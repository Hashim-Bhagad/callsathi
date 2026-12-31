import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart'
    show
        AskErrorCode,
        AskEvidence,
        AskHistory,
        AskStepRecord,
        AskTurnAnswer,
        AskTurnRecord,
        AskTurnStatus,
        AskUpdate,
        ResolvedAskTurn;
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
    this.stopped = false,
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

  /// The User pressed Stop while it ran ([AskController.stop]): nothing
  /// that arrives later is shown, spoken or saved.
  final bool stopped;

  bool get done => answer != null || people != null || error != null || stopped;

  AskTurn copyWith({
    List<AgentStep>? steps,
    AskAnswer? answer,
    AskPeopleEvent? people,
    List<Citation>? fallback,
    String? error,
    bool? stopped,
  }) =>
      AskTurn(
        id: id,
        question: question,
        byVoice: byVoice,
        steps: steps ?? this.steps,
        answer: answer ?? this.answer,
        people: people ?? this.people,
        fallback: fallback ?? this.fallback,
        error: error ?? this.error,
        stopped: stopped ?? this.stopped,
      );
}

/// The error line of a turn that could not reach Memory.
const askMemoryErrorText = "Couldn't reach Memory. Try again.";

/// The line of a turn whose question was still running when Memory erased
/// someone (a Person deleted or marked Private, the Sample removed, Ask
/// history cleared) or a row it read changed: its result is not shown,
/// spoken or saved, and neither is its question (it may name the Person
/// who was erased). It has no Retry.
const askMemoryChangedText = 'Memory changed while I was answering. Ask again.';

/// A stored turn as the Ask screen shows it, checked against Memory now
/// (see `AskHistory.resolve`): evidence that is gone or changed is not shown.
/// [drafts] keeps the drafts of an answer already on screen (each is read
/// again from Memory when the User confirms it).
AskTurn askTurnOf(int id, ResolvedAskTurn r, MemoryRepo repo, {List<DraftAction> drafts = const []}) {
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
          messages: r.messages,
          unverified: r.unverified,
          drafts: drafts,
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

/// One run of a question, captured when it starts: the store and backend it
/// runs against and its scope, so a late result can only land where it was
/// asked, and only while that store is still the one on screen.
class _Run {
  _Run(this.history, this.backend, this.personId, this.epoch);
  final AskHistory history;
  final AskBackend backend;
  final int? personId;

  /// [AskHistory.eraseEpoch] when the run started. Any erase since, and
  /// nothing the run found is shown or saved.
  final int epoch;

  MemoryDatabase get store => history.m;

  /// What the result showed, captured with its evidence when it arrived.
  AskTurnAnswer? record;
  bool fromSample = false;
}

class AskController extends Notifier<List<AskTurn>> {
  final _subs = <int, StreamSubscription<AskEvent>>{};
  final _timers = <int, Timer>{};
  int _next = 0;

  /// After this long without a question the session is over (the core's
  /// `AskConversation.idleReset`).
  static const idleReset = Duration(minutes: 10);

  /// This session's id in Ask history. A new one on [newConversation].
  late String _conversationId;
  String get conversationId => _conversationId;

  /// The store this session lives in. When the screens switch store (the
  /// first real call arrives, or the last one is removed) the session ends.
  MemoryDatabase? _store;

  /// Screen turn id -> saved `ask_turn` row id (in [_store]).
  final _rows = <int, int>{};

  /// The running (or not yet saved, or stopped) run of each turn.
  final _runs = <int, _Run>{};

  /// The Person each turn was asked about. Retry keeps it.
  final _scope = <int, int?>{};

  /// Who each turn's scope Person was when it was asked ([AskPerson.identOf]),
  /// so a Retry never runs against an id SQLite gave someone new.
  final _scopeIdent = <int, String?>{};

  /// Turn [id]'s scope Person is still the one it was asked about.
  bool _scopeLive(int id) {
    final p = _scope[id];
    if (p == null) return true;
    final history = _history();
    if (history == null) return false;
    try {
      final now = AskPerson.identOf(history.m, p);
      final then = _scopeIdent[id];
      return now != null && (then == null || AskPerson.sameIdent(then, now));
    } on Object {
      return false;
    }
  }

  void _setScope(int id, int? personId, MemoryDatabase? store) {
    _scope[id] = personId;
    try {
      _scopeIdent[id] = personId == null || store == null ? null : AskPerson.identOf(store, personId);
    } on Object {
      _scopeIdent[id] = null;
    }
  }

  /// What each saved turn showed when it was last drawn ([_sig]), so a
  /// refresh redraws it only when its live evidence changed.
  final _shown = <int, String>{};

  /// Turns stopped by an erase or a change ([askMemoryChangedText]).
  final _halted = <int>{};

  /// When the latest question was asked.
  int _lastAt = 0;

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
    // The backend is rebuilt on every Memory refresh: give the new one this
    // session's follow-up context again.
    ref.listen(askBackendProvider, (prev, next) {
      if (!identical(prev, next)) _resume(next);
    });
    _conversationId = AskHistory.newConversationId(_now());
    return _restore();
  }

  static int _now() => appNow().millisecondsSinceEpoch;

  AskHistory? _history() {
    try {
      return ref.read(askHistoryProvider);
    } on Object {
      return null;
    }
  }

  /// The latest saved session, when it is recent enough to follow up on
  /// (the core's idle reset); older ones are in History.
  List<AskTurn> _restore() {
    try {
      final history = ref.read(askHistoryProvider);
      _store = history.m;
      final turns = history.resumable(nowMs: _now(), idleReset: idleReset);
      if (turns == null || turns.isEmpty) return const [];
      final repo = ref.read(memoryRepoProvider);
      _conversationId = turns.first.conversationId;
      _lastAt = turns.last.createdAt;
      final person = turns.last.personId;
      if (person != null && repo.person(person) != null) {
        final convo = _conversationId;
        final epoch = history.eraseEpoch();
        Future.microtask(() {
          if (!ref.mounted || ref.read(askPersonProvider) != null || convo != _conversationId) return;
          // Only while the same session, store and Memory are on screen.
          final now = _history();
          if (now == null || !identical(now.m, _store) || now.eraseEpoch() != epoch) return;
          ref.read(askPersonProvider.notifier).set(person);
        });
      }
      final out = [
        for (final t in turns)
          () {
            final id = _next++;
            _rows[id] = t.id!;
            _setScope(id, t.personId, history.m);
            final r = history.resolve(t);
            _shown[id] = _sig(r);
            return askTurnOf(id, r, repo);
          }(),
      ];
      final backend = ref.read(askBackendProvider);
      if (backend case final ResumableAskBackend r) r.resumeConversation(turns);
      return out;
    } on Object {
      return const [];
    }
  }

  /// Rebuilds [backend]'s follow-up context from this session's saved
  /// turns (each checked against Memory now, see `restoreAskConversation`).
  void _resume(AskBackend backend) {
    if (backend is! ResumableAskBackend || _rows.isEmpty) return;
    final resumable = backend as ResumableAskBackend;
    final history = _history();
    if (history == null || !identical(history.m, _store)) return;
    try {
      resumable.resumeConversation(history.conversation(_conversationId));
    } on Object {
      // Memory may be closing; the next question starts without context.
    }
  }

  /// Ask is shown again (its tab, the app came back, Back from a screen on
  /// top, a link to `/memory`): a session idle for longer than [idleReset]
  /// is over, so it is not shown as one to follow up. A clock that jumped
  /// back past the last question ends it too.
  void opened() {
    if (_followStore()) return;
    if (_unbindGone()) return;
    if (state.isEmpty || _subs.isNotEmpty) return;
    if (_idle()) newConversation(personId: ref.read(askPersonProvider));
  }

  bool _idle() {
    final now = _now();
    return now - _lastAt > idleReset.inMilliseconds || _lastAt > now + idleReset.inMilliseconds;
  }

  /// True when the screens now show another store than this session's.
  bool _storeMoved() {
    final history = _history();
    return history != null && _store != null && !identical(history.m, _store);
  }

  /// The screens switched store: what is on screen, and anything still
  /// running, belongs to the old one. Nothing of it is saved.
  void _storeChanged() => newConversation();

  /// Follows a store switch. Returns true when there was one. Even with
  /// nothing on screen, the bound Person is an id in the old store (it may
  /// name nobody, or someone else, in the new one), so Ask is unbound.
  bool _followStore() {
    if (!_storeMoved()) return false;
    if (state.isNotEmpty || _runs.isNotEmpty) {
      _discardErasedRuns();
      _storeChanged();
    } else {
      _store = _history()?.m;
      ref.read(askPersonProvider.notifier).set(null);
    }
    return true;
  }

  /// The Person Ask is bound to is gone (deleted or marked Private, from
  /// their page or from Settings), or their id now names someone else (see
  /// [AskPerson.stillBound]): the session about them ends, as "Ask about
  /// this Person" sessions do when their Person is erased, and Ask is about
  /// everyone again. Returns true when it ended the session.
  bool _unbindGone() {
    if (ref.read(askPersonProvider) == null || ref.read(askPersonProvider.notifier).stillBound()) return false;
    _discardErasedRuns();
    newConversation();
    return true;
  }

  /// Before a session ends for an erase: a run whose result names someone
  /// erased takes its saved row (a Retry's) with it.
  void _discardErasedRuns() {
    for (final t in [...state]) {
      final run = _runs[t.id];
      final rec = run?.record;
      if (run == null || rec == null) continue;
      try {
        if (run.history.check(_probe(t, run, rec)) == AskEvidence.erased) _discard(t, run);
      } on Object {
        // Memory closing.
      }
    }
  }

  /// [run]'s store had an erase since it started (or cannot be read).
  bool _epochMoved(_Run run) {
    try {
      return run.history.eraseEpoch() != run.epoch;
    } on Object {
      return true;
    }
  }

  /// What a resolved turn shows, for [_shown]. With the names: a Person can be
  /// renamed.
  String _sig(ResolvedAskTurn r) {
    final repo = ref.read(memoryRepoProvider);
    return [
      r.text,
      r.passages.map((p) => '${p.passageId} ${p.personName}').join(','),
      r.notes.map((n) => '${n.id} ${n.label}').join(','),
      r.messages.map((m) => '${m.key} ${m.personName}').join(','),
      r.people.map((id) => '$id ${repo.person(id)?.label}').join(','),
    ].join('|');
  }

  /// Drops turns whose saved rows were deleted (privacy), stops runs that
  /// started before an erase, and re-checks the evidence of the rest; a turn
  /// whose sources changed is shown as stored now, so a stale quote never
  /// stays on screen.
  void _recheck() {
    if (_followStore()) return;
    if (_unbindGone()) return;
    if (state.isEmpty) return;
    try {
      final history = ref.read(askHistoryProvider);
      final stored = {for (final t in history.conversation(_conversationId)) t.id!: t};
      final repo = ref.read(memoryRepoProvider);
      var changed = false;
      final next = <AskTurn>[];
      for (final t in state) {
       try {
        final row = _rows[t.id];
        final run = _runs[t.id];
        if (row != null && stored[row] == null) {
          // A privacy erase took its row: what a Retry is fetching goes too.
          _hush(t);
          _forget(t.id);
          changed = true;
          continue;
        }
        if (_halted.contains(t.id)) {
          next.add(t);
          continue;
        }
        if (run != null) {
          // Running, stopped, or shown and not saved yet (a Retry too): check
          // what it has against Memory now. Erased first, so an erased turn
          // goes with its row and question instead of only stopping.
          final settled = _settle(t, run);
          if (!identical(settled, t)) changed = true;
          if (settled != null) next.add(settled);
          continue;
        }
        if (row == null || !t.done) {
          next.add(t);
          continue;
        }
        final r = history.resolve(stored[row]!);
        // Only when what it shows changed: an answer is not rebuilt (and its
        // draft cards not reset) on every refresh. A draft is dropped once
        // any of its answer's evidence is gone: it may quote that call.
        final sig = _sig(r);
        if (sig != _shown[t.id]) {
          // What was read aloud may no longer be backed.
          _hush(t);
          _shown[t.id] = sig;
          next.add(askTurnOf(t.id, r, repo, drafts: r.dropped == 0 ? t.answer?.drafts ?? const [] : const []));
          changed = true;
        } else {
          next.add(t);
        }
       } on Object {
        // This turn could not be read now: it stays, and the turns already
        // dropped above stay dropped (their rows and runs are gone).
        next.add(t);
       }
      }
      if (changed) {
        state = next;
        ref.read(askHistoryRevisionProvider.notifier).bump();
      }
    } on Object {
      // Memory may be closing; the screen keeps what it has.
    }
  }

  /// Stops turn [t]'s run without saving anything. The turn says
  /// [askMemoryChangedText] in place of its question, steps and result (the
  /// question may name the Person just erased), with no Retry: its scope is
  /// forgotten, so it can never run against an id SQLite gave someone new.
  /// Its saved row (a Retry's) is left as it was.
  AskTurn _interrupted(AskTurn t) {
    _subs.remove(t.id)?.cancel();
    _timers.remove(t.id)?.cancel();
    _runs.remove(t.id);
    _scope.remove(t.id);
    _scopeIdent.remove(t.id);
    _shown.remove(t.id);
    _halted.add(t.id);
    _hush(t);
    return AskTurn(id: t.id, question: '', byVoice: t.byVoice, error: askMemoryChangedText);
  }

  void _interrupt(int id) {
    final t = state.where((x) => x.id == id).firstOrNull;
    if (t == null) return;
    final next = _interrupted(t);
    _update(id, (_) => next);
  }

  /// No evidence: [_settle] then checks only the scope Person.
  static const _nothing = AskTurnAnswer.error(AskErrorCode.memory);

  /// Turn [t]'s [run] against Memory now ([rec], else what arrived). Null
  /// when its scope Person or evidence was erased: it is taken off the
  /// screen and its row deleted. A stopped turn ([_interrupted]) when an
  /// erase came after the run started or its sources changed. Else [t].
  AskTurn? _settle(AskTurn t, _Run run, {AskTurnAnswer? rec}) {
    AskEvidence verdict;
    try {
      verdict = run.history.check(_probe(t, run, rec ?? run.record ?? _nothing));
    } on Object {
      verdict = AskEvidence.stale;
    }
    if (verdict == AskEvidence.erased) {
      _discard(t, run);
      return null;
    }
    if (verdict == AskEvidence.stale || _epochMoved(run)) return _interrupted(t);
    return t;
  }

  /// Puts what [_settle] gave for turn [id] on screen.
  void _apply(int id, AskTurn? next) {
    if (next == null) {
      state = [for (final t in state) if (t.id != id) t];
      _bumpHistory();
    } else {
      _update(id, (t) => identical(t, next) ? t : next);
    }
  }

  void _bumpHistory() {
    try {
      ref.read(askHistoryRevisionProvider.notifier).bump();
    } on Object {
      // Disposed.
    }
  }

  /// A hands-free turn taken off the screen stops being read aloud.
  void _hush(AskTurn t) {
    if (t.byVoice) _stopSpeaking();
  }

  void _stopSpeaking() {
    try {
      if (!ref.read(voiceAskAvailableProvider)) return;
      unawaited(ref.read(voiceAskProvider).stopSpeaking().catchError((Object _) {}));
    } on Object {
      // No speaker.
    }
  }

  /// Forgets everything about screen turn [id] (not the screen list).
  void _forget(int id) {
    _subs.remove(id)?.cancel();
    _timers.remove(id)?.cancel();
    _rows.remove(id);
    _runs.remove(id);
    _scope.remove(id);
    _scopeIdent.remove(id);
    _shown.remove(id);
    _halted.remove(id);
  }

  /// Forgets turn [t] and deletes its saved row (not the screen list).
  void _discard(AskTurn t, _Run run) {
    final row = _rows[t.id];
    _hush(t);
    _forget(t.id);
    if (row != null) {
      try {
        run.history.delete(row);
      } on Object {
        // Gone already.
      }
    }
  }

  /// Takes turn [id] off the screen: its Person or evidence was erased, or
  /// its saved row was. Its row goes too, so it is never shown again.
  void _drop(int id, _Run run) {
    final t = state.where((x) => x.id == id).firstOrNull;
    if (t != null) {
      _discard(t, run);
    } else {
      _forget(id);
    }
    _apply(id, null);
  }

  AskTurnRecord _probe(AskTurn t, _Run run, AskTurnAnswer rec) => AskTurnRecord(
        conversationId: _conversationId,
        question: t.question,
        byVoice: t.byVoice,
        personId: run.personId,
        createdAt: _now(),
        isSample: run.backend.isSample || run.fromSample,
        answer: rec,
      );

  /// [run] is still the live run of turn [id], in this session's store.
  bool _current(int id, _Run run) => identical(_runs[id], run) && identical(run.store, _store);

  /// A result arrived: it is captured with its evidence and checked before
  /// it is drawn or spoken. One whose Person or evidence was erased on the
  /// way, or whose saved row was, is dropped. One that started before an
  /// erase, or whose sources changed on the way, is not shown: the turn says
  /// [askMemoryChangedText].
  void _arrive(int id, _Run run, {AskAnswer? answer, AskPeopleEvent? people}) {
    _timers.remove(id)?.cancel();
    if (!_current(id, run)) return;
    if (_storeMoved()) {
      _storeChanged();
      return;
    }
    final t = state.where((x) => x.id == id).firstOrNull;
    if (t == null) return;
    AskTurnAnswer? rec;
    final AskEvidence verdict;
    try {
      final row = _rows[id];
      if (row != null && !run.history.existing([row]).contains(row)) {
        // A Retry whose saved row an erase took.
        _drop(id, run);
        return;
      }
      rec = answer != null
          ? answer.record ?? askTurnAnswerFromCitations(answer, run.store)
          : people!.record ?? askTurnAnswerFromPeople(people, run.store);
      // The merged cards replace the keyword ones: keep the Persons both
      // were built from, so one erased in between is still noticed.
      final before = run.record;
      if (rec != null && people != null && before != null) rec = _withEvidence(rec, before.evidencePeople);
      run.fromSample = answer?.fromSample ?? people!.fromSample;
      verdict = rec == null ? AskEvidence.erased : run.history.check(_probe(t, run, rec));
    } on Object {
      _update(id, (t) => t.copyWith(error: askMemoryErrorText));
      return;
    }
    if (verdict == AskEvidence.erased) {
      _drop(id, run);
      return;
    }
    if (verdict == AskEvidence.stale || _epochMoved(run)) {
      _interrupt(id);
      return;
    }
    run.record = rec;
    final firstPeople = t.people == null;
    _shown.remove(id);
    if (answer != null) {
      _update(id, (t) => t.copyWith(answer: answer));
      _speakIfVoice(id, answer.speakable);
      return;
    }
    final e = people!;
    // Keyword cards first, then the merged ones replace them: the answer is
    // spoken once, for the first.
    _update(id, (t) => t.copyWith(people: e));
    if (!firstPeople) return;
    _speakIfVoice(
        id,
        e.people.isNotEmpty
            ? 'I found ${e.people.take(2).map((p) => p.title).join(' and ')}${e.people.length > 2 ? ', and ${e.people.length - 2} more' : ''}. They are on the screen.'
            : e.passages.isNotEmpty
                ? 'I found ${e.passages.length == 1 ? 'one moment' : '${e.passages.length} moments'} in your calls. They are on the screen.'
                : "I couldn't find anyone by that name.");
  }

  /// [a] with [more] added to its evidence Persons.
  static AskTurnAnswer _withEvidence(AskTurnAnswer a, Iterable<int> more) => AskTurnAnswer(
        status: a.status,
        errorCode: a.errorCode,
        offline: a.offline,
        canRetry: a.canRetry,
        answerText: a.answerText,
        passageIds: a.passageIds,
        noteSectionIds: a.noteSectionIds,
        peopleIds: a.peopleIds,
        evidencePeople: [
          ...{...a.evidencePeople, ...more},
        ],
        fingerprints: a.fingerprints,
        citeMs: a.citeMs,
        unverified: a.unverified,
        steps: a.steps,
      );

  /// Saves a finished turn into the store its run started in (Retry updates
  /// its row, with its scope). Never fails the turn on screen, but a result
  /// whose Person or evidence was erased or changed, or whose saved row was,
  /// is taken off the screen and never saved again. One that started before
  /// an erase is not saved at all ([askMemoryChangedText]).
  void _save(int id, _Run run) {
    final t = state.where((x) => x.id == id).firstOrNull;
    if (t == null || !t.done) return;
    if (_storeMoved()) {
      _storeChanged();
      return;
    }
    try {
      // A turn that failed after a result arrived: that result's evidence
      // still decides whether the turn (and a Retry's row) may stay.
      final shown = run.record;
      if (t.error != null && shown != null) {
        final first = _settle(t, run, rec: shown);
        if (!identical(first, t)) {
          _apply(id, first);
          return;
        }
      }
      final base = t.error != null ? const AskTurnAnswer.error(AskErrorCode.memory) : shown;
      if (base == null) return;
      final answer = base.withSteps([
        for (final s in t.steps) AskStepRecord(kind: s.kind.name, label: s.label, elapsedMs: s.elapsedMs),
      ]);
      // Erased first (the turn and its row go), then an erase since it
      // started or changed sources (it stops, its row stays).
      final settled = _settle(t, run, rec: answer);
      if (!identical(settled, t)) {
        _apply(id, settled);
        return;
      }
      final sample = run.backend.isSample || run.fromSample;
      final row = _rows[id];
      final record = AskTurnRecord(
        conversationId: _conversationId,
        question: t.question,
        byVoice: t.byVoice,
        personId: run.personId,
        createdAt: _now(),
        isSample: sample,
        answer: answer,
      );
      // The save and what it shows are read in one transaction, so a change
      // in between cannot leave the screen and [_shown] out of step.
      final m = run.store;
      ({AskUpdate result, int? id, String? sig}) write() {
        if (row != null) {
          final u = run.history.updateAnswer(row, answer, personId: run.personId, isSample: sample, startedAt: run.epoch);
          return (result: u, id: row, sig: u == AskUpdate.updated ? _sig(run.history.resolve(record)) : null);
        }
        final added = run.history.add(record, startedAt: run.epoch);
        return (
          result: added == null ? AskUpdate.refused : AskUpdate.updated,
          id: added,
          sig: added == null ? null : _sig(run.history.resolve(record)),
        );
      }

      final saved = m.db.autocommit ? m.transaction(write) : write();
      switch (saved.result) {
        case AskUpdate.updated:
          break;
        case AskUpdate.missing || AskUpdate.erased:
          // Its row was erased (or just deleted with it).
          _drop(id, run);
          return;
        case AskUpdate.refused:
          // Changed between the check above and the save: check again. A
          // Retry's row stays as it was.
          final again = _settle(t, run, rec: answer);
          _apply(id, identical(again, t) ? _interrupted(t) : again);
          return;
      }
      _rows[id] = saved.id!;
      _runs.remove(id);
      _shown[id] = saved.sig!;
      ref.read(askHistoryRevisionProvider.notifier).bump();
      final backend = ref.read(askBackendProvider);
      if (!identical(backend, run.backend)) _resume(backend);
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
    // A question in another store, or after the idle reset, or about a
    // Person who is gone, starts fresh.
    if (_storeMoved()) _storeChanged();
    _unbindGone();
    opened();
    final id = _next++;
    _lastAt = _now();
    state = [...state, AskTurn(id: id, question: q, byVoice: byVoice)];
    _start(id, q, personId: ref.read(askPersonProvider));
  }

  /// Stop: turn [id] stops running. Its run is cancelled (the agent stops
  /// waiting for the model), so nothing more is shown, spoken or saved. The
  /// turn keeps its question, its steps so far and any source cards already
  /// shown, and offers Ask again ([retry]). Its run is kept: an erase in
  /// Memory still takes what it showed off the screen ([_recheck]).
  void stop(int id) {
    final t = state.where((x) => x.id == id).firstOrNull;
    if (t == null || t.done) return;
    _subs.remove(id)?.cancel();
    _timers.remove(id)?.cancel();
    _hush(t);
    _update(id, (t) => t.copyWith(stopped: true));
  }

  /// Retry replaces the turn's result with a fresh run, about the same
  /// Person as the first run, even if the session was unbound since.
  void retry(int id) {
    // A turn stopped by an erase has no Retry: its scope is forgotten.
    if (_halted.contains(id)) return;
    final turn = state.where((t) => t.id == id).firstOrNull;
    if (turn == null) return;
    if (_followStore()) return;
    if (_unbindGone()) return;
    // What the turn has now is checked first: an erase since its run started
    // stops it (no Retry), an erased result takes it off the screen.
    final run = _runs[id];
    if (run != null) {
      final settled = _settle(turn, run);
      if (!identical(settled, turn)) {
        _apply(id, settled);
        return;
      }
    }
    final row = _rows[id];
    final history = _history();
    try {
      if (row != null && history != null && !history.existing([row]).contains(row)) {
        // An erase took its saved row.
        _hush(turn);
        _forget(id);
        _apply(id, null);
        return;
      }
    } on Object {
      // Checked again when the result arrives.
    }
    if (!_scopeLive(id)) {
      // Its Person is gone or the id now names someone else.
      _interrupt(id);
      return;
    }
    _subs.remove(id)?.cancel();
    _timers.remove(id)?.cancel();
    // A session past its idle reset is over: Retry does not keep it alive.
    if (_subs.isEmpty && _idle()) {
      newConversation(personId: ref.read(askPersonProvider.notifier).stillBound() ? ref.read(askPersonProvider) : null);
      return;
    }
    _lastAt = _now();
    state = [for (final t in state) t.id == id ? AskTurn(id: id, question: turn.question, byVoice: turn.byVoice) : t];
    _start(id, turn.question, personId: _scope[id]);
  }

  /// Clears the screen and starts a fresh session: earlier questions no
  /// longer inform the next one. [personId] binds the new session to one
  /// Person ("Ask about this Person"); null unbinds.
  void newConversation({int? personId}) {
    // An answer being read aloud belongs to the session that ends.
    if (state.any((t) => t.byVoice)) _stopSpeaking();
    for (final s in _subs.values) {
      s.cancel();
    }
    for (final t in _timers.values) {
      t.cancel();
    }
    _subs.clear();
    _timers.clear();
    _rows.clear();
    _runs.clear();
    _scope.clear();
    _scopeIdent.clear();
    _shown.clear();
    _halted.clear();
    _lastAt = 0;
    _store = _history()?.m;
    _conversationId = AskHistory.newConversationId(_now());
    ref.read(askBackendProvider).newConversation();
    ref.read(askPersonProvider.notifier).set(personId);
    state = const [];
  }

  /// History deleted [conversationId], or everything when it is null: if
  /// the screen shows it, start fresh, so a follow-up cannot lean on it.
  void historyDeleted([String? conversationId]) {
    if (conversationId != null && conversationId != _conversationId) return;
    if (_unbindGone()) return;
    newConversation(personId: ref.read(askPersonProvider));
  }

  void _start(int id, String q, {required int? personId}) {
    final _Run run;
    try {
      final history = ref.read(askHistoryProvider);
      run = _Run(history, ref.read(askBackendProvider), personId, history.eraseEpoch());
    } on Object {
      _update(id, (t) => t.copyWith(error: askMemoryErrorText));
      return;
    }
    _store ??= run.store;
    _runs[id] = run;
    _setScope(id, personId, run.store);
    final backend = run.backend;
    _timers[id] = Timer(ref.read(askTimeoutProvider), () async {
      final current = state.where((t) => t.id == id).firstOrNull;
      if (current == null || current.done) return;
      final sources = await backend.sources(q, personId: personId);
      if (!ref.mounted || !_current(id, run) || _storeMoved() || _epochMoved(run)) return;
      _update(id, (t) => t.done ? t : t.copyWith(fallback: sources));
    });
    _subs[id] = backend.ask(q, personId: personId).listen(
      (e) {
        switch (e) {
          case AskStepEvent(:final step):
            _step(id, run, step);
          case AskAnswerEvent(:final answer):
            _arrive(id, run, answer: answer);
          case AskPeopleEvent():
            _arrive(id, run, people: e);
        }
      },
      onError: (Object _) {
        _timers.remove(id)?.cancel();
        if (_current(id, run)) _update(id, (t) => t.copyWith(error: askMemoryErrorText));
      },
      onDone: () {
        if (!_current(id, run)) return;
        _subs.remove(id);
        _save(id, run);
      },
    );
  }

  /// A step of turn [id]'s [run]: shown only while its store is on screen
  /// and nobody was erased since it started (a step label can name them).
  void _step(int id, _Run run, AgentStep step) {
    if (!_current(id, run)) return;
    if (_storeMoved()) {
      _storeChanged();
      return;
    }
    if (_epochMoved(run)) {
      final t = state.where((x) => x.id == id).firstOrNull;
      if (t != null) _apply(id, _settle(t, run));
      return;
    }
    _update(id, (t) => t.copyWith(steps: [...t.steps, step]));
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
///
/// Each binding remembers the store, [AskHistory.eraseEpoch] and the
/// Person's numbers at the time, so an id SQLite reused for someone new
/// after an erase is never taken for the Person the User picked.
class AskPerson extends Notifier<int?> {
  @override
  int? build() => null;

  /// The latest binding. Kept after `set(null, keepUndo: true)` ("Ask about
  /// everyone"), for [restore]; any other change forgets it.
  ({int id, MemoryDatabase store, int epoch, String ident})? _at;

  void set(int? personId, {bool keepUndo = false}) {
    if (personId != null) {
      _at = _capture(personId);
    } else if (!keepUndo) {
      _at = null;
    }
    state = personId;
  }

  /// Undo for "Ask about everyone": binds again only if nothing else bound
  /// or started a new session since, in the same store, with no erase since
  /// the binding, and while the Person is still there.
  void restore(int personId) {
    if (state != null) return;
    final at = _at;
    if (at == null || at.id != personId) return;
    try {
      final h = ref.read(askHistoryProvider);
      if (!identical(h.m, at.store) || h.eraseEpoch() != at.epoch) return;
      final now = identOf(h.m, personId);
      if (now == null || !sameIdent(at.ident, now)) return;
    } on Object {
      return;
    }
    state = personId;
  }

  /// The bound id still names the Person it was bound to: same store, still
  /// in Memory, and (after any erase) the same Person by their numbers. True
  /// when unbound; false when the binding could not be recorded.
  bool stillBound() {
    final id = state;
    if (id == null) return true;
    try {
      final h = ref.read(askHistoryProvider);
      // The count first: an erase after this read is seen next time, and
      // an older count is never paired with a newer Person.
      final epoch = h.eraseEpoch();
      final at = _at;
      if (at == null || at.id != id || at.ident.isEmpty || !identical(h.m, at.store)) return false;
      final now = identOf(h.m, id);
      if (now == null) return false;
      if (epoch == at.epoch) return true;
      if (!sameIdent(at.ident, now)) return false;
      _at = (id: id, store: at.store, epoch: epoch, ident: now);
      return true;
    } on Object {
      // Memory closing; checked again on the next refresh.
      return true;
    }
  }

  ({int id, MemoryDatabase store, int epoch, String ident})? _capture(int id) {
    try {
      final h = ref.read(askHistoryProvider);
      final epoch = h.eraseEpoch();
      return (id: id, store: h.m, epoch: epoch, ident: identOf(h.m, id) ?? '');
    } on Object {
      return null;
    }
  }

  /// Who [id] is: whether they are a Sample Person, and their numbers. Null
  /// when nobody has the id.
  static String? identOf(MemoryDatabase m, int id) {
    final p = m.db.select('SELECT is_sample FROM person WHERE id = ?', [id]).firstOrNull;
    if (p == null) return null;
    final phones = [for (final r in m.db.select('SELECT e164 FROM person_phone WHERE person_id = ? ORDER BY e164', [id])) r['e164']];
    return '${p['is_sample']}|${phones.join(',')}';
  }

  /// [now] is the Person [then] named: same kind, and every number they had
  /// (a number added since is fine; one gone, or none to compare, is not).
  static bool sameIdent(String then, String now) {
    if (then == now) return true;
    final a = then.split('|'), b = now.split('|');
    if (a.length != 2 || b.length != 2 || a[0] != b[0] || a[1].isEmpty) return false;
    return b[1].split(',').toSet().containsAll(a[1].split(','));
  }
}

final askPersonProvider = NotifierProvider<AskPerson, int?>(AskPerson.new);
