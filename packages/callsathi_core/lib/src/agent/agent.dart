/// The Ask agent loop (FINAL_PLAN 5.1): DeepSeek V4.1 Flash on Fireworks,
/// temperature 0.2, tool calling, at most 4 tool rounds and 15 s, source
/// cards with Retry at 6 s. Genkit runs the tool loop (genkit_loop.dart).
/// Every model round trip goes through the credit gateway (about 1.2 to
/// 1.5 s each from India, more with reasoning), so 8 s was too tight for a
/// three-round answer.
///
/// History rule: the assistant message is appended exactly as returned
/// (`ChatResult.message`, including provider fields such as
/// `reasoning_content`), then one `tool` message per `tool_call_id`. Earlier
/// turns are never rewritten.
library;

import 'dart:async';
import 'dart:convert';

import 'package:genkit/genkit.dart' as genkit;

import '../dto/dtos.dart';
import '../llm/fireworks.dart';
import '../memory/ask_history.dart' show AskHistory, evidenceOwners;
import '../ports/ports.dart';
import '../retrieval/call_search.dart';
import '../retrieval/models.dart';
import 'conversation.dart';
import 'drafts.dart';
import 'guardrails.dart';
import 'prompt.dart';
import 'scope.dart';
import 'tools.dart';

part 'genkit_loop.dart';

class AgentBudget {
  const AgentBudget({
    this.maxToolRounds = 4,
    this.fallbackAfter = const Duration(seconds: 6),
    this.hardLimit = const Duration(seconds: 15),
  });
  final int maxToolRounds;

  /// With no answer yet, show the top source cards and Retry.
  final Duration fallbackAfter;

  /// Stop waiting for the model.
  final Duration hardLimit;
}

enum AskOutcome {
  /// A cited answer.
  answered,

  /// Nothing supported an answer: "I couldn't find that in your calls" plus
  /// the top 3 hits.
  notFound,

  /// The agent took too long or failed: source cards and Retry.
  fallback,

  /// No network: keyword results, labelled "Offline results".
  offline,

  /// Not something Ask is for ([AskAnswer.declined]): one sentence that says
  /// what it can do instead, and nothing else.
  declined,
}

class AskAnswer {
  const AskAnswer({
    required this.outcome,
    required this.text,
    this.parts = const [],
    this.citations = const [],
    this.unverifiedNumbers = const [],
    this.drafts = const [],
    this.sources = const [],
    this.offline = false,
    this.canRetry = false,
    this.steps = const [],
    this.evidencePeople = const [],
    this.textForModel,
  });

  AskAnswer.declined(OffScope why, {List<int> evidencePeople = const []})
      : this(
          outcome: AskOutcome.declined,
          text: why.line,
          parts: [TextPart(why.line)],
          evidencePeople: evidencePeople,
        );

  final AskOutcome outcome;

  /// Plain text (citations removed, unverified numbers tagged).
  final String text;

  /// The answer as text, citation chips and unverified numbers, for display.
  final List<AnswerPart> parts;
  final List<CitationChip> citations;
  final List<String> unverifiedNumbers;
  final List<DraftCard> drafts;

  /// Source cards (Passages), cited ones first.
  final List<PassageHit> sources;

  /// Some results are keyword-only.
  final bool offline;
  final bool canRetry;
  final List<AgentStep> steps;

  /// Every Person any tool returned during the turn (search hits, contacts,
  /// Promises, calls, clips, Notes, drafts), cited or not, so a saved turn
  /// is found when one of them is erased even if the answer names them
  /// without a citation ([TurnContext.personIds]).
  final List<int> evidencePeople;

  /// The answer as a follow-up's model and Ask history get it, when that is
  /// not what [parts] say: a calendar answer without its event titles, which
  /// stay on the phone's screen.
  final String? textForModel;

  String? get offlineLabel => offline ? SearchResult.offlineLabel : null;

  static const notFoundText = "I couldn't find that in your calls";
  static const notFoundAnywhereText = "I couldn't find that in your calls or messages";
  static const slowText = 'Still working. Here are the closest matches.';
  static const timedOutText = 'That took too long. Here are the closest matches.';
  static const offlineText = "You're offline. Here are keyword matches.";
  static const errorText = "Couldn't reach the AI. Here are keyword matches.";
}

/// [AskRun.answer] fails with this when the User stopped the run
/// ([AskRun.cancel]).
class AskCancelled implements Exception {
  const AskCancelled();
  @override
  String toString() => 'AskCancelled';
}

/// One Ask turn in progress.
class AskRun {
  AskRun._(this.steps, this.answers, this.answer, this._found, this._cancel);

  /// Every step, as it happens (also logged under [AgentStep.logTag]).
  final Stream<AgentStep> steps;

  /// The 6 s fallback (if it fires), then the final answer.
  final Stream<AskAnswer> answers;

  /// The final answer (by [AgentBudget.hardLimit]).
  final Future<AskAnswer> answer;

  final List<PassageHit> Function() _found;

  /// The moments the agent's tools have found so far (search hits, the
  /// Passages of get_last_calls), still in Memory, in first-seen order. The
  /// 6 s source cards show these; empty until a tool has returned some.
  List<PassageHit> get found => _found();

  final void Function() _cancel;

  /// The User pressed Stop: the run stops waiting for the model and its
  /// tools at once, adds no more steps or answers, closes [steps] and
  /// [answers], and [answer] fails with [AskCancelled]. Nothing of it is
  /// recorded in the conversation, so the next question is not a follow-up
  /// of this one. A model request already sent finishes on its own and is
  /// ignored. No effect once the run has finished.
  void cancel() => _cancel();
}

class AskAgent {
  AskAgent({
    required this.llm,
    required this.tools,
    required this.search,
    required this.guard,
    this.connectivity,
    this.clock = const SystemClock(),
    this.log = const NullLog(),
    this.model = FireworksModels.deepseekFlash,
    this.temperature = 0.2,
    this.budget = const AgentBudget(),
    this.traceText = false,
  });

  final LlmClient llm;
  final AskTools tools;
  final CallSearch search;
  final AnswerGuard guard;
  final Connectivity? connectivity;
  final Clock clock;
  final Log log;
  final String model;
  final double temperature;
  final AgentBudget budget;

  /// Puts the question, tool arguments, tool results and final text in the
  /// Genkit traces. Only for the dev lab, on made-up calls.
  final bool traceText;

  /// Runs one turn. With [conversation], earlier exchanges of the session go
  /// to the model so a follow-up is understood, and this turn is recorded in
  /// it. A follow-up without [personId] stays on the session's Person.
  ///
  /// [heard]: the words are the Other party's, from a live call. The User
  /// asked for help with them, but they are not the User's instructions, and
  /// nothing can be drafted from them.
  AskRun run(String question, {int? personId, AskConversation? conversation, bool heard = false}) {
    final steps = StreamController<AgentStep>();
    final answers = StreamController<AskAnswer>();
    final done = Completer<AskAnswer>();
    final followUp = conversation?.isFollowUpAt(clock.nowMs()) ?? false;
    final person = personId ?? (followUp ? conversation!.personId : null);
    final turn = _Turn(this, question, person, steps, answers, done, conversation: conversation, followUp: followUp, heard: heard);
    unawaited(turn.run());
    return AskRun._(steps.stream, answers.stream, done.future, () => turn._liveHits(turn.ctx.hits), turn.cancel);
  }
}

class _HardLimit implements Exception {}

class _Stopped implements Exception {}

class _Turn {
  _Turn(this.a, this.question, this.personId, this.steps, this.answers, this.done,
      {this.conversation, this.followUp = false, this.heard = false})
      : ctx = TurnContext(
          question: question,
          personId: personId,
          heard: heard,
          mayDraft: !heard && wantsDraft(question, [for (final e in conversation?.exchanges ?? const <AskExchange>[]) e.question]),
          earlier: [if (followUp) for (final e in conversation!.exchanges) '${e.question} ${e.answerForModel}'],
        ),
        _epoch = _eraseEpoch(a) {
    if (followUp) {
      final carried = conversation!.carriedIds(a.clock.nowMs());
      ctx.passageIds.addAll(carried.passages);
      ctx.noteSectionIds.addAll(carried.notes);
      ctx.chatKeys.addAll(carried.chats);
      // The earlier answers' Persons are evidence of this one too.
      ctx.personIds.addAll(carried.people);
      try {
        ctx.personIds.addAll(evidenceOwners(a.guard.db, carried.passages, carried.notes));
      } on Object {
        // Memory closing: the save-time checks still catch an erase.
      }
    }
  }

  /// [AskHistory.eraseEpoch] when the turn started (null: unreadable).
  final int? _epoch;

  static int? _eraseEpoch(AskAgent a) {
    try {
      return AskHistory(a.guard.db).eraseEpoch();
    } on Object {
      return null;
    }
  }

  /// No Person was deleted or marked Private (and no Sample removed) while
  /// the turn ran.
  bool get _noEraseSince => _epoch != null && _eraseEpoch(a) == _epoch;

  /// The session this turn is recorded in (null: a one-off question).
  final AskConversation? conversation;

  /// The session has earlier exchanges that go to the model.
  final bool followUp;

  /// The question was said by the Other party on a live call.
  final bool heard;

  final AskAgent a;
  final String question;
  final int? personId;
  final StreamController<AgentStep> steps;
  final StreamController<AskAnswer> answers;
  final Completer<AskAnswer> done;
  final TurnContext ctx;
  final sw = Stopwatch();
  final trace = <AgentStep>[];
  var _i = 0;
  var _finished = false;

  /// Completes when the User stops the run ([cancel]).
  final _stop = Completer<void>();
  bool get _stopped => _stop.isCompleted;

  void cancel() {
    if (_finished || _stopped) return;
    _stop.complete();
  }

  /// [f], unless the User stops the run first: then [_Stopped]. The losing
  /// future's result or error is ignored.
  Future<T> _orStop<T>(Future<T> f) {
    if (_stopped) throw _Stopped();
    return Future.any<T>([f, _stop.future.then<T>((_) => throw _Stopped())]);
  }

  void emit(AgentStepKind kind, String label, {String? tool, Map<String, Object?>? detail}) {
    final s = AgentStep(index: _i++, kind: kind, label: label, elapsedMs: sw.elapsedMilliseconds, tool: tool, detail: detail);
    trace.add(s);
    if (!steps.isClosed) steps.add(s);
    // Labels can hold the User's search terms (a name, a number, a phrase
    // from a call), so info gets only the shape of the step; the full label
    // stays in the on-screen trace and at debug. A tool name the model made
    // up is free text too.
    final safeTool = tool == null || AskTools.names.contains(tool) || tool == AskTools.messagesTool ? tool : 'unknown';
    final count = detail?['count'] ?? detail?['found'];
    a.log.log(AgentStep.logTag, LogLevel.info,
        'step ${s.index} ${kind.name}${safeTool == null ? '' : ' $safeTool'}${count == null ? '' : ' n=$count'} ${s.elapsedMs}ms');
    a.log.log(AgentStep.logTag, LogLevel.debug, s.toString());
  }

  Future<void> run() async {
    sw.start();
    final timer = Timer(a.budget.fallbackAfter, _showFallback);
    AskAnswer result;
    try {
      if (offScope(question, heard: heard) case final why?) {
        emit(AgentStepKind.answer, 'Not a question about your calls');
        result = AskAnswer.declined(why);
      } else if (a.connectivity != null && !a.connectivity!.isOnline) {
        emit(AgentStepKind.error, 'Offline: searching by keyword');
        result = await _sourcesAnswer(AskOutcome.offline, AskAnswer.offlineText, offline: true);
      } else {
        result = await _loop();
      }
    } on _Stopped {
      _end(timer);
      return;
    } on _HardLimit {
      emit(AgentStepKind.fallback, 'Stopped at ${a.budget.hardLimit.inSeconds} s: showing top sources');
      result = await _sourcesAnswer(AskOutcome.fallback, AskAnswer.timedOutText, retry: true);
    } on ApiTimeout {
      emit(AgentStepKind.fallback, 'Stopped at ${a.budget.hardLimit.inSeconds} s: showing top sources');
      result = await _sourcesAnswer(AskOutcome.fallback, AskAnswer.timedOutText, retry: true);
    } catch (e) {
      final offline = (e is ApiError && e.status == 0) || (a.connectivity != null && !a.connectivity!.isOnline);
      emit(AgentStepKind.error, offline ? 'Offline: searching by keyword' : 'The AI did not answer: showing keyword results',
          detail: {'error': e.runtimeType.toString()});
      result = await _sourcesAnswer(offline ? AskOutcome.offline : AskOutcome.fallback,
          offline ? AskAnswer.offlineText : AskAnswer.errorText,
          offline: offline, retry: true);
    }
    if (_stopped) {
      _end(timer);
      return;
    }
    _finished = true;
    timer.cancel();
    final withSteps = _withSteps(result);
    // Recorded before the answer is delivered, so the next question sees it.
    // Not when someone was erased while it ran: it may have read their rows.
    if (_noEraseSince) conversation?.record(question, withSteps, atMs: a.clock.nowMs(), personId: personId);
    answers.add(withSteps);
    // close() futures only complete once someone listens; never wait on them.
    unawaited(answers.close());
    unawaited(steps.close());
    done.complete(withSteps);
  }

  /// The User stopped the run: nothing more is shown or recorded.
  void _end(Timer timer) {
    _finished = true;
    timer.cancel();
    a.log.log(AgentStep.logTag, LogLevel.info, 'stopped by the User ${sw.elapsedMilliseconds}ms');
    unawaited(answers.close());
    unawaited(steps.close());
    // Nobody may be waiting on it: the stop must not surface as an uncaught error.
    done.future.ignore();
    done.completeError(const AskCancelled());
  }

  Future<AskAnswer> _loop() async {
    emit(AgentStepKind.planning, 'Reading your question');
    ctx.standIns = await _orStop(a.tools.standIns());
    final prior = [
      // An earlier answer can hold what a message said.
      for (final m in followUp ? conversation!.priorMessages(a.clock.nowMs()) : const <Map<String, dynamic>>[])
        m['role'] == 'assistant' && ctx.standIns != null ? {...m, 'content': ctx.standIns!.hide(m['content'] as String).text} : m,
    ];
    if (prior.isNotEmpty) emit(AgentStepKind.planning, 'Following up on ${prior.length ~/ 2} earlier ${prior.length == 2 ? 'question' : 'questions'}');
    final messages = <Map<String, dynamic>>[
      {
        'role': 'system',
        'content': askSystemPrompt(nowMs: a.clock.nowMs(), personContext: _personContext(), followUp: prior.isNotEmpty, heard: heard, messages: ctx.standIns != null),
      },
      ...prior,
      {'role': 'user', 'content': heard ? heardOnCall(question) : question},
    ];
    final answer = await _generate(messages);
    final content = ctx.standIns?.restore(answer) ?? answer;

    final g = a.guard.check(withoutDecline(content), ctx);
    // The model says it is not for Ask, or answered with code. A cited
    // sentence in front does not make code an answer about a call.
    if ((g.hasCitation ? null : declineIn(content)) ?? (hasCode(g.text) ? OffScope.code : null) case final why?) {
      emit(AgentStepKind.answer, 'Not a question about your calls');
      return AskAnswer.declined(why, evidencePeople: _people());
    }
    if (g.unsupported > 0) {
      emit(AgentStepKind.answer, 'Left out ${g.unsupported} ${g.unsupported == 1 ? 'sentence' : 'sentences'} your calls do not back');
    }
    if (g.droppedCitationIds.isNotEmpty) {
      emit(AgentStepKind.answer, 'Dropped ${g.droppedCitationIds.length} unknown citations',
          detail: {'dropped': g.droppedCitationIds});
    }
    final drafts = _liveDrafts();
    if (!g.hasCitation && ctx.calendarChecks.isNotEmpty) {
      // A calendar question: the answer is made from the calendar itself,
      // so no time in it is the model's own.
      final text = {for (final c in ctx.calendarChecks) c.answer()}.join('\n');
      emit(AgentStepKind.answer, 'Answer ready from your calendar', detail: {'drafts': ctx.drafts.length});
      return AskAnswer(
        outcome: AskOutcome.answered,
        text: text,
        parts: [TextPart(text)],
        drafts: drafts,
        offline: ctx.offline,
        evidencePeople: _people(),
        textForModel: {for (final c in ctx.calendarChecks) c.answer(titles: false)}.join('\n'),
      );
    }
    if (!g.hasCitation && ctx.mayDraft && drafts.isNotEmpty) {
      const text = 'Draft ready.';
      emit(AgentStepKind.answer, 'Draft ready to check', detail: {'drafts': drafts.length});
      return AskAnswer(
        outcome: AskOutcome.answered,
        text: text,
        parts: const [TextPart(text)],
        drafts: drafts,
        offline: ctx.offline,
        evidencePeople: _people(),
      );
    }
    if (!g.hasCitation) {
      emit(AgentStepKind.answer, 'Nothing in your calls${ctx.standIns == null ? '' : ' or messages'} supports an answer');
      return _sourcesAnswer(AskOutcome.notFound, ctx.standIns == null ? AskAnswer.notFoundText : AskAnswer.notFoundAnywhereText, limit: 3, offline: ctx.offline);
    }
    final cited = g.citations.where((c) => c.kind == CitationKind.passage).map((c) => c.id).toList();
    final sources = [
      ...a.search.loadPassages(cited)..sort((x, y) => cited.indexOf(x.passageId).compareTo(cited.indexOf(y.passageId))),
      ..._liveHits(ctx.hits.where((h) => !cited.contains(h.passageId))),
    ].take(5).toList();
    emit(AgentStepKind.answer,
        'Answer ready: ${g.citations.length} ${g.citations.length == 1 ? 'source' : 'sources'}'
        '${g.unverifiedNumbers.isEmpty ? '' : ', ${g.unverifiedNumbers.length} unverified'}',
        detail: {'citations': g.citations.length, 'unverified': g.unverifiedNumbers.length, 'drafts': ctx.drafts.length});
    return AskAnswer(
      outcome: AskOutcome.answered,
      text: g.text,
      parts: g.parts,
      citations: g.citations,
      unverifiedNumbers: g.unverifiedNumbers,
      drafts: drafts,
      sources: sources,
      offline: ctx.offline,
      evidencePeople: _people(),
    );
  }

  /// This turn's drafts whose Promise, Task, Person and Passages are all
  /// still in Memory: a draft built from a row erased while the agent ran
  /// (its Person deleted or marked Private, its call reprocessed) is not
  /// offered.
  ///
  /// After any erase while the turn ran, no draft is offered: an id the
  /// agent saw may now name a new row. A message also needs its Person to
  /// still have the number it was drafted to.
  List<DraftCard> _liveDrafts() {
    if (ctx.drafts.isEmpty || !_noEraseSince) return const [];
    final db = a.guard.db.db;
    bool has(String table, int id) => db.select('SELECT 1 FROM $table WHERE id = ?', [id]).isNotEmpty;
    try {
      return [
        for (final d in ctx.drafts)
          if (switch (d) {
            TaskDraft() => has('promise', d.promiseId),
            EventDraft() => has('task', d.taskId),
            MessageDraft() => db.select('SELECT 1 FROM person_phone WHERE person_id = ? AND e164 = ?',
                    [d.personId, d.e164AtDraft]).isNotEmpty &&
                db.select('SELECT count(*) AS n FROM passage WHERE id IN (SELECT value FROM json_each(?))',
                        [jsonEncode(d.passageIds.toSet().toList())]).first['n'] ==
                    d.passageIds.toSet().length,
          })
            d,
      ];
    } on Object {
      return const [];
    }
  }

  /// [hits] whose Passage is still in Memory (a source card found earlier in
  /// the turn may belong to someone erased since).
  List<PassageHit> _liveHits(Iterable<PassageHit> hits) {
    final list = hits.toList();
    if (list.isEmpty) return const [];
    try {
      final live = {
        for (final r in a.guard.db.db.select('SELECT id FROM passage WHERE id IN (SELECT value FROM json_each(?))',
            [jsonEncode([for (final h in list) h.passageId])]))
          r['id'] as int,
      };
      return [for (final h in list) if (live.contains(h.passageId)) h];
    } on Object {
      return const [];
    }
  }

  /// Every Person this turn's tools returned, plus its source cards'.
  List<int> _people([Iterable<PassageHit> hits = const []]) => [
        ...{...ctx.personIds, for (final h in hits) h.personId},
      ];

  Future<void> _showFallback() async {
    if (_finished || _stopped) return;
    final ans = await _sourcesAnswer(AskOutcome.fallback, AskAnswer.slowText, retry: true);
    if (_finished || _stopped) return;
    emit(AgentStepKind.fallback, 'Taking longer than ${a.budget.fallbackAfter.inSeconds} s: showing top sources',
        detail: {'sources': [for (final s in ans.sources) s.passageId]});
    answers.add(_withSteps(ans));
  }

  /// Source cards: this turn's search hits, else a keyword search on the
  /// question itself.
  Future<AskAnswer> _sourcesAnswer(AskOutcome outcome, String text,
      {int limit = 5, bool offline = false, bool retry = false}) async {
    var hits = _liveHits(ctx.hits).take(limit).toList();
    if (hits.isEmpty) {
      final res = await a.search.search(SearchRequest(
        query: question,
        rawQuery: question,
        personId: personId,
        k: limit,
        keywordOnly: true,
      ));
      hits = res.hits;
    }
    return AskAnswer(
      outcome: outcome,
      text: text,
      parts: [TextPart(text)],
      drafts: _liveDrafts(),
      sources: hits,
      offline: offline || ctx.offline,
      canRetry: retry,
      evidencePeople: _people(hits),
    );
  }

  AskAnswer _withSteps(AskAnswer x) => AskAnswer(
        outcome: x.outcome,
        text: x.text,
        parts: x.parts,
        citations: x.citations,
        unverifiedNumbers: x.unverifiedNumbers,
        drafts: x.drafts,
        sources: x.sources,
        offline: x.offline,
        canRetry: x.canRetry,
        steps: List.unmodifiable(trace),
        evidencePeople: x.evidencePeople,
        textForModel: x.textForModel,
      );

  String? _personContext() {
    if (personId == null) return null;
    final p = a.search.loadPeople([personId!]);
    if (p.isEmpty) return null;
    final c = p.first;
    return 'The User opened Ask from Person ${c.personId} (${c.name}${c.role == null ? '' : ', ${c.role}'}). '
        'Questions are about this Person unless they say otherwise.';
  }

  static Map<String, dynamic>? _argsOrNull(String json) {
    try {
      final v = jsonDecode(json);
      return v is Map ? v.cast<String, dynamic>() : null;
    } catch (_) {
      return null;
    }
  }
}
