/// The seam between the Ask screen and the Ask agent. `CoreAskBackend`
/// (core_ask_backend.dart) implements [AskBackend] over the core's
/// AskService when a Fireworks key is set and Memory has real calls.
/// Otherwise [SampleAskBackend] answers from the sample Memory with canned
/// agent steps, and says "Sample" on every answer.
library;

import 'dart:async';

import 'package:callsathi_core/ask.dart' as core show ConfirmCheck, DraftCard;
import 'package:callsathi_core/chat.dart' show ChatMessageHit;
import 'package:callsathi_core/memory.dart' as mem show AskTurnAnswer, AskTurnRecord;
import 'package:callsathi_core/callsathi_core.dart';

import '../ui/format.dart';
import 'memory_repo.dart';
import 'models.dart';
import 'sample_data.dart';
import 'clock.dart';

/// One cited fact: "Raju · 3 Dec · 02:14". Opens the Call at [tStartMs].
class Citation {
  const Citation({
    required this.callId,
    required this.personName,
    required this.callStartedAtMs,
    required this.tStartMs,
    required this.quote,
  });
  final int callId;
  final String personName;
  final int callStartedAtMs;
  final int tStartMs;

  /// From `text_original` only, never the English rewrite.
  final String quote;

  String get label => citationLabel(personName, callStartedAtMs, tStartMs);

  /// "Call with Raju · 3 Dec · 02:14": the head of a source card. The quote
  /// can hold both sides of the call, so the card names the call, not who
  /// said it.
  String get callLabel => 'Call with $label';
}

/// The follow-up a tapped option sends back to the agent ("Which one do you
/// mean?"): "The one with Raju on 3 Dec, at 02:14".
String optionFollowUp(Citation c) => '$_optionStart${c.personName}${_optionMoment(c)}';

const _optionStart = 'The one with ';
String _optionMoment(Citation c) => ' on ${formatDayMonth(c.callStartedAtMs)}, at ${formatOffset(c.tStartMs)}';

/// An answer that asks back ("...Which one do you mean?") and cites two or
/// more different moments lists those moments as options to tap. The
/// agent's prompt asks it to do exactly this when two People or quotes fit.
List<Citation> optionsOf(String text, List<Citation> cited) {
  if (!text.trim().endsWith('?')) return const [];
  final byMoment = <String, Citation>{};
  for (final c in cited) {
    byMoment.putIfAbsent('${c.callId}@${c.tStartMs}', () => c);
  }
  return byMoment.length >= 2 ? byMoment.values.toList() : const [];
}

/// A Note section the answer cites ("Tile pitch · Rates"). Notes have no
/// call or moment, so they show as their own chip and open Notes.
class NoteSource {
  const NoteSource({required this.noteSectionId, required this.label});
  final int noteSectionId;
  final String label;
}

enum DraftKind { task, calendar, whatsapp, sms }

/// Something the agent prepared but never does alone: the User confirms it.
class DraftAction {
  const DraftAction({
    required this.kind,
    required this.title,
    this.body,
    this.recipientName,
    this.e164,
    this.dueAtMs,
    this.promiseId,
    this.card,
  });
  final DraftKind kind;
  final String title;
  final String? body;
  final String? recipientName;
  final String? e164;
  final int? dueAtMs;
  final int? promiseId;

  /// The core draft this came from, re-checked by [AskBackend.confirm].
  /// Null for the sample's canned drafts.
  final core.DraftCard? card;
}

class AskAnswer {
  const AskAnswer({
    required this.text,
    this.citations = const [],
    this.notes = const [],
    this.messages = const [],
    this.unverified = const [],
    this.drafts = const [],
    this.options = const [],
    this.notFound = false,
    this.offline = false,
    this.canRetry = false,
    this.asSources = false,
    this.spoken,
    this.fromSample = false,
    this.record,
  });

  final String text;

  /// What Ask history stores for this answer (the core's guarded text with
  /// citation markers and the evidence ids). Null: the controller builds it
  /// from [citations] (the sample's canned answers).
  final mem.AskTurnAnswer? record;

  /// It cites seeded Sample calls in real Memory, so it is labelled Sample
  /// (story 98) even though the agent is live.
  final bool fromSample;

  /// The answer as one short line for hands-free Ask (text-to-speech):
  /// sources named once at the end, drafts never confirmed by voice.
  final String? spoken;

  String get speakable => spoken ?? text;
  final List<Citation> citations;

  /// Note sections the answer cites, beside the call [citations].
  final List<NoteSource> notes;

  /// Chat messages the answer cites (WhatsApp, Slack).
  final List<ChatMessageHit> messages;

  /// Substrings of [text] (numbers) not found in any cited Passage.
  final List<String> unverified;
  final List<DraftAction> drafts;

  /// Dated options when two People or quotes fit ("Which one do you mean?").
  final List<Citation> options;

  /// "I couldn't find that in your calls" plus the top hits in [citations].
  final bool notFound;

  /// Keyword results only (no network).
  final bool offline;

  /// The agent timed out or failed; the source cards come with Retry.
  final bool canRetry;

  /// [citations] are search hits, not cited claims: show each with its quote.
  final bool asSources;
}

sealed class AskEvent {
  const AskEvent();
}

class AskStepEvent extends AskEvent {
  const AskStepEvent(this.step);
  final AgentStep step;
}

/// The fast path: a short query that names a Person or role.
class AskPeopleEvent extends AskEvent {
  const AskPeopleEvent(this.people, {this.passages = const [], this.fromSample = false, this.offline = false, this.record});
  final List<PersonRow> people;
  final List<Citation> passages;

  /// What Ask history stores (see [AskAnswer.record]).
  final mem.AskTurnAnswer? record;

  /// Keyword matches only: the search by meaning could not reach the network.
  final bool offline;

  /// Some card is a seeded Sample Person or call (story 98).
  final bool fromSample;
}

class AskAnswerEvent extends AskEvent {
  const AskAnswerEvent(this.answer);
  final AskAnswer answer;
}

abstract interface class AskBackend {
  /// True for the sample: the screen labels every answer "Sample".
  bool get isSample;

  /// Steps, then exactly one [AskAnswerEvent] or [AskPeopleEvent].
  /// [personId] binds the question to one Person ("Ask about this Person").
  /// Questions in one session are follow-ups of each other ("the one from
  /// 3 Dec") until [newConversation].
  Stream<AskEvent> ask(String question, {int? personId});

  /// Starts a fresh session: earlier questions no longer inform the next one.
  void newConversation();

  /// Keyword source cards for the 6 s fallback (offline-safe, fast). With
  /// [personId] (an Ask bound to one Person) only their calls are shown.
  Future<List<Citation>> sources(String question, {int? personId});

  /// The confirm-time re-check of [draft], with the User's edits. Act only
  /// when the result is ok, and on its payload; otherwise show its problem.
  Future<core.ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle});
}

/// A backend whose session can continue after a restart.
abstract interface class ResumableAskBackend {
  /// [turns] (oldest first, from Ask history) inform the next question
  /// again, minus any whose evidence has since left Memory.
  void resumeConversation(List<mem.AskTurnRecord> turns);
}

/// Canned agent over the sample Memory; falls back to real FTS keyword search.
class SampleAskBackend implements AskBackend {
  SampleAskBackend(this.repo, {this.stepDelay = const Duration(milliseconds: 350), this.offline = false});

  final MemoryRepo repo;
  final Duration stepDelay;
  final bool offline;

  @override
  bool get isSample => true;

  @override
  Future<List<Citation>> sources(String question, {int? personId}) async =>
      [for (final h in repo.searchPassages(question, limit: 4, personId: personId)) _hitCitation(h)];

  /// The sample's drafts are canned (no core draft): nothing to re-check.
  @override
  Future<core.ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async =>
      const core.ConfirmCheck.ok({});

  Citation _hitCitation(PassageHit h) => Citation(
        callId: h.passage.callId,
        personName: h.personName,
        callStartedAtMs: h.callStartedAt,
        tStartMs: h.tStartMs,
        quote: h.quote,
      );

  /// A canned moment. Null when Ask is bound to someone else ([personId]).
  Citation? _cite(String sourceKey, int turnIdx, int? personId) {
    final rows = repo.memory.db.select('''
      SELECT c.id, c.started_at, p.display_name, t.t_start_ms, t.text_original
      FROM call c JOIN person p ON p.id = c.person_id JOIN turn t ON t.call_id = c.id AND t.idx = ?
      WHERE c.source_key = ? AND c.person_id = COALESCE(?, c.person_id)''', [turnIdx, sourceKey, personId]);
    if (rows.isEmpty) return null;
    final r = rows.first;
    return Citation(
      callId: r['id'] as int,
      personName: (r['display_name'] as String?) ?? 'New number',
      callStartedAtMs: r['started_at'] as int,
      tStartMs: r['t_start_ms'] as int,
      quote: r['text_original'] as String,
    );
  }

  /// The two courier calls of "Which one do you mean?".
  List<Citation> _courierCalls(int? personId) => [
        ?_cite(SampleKeys.raju, 2, personId),
        ?_cite(SampleKeys.rajuOld, 0, personId),
      ];

  @override
  void newConversation() {}

  @override
  Stream<AskEvent> ask(String question, {int? personId}) async* {
    final sw = Stopwatch()..start();
    var i = 0;
    AgentStep step(AgentStepKind kind, String label, {String? tool}) =>
        AgentStep(index: i++, kind: kind, label: label, elapsedMs: sw.elapsedMilliseconds, tool: tool);
    Future<void> wait() => stepDelay == Duration.zero ? Future<void>.value() : Future<void>.delayed(stepDelay);

    final q = question.toLowerCase().trim();
    final words = RegExp(r'[\p{L}\p{N}]+', unicode: true).allMatches(q).length;

    // A tapped option of "Which one do you mean?", under any name it showed.
    final picked = question.startsWith(_optionStart)
        ? _courierCalls(personId).where((o) => question.trim().endsWith(_optionMoment(o))).firstOrNull
        : null;
    if (picked != null) {
      yield AskStepEvent(step(AgentStepKind.answer, 'Answering for the call you picked'));
      yield AskAnswerEvent(AskAnswer(
        text: 'On ${formatDayMonth(picked.callStartedAtMs)}, ${picked.personName} said: "${picked.quote}"',
        citations: [picked],
      ));
      return;
    }

    // Fast path: one or two words that name a Person or role. No model call.
    // Not when the question is about one Person already.
    if (words <= 2 && personId == null) {
      final people = repo.searchPeople(q);
      if (people.isNotEmpty) {
        yield AskStepEvent(step(AgentStepKind.toolCall, "Searching People: '$question', ${people.length} found",
            tool: 'search_people'));
        final hits = repo.searchPassages(q, limit: 3);
        yield AskPeopleEvent(people, passages: [for (final h in hits) _hitCitation(h)]);
        return;
      }
    }

    yield AskStepEvent(step(AgentStepKind.planning, 'Planning: what to look up'));
    await wait();

    if (offline) {
      final hits = repo.searchPassages(q, personId: personId);
      yield AskStepEvent(step(AgentStepKind.toolCall, "Keyword search: '$question', ${hits.length} found", tool: 'search_calls'));
      yield AskAnswerEvent(AskAnswer(
        text: hits.isEmpty ? "I couldn't find that in your calls." : 'These calls match your words.',
        citations: [for (final h in hits) _hitCitation(h)],
        notFound: hits.isEmpty,
        offline: true,
      ));
      return;
    }

    if (q.contains('owe') || q.contains('due') || q.contains('this week')) {
      final open = repo.promises(personId: personId).where((p) => !p.isPossible).toList();
      final mine = open.where((p) => p.owedBy == OwedBy.user).toList();
      final theirs = open.where((p) => p.owedBy == OwedBy.other).toList();
      yield AskStepEvent(step(AgentStepKind.toolCall, 'Reading Promises: ${open.length} open', tool: 'list_promises'));
      await wait();
      final asksOwedToMe = RegExp(r'\bowes? me\b|\bowed to me\b').hasMatch(q);
      final list = asksOwedToMe ? theirs : mine;
      String line(PromiseRow p) =>
          '${p.what}${p.dueAt == null ? '' : ', ${formatWeekday(p.dueAt!)}'}';
      final text = list.isEmpty
          ? (asksOwedToMe ? 'Nobody owes you anything right now.' : 'You owe nothing right now.')
          : '${asksOwedToMe ? 'Owed to you' : 'You owe'} ${list.length}: ${list.map(line).join('; ')}.';
      final cites = <Citation>[
        for (final p in list)
          if (p.tStartMs != null)
            Citation(
              callId: p.callId,
              personName: p.personName,
              callStartedAtMs: p.callStartedAt,
              tStartMs: p.tStartMs!,
              quote: repo.callDetail(p.callId)?.turns.firstWhere((t) => t.idx == p.turnIdx).text ?? '',
            ),
      ];
      yield AskStepEvent(step(AgentStepKind.answer, 'Answer with ${cites.length} citations'));
      yield AskAnswerEvent(AskAnswer(text: text, citations: cites));
      return;
    }

    if (q.contains('tile') || q.contains('ramesh')) {
      final quote = _cite(SampleKeys.ramesh, 2, personId);
      final delivery = _cite(SampleKeys.ramesh, 4, personId);
      if (quote != null) {
        yield AskStepEvent(step(AgentStepKind.toolCall, "Searching calls: 'tile quote', 2 found", tool: 'search_calls'));
        await wait();
        yield AskStepEvent(step(AgentStepKind.toolResult, 'Reading the call with Ramesh', tool: 'get_call'));
        await wait();
        final wantsDraft = q.contains('remind') || q.contains('message') || q.contains('whatsapp') || q.contains('send');
        yield AskStepEvent(step(AgentStepKind.answer, 'Answer with 2 citations'));
        yield AskAnswerEvent(AskAnswer(
          text: 'Ramesh quoted ₹12,000 for 20 boxes of 2x2 vitrified tiles, loading free. He said he will deliver by Friday.',
          citations: [quote, ?delivery],
          drafts: [
            if (wantsDraft)
              const DraftAction(
                kind: DraftKind.whatsapp,
                title: 'WhatsApp to Ramesh',
                recipientName: 'Ramesh',
                e164: '+919812345602',
                body: 'As discussed: 20 boxes by Friday, ₹12,000 total.',
              ),
          ],
        ));
        return;
      }
    }

    if (q.contains('mehta')) {
      final pay = _cite(SampleKeys.mehta, 3, personId);
      if (pay != null) {
        yield AskStepEvent(step(AgentStepKind.toolCall, "Searching calls: 'Mehta ji payment', 1 found", tool: 'search_calls'));
        await wait();
        yield AskStepEvent(step(AgentStepKind.answer, 'Answer with 1 citation'));
        yield AskAnswerEvent(AskAnswer(
          text: 'Mehta ji said he will pay ₹8,000 on Saturday, and ₹2,000 more after the fitting.',
          citations: [pay],
          unverified: const ['₹2,000'],
          // Mehta ji owes the User, so this is a calendar reminder, not a Task.
          drafts: [
            DraftAction(kind: DraftKind.calendar, title: 'Reminder: Mehta ji pays ₹8,000', dueAtMs: _nextSaturdayAt10()),
          ],
        ));
        return;
      }
    }

    if (q.contains('dakiya') || q.contains('courier') || q.contains('mailman') || q.contains('postman') || q.contains('parcel')) {
      final options = _courierCalls(personId);
      if (options.isNotEmpty) {
        yield AskStepEvent(step(AgentStepKind.toolCall, "Searching calls: 'courier parcel', 2 found", tool: 'search_calls'));
        await wait();
        yield AskStepEvent(step(AgentStepKind.answer, 'Two calls fit'));
        yield AskAnswerEvent(AskAnswer(
          text: 'Raju, the courier (dakiya), called twice. Which one do you mean?',
          options: options,
        ));
        return;
      }
    }

    final hits = repo.searchPassages(q, limit: 3, personId: personId);
    yield AskStepEvent(step(AgentStepKind.toolCall, "Searching calls: '$question', ${hits.length} found", tool: 'search_calls'));
    await wait();
    yield AskStepEvent(step(AgentStepKind.answer, 'Nothing supports an answer'));
    yield AskAnswerEvent(AskAnswer(
      text: "I couldn't find that in your calls.",
      citations: [for (final h in hits) _hitCitation(h)],
      notFound: true,
    ));
  }
}

/// Saturday 10:00 after today, for the sample's calendar reminder.
int _nextSaturdayAt10() {
  final now = appNow();
  var days = (DateTime.saturday - now.weekday) % 7;
  if (days == 0) days = 7;
  return DateTime(now.year, now.month, now.day + days, 10).millisecondsSinceEpoch;
}
