import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart'
    show AskErrorCode, AskHistory, AskStepRecord, AskTurnAnswer, AskTurnRecord, AskTurnStatus, ResolvedAskTurn;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/ask_backend.dart';
import '../../data/ask_history.dart';
import '../../data/clock.dart';
import '../../data/memory_repo.dart';
import '../../data/providers.dart';
import '../../platform/voice_ask.dart' show voiceAskAvailableProvider, voiceAskProvider;

/// After this long without an answer, show source cards and Retry (user story 72).
final askTimeoutProvider = Provider<Duration>((ref) => const Duration(seconds: 6));

class AskTurn {
  const AskTurn({
    required this.id,
    required this.question,
    this.steps = const [],
    this.answer,
    this.people,
    this.fallback,
    this.error,
    this.byVoice = false,
  });

  final int id;
  final String question;

  /// Asked hands-free: the answer is read aloud when it arrives.
  final bool byVoice;
  final List<AgentStep> steps;
  final AskAnswer? answer;
  final AskPeopleEvent? people;

  /// Source cards shown when the agent took too long.
  final List<Citation>? fallback;
  final String? error;

  bool get done => answer != null || people != null || error != null;

  AskTurn copyWith({List<AgentStep>? steps, AskAnswer? answer, AskPeopleEvent? people, List<Citation>? fallback, String? error}) =>
      AskTurn(
        id: id,
        question: question,
        byVoice: byVoice,
        steps: steps ?? this.steps,
        answer: answer ?? this.answer,
        people: people ?? this.people,
        fallback: fallback ?? this.fallback,
        error: error ?? this.error,
      );
}

/// The error line of a turn that could not reach Memory.
const askMemoryErrorText = "Couldn't reach Memory. Try again.";

/// A stored turn as the Ask screen shows it, checked against Memory now
/// (see `AskHistory.resolve`): evidence that is gone or changed is not shown.
AskTurn askTurnOf(int id, ResolvedAskTurn r, MemoryRepo repo) {
  final rec = r.record;
  final a = rec.answer;
  final steps = [
    for (final (i, s) in a.steps.indexed)
      AgentStep(
        index: i,
        kind: AgentStepKind.values.asNameMap()[s.kind] ?? AgentStepKind.answer,
        label: s.label,
        elapsedMs: s.elapsedMs,
      ),
  ];
  final cites = [
    for (final p in r.passages)
      Citation(
        callId: p.callId,
        personName: p.personName,
        callStartedAtMs: p.callStartedAt,
        tStartMs: p.tStartMs,
        quote: p.textOriginal,
      ),
  ];
  final base = AskTurn(id: id, question: rec.question, byVoice: rec.byVoice, steps: steps);
  switch (a.status) {
    case AskTurnStatus.error:
      return base.copyWith(error: askMemoryErrorText);
    case AskTurnStatus.people:
      return base.copyWith(
        people: AskPeopleEvent(
          [for (final pid in r.people) ?repo.person(pid)],
          passages: cites,
          offline: a.offline,
          fromSample: r.isSample,
        ),
      );
    case AskTurnStatus.answered || AskTurnStatus.noAnswer || AskTurnStatus.sources:
      final answered = a.status == AskTurnStatus.answered;
      final options = answered ? optionsOf(r.text, cites) : const <Citation>[];
      return base.copyWith(
        answer: AskAnswer(
          text: r.text,
          citations: options.isEmpty ? cites : const [],
          options: options,
          notes: [for (final n in r.notes) NoteSource(noteSectionId: n.id, label: n.label)],
          unverified: r.unverified,
          notFound: a.status == AskTurnStatus.noAnswer,
          offline: a.offline,
          canRetry: a.canRetry,
          asSources: !answered,
          fromSample: r.isSample,
          record: a,
        ),
      );
  }
}

class AskController extends Notifier<List<AskTurn>> {
  final _subs = <int, StreamSubscription<AskEvent>>{};
  final _timers = <int, Timer>{};
  int _next = 0;

  /// This session's id in Ask history. A new one on [newConversation].
  late String _conversationId;
  String get conversationId => _conversationId;

  /// Screen turn id -> saved `ask_turn` row id, and the store they are in.
  final _rows = <int, int>{};
  MemoryDatabase? _savedIn;

  /// The Person each running turn was asked about.
  final _personOf = <int, int?>{};

  @override
  List<AskTurn> build() {
    ref.onDispose(() {
      for (final s in _subs.values) {
        s.cancel();
      }
      for (final t in _timers.values) {
        t.cancel();
      }
    });
    // A Person deleted or marked Private, a call reprocessed: drop what
    // the saved rows no longer back.
    ref.listen(memoryRevisionProvider, (_, _) => _recheck());
    _conversationId = AskHistory.newConversationId(_now());
    return _restore();
  }

  static int _now() => appNow().millisecondsSinceEpoch;

  /// The latest saved session, when it is recent enough to follow up on
  /// (the core's idle reset); older ones are in History.
  List<AskTurn> _restore() {
    try {
      final history = ref.read(askHistoryProvider);
      final turns = history.resumable(nowMs: _now());
      if (turns == null || turns.isEmpty) return const [];
      final repo = ref.read(memoryRepoProvider);
      _conversationId = turns.first.conversationId;
      _savedIn = history.m;
      final backend = ref.read(askBackendProvider);
      if (backend case final ResumableAskBackend r) r.resumeConversation(turns);
      final person = turns.last.personId;
      if (person != null && repo.person(person) != null) {
        Future.microtask(() {
          if (ref.mounted && ref.read(askPersonProvider) == null) ref.read(askPersonProvider.notifier).set(person);
        });
      }
      return [
        for (final t in turns)
          () {
            final id = _next++;
            _rows[id] = t.id!;
            return askTurnOf(id, history.resolve(t), repo);
          }(),
      ];
    } on Object {
      return const [];
    }
  }

  /// Drops turns whose saved rows were deleted (privacy), and re-checks the
  /// evidence of the rest; a turn whose sources changed is shown as stored
  /// now, so a stale quote never stays on screen.
  void _recheck() {
    if (_rows.isEmpty) return;
    try {
      final history = ref.read(askHistoryProvider);
      if (!identical(history.m, _savedIn)) return;
      final stored = {for (final t in history.conversation(_conversationId)) t.id!: t};
      final repo = ref.read(memoryRepoProvider);
      var changed = false;
      final next = <AskTurn>[];
      for (final t in state) {
        final row = _rows[t.id];
        if (row == null || !t.done) {
          next.add(t);
          continue;
        }
        final rec = stored[row];
        if (rec == null) {
          _rows.remove(t.id);
          changed = true;
          continue;
        }
        final r = history.resolve(rec);
        if (r.dropped > 0) {
          next.add(askTurnOf(t.id, r, repo));
          changed = true;
        } else {
          next.add(t);
        }
      }
      if (changed) state = next;
    } on Object {
      // Memory may be closing; the screen keeps what it has.
    }
  }

  /// Saves a finished turn (Retry updates its row). Never fails the turn.
  void _save(int id) {
    final t = state.where((x) => x.id == id).firstOrNull;
    if (t == null || !t.done) return;
    try {
      final history = ref.read(askHistoryProvider);
      final backend = ref.read(askBackendProvider);
      final db = history.m;
      final AskTurnAnswer base;
      var sample = backend.isSample;
      if (t.error != null) {
        base = const AskTurnAnswer.error(AskErrorCode.memory);
      } else if (t.answer case final a?) {
        base = a.record ?? askTurnAnswerFromCitations(a, db);
        sample = sample || a.fromSample;
      } else {
        final p = t.people!;
        base = p.record ?? askTurnAnswerFromPeople(p, db);
        sample = sample || p.fromSample;
      }
      final answer = base.withSteps([
        for (final s in t.steps) AskStepRecord(kind: s.kind.name, label: s.label, elapsedMs: s.elapsedMs),
      ]);
      final row = _rows[id];
      if (row != null && identical(db, _savedIn) && history.updateAnswer(row, answer, isSample: sample)) {
        // Retry: same row, new answer.
      } else {
        _rows[id] = history.add(AskTurnRecord(
          conversationId: _conversationId,
          question: t.question,
          byVoice: t.byVoice,
          personId: _personOf[id],
          createdAt: _now(),
          isSample: sample,
          answer: answer,
        ));
        _savedIn = db;
      }
      ref.read(askHistoryRevisionProvider.notifier).bump();
    } on Object {
      // History is a convenience: the answer on screen stands.
    }
  }

  void _update(int id, AskTurn Function(AskTurn t) f) {
    state = [for (final t in state) t.id == id ? f(t) : t];
  }

  void ask(String question, {bool byVoice = false}) {
    final q = question.trim();
    if (q.isEmpty) return;
    final id = _next++;
    state = [...state, AskTurn(id: id, question: q, byVoice: byVoice)];
    _start(id, q);
  }

  /// Retry replaces the turn's result with a fresh run.
  void retry(int id) {
    final turn = state.firstWhere((t) => t.id == id);
    _subs.remove(id)?.cancel();
    _timers.remove(id)?.cancel();
    state = [for (final t in state) t.id == id ? AskTurn(id: id, question: turn.question, byVoice: turn.byVoice) : t];
    _start(id, turn.question);
  }

  /// Clears the screen and starts a fresh session: earlier questions no
  /// longer inform the next one. [personId] binds the new session to one
  /// Person ("Ask about this Person"); null unbinds.
  void newConversation({int? personId}) {
    for (final s in _subs.values) {
      s.cancel();
    }
    for (final t in _timers.values) {
      t.cancel();
    }
    _subs.clear();
    _timers.clear();
    _rows.clear();
    _personOf.clear();
    _conversationId = AskHistory.newConversationId(_now());
    ref.read(askBackendProvider).newConversation();
    ref.read(askPersonProvider.notifier).set(personId);
    state = const [];
  }

  /// History deleted [conversationId], or everything when it is null: if
  /// the screen shows it, start fresh, so a follow-up cannot lean on it.
  void historyDeleted([String? conversationId]) {
    if (conversationId != null && conversationId != _conversationId) return;
    newConversation(personId: ref.read(askPersonProvider));
  }

  void _start(int id, String q) {
    final backend = ref.read(askBackendProvider);
    final personId = ref.read(askPersonProvider);
    _personOf[id] = personId;
    _timers[id] = Timer(ref.read(askTimeoutProvider), () async {
      final current = state.where((t) => t.id == id).firstOrNull;
      if (current == null || current.done) return;
      final sources = await backend.sources(q, personId: personId);
      _update(id, (t) => t.done ? t : t.copyWith(fallback: sources));
    });
    _subs[id] = backend.ask(q, personId: personId).listen(
      (e) {
        switch (e) {
          case AskStepEvent(:final step):
            _update(id, (t) => t.copyWith(steps: [...t.steps, step]));
          case AskAnswerEvent(:final answer):
            _timers.remove(id)?.cancel();
            _update(id, (t) => t.copyWith(answer: answer));
            _speakIfVoice(id, answer.speakable);
          case AskPeopleEvent(:final people, :final passages):
            _timers.remove(id)?.cancel();
            // Keyword cards first, then the merged ones replace them: the
            // answer is spoken once, for the first.
            final first = state.where((t) => t.id == id).firstOrNull?.people == null;
            _update(id, (t) => t.copyWith(people: e));
            if (!first) break;
            _speakIfVoice(
                id,
                people.isNotEmpty
                    ? 'I found ${people.take(2).map((p) => p.title).join(' and ')}${people.length > 2 ? ', and ${people.length - 2} more' : ''}. They are on the screen.'
                    : passages.isNotEmpty
                        ? 'I found ${passages.length == 1 ? 'one moment' : '${passages.length} moments'} in your calls. They are on the screen.'
                        : "I couldn't find anyone by that name.");
        }
      },
      onError: (Object _) {
        _timers.remove(id)?.cancel();
        _update(id, (t) => t.copyWith(error: askMemoryErrorText));
      },
      onDone: () {
        _subs.remove(id);
        _save(id);
      },
    );
  }

  /// Hands-free turns hear their answer. The speaker is read only here, so
  /// typed questions never touch the text-to-speech engine.
  void _speakIfVoice(int id, String text) {
    final turn = state.where((t) => t.id == id).firstOrNull;
    if (turn == null || !turn.byVoice || !ref.read(voiceAskAvailableProvider)) return;
    unawaited(ref.read(voiceAskProvider).speak(text).catchError((Object _) {}));
  }
}

final askControllerProvider = NotifierProvider<AskController, List<AskTurn>>(AskController.new);

/// The Person this Ask session is bound to ("Ask about this Person"), if any.
class AskPerson extends Notifier<int?> {
  @override
  int? build() => null;

  void set(int? personId) => state = personId;

  /// Undo for "Ask about everyone": binds again only if nothing else bound
  /// or started a new session since.
  void restore(int personId) {
    if (state == null) state = personId;
  }
}

final askPersonProvider = NotifierProvider<AskPerson, int?>(AskPerson.new);
