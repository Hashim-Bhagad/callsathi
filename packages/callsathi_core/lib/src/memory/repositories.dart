/// Repositories over the Memory schema (plain SQL on the sqlite3 package).
///
/// [MemoryStore] is the one object the brain and the app hold. It owns the
/// connection, the Private gate, the job queue and every repository.
library;

import 'dart:convert';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../ingest/live_transcript.dart';
import '../ports/ports.dart';
import 'callbacks.dart' show callbackKey;
import 'database.dart';
import 'inquiries.dart';
import 'jobs.dart';
import 'keys.dart';
import 'models.dart';
import 'people.dart';
import 'private_gate.dart';
import 'tasks.dart';
import 'turn_english.dart';
import 'tx.dart';
import 'values.dart';
import 'word_record.dart';

/// How long call audio is kept unless the Call is pinned.
const Duration audioRetention = Duration(days: 30);

class MemoryStore {
  MemoryStore(this.m, {required this.gate, this.clock = const SystemClock()});

  final MemoryDatabase m;
  final PrivateGate gate;
  final Clock clock;

  late final JobQueue jobs = JobQueue(m, clock);
  late final PersonRefresher refresher = PersonRefresher(m, clock);
  late final PersonRepository people = PersonRepository._(this);
  late final CallRepository calls = CallRepository._(this);
  late final PromiseRepository promises = PromiseRepository._(this);
  late final TaskRepository tasks = TaskRepository._(this);
  late final NoteRepository notes = NoteRepository._(this);
  late final TrustEventRepository trustEvents = TrustEventRepository._(this);
  late final ProofClipRepository proofClips = ProofClipRepository._(this);
  late final InquiryRepository inquiries = InquiryRepository(m, clock);
  late final TurnEnglishRepository turnsEn = TurnEnglishRepository(m, clock);

  T tx<T>(T Function() body) => inTx(m, body);
}

// ---------------------------------------------------------------------------
// People
// ---------------------------------------------------------------------------

class PersonRepository {
  PersonRepository._(this._s);
  final MemoryStore _s;
  MemoryDatabase get _m => _s.m;

  PersonRow? byId(int id) => _s.refresher.load(id);

  PersonRow? byNumber(String number) {
    final rows = _m.db.select(
      'SELECT p.* FROM person_phone pp JOIN person p ON p.id = pp.person_id WHERE pp.e164 = ?',
      [normaliseOrRaw(number)],
    );
    return rows.isEmpty ? null : PersonRow.fromRow(rows.first);
  }

  List<String> phones(int personId) => [
    for (final r in _m.db.select('SELECT e164 FROM person_phone WHERE person_id = ? ORDER BY e164', [personId]))
      r['e164'] as String,
  ];

  /// The People list, most recent first. [query] matches name, role or aliases.
  List<PersonRow> list({String? query, int limit = 200}) {
    final q = query?.trim();
    final rows = q == null || q.isEmpty
        ? _m.db.select('SELECT * FROM person ORDER BY last_call_at DESC, id DESC LIMIT ?', [limit])
        : _m.db.select(
            'SELECT * FROM person WHERE display_name LIKE ?1 OR role LIKE ?1 OR aliases_json LIKE ?1 '
            'ORDER BY last_call_at DESC, id DESC LIMIT ?2',
            ['%$q%', limit],
          );
    return [for (final r in rows) PersonRow.fromRow(r)];
  }

  /// Finds or creates the Person for a number. A Saved contact's name always
  /// wins over an inferred one (never over a User edit). Run the Private gate
  /// first: this never checks it.
  int ensureForNumber(String number, {SavedContactInfo? contact, bool isSample = false}) => _s.tx(() {
    final e164 = normaliseOrRaw(number);
    final now = _s.clock.nowMs();
    var personId = personIdFor(_m, e164, contact);
    if (personId == null) {
      _m.db.execute(
        'INSERT INTO person(display_name, name_source, contact_lookup_key, is_sample, updated_at) VALUES (?, ?, ?, ?, ?)',
        [contact?.displayName, contact == null ? 'inferred' : 'saved', contact?.lookupKey, isSample ? 1 : 0, now],
      );
      personId = _m.db.lastInsertRowId;
    } else if (contact != null) {
      _m.db.execute(
        "UPDATE person SET contact_lookup_key = ?, display_name = CASE WHEN name_source = 'user' THEN display_name ELSE ? END, "
        "name_source = CASE WHEN name_source = 'user' THEN 'user' ELSE 'saved' END, updated_at = ? WHERE id = ?",
        [contact.lookupKey, contact.displayName, now, personId],
      );
    }
    // The number goes to whoever it is saved as now.
    _m.db.execute(
      'INSERT INTO person_phone(e164, person_id) VALUES (?, ?) ON CONFLICT(e164) DO UPDATE SET person_id = excluded.person_id',
      [e164, personId],
    );
    for (final n in contact?.numbersE164 ?? const <String>[]) {
      _m.db.execute('INSERT OR IGNORE INTO person_phone(e164, person_id) VALUES (?, ?)', [normaliseOrRaw(n), personId]);
    }
    return personId;
  });

  /// The User's name edit outranks everything inferred or saved.
  void editName(int personId, String name) => _edit(
    personId,
    'UPDATE person SET display_name = ?, name_source = \'user\', name_confidence = 1.0 WHERE id = ?',
    [name.trim(), personId],
  );

  /// The User's role edit outranks every inferred role.
  void editRole(int personId, String? role) => _edit(
    personId,
    "UPDATE person SET role = ?, role_source = 'user', role_confidence = 1.0 WHERE id = ?",
    [role?.trim().isEmpty == true ? null : role?.trim(), personId],
  );

  /// After the User saved an Unsaved person to the address book.
  /// The contact's other numbers join the Person too (a number already on
  /// another Person stays there). Not when the contact may be a Private
  /// person's: a Person with their lookup key would count as someone else.
  void linkSavedContact(int personId, SavedContactInfo contact) => _s.tx(() {
    if (_s.gate.isMaybePrivate(contact)) return;
    for (final n in contact.numbersE164) {
      _m.db.execute('INSERT OR IGNORE INTO person_phone(e164, person_id) VALUES (?, ?)', [normaliseOrRaw(n), personId]);
    }
    _edit(
      personId,
      "UPDATE person SET contact_lookup_key = ?, display_name = CASE WHEN name_source = 'user' THEN display_name ELSE ? END, "
      "name_source = CASE WHEN name_source = 'user' THEN 'user' ELSE 'saved' END WHERE id = ?",
      [contact.lookupKey, contact.displayName, personId],
    );
  });

  /// "Raju - courier": the suggested name when saving an Unsaved person.
  String suggestedContactName(int personId) {
    final p = byId(personId);
    if (p == null) return '';
    final name = p.displayName ?? 'Unsaved';
    return p.role == null ? name : '$name - ${p.role}';
  }

  void _edit(int personId, String sql, List<Object?> args) => _s.tx(() {
    _m.db.execute(sql, args);
    _s.refresher.refresh(personId);
    // A User edit reaches Passage search at once (FINAL_PLAN 4.3).
    final p = byId(personId);
    if (p != null) refreshPassagePersonText(_m, p);
    _s.jobs.enqueue(JobKind.embedPerson, payload: {'person_id': personId});
  });

  PersonDetail? detail(int personId) {
    final p = byId(personId);
    if (p == null) return null;
    return PersonDetail(
      person: p,
      phones: phones(personId),
      calls: [
        for (final r in _m.db.select('SELECT * FROM call WHERE person_id = ? ORDER BY started_at DESC', [personId]))
          CallRow.fromRow(r),
      ],
      promises: _s.promises.forPerson(personId),
      notes: _s.notes.forPerson(personId),
    );
  }
}

// ---------------------------------------------------------------------------
// Calls
// ---------------------------------------------------------------------------

/// Everything the brain knows at hang-up.
class LiveCallRecord {
  const LiveCallRecord({
    required this.e164,
    required this.direction,
    required this.startedAtMs,
    required this.endedAtMs,
    required this.answered,
    required this.trust,
    this.speakerOnSeconds = 0,
    this.liveStreamed = false,
    this.voiceLiveState,
    this.voiceLivePMax,
    this.voicePostPMedian,
    this.modelId,
    this.contact,
    this.trustEvents = const [],
    this.isReplay = false,
    this.isSample = false,
  });

  /// Builds the record from the brain's [CallEnded].
  factory LiveCallRecord.fromCallEnded(
    CallEnded e, {
    String? voiceLiveState,
    double? voiceLivePMax,
    String? modelId,
    SavedContactInfo? contact,
    List<TrustEventInput> trustEvents = const [],
  }) => LiveCallRecord(
    e164: e.e164,
    direction: e.direction,
    startedAtMs: e.startedAtMs,
    endedAtMs: e.endedAtMs,
    answered: e.answered,
    trust: e.finalTrust,
    speakerOnSeconds: e.speakerOnSeconds,
    liveStreamed: e.liveStreamed,
    voiceLiveState: voiceLiveState,
    voiceLivePMax: voiceLivePMax,
    modelId: modelId,
    contact: contact,
    trustEvents: trustEvents,
    isReplay: e.replay,
  );

  final String e164;
  final CallDirection direction;
  final int startedAtMs;
  final int endedAtMs;
  final bool answered;
  final TrustState trust;
  final int speakerOnSeconds;
  final bool liveStreamed;
  final String? voiceLiveState;
  final double? voiceLivePMax;
  final double? voicePostPMedian;
  final String? modelId;
  final SavedContactInfo? contact;
  final List<TrustEventInput> trustEvents;
  final bool isReplay;
  final bool isSample;
}

class CallRepository {
  CallRepository._(this._s);
  final MemoryStore _s;
  MemoryDatabase get _m => _s.m;

  CallRow? byId(int id) {
    final rows = _m.db.select('SELECT * FROM call WHERE id = ?', [id]);
    return rows.isEmpty ? null : CallRow.fromRow(rows.first);
  }

  CallRow? bySourceKey(String key) {
    final rows = _m.db.select('SELECT * FROM call WHERE source_key = ?', [key]);
    return rows.isEmpty ? null : CallRow.fromRow(rows.first);
  }

  /// Writes the live Call row, its trust fields and trust events at hang-up,
  /// in one transaction, and refreshes the Person's brief. Idempotent: the
  /// same number and start time return the existing row.
  ///
  /// Returns null (and writes nothing) for a Private person.
  int? insertLiveCall(LiveCallRecord r) {
    // The gate is read inside the write transaction, so a Person marked
    // Private meanwhile is never written.
    return _s.tx(() {
      if (_s.gate.isPrivate(r.e164)) return null;
      final e164 = normaliseOrRaw(r.e164);
      // A repeated hang-up for the same Call returns the row already written.
      final existing = bySourceKey('${r.isReplay ? 'replay' : 'live'}:$e164:${r.startedAtMs}');
      if (existing != null) return existing.id;
      final personId = _s.people.ensureForNumber(e164, contact: r.contact, isSample: r.isSample);
      final direction = !r.answered && r.direction == CallDirection.incoming ? CallDirection.missed : r.direction;
      final id = insertCall(
        personId: personId,
        sourceKey: '${r.isReplay ? 'replay' : 'live'}:$e164:${r.startedAtMs}',
        e164: e164,
        direction: direction,
        startedAtMs: r.startedAtMs,
        endedAtMs: r.endedAtMs,
        durationS: r.answered ? ((r.endedAtMs - r.startedAtMs) / 1000).round() : 0,
        liveStreamed: r.liveStreamed,
        speakerOnS: r.speakerOnSeconds,
        trustLevel: r.trust.level,
        trustReasons: r.trust.reasons,
        voiceLiveState: r.voiceLiveState,
        voiceLivePMax: r.voiceLivePMax,
        voicePostPMedian: r.voicePostPMedian,
        modelId: r.modelId,
        isReplay: r.isReplay,
        isSample: r.isSample,
      );
      _s.trustEvents.insertAll(id, r.trustEvents);
      _s.refresher.refresh(personId);
      return id;
    });
  }

  /// Low-level insert used by the live path, missed-call ingestion and
  /// Sample Memory. Does not check the Private gate.
  int insertCall({
    required int personId,
    required String sourceKey,
    required String e164,
    required CallDirection direction,
    required int startedAtMs,
    int? endedAtMs,
    int durationS = 0,
    bool liveStreamed = false,
    int speakerOnS = 0,
    TrustLevel trustLevel = TrustLevel.notChecked,
    List<TrustReason> trustReasons = const [],
    String? voiceLiveState,
    double? voiceLivePMax,
    double? voicePostPMedian,
    String? modelId,
    IngestState ingestState = IngestState.awaitingRecording,
    bool isReplay = false,
    bool isSample = false,
  }) => _s.tx(() {
    _m.db.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, live_streamed, '
      'speaker_on_s, trust_level, trust_reasons_json, voice_live_state, voice_live_p_max, voice_post_p_median, '
      'model_id, ingest_state, ingest_rev, is_replay, is_sample) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        personId, sourceKey, e164, direction.wire, startedAtMs, endedAtMs, durationS, liveStreamed ? 1 : 0, //
        speakerOnS, trustLevel.dbValue, jsonEncode([for (final t in trustReasons) t.toJson()]), voiceLiveState,
        voiceLivePMax, voicePostPMedian, modelId, ingestState.wire, nextIngestRev(_m), isReplay ? 1 : 0,
        isSample ? 1 : 0,
      ],
    );
    final id = _m.db.lastInsertRowId;
    // SQLite reuses a deleted Call's id: nothing keyed by the old Call may
    // carry over to this one.
    deleteCallMeta(_m, id);
    return id;
  });

  /// At ring time, after the Private gate (BRAIN_DESIGN 3.1): resolves the
  /// Person and writes a provisional Call with `source_key = live:<token>`,
  /// `ended_at = NULL` and Trust `unchecked`. [finalizeLiveCall] completes it at
  /// hang-up; call-log reconciliation later swaps the key for the log's key.
  ///
  /// Returns null (and writes nothing) for a Private person.
  int? insertProvisionalCall({
    required String e164,
    required CallDirection direction,
    required int startedAtMs,
    required String sessionToken,
    SavedContactInfo? contact,
    bool isReplay = false,
  }) {
    return _s.tx(() {
      if (_s.gate.isPrivate(e164)) return null;
      final n = normaliseOrRaw(e164);
      final personId = _s.people.ensureForNumber(n, contact: contact);
      return insertCall(
        personId: personId,
        sourceKey: '${isReplay ? 'replay' : 'live'}:$sessionToken',
        e164: n,
        direction: direction,
        startedAtMs: startedAtMs,
        isReplay: isReplay,
      );
    });
  }

  /// At hang-up: finalises a provisional Call's timing, Trust fields and trust
  /// events in one transaction and refreshes the Person. Returns false when the
  /// Call no longer exists (deleted or made Private meanwhile): nothing is
  /// recreated.
  bool finalizeLiveCall(int callId, LiveCallRecord r) => _s.tx(() {
    final call = byId(callId);
    if (call == null) return false;
    final direction = !r.answered && r.direction == CallDirection.incoming ? CallDirection.missed : r.direction;
    _m.db.execute(
      'UPDATE call SET direction = ?, started_at = ?, ended_at = ?, duration_s = ?, live_streamed = ?, speaker_on_s = ?, '
      'trust_level = ?, trust_reasons_json = ?, voice_live_state = ?, voice_live_p_max = ?, voice_post_p_median = ?, '
      'model_id = ? WHERE id = ?',
      [
        direction.wire, r.startedAtMs, r.endedAtMs, r.answered ? ((r.endedAtMs - r.startedAtMs) / 1000).round() : 0, //
        r.liveStreamed ? 1 : 0, r.speakerOnSeconds, r.trust.level.dbValue,
        jsonEncode([for (final t in r.trust.reasons) t.toJson()]), r.voiceLiveState, r.voiceLivePMax,
        r.voicePostPMedian, r.modelId, callId,
      ],
    );
    _s.trustEvents.insertAll(callId, r.trustEvents);
    _s.refresher.refresh(call.personId);
    return true;
  });

  void setIngestState(int callId, IngestState state) => _s.tx(() {
    _m.db.execute('UPDATE call SET ingest_state = ? WHERE id = ?', [state.wire, callId]);
    if (state == IngestState.metadataOnly) {
      _m.db.execute('DELETE FROM meta WHERE key = ?', [liveTranscriptKey(callId)]);
    }
  });

  /// The Calls tab, newest first. Page with [beforeStartedAt].
  List<CallListItem> feed({CallFilter filter = CallFilter.all, int limit = 50, int? beforeStartedAt}) {
    final where = <String>[
      if (beforeStartedAt != null) 'c.started_at < ?',
      switch (filter) {
        CallFilter.all => '1',
        CallFilter.unsaved => 'p.contact_lookup_key IS NULL',
        CallFilter.risky => "c.trust_level IN ('be_careful','likely_scam')",
        CallFilter.pinned => 'c.pinned = 1',
      },
    ];
    final rows = _m.db.select(
      'SELECT c.* FROM call c JOIN person p ON p.id = c.person_id WHERE ${where.join(' AND ')} '
      'ORDER BY c.started_at DESC, c.id DESC LIMIT ?',
      [?beforeStartedAt, limit],
    );
    final calls = [for (final r in rows) CallRow.fromRow(r)];
    if (calls.isEmpty) return const [];
    final personIds = {for (final c in calls) c.personId}.toList();
    final people = <int, PersonRow>{
      for (final r in _m.db.select('SELECT * FROM person WHERE id IN (SELECT value FROM json_each(?))', [
        jsonEncode(personIds),
      ]))
        r['id'] as int: PersonRow.fromRow(r),
    };
    // A Person erased between the two reads drops out of the page.
    return [
      for (final c in calls)
        if (people[c.personId] case final p?) CallListItem(call: c, person: p),
    ];
  }

  CallDetail? detail(int callId) {
    final call = byId(callId);
    if (call == null) return null;
    final person = _s.people.byId(call.personId);
    if (person == null) return null;
    final promises = _s.promises.forCall(callId);
    return CallDetail(
      call: call,
      person: person,
      turns: turns(callId),
      passages: passages(callId),
      entities: [
        for (final r in _m.db.select('SELECT * FROM entity WHERE call_id = ? ORDER BY turn_idx, id', [callId]))
          EntityRow.fromRow(r),
      ],
      promises: promises,
      tasks: [
        for (final r in _m.db.select(
          'SELECT t.* FROM task t JOIN promise p ON p.id = t.promise_id WHERE p.call_id = ? ORDER BY t.id',
          [callId],
        ))
          TaskRow.fromRow(r),
      ],
      trustEvents: _s.trustEvents.forCall(callId),
      proofClips: _s.proofClips.forCall(callId),
    );
  }

  List<TurnRow> turns(int callId) => [
    for (final r in _m.db.select('SELECT * FROM turn WHERE call_id = ? ORDER BY idx', [callId])) TurnRow.fromRow(r),
  ];

  List<PassageRow> passages(int callId) => [
    for (final r in _m.db.select('SELECT * FROM passage WHERE call_id = ? ORDER BY idx', [callId]))
      PassageRow.fromRow(r),
  ];

  /// Pinned Calls keep their audio past 30 days. Any pin change here also
  /// clears the mark that a Proof clip pinned the Call. Returns whether it
  /// was there: an Undo passes it back as [byClip], so unpinning the clip
  /// still unpins the Call.
  bool setPinned(int callId, bool pinned, {bool byClip = false}) => _s.tx(() {
    final key = ProofClipRepository.clipPinKey(callId);
    final wasByClip = _m.getMeta(key) == '1';
    _m.db.execute('UPDATE call SET pinned = ? WHERE id = ?', [pinned ? 1 : 0, callId]);
    _m.db.execute('DELETE FROM meta WHERE key = ?', [key]);
    if (pinned && byClip && _s.proofClips.forCall(callId).any((c) => c.pinned)) _m.setMeta(key, '1');
    return wasByClip;
  });

  /// "This was a mistake" on a Call's Trust result (feeds the next calibration).
  void markTrustMistake(int callId, {bool mistake = true}) =>
      _m.db.execute('UPDATE call SET trust_mistake = ? WHERE id = ?', [mistake ? 1 : 0, callId]);

  /// Calls flagged as Trust mistakes, for the calibration export.
  List<CallRow> trustMistakes() => [
    for (final r in _m.db.select('SELECT * FROM call WHERE trust_mistake = 1 ORDER BY started_at DESC'))
      CallRow.fromRow(r),
  ];
}

// ---------------------------------------------------------------------------
// Promises and Tasks
// ---------------------------------------------------------------------------

/// The number the home-screen widget's call button dials, and the name to
/// show on it: null when the name is unknown or only inferred.
typedef WidgetCallBack = ({String e164, String? name});

/// A widget that also has a call button. The button changes with the next
/// [WidgetRefresher.refresh], which redraws the widget.
abstract interface class CallBackWidget implements WidgetRefresher {
  Future<void> setCallBack(WidgetCallBack? callBack);
}

/// One open Promise as the home-screen widget lists it: who and what, and
/// when it is due, so the widget can say "Today" or "Late" after midnight
/// without the app. [who] follows the widget's naming rule
/// ([PromiseRepository.widgetPersonName]).
typedef WidgetPromise = ({int id, bool youOwe, String who, String what, int? dueAt});

/// A widget that lists Promises row by row (each opens or ticks off that
/// Promise) and shows how many inquiries are New. Its rows change with the
/// next [WidgetRefresher.refresh], which redraws the widget.
abstract interface class PromiseRowsWidget implements WidgetRefresher {
  /// How many rows a widget is given at most: the tallest widget shows
  /// fewer, and the rest feed its count of what is due.
  static const maxRows = 12;

  Future<void> setRows(List<WidgetPromise> rows, {required int newInquiries});
}

/// One open dated Promise's due time, so the widget header counts every late
/// and due-today Promise even when more than [PromiseRowsWidget.maxRows] are open.
typedef WidgetDue = ({int id, int dueAt});

/// A widget that counts late and due-today Promises from every open dated
/// Promise, not only the rows it draws.
abstract interface class PromiseDueWidget implements WidgetRefresher {
  Future<void> setDueTimes(List<WidgetDue> dueTimes);
}

/// A widget that offers "Undo" after a tick, with the Promise's words. They
/// go when that Promise is no longer done: opened again, or erased.
abstract interface class PromiseUndoWidget implements WidgetRefresher {
  Future<void> syncUndo(bool Function(int promiseId) isStillDone);
}

class PromiseRepository {
  PromiseRepository._(this._s);
  final MemoryStore _s;
  MemoryDatabase get _m => _s.m;

  static const _withPerson =
      'SELECT pr.*, p.display_name AS person_label FROM promise pr JOIN person p ON p.id = pr.person_id';

  PromiseRow? byId(int id) {
    final rows = _m.db.select('$_withPerson WHERE pr.id = ?', [id]);
    return rows.isEmpty ? null : PromiseRow.fromRow(rows.first);
  }

  List<PromiseRow> forCall(int callId) => [
    for (final r in _m.db.select('$_withPerson WHERE pr.call_id = ? ORDER BY pr.turn_idx, pr.id', [callId]))
      PromiseRow.fromRow(r),
  ];

  List<PromiseRow> forPerson(int personId) => [
    for (final r in _m.db.select('$_withPerson WHERE pr.person_id = ? ORDER BY pr.due_at IS NULL, pr.due_at, pr.id', [
      personId,
    ]))
      PromiseRow.fromRow(r),
  ];

  /// Open Promises split "You owe" / "Owed to you", plus "Possible Promises".
  PromiseLists openLists() {
    final rows = [
      for (final r in _m.db.select(
        "$_withPerson WHERE pr.status = 'open' ORDER BY pr.due_at IS NULL, pr.due_at, pr.id",
      ))
        PromiseRow.fromRow(r),
    ];
    return PromiseLists(
      youOwe: [
        for (final p in rows)
          if (!p.isPossible && p.owedBy == OwedBy.user) p,
      ],
      owedToYou: [
        for (final p in rows)
          if (!p.isPossible && p.owedBy == OwedBy.other) p,
      ],
      possible: [
        for (final p in rows)
          if (p.isPossible) p,
      ],
    );
  }

  /// The next three open, firm Promises (both ways) for the widget, soonest first:
  /// "You owe Ramesh: 20 boxes of tiles, Dec 5". Promises waiting for the User
  /// to check who owes them (speakers unsure) are left out, as their Tasks are.
  List<String> nextThree() => _widgetLines(_widgetPromises());

  List<String> _widgetLines(List<PromiseRow> rows) {
    final top = rows.take(3);
    final names = {
      for (final id in {for (final p in top) p.personId})
        if (_s.people.byId(id) case final person?) id: widgetPersonName(person),
    };
    return [
      for (final p in top)
        if (names[p.personId] ?? 'Unsaved person' case final who)
          '${p.owedBy == OwedBy.user ? 'You owe $who' : '$who owes you'}: '
              '${p.what}${p.dueAt == null ? '' : ', ${formatDay(p.dueAt!)}'}',
    ];
  }

  List<WidgetPromise> _widgetRows(Iterable<PromiseRow> rows) {
    final names = <int, String>{};
    return [
      for (final p in rows)
        (
          id: p.id,
          youOwe: p.owedBy == OwedBy.user,
          who: names[p.personId] ??= switch (_s.people.byId(p.personId)) {
            final person? => widgetPersonName(person),
            null => 'Unsaved person',
          },
          what: p.what,
          dueAt: p.dueAt,
        ),
    ];
  }

  /// The name the widget shows for [p], by the same rule as the app's
  /// screens: a Saved contact's or the User's own name as it is; a name
  /// inferred from what was said, with evidence, as "Probably: Raju"; and
  /// "Unsaved person" when there is no name to show (an unproven guess is
  /// never shown).
  static String widgetPersonName(PersonRow p) {
    if (!p.hasShowableName) return 'Unsaved person';
    return _isConfirmedName(p) ? p.displayName! : 'Probably: ${p.displayName!}';
  }

  static bool _isConfirmedName(PersonRow p) => p.isSavedContact || p.nameSource != 'inferred';

  /// Who the widget's call button rings: the person in its top line, on the
  /// number of the Call that Promise comes from. Null without a number, and
  /// for a number with any Call marked Be careful or Likely scam, or with scam
  /// signs found afterwards, unless the User said that was a mistake.
  WidgetCallBack? widgetCallBack() => _widgetCallBack(_widgetPromises());

  WidgetCallBack? _widgetCallBack(List<PromiseRow> rows) {
    if (rows.isEmpty) return null;
    final e164 = _s.calls.byId(rows.first.callId)?.e164 ?? '';
    if (!RegExp(r'^\+?\d{3,15}$').hasMatch(e164)) return null;
    for (final r in _m.db.select('SELECT * FROM call WHERE e164 = ? AND trust_mistake = 0', [e164])) {
      final call = CallRow.fromRow(r);
      if (call.trustLevel.rank >= TrustLevel.beCareful.rank || call.scamSignals.isNotEmpty) return null;
    }
    final person = _s.people.byId(rows.first.personId);
    final named = person != null && person.hasShowableName && _isConfirmedName(person);
    return (e164: e164, name: named ? person.displayName : null);
  }

  /// Refreshes the home-screen widget: "You owe 3 · Owed to you 2", the next
  /// three, the call button on widgets that have one, and the rows and New
  /// inquiries count on widgets that list them.
  Future<void> refreshWidget(WidgetRefresher widget) async {
    final rows = _widgetPromises();
    final mine = rows.where((p) => p.owedBy == OwedBy.user).length;
    if (widget case final CallBackWidget w) await w.setCallBack(_widgetCallBack(rows));
    if (widget case final PromiseRowsWidget w) {
      await w.setRows(_widgetRows(rows.take(PromiseRowsWidget.maxRows)), newInquiries: _s.inquiries.countNew());
    }
    if (widget case final PromiseDueWidget w) {
      await w.setDueTimes([for (final p in rows) if (p.dueAt != null) (id: p.id, dueAt: p.dueAt!)]);
    }
    if (widget case final PromiseUndoWidget w) await w.syncUndo((id) => byId(id)?.status == 'done');
    await widget.refresh(youOwe: mine, owedToYou: rows.length - mine, nextThree: _widgetLines(rows));
  }

  /// The widget and the daily digest only show firm Promises with a known
  /// direction from real Calls. The Promises screen can still show Sample
  /// rows and let the User check who owes a Promise.
  List<PromiseRow> _widgetPromises() => [
    for (final r in _m.db.select(
      'SELECT pr.* FROM promise pr JOIN call c ON c.id = pr.call_id '
      "WHERE pr.status = 'open' AND (pr.user_confirmed = 1 OR (pr.confidence >= ? AND pr.needs_review = 0)) "
      'AND c.is_sample = 0 AND c.is_replay = 0 ORDER BY pr.due_at IS NULL, pr.due_at, pr.id',
      [firmPromiseConfidence],
    ))
      PromiseRow.fromRow(r),
  ];

  /// The User confirms a Promise (also lifts a Possible one): Task rules re-run.
  void confirm(int promiseId) => _s.tx(() {
    final p = byId(promiseId);
    if (p == null) return;
    final lifted = !p.userConfirmed && p.confidence < firmPromiseConfidence;
    _update(promiseId, 'UPDATE promise SET user_confirmed = 1, needs_review = 0 WHERE id = ?');
    if (lifted) {
      _m.db.execute(
        'UPDATE chat_fact SET linked_upto = ?1 - 1 '
        'WHERE linked_upto >= ?1 AND chat_person_id IN (SELECT id FROM chat_person WHERE person_id = ?2)',
        [promiseId, p.personId],
      );
    }
  });

  /// Done or cancelled by the User: also marked as the User's, so a later
  /// digest of the Call keeps the row and never brings it back as open.
  void markDone(int promiseId) => _s.tx(() {
    noteSettled(_m, promiseId, _s.clock.nowMs());
    _update(promiseId, "UPDATE promise SET status = 'done', user_confirmed = 1 WHERE id = ?");
    settleOutcome(_m, promiseId, _s.clock.nowMs());
  });

  void cancel(int promiseId) => _s.tx(() {
    noteSettled(_m, promiseId, _s.clock.nowMs());
    _update(promiseId, "UPDATE promise SET status = 'cancelled', user_confirmed = 1 WHERE id = ?");
  });

  void _update(int promiseId, String sql) => _s.tx(() {
    final p = byId(promiseId);
    if (p == null) return;
    _m.db.execute(sql, [promiseId]);
    syncTaskForPromise(_m.db, promiseId);
    _s.refresher.refresh(p.personId);
  });

  /// "Swap speakers": one update that flips who is the User, flips owed_by on
  /// every Promise of the Call, and rebuilds their Tasks. The User's tap
  /// settles the labels, so review flags are cleared. With no User speaker
  /// known before, owed_by was only a guess: each Promise then goes to whoever
  /// speaks in its turn, except one the User confirmed. With three or more
  /// speakers, what one who is not swapped promised stays theirs.
  ///
  /// Returns what [undoSwapSpeakers] needs: a second swap is not an Undo.
  /// Null when the Call is gone. [to] names the User's speaker id instead of
  /// taking the next one.
  SwapSpeakersUndo? swapSpeakers(int callId, {String? to}) => _s.tx(() {
    final call = _s.calls.byId(callId);
    if (call == null) return null;
    final all = forCall(callId);
    final before = SwapSpeakersUndo._(
      call,
      _m.getMeta(userSpeakersKey(callId)),
      {for (final t in _s.calls.turns(callId)) t.idx: t.speaker},
      [for (final p in all) (p, _s.tasks.forPromise(p.id))],
    );
    final ids = [
      for (final r in _m.db.select(
        'SELECT DISTINCT speaker_id FROM turn WHERE call_id = ? AND speaker_id IS NOT NULL ORDER BY speaker_id',
        [callId],
      ))
        r['speaker_id'] as String,
    ];
    final current = call.userSpeakerId;
    final knew = ids.isEmpty || (current != null && current != 'unknown');
    if (ids.isNotEmpty) {
      // With one speaker id, already the User: then none of the words are.
      final newUser = to ?? ids.firstWhere((id) => id != current, orElse: () => 'none');
      // The User's choice outlives a reprocess (see IngestCommitter).
      _m.setMeta(userSpeakersKey(callId), newUser);
      _m.db.execute(
        "UPDATE turn SET speaker = CASE WHEN speaker_id = ? THEN 'user' ELSE 'other' END WHERE call_id = ?",
        [newUser, callId],
      );
      _m.db.execute('UPDATE call SET user_speaker_id = ?, speaker_confidence = 1.0 WHERE id = ?', [newUser, callId]);
    } else {
      // No diarization ids (the sample, an imported Call): flip the labels.
      _m.db.execute(
        "UPDATE turn SET speaker = CASE speaker WHEN 'user' THEN 'other' WHEN 'other' THEN 'user' ELSE speaker END "
        'WHERE call_id = ?',
        [callId],
      );
      _m.db.execute('UPDATE call SET speaker_confidence = 1.0 WHERE id = ?', [callId]);
    }
    final user = _s.calls.byId(callId)!.userSpeakerId;
    final speakerOf = {for (final t in _s.calls.turns(callId)) t.idx: t.speakerId};
    OwedBy sideNow(PromiseRow p) {
      final speaker = speakerOf[p.turnIdx];
      if (knew) {
        // [to] can confirm the speaker it already was.
        if (ids.isNotEmpty && user == current) return p.owedBy;
        if (speaker != null && speaker != current && speaker != user) return OwedBy.other;
        return p.owedBy == OwedBy.user ? OwedBy.other : OwedBy.user;
      }
      if (p.userConfirmed || speaker == null) return p.owedBy;
      return speaker == user ? OwedBy.user : OwedBy.other;
    }

    // Ones the User settled first: they keep the key a later digest looks for.
    bool settled(PromiseRow p) => p.userConfirmed || p.status != 'open';
    final promises = [...all.where(settled), ...all.where((p) => !settled(p))];
    for (final p in promises) {
      _m.db.execute("UPDATE promise SET extraction_key = 'swap:' || id WHERE id = ?", [p.id]);
    }
    final keys = <String>{};
    for (final p in promises) {
      final side = sideNow(p);
      var key = extractionKey(callId, p.turnIdx ?? -p.id, side);
      // Two guessed sides in one turn can turn out to be the same side.
      if (!keys.add(key)) key = extractionKey(callId, -p.id, side);
      _m.db.execute('UPDATE promise SET owed_by = ?, needs_review = 0, extraction_key = ? WHERE id = ?', [side.wire, key, p.id]);
      syncTaskForPromise(_m.db, p.id);
    }
    _s.refresher.refresh(call.personId);
    return before;
  });

  /// The Call, its turns, its Promises and their Tasks as they were before the
  /// swap. Does nothing when the Call is gone or was digested since.
  void undoSwapSpeakers(SwapSpeakersUndo u) => _s.tx(() {
    final was = u._call;
    final call = _s.calls.byId(was.id);
    if (call == null || call.ingestRev != was.ingestRev || call.procVersion != was.procVersion) return;
    _m.setMeta(userSpeakersKey(was.id), u._chosen);
    _m.db.execute('UPDATE call SET user_speaker_id = ?, speaker_confidence = ? WHERE id = ?', [
      was.userSpeakerId,
      was.speakerConfidence,
      was.id,
    ]);
    for (final e in u._speakers.entries) {
      _m.db.execute('UPDATE turn SET speaker = ? WHERE call_id = ? AND idx = ?', [e.value, was.id, e.key]);
    }
    for (final (p, _) in u._promises) {
      _m.db.execute("UPDATE promise SET extraction_key = 'swap:' || id WHERE id = ?", [p.id]);
    }
    for (final (p, task) in u._promises) {
      _m.db.execute('UPDATE promise SET owed_by = ?, needs_review = ?, extraction_key = ? WHERE id = ?', [
        p.owedBy.wire,
        p.needsReview ? 1 : 0,
        p.extractionKey,
        p.id,
      ]);
      _m.db.execute('DELETE FROM task WHERE promise_id = ?', [p.id]);
      if (task != null) {
        _m.db.execute(
          'INSERT INTO task(promise_id, title, due_at, state, target, external_ref) VALUES (?, ?, ?, ?, ?, ?)',
          [p.id, task.title, task.dueAt, task.state, task.target, task.externalRef],
        );
      }
      // The User may have marked it done or not agreed since.
      syncTaskForPromise(_m.db, p.id);
    }
    _s.refresher.refresh(call.personId);
  });
}

/// A Call as it was before [PromiseRepository.swapSpeakers].
class SwapSpeakersUndo {
  const SwapSpeakersUndo._(this._call, this._chosen, this._speakers, this._promises);
  final CallRow _call;

  /// What [userSpeakersKey] held.
  final String? _chosen;

  /// Turn index to its speaker label.
  final Map<int, String> _speakers;
  final List<(PromiseRow, TaskRow?)> _promises;
}

/// `meta` key of the speaker id that is the User: heard on their own side of
/// the call, or chosen with "Swap speakers". No digest changes it.
String userSpeakersKey(int callId) => 'user_speaker_by_user:$callId';

/// `meta` key of the live capture's `CallSides`, until its text is named.
String callSidesKey(int callId) => 'call_sides:$callId';

/// `meta` key of a `CallSides` for call audio whose sides are not known yet:
/// "user" there means the second side (see `ingest/side_question.dart`).
String unsureSidesKey(int callId) => 'call_sides_unsure:$callId';

/// `meta` key of the stored "Read quote details" answer for one Call
/// (`ingest/quote_read.dart`).
String quoteDetailsKey(int callId) => 'quote_details:$callId';

/// `meta` key of the hash of the recording file attached to a Call.
String recordingFileKey(Object callId) => 'recording_file:$callId';

/// `meta` key of when the User marked the Promises of a Call done or not
/// agreed: a JSON map of Promise id to time.
String promisesSettledKey(int callId) => 'promises_settled:$callId';

/// The User marked this Promise done or not agreed at [atMs].
void noteSettled(MemoryDatabase m, int promiseId, int atMs) {
  final rows = m.db.select('SELECT call_id FROM promise WHERE id = ?', [promiseId]);
  if (rows.isEmpty) return;
  final key = promisesSettledKey(rows.first['call_id'] as int);
  m.setMetaJson(key, {...?m.getMetaJson(key), '$promiseId': atMs});
}

/// Drops what `meta` keeps for one Call: a reused id must not inherit it.
void deleteCallMeta(MemoryDatabase m, int callId) {
  final keys = [
    ProofClipRepository.clipPinKey(callId),
    userSpeakersKey(callId),
    callSidesKey(callId),
    unsureSidesKey(callId),
    liveTranscriptKey(callId),
    callbackKey(callId),
    quoteDetailsKey(callId),
    recordingFileKey(callId),
    promisesSettledKey(callId),
  ];
  m.db.execute('DELETE FROM meta WHERE key IN (${List.filled(keys.length, '?').join(', ')})', keys);
}

class TaskRepository {
  TaskRepository._(this._s);
  final MemoryStore _s;
  MemoryDatabase get _m => _s.m;

  TaskRow? byId(int id) {
    final rows = _m.db.select('SELECT * FROM task WHERE id = ?', [id]);
    return rows.isEmpty ? null : TaskRow.fromRow(rows.first);
  }

  TaskRow? forPromise(int promiseId) {
    final rows = _m.db.select('SELECT * FROM task WHERE promise_id = ?', [promiseId]);
    return rows.isEmpty ? null : TaskRow.fromRow(rows.first);
  }

  List<TaskRow> byState(String state) => [
    for (final r in _m.db.select('SELECT * FROM task WHERE state = ? ORDER BY due_at IS NULL, due_at, id', [state]))
      TaskRow.fromRow(r),
  ];

  /// The User's Confirm tap. Only now may the app add it to the calendar.
  void confirm(int taskId, {String target = 'local', String? externalRef}) => _m.db.execute(
    "UPDATE task SET state = 'confirmed', target = ?, external_ref = ? WHERE id = ?",
    [target, externalRef, taskId],
  );

  void markDone(int taskId) => _s.tx(() {
    final t = byId(taskId);
    if (t == null) return;
    _m.db.execute("UPDATE task SET state = 'done' WHERE id = ?", [taskId]);
    _s.promises.markDone(t.promiseId);
  });
}

// ---------------------------------------------------------------------------
// Notes
// ---------------------------------------------------------------------------

class NoteRepository {
  NoteRepository._(this._s);
  final MemoryStore _s;
  MemoryDatabase get _m => _s.m;

  NoteRow? byId(int id) {
    final rows = _m.db.select('SELECT * FROM note WHERE id = ?', [id]);
    return rows.isEmpty ? null : NoteRow(rows.first, sections(id));
  }

  List<NoteSectionRow> sections(int noteId) => [
    for (final r in _m.db.select('SELECT * FROM note_section WHERE note_id = ? ORDER BY idx', [noteId]))
      NoteSectionRow.fromRow(r),
  ];

  List<NoteRow> forPerson(int personId) => [
    for (final r in _m.db.select('SELECT * FROM note WHERE person_id = ? ORDER BY updated_at DESC', [personId]))
      NoteRow(r, sections(r['id'] as int)),
  ];

  List<NoteRow> byKind(String kind) => [
    for (final r in _m.db.select('SELECT * FROM note WHERE kind = ? ORDER BY updated_at DESC', [kind]))
      NoteRow(r, sections(r['id'] as int)),
  ];

  /// Creates a Note, splits it into sections (Markdown `#` headings, else
  /// paragraphs) indexed in note_fts, and queues their embedding.
  int create({required String kind, required String body, String? title, int? personId, int? callId}) => _s.tx(() {
    _m.db.execute('INSERT INTO note(person_id, call_id, kind, title, body, updated_at) VALUES (?, ?, ?, ?, ?, ?)', [
      personId,
      callId,
      kind,
      title,
      body,
      _s.clock.nowMs(),
    ]);
    final id = _m.db.lastInsertRowId;
    _writeSections(id, body, title);
    return id;
  });

  void update(int noteId, {required String body, String? title}) => _s.tx(() {
    _m.db.execute('UPDATE note SET body = ?, title = ?, updated_at = ? WHERE id = ?', [
      body,
      title,
      _s.clock.nowMs(),
      noteId,
    ]);
    _m.db.execute('DELETE FROM note_section WHERE note_id = ?', [noteId]);
    _writeSections(noteId, body, title);
  });

  /// Deletes the Note, and the embedding still queued for it.
  void delete(int noteId) => _s.tx(() {
    _m.db.execute(
      "UPDATE job SET state = 'cancelled', lease_until = NULL, claim_token = NULL WHERE kind = 'embed_note' "
      "AND state IN ('queued','running') AND json_extract(payload_json, '\$.note_id') = ?",
      [noteId],
    );
    _m.db.execute('DELETE FROM note WHERE id = ?', [noteId]);
  });

  /// The title is indexed with every section's heading, so searching a
  /// Note's title finds it.
  void _writeSections(int noteId, String body, [String? title]) {
    final parts = splitNoteSections(body);
    for (var i = 0; i < parts.length; i++) {
      _m.db.execute('INSERT INTO note_section(note_id, idx, heading, body) VALUES (?, ?, ?, ?)', [
        noteId,
        i,
        parts[i].heading,
        parts[i].body,
      ]);
      final sid = _m.db.lastInsertRowId;
      _m.db.execute('INSERT INTO note_fts(rowid, heading, body) VALUES (?, ?, ?)', [
        sid,
        [?title?.trim(), ?parts[i].heading].where((t) => t.isNotEmpty).join(' '),
        parts[i].body,
      ]);
    }
    _s.jobs.enqueue(JobKind.embedNote, payload: {'note_id': noteId});
  }
}

/// Splits a Note body into sections: one per Markdown heading, or one per
/// paragraph when there are no headings.
List<({String? heading, String body})> splitNoteSections(String body) {
  final lines = body.split('\n');
  final hasHeadings = lines.any((l) => RegExp(r'^\s*#{1,6}\s+\S').hasMatch(l));
  final out = <({String? heading, String body})>[];
  if (hasHeadings) {
    String? heading;
    final buf = <String>[];
    void flush() {
      final text = buf.join('\n').trim();
      if (text.isNotEmpty || heading != null) out.add((heading: heading, body: text));
      buf.clear();
    }

    for (final l in lines) {
      final m = RegExp(r'^\s*#{1,6}\s+(.*)$').firstMatch(l);
      if (m != null) {
        flush();
        heading = m[1]!.trim();
      } else {
        buf.add(l);
      }
    }
    flush();
  } else {
    for (final para in body.split(RegExp(r'\n\s*\n'))) {
      if (para.trim().isNotEmpty) out.add((heading: null, body: para.trim()));
    }
  }
  return out.isEmpty ? [(heading: null, body: body.trim())] : out;
}

// ---------------------------------------------------------------------------
// Trust events and Proof clips
// ---------------------------------------------------------------------------

class TrustEventRepository {
  TrustEventRepository._(this._s);
  final MemoryStore _s;

  void insertAll(int callId, List<TrustEventInput> events) => _s.tx(() {
    for (final e in events) {
      _s.m.db.execute('INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) VALUES (?, ?, ?, ?, ?)', [
        callId,
        e.tMs,
        e.kind,
        e.value,
        e.detail == null ? null : jsonEncode(e.detail),
      ]);
    }
  });

  List<TrustEventRow> forCall(int callId) => [
    for (final r in _s.m.db.select('SELECT * FROM trust_event WHERE call_id = ? ORDER BY t_ms, id', [callId]))
      TrustEventRow.fromRow(r),
  ];
}

class NoAudioForClip implements Exception {
  @override
  String toString() => 'NoAudioForClip: this call no longer has its audio';
}

class ProofClipRepository {
  ProofClipRepository._(this._s);
  final MemoryStore _s;
  MemoryDatabase get _m => _s.m;

  ProofClipRow? byId(int id) {
    final rows = _m.db.select('SELECT * FROM proof_clip WHERE id = ?', [id]);
    return rows.isEmpty ? null : ProofClipRow.fromRow(rows.first);
  }

  List<ProofClipRow> forCall(int callId) => [
    for (final r in _m.db.select('SELECT * FROM proof_clip WHERE call_id = ? ORDER BY t_start_ms', [callId]))
      ProofClipRow.fromRow(r),
  ];

  /// Records a Proof clip the app cut from the Call's audio. The quote is the
  /// original text of the turns in the range (never a rewrite). Making a clip
  /// pins the clip AND its Call. Throws [NoAudioForClip] when the audio is gone.
  ProofClipRow create({
    required int callId,
    required int tStartMs,
    required int tEndMs,
    String? filePath,
    int? passageId,
  }) => _s.tx(() {
    final call = _s.calls.byId(callId);
    if (call == null || !call.hasAudio) throw NoAudioForClip();
    final turns = _m.db.select(
      'SELECT text_original FROM turn WHERE call_id = ? AND t_end_ms > ? AND t_start_ms < ? ORDER BY idx',
      [callId, tStartMs, tEndMs],
    );
    final quote = turns.map((r) => r['text_original'] as String).join('\n');
    final passage = passageId == null
        ? _m.db.select(
            'SELECT id, rewrite_en FROM passage WHERE call_id = ? AND t_start_ms <= ? AND t_end_ms >= ? ORDER BY idx LIMIT 1',
            [callId, tStartMs, tStartMs],
          )
        : _m.db.select('SELECT id, rewrite_en FROM passage WHERE id = ? AND call_id = ?', [passageId, callId]);
    _m.db.execute(
      'INSERT INTO proof_clip(call_id, passage_id, t_start_ms, t_end_ms, file_path, quote_original, quote_english, pinned, created_at) '
      'VALUES (?, ?, ?, ?, ?, ?, ?, 1, ?)',
      [
        callId, passage.isEmpty ? null : passage.first['id'], tStartMs, tEndMs, filePath, quote, //
        passage.isEmpty ? null : passage.first['rewrite_en'], _s.clock.nowMs(),
      ],
    );
    final id = _m.db.lastInsertRowId;
    _pinCallFor(call);
    return byId(id)!;
  });

  /// Story 80: pinning a clip pins it and its Call's audio; unpinning the
  /// Call's last pinned clip unpins the Call again, unless the User pinned
  /// the Call themselves. Then both go once the audio expires.
  void setPinned(int clipId, bool pinned) => _s.tx(() {
    final clip = byId(clipId);
    if (clip == null) return;
    _m.db.execute('UPDATE proof_clip SET pinned = ? WHERE id = ?', [pinned ? 1 : 0, clipId]);
    final call = _s.calls.byId(clip.callId);
    if (call == null) return;
    if (pinned) {
      _pinCallFor(call);
      return;
    }
    final stillPinned = _m.db.select('SELECT 1 FROM proof_clip WHERE call_id = ? AND pinned = 1 LIMIT 1', [
      call.id,
    ]).isNotEmpty;
    if (!stillPinned && _m.getMeta(clipPinKey(call.id)) == '1') _s.calls.setPinned(call.id, false);
  });

  /// Meta key marking a Call that a Proof clip pinned (not the User).
  static String clipPinKey(int callId) => 'proof_clip_pinned_call:$callId';

  void _pinCallFor(CallRow call) {
    if (call.pinned) return;
    _s.calls.setPinned(call.id, true);
    _m.setMeta(clipPinKey(call.id), '1');
  }

  void markShared(int clipId) =>
      _m.db.execute('UPDATE proof_clip SET shared_at = ? WHERE id = ?', [_s.clock.nowMs(), clipId]);
}
