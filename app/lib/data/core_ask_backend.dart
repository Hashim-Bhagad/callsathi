/// [AskBackend] over the core's AskService (FINAL_PLAN 5.1): the fast path
/// for short Person or role queries, else the agent with its visible steps.
library;

import 'dart:async';

import 'package:callsathi_core/ask.dart' as core;
import 'package:callsathi_core/callsathi_core.dart' show AgentStep, AgentStepKind;
import 'package:callsathi_core/memory.dart' as mem show AskHistory, AskTurnRecord;

import 'ask_backend.dart';
import 'memory_repo.dart';

class CoreAskBackend implements AskBackend, ResumableAskBackend {
  CoreAskBackend(this.repo, this._service, {this.fastMergeWait = const Duration(milliseconds: 1500)});

  /// Reads over the same Memory the service searches.
  final MemoryRepo repo;
  final Future<core.AskService> _service;

  /// How long the fast path waits for vector results before it shows the
  /// keyword ones.
  final Duration fastMergeWait;

  @override
  bool get isSample => false;

  /// This Ask session's earlier exchanges. The turns themselves are saved
  /// in Ask history by the controller; this object is rebuilt from them by
  /// [resumeConversation] after a restart. The core prunes any exchange
  /// whose Passages or Person were since deleted or marked Private before it
  /// reaches the model again.
  var _conversation = core.AskConversation();

  @override
  void resumeConversation(List<mem.AskTurnRecord> turns) =>
      _conversation = core.restoreAskConversation(mem.AskHistory(repo.memory), turns);

  /// A fresh object, not clear(): a question still running from the old
  /// session holds the old one, so its late answer can never be recorded
  /// into (or bind a Person to) the new session.
  @override
  void newConversation() => _conversation = core.AskConversation();

  /// The agent runs still in progress, by [_runKey], so the 6 s cards can
  /// show what the agent has found so far.
  final _running = <String, core.AskRun>{};

  static String _runKey(String question, int? personId) => '${personId ?? ''}|${question.trim()}';

  /// The 6 s source cards: the moments the agent has found so far for this
  /// question (a search, the last call it read), else keyword matches on
  /// the question (FTS5 only, works offline).
  @override
  Future<List<Citation>> sources(String question, {int? personId}) async {
    final found = _running[_runKey(question, personId)]?.found ?? const [];
    if (found.isNotEmpty) return [for (final h in found.take(4)) citationOfHit(h)];
    return [
      for (final h in repo.searchPassages(question, limit: 4, personId: personId))
        Citation(
          callId: h.passage.callId,
          personName: h.personName,
          callStartedAtMs: h.callStartedAt,
          tStartMs: h.tStartMs,
          quote: h.quote,
        ),
    ];
  }

  /// Re-reads the recipient and content through the core AskService.
  @override
  Future<core.ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async {
    final card = draft.card;
    if (card == null) return const core.ConfirmCheck.blocked("This draft can't be checked. Ask again.");
    return (await _service).confirm(card, editedBody: editedBody, editedTitle: editedTitle);
  }

  /// Cancelling does not end an `async*` body that is waiting, so [_ask] is
  /// told, and starts no run after Stop or a new session.
  @override
  Stream<AskEvent> ask(String question, {int? personId}) {
    final conversation = _conversation;
    var stopped = false;
    late final StreamSubscription<AskEvent> events;
    late final StreamController<AskEvent> out;
    out = StreamController(
      onListen: () => events = _ask(question, personId, conversation, () => stopped)
          .listen(out.add, onError: out.addError, onDone: out.close),
      onCancel: () {
        stopped = true;
        return events.cancel();
      },
    );
    return out.stream;
  }

  Stream<AskEvent> _ask(String question, int? personId, core.AskConversation conversation, bool Function() stopped) async* {
    final service = await _service;
    if (stopped()) return;
    final q = question.trim();
    // The controller always passes the session's scope: none means "Ask
    // about everyone", so a follow-up must not stay on an earlier Person.
    if (personId == null) conversation.unbind();

    // A follow-up or a Person-bound question needs the agent, not keywords.
    final followUp = service.isFollowUp(conversation);
    if (personId == null && !followUp && service.isFastQuery(q)) {
      // FINAL_PLAN 5.5: keyword People and Passages at once, then the
      // vector matches merged in when the query embedding returns.
      final sw = Stopwatch()..start();
      final fast = service.fastSearch(q);
      // A late failure of the merged search must not go unhandled.
      unawaited(fast.merged.then((_) {}, onError: (Object _) {}));
      AskPeopleEvent cards(core.FastSearchResult r) {
        final people = [for (final c in r.people) ?repo.person(c.personId)];
        final passages = [for (final h in r.passages.take(3)) citationOfHit(h)];
        return AskPeopleEvent(
          people,
          passages: passages,
          fromSample: people.any((p) => p.isSample) || _anySample(passages),
          offline: r.offline,
          record: core.askTurnAnswerOfPeople(
            [for (final p in people) p.id],
            r.passages.take(3).toList(),
            offline: r.offline,
            // A card left out because its Person is gone still counts.
            alsoFrom: [for (final c in r.people) c.personId],
          ),
        );
      }
      bool any(AskPeopleEvent e) => e.people.isNotEmpty || e.passages.isNotEmpty;
      final first = cards(fast.immediate);
      if (any(first)) {
        yield AskStepEvent(AgentStep(
          index: 0,
          kind: AgentStepKind.toolCall,
          label: "Searching by keyword: '$q', ${first.people.length} ${first.people.length == 1 ? 'person' : 'people'}, "
              '${first.passages.length} ${first.passages.length == 1 ? 'moment' : 'moments'}',
          elapsedMs: sw.elapsedMilliseconds,
          tool: 'search_people',
        ));
        yield first;
      }
      core.FastSearchResult? merged;
      try {
        merged = await fast.merged.timeout(fastMergeWait);
      } on Object {
        // Keep the keyword results.
      }
      if (stopped()) return;
      if (merged != null && merged.offline && any(first)) {
        // Same cards, now labelled: nothing by meaning could be added.
        yield cards(merged);
        return;
      }
      final second = merged == null || !merged.withVectors ? null : cards(merged);
      if (second != null && any(second) && !_sameCards(first, second)) {
        yield AskStepEvent(AgentStep(
          index: 1,
          kind: AgentStepKind.toolCall,
          label: 'Matches by meaning added',
          elapsedMs: sw.elapsedMilliseconds,
          tool: 'search_people',
        ));
        yield second;
        return;
      }
      if (any(first)) return;
      if (second != null && any(second)) {
        yield second;
        return;
      }
    }

    final run = service.ask(q, personId: personId, conversation: conversation);
    final key = _runKey(q, personId);
    _running[key] = run;
    void finished() {
      if (identical(_running[key], run)) _running.remove(key);
    }
    // The controller stops listening when the User presses Stop (or the
    // session ends): the run stops too, so no late answer is made.
    final events = StreamController<AskEvent>(onCancel: run.cancel);
    final stepsDone = Completer<void>();
    // A step that arrives after the answer closed the stream is dropped:
    // the listener is stopped first, and every add checks.
    final steps = run.steps.listen(
      (s) {
        if (!events.isClosed) events.add(AskStepEvent(s));
      },
      onDone: () {
        if (!stepsDone.isCompleted) stepsDone.complete();
      },
      onError: (Object _) {},
    );
    unawaited(run.answer.then(
      (a) async {
        // Let the last steps arrive before the answer.
        await stepsDone.future.timeout(const Duration(milliseconds: 200), onTimeout: () {});
        if (!events.isClosed) events.add(AskAnswerEvent(mapAnswer(a)));
      },
      onError: (Object e, StackTrace st) {
        if (!events.isClosed) events.addError(e, st);
      },
    ).whenComplete(() async {
      finished();
      await steps.cancel();
      await events.close();
    }));
    yield* events.stream;
  }

  static bool _sameCards(AskPeopleEvent a, AskPeopleEvent b) =>
      a.people.map((p) => p.id).join(',') == b.people.map((p) => p.id).join(',') &&
      a.passages.map((c) => '${c.callId}@${c.tStartMs}').join(',') == b.passages.map((c) => '${c.callId}@${c.tStartMs}').join(',');

  /// The core answer in the app's answer model.
  AskAnswer mapAnswer(core.AskAnswer a) {
    final byPassage = {for (final h in a.sources) h.passageId: h};
    final chips = <Citation>[
      for (final c in a.citations)
        if (c.kind == core.CitationKind.passage && c.callId != null)
          Citation(
            callId: c.callId!,
            personName: c.personName ?? byPassage[c.id]?.personName ?? 'New number',
            callStartedAtMs: byPassage[c.id]?.callStartedAt ?? repo.call(c.callId!)?.startedAt ?? 0,
            tStartMs: c.tStartMs ?? 0,
            quote: c.quoteOriginal ?? byPassage[c.id]?.textOriginal ?? '',
          ),
    ];
    final sourceCards = [for (final h in a.sources.take(3)) citationOfHit(h)];
    final answered = a.outcome == core.AskOutcome.answered;
    final notes = [
      for (final c in a.citations)
        if (c.kind == core.CitationKind.note) NoteSource(noteSectionId: c.id, label: c.label),
    ];
    final shown = answered ? chips : sourceCards;
    // "Which one do you mean?": the cited moments become options to tap.
    final options = answered ? optionsOf(a.text, chips) : const <Citation>[];
    return AskAnswer(
      text: a.text,
      fromSample: _anySample(shown),
      citations: options.isEmpty ? shown : const [],
      options: options,
      notes: answered ? notes : const [],
      messages: answered ? [for (final c in a.citations) ?c.message] : const [],
      unverified: a.unverifiedNumbers,
      drafts: [for (final d in a.drafts) draftOf(d)],
      notFound: a.outcome == core.AskOutcome.notFound,
      offline: a.offline,
      canRetry: a.canRetry,
      asSources: !answered,
      spoken: core.spokenAnswer(a),
      record: core.askTurnAnswerOf(a),
    );
  }

  /// Whether any cited call is a seeded Sample call.
  bool _anySample(List<Citation> cites) => {for (final c in cites) c.callId}.any((id) => repo.call(id)?.isSample ?? false);

  static Citation citationOfHit(core.PassageHit h) => Citation(
        callId: h.callId,
        personName: h.personName,
        callStartedAtMs: h.callStartedAt,
        tStartMs: h.tStartMs,
        quote: h.textOriginal,
      );

  static DraftAction draftOf(core.DraftCard d) => switch (d) {
        core.TaskDraft() => DraftAction(
            kind: DraftKind.task,
            title: d.title,
            recipientName: d.personName,
            dueAtMs: d.dueAt,
            promiseId: d.promiseId,
            card: d,
          ),
        core.EventDraft() => DraftAction(kind: DraftKind.calendar, title: d.title, dueAtMs: d.startAt, card: d),
        core.MessageDraft() => DraftAction(
            kind: d.channel == core.MessageChannel.whatsapp ? DraftKind.whatsapp : DraftKind.sms,
            title: '${d.channel == core.MessageChannel.whatsapp ? 'WhatsApp' : 'SMS'} to ${d.personName}',
            body: d.body,
            recipientName: d.personName,
            e164: d.e164AtDraft,
            card: d,
          ),
      };
}
