/// Every SQL statement the app engine runs, in one place (schema v1).
///
/// Reads are plain SELECTs. Writes are User actions only: confirm a Task,
/// swap speakers, pin, "This was a mistake", edits, Notes and Proof-clip rows.
/// Deleting a Person and marking them Private are interim versions here until
/// the core's deletion service lands (it also removes vectors and the
/// Private-number HMACs).
library;

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart' show BlobScanIndex, likeSearch, passageLikeColumns, personLikeColumns;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart'
    show
        DeletionResult,
        InquiryRow,
        InquiryState,
        JobQueue,
        MemoryStore,
        PersonLifecycle,
        PrivateGate,
        noteSettled,
        privatePersonCandidates,
        readLiveTranscript,
        recordOutcome,
        settleOutcome,
        SideQuestions,
        SwapSpeakersUndo;

import '../platform/audio_vault.dart';
import 'clock.dart';
import 'models.dart';

enum CallFilter { all, unsaved, risky, pinned }

class MemoryRepo {
  /// [lifecycle] builds the core PersonLifecycle for this store (the real
  /// Memory passes the Keystore-keyed one from `personLifecycleProvider`).
  MemoryRepo(this.memory, {this._lifecycle});
  final MemoryDatabase memory;
  final Future<PersonLifecycle> Function()? _lifecycle;

  /// The core repositories, so a User edit keeps what Memory derives from it
  /// in step: Tasks, the Caller brief, search and the profile embedding. None
  /// of the calls made through it reads the Private gate, so its key is unused.
  late final MemoryStore _core = MemoryStore(memory, gate: PrivateGate.withKey(memory, Uint8List(32)));

  /// "Did you say this?" after a call recorded with call audio.
  late final sideQuestions = SideQuestions(_core);

  // ---------------------------------------------------------------- reads

  bool get isEmpty => (memory.db.select('SELECT COUNT(*) AS n FROM call').first['n'] as int) == 0;

  static const _personCols = '''
    p.id AS p_id, p.display_name AS p_name, p.name_source AS p_name_source, p.role AS p_role, p.org AS p_org,
    p.contact_lookup_key AS p_lookup, p.call_count AS p_call_count, p.last_call_at AS p_last_call_at,
    p.is_sample AS p_is_sample, p.brief_json AS p_brief, p.name_evidence AS p_evidence,
    (SELECT group_concat(e164, ',') FROM person_phone pp WHERE pp.person_id = p.id) AS p_numbers''';

  PersonRow _person(Map<String, Object?> r) {
    final brief = r['p_brief'] as String?;
    final numbers = (r['p_numbers'] as String?)?.split(',') ?? const <String>[];
    return PersonRow(
      id: r['p_id'] as int,
      displayName: r['p_name'] as String?,
      nameSource: r['p_name_source'] as String,
      role: r['p_role'] as String?,
      org: r['p_org'] as String?,
      contactLookupKey: r['p_lookup'] as String?,
      callCount: r['p_call_count'] as int,
      lastCallAt: r['p_last_call_at'] as int?,
      isSample: (r['p_is_sample'] as int) == 1,
      brief: brief == null ? null : CallerBrief.fromJson((jsonDecode(brief) as Map).cast()),
      numbers: numbers,
      nameEvidence: r['p_evidence'] as String?,
    );
  }

  static const _callSelect = '''
    SELECT c.*, $_personCols FROM call c JOIN person p ON p.id = c.person_id''';

  CallRow _call(Map<String, Object?> r) {
    final reasons = <TrustReason>[];
    try {
      for (final j in jsonDecode(r['trust_reasons_json'] as String) as List) {
        reasons.add(TrustReason.fromJson((j as Map).cast()));
      }
    } on FormatException {
      // Leave the reasons empty rather than show a broken row.
    }
    // A row the Guard never closed (it was killed) stops counting after 3 hours.
    final inProgress =
        (r['source_key'] as String?)?.startsWith('live:') == true &&
        r['ended_at'] == null &&
        appNow().millisecondsSinceEpoch - (r['started_at'] as int) < const Duration(hours: 3).inMilliseconds;
    return CallRow(
      id: r['id'] as int,
      person: _person(r),
      e164: r['e164'] as String,
      direction: CallDirection.fromWire(r['direction'] as String),
      startedAt: r['started_at'] as int,
      endedAt: r['ended_at'] as int?,
      durationS: r['duration_s'] as int,
      trustLevel: _level(r['id'] as int, TrustLevel.fromWire(r['trust_level'] as String), inProgress: inProgress),
      reasons: reasons,
      trustMistake: (r['trust_mistake'] as int) == 1,
      audioPath: r['audio_path'] as String?,
      audioSource: AudioSource.fromWire(r['audio_source'] as String),
      audioExpiresAt: r['audio_expires_at'] as int?,
      pinned: (r['pinned'] as int) == 1,
      summary: decodeStringList(r['summary_en']),
      summaryIsDraft: (r['summary_is_draft'] as int) == 1,
      recapDraft: r['recap_draft'] as String?,
      ingestState: IngestState.fromWire(r['ingest_state'] as String),
      isSample: (r['is_sample'] as int) == 1,
      isReplay: (r['is_replay'] as int) == 1,
      speakerConfidence: (r['speaker_confidence'] as num?)?.toDouble(),
      liveStreamed: (r['live_streamed'] as int) == 1,
      speakerOnS: r['speaker_on_s'] as int,
      modelId: r['model_id'] as String?,
      scamSignals: _scamSignals(r['scam_signals_json'] as String?),
      inProgress: inProgress,
    );
  }

  /// `call.trust_level` stores "Checking" as unchecked, so a call still under
  /// way read "Not checked" in the list while the overlay said "Checking".
  /// For such a call the newest level event tells the two apart.
  TrustLevel _level(int callId, TrustLevel stored, {required bool inProgress}) {
    if (!inProgress || stored != TrustLevel.notChecked) return stored;
    final last = memory.db.select(
      "SELECT value FROM trust_event WHERE call_id = ? AND kind = 'level' ORDER BY t_ms DESC, id DESC LIMIT 1",
      [callId],
    );
    return last.isNotEmpty && last.first['value'] == TrustLevel.checking.wire ? TrustLevel.checking : stored;
  }

  static List<({String category, int turnIdx})> _scamSignals(String? json) {
    if (json == null) return const [];
    try {
      return [
        for (final j in jsonDecode(json) as List)
          if (j is Map && j['category'] is String && j['turn_idx'] is int)
            (category: j['category'] as String, turnIdx: j['turn_idx'] as int),
      ];
    } on FormatException {
      return const [];
    }
  }

  static String _where(CallFilter filter) => switch (filter) {
    CallFilter.all => '',
    CallFilter.unsaved => "WHERE p.contact_lookup_key IS NULL AND p.name_source <> 'saved'",
    CallFilter.risky =>
      "WHERE c.trust_level IN ('be_careful','likely_scam') "
          "OR (c.trust_level <> 'looks_real' AND COALESCE(c.scam_signals_json, '[]') <> '[]')",
    CallFilter.pinned => 'WHERE c.pinned = 1',
  };

  /// One page of the feed, newest first. [offset] skips that many calls, so
  /// the Calls screen can show older calls past the first page. [query]
  /// keeps the calls that hold every word of it (see [_search]).
  List<CallRow> calls({CallFilter filter = CallFilter.all, String query = '', int limit = 200, int offset = 0}) {
    final (where, args) = _search(filter, query);
    return [
      for (final r in memory.db.select('$_callSelect $where ORDER BY c.started_at DESC, c.id DESC LIMIT ? OFFSET ?', [
        ...args,
        limit,
        offset,
      ]))
        _call(r),
    ];
  }

  /// How many calls [filter] and [query] match, with no page limit.
  int callCount({CallFilter filter = CallFilter.all, String query = ''}) {
    final (where, args) = _search(filter, query);
    return memory.db.select('SELECT COUNT(*) AS n FROM call c JOIN person p ON p.id = c.person_id $where', args).first['n']
        as int;
  }

  /// [filter] and [query] as SQL. Every word of the query must be in the
  /// call: in the shown name, role or number of the Person, in the summary,
  /// or in what was said (as spoken or in English). Words match from their
  /// start: "tile" finds "tiles".
  (String, List<Object?>) _search(CallFilter filter, String query) {
    final words = [
      for (final w in query.trim().split(RegExp(r'\s+')))
        if (RegExp(r'[\p{L}\p{N}]', unicode: true).hasMatch(w)) w.toLowerCase(),
    ];
    final base = _where(filter);
    // Only signs ("?"), no words: nothing can match.
    if (words.isEmpty) return query.trim().isEmpty ? (base, const []) : ('WHERE 0', const []);
    final everyone = people();
    final args = <Object?>[];
    final parts = <String>[if (base.isNotEmpty) '(${base.substring('WHERE '.length)})'];
    for (final w in words) {
      // "98200-11111" is a number too, however it is written.
      final digits = RegExp(r'^[\d+().-]+$').hasMatch(w) ? w.replaceAll(RegExp(r'\D'), '') : w;
      // The People list's own rule, so a name that is not shown is not found.
      final ids = [
        for (final p in everyone)
          if ('${p.title} ${p.org ?? ''}'.toLowerCase().contains(w) || p.numbers.any((n) => n.contains(digits))) p.id,
      ];
      parts.add(
        '(c.person_id IN (SELECT value FROM json_each(?)) '
        "OR LOWER(COALESCE(c.summary_en, '')) LIKE ? ESCAPE '\\' "
        'OR c.id IN (SELECT ps.call_id FROM passage_fts JOIN passage ps ON ps.id = passage_fts.rowid '
        'WHERE passage_fts MATCH ?))',
      );
      args
        ..add(jsonEncode(ids))
        ..add('%${w.replaceAllMapped(RegExp(r'[\\%_]'), (m) => '\\${m[0]}')}%')
        ..add('"${w.replaceAll('"', '""')}"*');
    }
    return ('WHERE ${parts.join(' AND ')}', args);
  }

  /// People with a call that was a Likely scam (or had scam signs) and that
  /// the User did not mark a mistake: lists offer no one-tap call to them.
  Set<int> scamPeople() => {
    for (final r in memory.db.select(
      "SELECT DISTINCT person_id FROM call WHERE trust_mistake = 0 AND (trust_level = 'likely_scam' "
      "OR (scam_signals_json IS NOT NULL AND scam_signals_json NOT IN ('', '[]')))",
    ))
      r['person_id'] as int,
  };

  /// Calls rated Likely scam that started at [sinceMs] or later, newest
  /// first, without those the User marked a mistake.
  List<CallRow> likelyScamsSince(int sinceMs) => [
    for (final r in memory.db.select(
      "$_callSelect WHERE c.trust_level = 'likely_scam' AND c.trust_mistake = 0 AND c.started_at >= ? "
      'ORDER BY c.started_at DESC, c.id DESC',
      [sinceMs],
    ))
      _call(r),
  ];

  /// True totals for Settings, Storage: every call in this store, those that
  /// still keep audio, and the pinned ones. Not limited to a page.
  ({int calls, int withAudio, int pinned}) storageCounts() {
    final r = memory.db.select('''
      SELECT COUNT(*) AS n,
             COALESCE(SUM(audio_path IS NOT NULL AND audio_path <> ''), 0) AS audio,
             COALESCE(SUM(pinned = 1), 0) AS pinned
      FROM call''').first;
    return (calls: r['n'] as int, withAudio: r['audio'] as int, pinned: r['pinned'] as int);
  }

  /// The Calls feed status, counted over all of Memory. A call still under
  /// way (a `live:` row the Guard has not closed, under 3 hours old) is left
  /// out: it has no after-call state yet. [riskySinceMs] bounds the risky
  /// count, which leaves out calls the User marked a mistake. [firstPick] and
  /// [firstFailed] are the newest such calls, to open.
  ({
    Map<IngestState, int> byState,
    int risky,
    int? firstPick,
    int? firstFailed,
  })
  feedCounts({required int riskySinceMs}) {
    final live =
        "(c.source_key LIKE 'live:%' AND c.ended_at IS NULL AND c.started_at > ${appNow().millisecondsSinceEpoch - const Duration(hours: 3).inMilliseconds})";
    final byState = <IngestState, int>{
      for (final r in memory.db.select('SELECT c.ingest_state AS s, COUNT(*) AS n FROM call c WHERE NOT $live GROUP BY c.ingest_state'))
        IngestState.fromWire(r['s'] as String): r['n'] as int,
    };
    final risky =
        memory.db.select(
              'SELECT COUNT(*) AS n FROM call c WHERE NOT $live AND c.started_at >= ? AND c.trust_mistake = 0 AND '
              "(c.trust_level IN ('be_careful','likely_scam') OR "
              "(c.trust_level NOT IN ('looks_real','be_careful','likely_scam') AND COALESCE(c.scam_signals_json, '[]') <> '[]'))",
              [riskySinceMs],
            ).first['n']
            as int;
    int? newest(String state) =>
        memory.db
                .select(
                  'SELECT c.id FROM call c WHERE NOT $live AND c.ingest_state = ? ORDER BY c.started_at DESC LIMIT 1',
                  [state],
                )
                .firstOrNull?['id']
            as int?;
    return (
      byState: byState,
      risky: risky,
      firstPick: newest(IngestState.needsRecordingPick.wire),
      firstFailed: newest(IngestState.failed.wire),
    );
  }

  /// Calls the User marked "This was a mistake": the calibration set.
  List<CallRow> trustMistakes() => [
    for (final r in memory.db.select('$_callSelect WHERE c.trust_mistake = 1 ORDER BY c.started_at DESC')) _call(r),
  ];

  /// The trust check rows of every real Call that has any, one CSV line
  /// each, with that Call's "This was a mistake" mark as the label: the set
  /// the next threshold fit reads (FINAL_PLAN 6.5). No names or numbers:
  /// the Call is its row id, times are ms from the Call's start, and from
  /// each detail only the numbers and yes/no flags are kept (scores, window
  /// counts, weights), plus a voice window's model id, never text such as a
  /// matched phrase or a reason.
  /// Returns null when there are no rows.
  String? calibrationCsv() {
    final rows = memory.db.select('''
      SELECT c.id AS call_id, c.trust_mistake, c.trust_level, c.model_id, c.voice_live_p_max,
             c.voice_post_p_median, te.t_ms - c.started_at AS t_ms, te.kind, te.value, te.detail_json
      FROM trust_event te JOIN call c ON c.id = te.call_id
      WHERE c.is_sample = 0
      ORDER BY c.id, te.t_ms, te.id''');
    if (rows.isEmpty) return null;
    final out = StringBuffer(
      'call_id,mistake,final_level,model_id,voice_live_p_max,voice_post_p_median,t_ms,kind,value,numbers_json\n',
    );
    for (final r in rows) {
      out.writeln([
        r['call_id'],
        r['trust_mistake'],
        r['trust_level'],
        r['model_id'] ?? '',
        r['voice_live_p_max'] ?? '',
        r['voice_post_p_median'] ?? '',
        r['t_ms'],
        r['kind'],
        r['value'] ?? '',
        jsonEncode(_numbersOnly(r['detail_json'] as String?, keepModel: r['kind'] == 'voice')),
      ].map(_csvField).join(','));
    }
    return out.toString();
  }

  /// [keepModel]: a voice window also keeps its `model` id (a model name,
  /// never call content), so the fit tool can tell NPU windows from int8
  /// ones, even within one call that fell from the NPU to the CPU.
  static Map<String, Object> _numbersOnly(String? detailJson, {bool keepModel = false}) {
    if (detailJson == null) return const {};
    final Object? d;
    try {
      d = jsonDecode(detailJson);
    } on FormatException {
      return const {};
    }
    if (d is! Map) return const {};
    return {
      for (final e in d.entries)
        if (e.value is num || e.value is bool || (keepModel && e.key == 'model' && e.value is String))
          '${e.key}': e.value as Object,
    };
  }

  static String _csvField(Object? v) {
    final s = '$v';
    return s.contains(RegExp('[",\n]')) ? '"${s.replaceAll('"', '""')}"' : s;
  }

  CallRow? call(int id) {
    final rows = memory.db.select('$_callSelect WHERE c.id = ?', [id]);
    return rows.isEmpty ? null : _call(rows.first);
  }

  CallDetail? callDetail(int id) {
    final c = call(id);
    if (c == null) return null;
    final turns = [
      for (final r in memory.db.select(
        'SELECT idx, speaker, speaker_id, t_start_ms, t_end_ms, text_original FROM turn WHERE call_id = ? ORDER BY idx',
        [id],
      ))
        TurnRow(
          idx: r['idx'] as int,
          speaker: r['speaker'] as String,
          tStartMs: r['t_start_ms'] as int,
          tEndMs: r['t_end_ms'] as int,
          text: r['text_original'] as String,
          speakerId: r['speaker_id'] as String?,
        ),
    ];
    final passages = [
      for (final r in memory.db.select('SELECT * FROM passage WHERE call_id = ? ORDER BY idx', [id])) _passage(r),
    ];
    final events = [
      for (final r in memory.db.select(
        'SELECT t_ms, kind, value, detail_json FROM trust_event WHERE call_id = ? ORDER BY t_ms, id',
        [id],
      ))
        TrustEventRow(
          tMs: r['t_ms'] as int,
          kind: r['kind'] as String,
          value: r['value'] as String?,
          detail: _jsonMap(r['detail_json']),
        ),
    ];
    final clips = [
      for (final r in memory.db.select(
        'SELECT id, t_start_ms, t_end_ms, quote_original, file_path, pinned FROM proof_clip WHERE call_id = ? ORDER BY t_start_ms',
        [id],
      ))
        ProofClipRow(
          id: r['id'] as int,
          tStartMs: r['t_start_ms'] as int,
          tEndMs: r['t_end_ms'] as int,
          quote: r['quote_original'] as String,
          filePath: r['file_path'] as String?,
          pinned: (r['pinned'] as int) == 1,
          cutting: r['file_path'] == null && _cutting.contains(r['id'] as int),
        ),
    ];
    // A step that failed on its last run and waits to run again (the
    // newest), for "Trying again" ([JobQueue.retrying]).
    final waiting = memory.db.select(
      "SELECT attempts, next_run_at FROM job WHERE call_id = ? AND state = 'queued' AND last_error IS NOT NULL "
      'ORDER BY id DESC LIMIT 1',
      [id],
    );
    return CallDetail(
      call: c,
      turns: turns,
      passages: passages,
      promises: promises(callId: id, includeClosed: true),
      events: events,
      proofClips: clips,
      // Only until the batch transcript is in, and never on a Call that says
      // only its details are kept.
      liveLines: turns.isNotEmpty || c.ingestState == IngestState.metadataOnly
          ? const []
          : [for (final l in readLiveTranscript(memory, id)) LiveTextLine(startMs: l.startMs, text: l.text)],
      retry: waiting.isEmpty
          ? null
          : RetryInfo(
              tries: waiting.first['attempts'] as int,
              nextRunAt: waiting.first['next_run_at'] as int,
              parked: (waiting.first['next_run_at'] as int) >= JobQueue.parkedAt,
            ),
    );
  }

  PassageRow _passage(Map<String, Object?> r) => PassageRow(
    id: r['id'] as int,
    callId: r['call_id'] as int,
    idx: r['idx'] as int,
    turnFrom: r['turn_from'] as int,
    turnTo: r['turn_to'] as int,
    tStartMs: r['t_start_ms'] as int,
    tEndMs: r['t_end_ms'] as int,
    textOriginal: r['text_original'] as String,
    rewriteEn: r['rewrite_en'] as String?,
  );

  /// Open Promises (or all for one call / Person), next due first.
  List<PromiseRow> promises({int? callId, int? personId, bool includeClosed = false}) {
    final where = <String>[];
    final args = <Object?>[];
    if (!includeClosed) where.add("pr.status = 'open'");
    if (callId != null) {
      where.add('pr.call_id = ?');
      args.add(callId);
    }
    if (personId != null) {
      where.add('pr.person_id = ?');
      args.add(personId);
    }
    final sql =
        '''
      SELECT pr.*, $_personCols, c.started_at AS call_started_at, c.is_sample AS c_sample,
             t.state AS task_state, t.due_at AS task_due_at,
             (SELECT tu.t_start_ms FROM turn tu WHERE tu.call_id = pr.call_id AND tu.idx = pr.turn_idx) AS t_start
      FROM promise pr
      JOIN person p ON p.id = pr.person_id
      JOIN call c ON c.id = pr.call_id
      LEFT JOIN task t ON t.promise_id = pr.id
      ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY COALESCE(pr.due_at, t.due_at) IS NULL, COALESCE(pr.due_at, t.due_at), pr.id''';
    return [
      for (final r in memory.db.select(sql, args))
        PromiseRow(
          id: r['id'] as int,
          callId: r['call_id'] as int,
          personId: r['person_id'] as int,
          personName: shownName(_person(r)),
          owedBy: OwedBy.fromWire(r['owed_by'] as String),
          what: r['what'] as String,
          amountPaise: r['amount_paise'] as int?,
          dueAt: r['due_at'] as int?,
          duePhrase: r['due_phrase'] as String?,
          status: r['status'] as String,
          confidence: (r['confidence'] as num).toDouble(),
          needsReview: (r['needs_review'] as int) == 1,
          userConfirmed: (r['user_confirmed'] as int) == 1,
          turnIdx: r['turn_idx'] as int?,
          tStartMs: r['t_start'] as int?,
          callStartedAt: r['call_started_at'] as int,
          taskState: r['task_state'] as String?,
          isSample: (r['c_sample'] as int) == 1,
          taskDueAt: r['task_due_at'] as int?,
        ),
    ];
  }

  List<PersonRow> people() => [
    for (final r in memory.db.select(
      'SELECT $_personCols FROM person p ORDER BY p.last_call_at IS NULL, p.last_call_at DESC, p.id',
    ))
      _person(r),
  ];

  /// How a Person is named wherever a row stands for them (a Promise, a
  /// search hit): the shown name (an unproven guess is replaced by the
  /// number), with "Probably: " on an inferred one (SPEC: the truth rule).
  static String shownName(PersonRow p) => p.isProbable ? 'Probably: ${p.name}' : p.name;

  PersonRow? person(int id) {
    final rows = memory.db.select('SELECT $_personCols FROM person p WHERE p.id = ?', [id]);
    return rows.isEmpty ? null : _person(rows.first);
  }

  /// Inquiry briefs, newest call first; "Not a lead" left out.
  List<InquiryRow> inquiries({int limit = 200}) => _core.inquiries.list(limit: limit);

  InquiryRow? inquiry(int callId) => _core.inquiries.byCall(callId);

  int newInquiryCount() => _core.inquiries.countNew();

  /// The stored English line for each turn of a Call (schema v8), by turn idx.
  Map<int, String> turnEnglish(int callId) => _core.turnsEn.forCall(callId);

  PersonDetail? personDetail(int id) {
    final p = person(id);
    if (p == null) return null;
    final calls = [
      for (final r in memory.db.select('$_callSelect WHERE c.person_id = ? ORDER BY c.started_at DESC', [id])) _call(r),
    ];
    return PersonDetail(
      person: p,
      calls: calls,
      promises: promises(personId: id, includeClosed: true),
      notes: notes(personId: id),
    );
  }

  /// The Note a cited Note section belongs to, or null if it is gone.
  int? noteIdForSection(int sectionId) =>
      memory.db.select('SELECT note_id FROM note_section WHERE id = ?', [sectionId]).firstOrNull?['note_id'] as int?;

  List<NoteRow> notes({int? personId}) => [
    for (final r in memory.db.select(
      personId == null
          ? 'SELECT * FROM note ORDER BY updated_at DESC'
          : 'SELECT * FROM note WHERE person_id = ? ORDER BY updated_at DESC',
      [?personId],
    ))
      NoteRow(
        id: r['id'] as int,
        personId: r['person_id'] as int?,
        callId: r['call_id'] as int?,
        kind: r['kind'] as String,
        title: r['title'] as String?,
        body: r['body'] as String,
        updatedAt: r['updated_at'] as int,
      ),
  ];

  List<JobRow> jobs({int limit = 50}) => [
    for (final r in memory.db.select('SELECT * FROM job ORDER BY created_at DESC, id DESC LIMIT ?', [limit]))
      JobRow(
        id: r['id'] as int,
        kind: r['kind'] as String,
        callId: r['call_id'] as int?,
        state: r['state'] as String,
        attempts: r['attempts'] as int,
        nextRunAt: r['next_run_at'] as int,
        lastError: r['last_error'] as String?,
      ),
  ];

  /// Per-window VoiceGuard scores (trust_event kind 'voice'): p(AI) from
  /// detail_json, or from `value` on rows written before that.
  List<double> voiceScores() => [
    for (final r in memory.db.select("SELECT value, detail_json FROM trust_event WHERE kind = 'voice'"))
      ?voiceScoreOf(r['value'] as String?, _jsonMap(r['detail_json'])),
  ];

  /// The newest call's Person brief, for Home when the overlay
  /// cannot show (user story 16).
  (CallerBrief, CallRow)? latestBrief() {
    final latest = calls(limit: 1);
    if (latest.isEmpty) return null;
    final c = latest.first;
    return (c.person.brief ?? _fallbackBrief(c.person), c);
  }

  /// A brief from the Person row when none was stored yet: a Saved contact
  /// or a named Person is never shown as "New number".
  static CallerBrief _fallbackBrief(PersonRow p) {
    final named = p.displayName != null && p.name == p.displayName;
    if (!p.isSaved && !named) return CallerBrief.newNumber;
    return CallerBrief(
      kind: p.isProbable ? BriefKind.probably : BriefKind.known,
      personId: p.id,
      title: p.label,
      subtitle: p.callCount > 0 ? '${p.callCount} ${p.callCount == 1 ? 'call' : 'calls'}' : null,
      callCount: p.callCount,
      lastCallAtMs: p.lastCallAt,
      isSavedContact: p.isSaved,
    );
  }

  /// Keyword search over Passages (FTS5 bm25, or LIKE fallback when FTS5 is
  /// unavailable). Works offline.
  List<PassageHit> searchPassages(String query, {int limit = 5, int? personId}) {
    if (!memory.info.fts5) {
      Set<int>? candidates;
      if (personId != null) {
        candidates = {
          for (final r in memory.db.select(
            'SELECT pa.id FROM passage pa JOIN call c ON c.id = pa.call_id WHERE c.person_id = ?',
            [personId],
          ))
            r['id'] as int,
        };
        if (candidates.isEmpty) return const [];
      }
      final ids = likeSearch(
        memory.db,
        table: 'passage_fts',
        columns: passageLikeColumns,
        texts: [query],
        candidates: candidates,
        limit: limit,
      );
      if (ids.isEmpty) return const [];
      final rows = memory.db.select(
        '''
        SELECT pa.*, $_personCols, c.started_at AS call_started_at
        FROM passage pa
        JOIN call c ON c.id = pa.call_id
        JOIN person p ON p.id = c.person_id
        WHERE pa.id IN (SELECT value FROM json_each(?))''',
        [jsonEncode(ids)],
      );
      final byId = {for (final r in rows) r['id'] as int: r};
      return [
        for (final id in ids)
          if (byId[id] case final r?)
            () {
              final pa = _passage(r);
              return PassageHit(
                passage: pa,
                personName: shownName(_person(r)),
                callStartedAt: r['call_started_at'] as int,
                quote: _firstTurn(pa.callId, pa.turnFrom) ?? pa.textOriginal,
                tStartMs: pa.tStartMs,
              );
            }(),
      ];
    }
    final match = ftsQuery(query);
    if (match == null) return const [];
    final rows = memory.db.select(
      '''
      SELECT pa.*, $_personCols, c.started_at AS call_started_at
      FROM passage_fts f
      JOIN passage pa ON pa.id = f.rowid
      JOIN call c ON c.id = pa.call_id
      JOIN person p ON p.id = c.person_id
      WHERE passage_fts MATCH ?${personId == null ? '' : ' AND c.person_id = ?'}
      ORDER BY bm25(passage_fts)
      LIMIT ?''',
      [match, ?personId, limit],
    );
    return [
      for (final r in rows)
        () {
          final pa = _passage(r);
          return PassageHit(
            passage: pa,
            personName: shownName(_person(r)),
            callStartedAt: r['call_started_at'] as int,
            quote: _firstTurn(pa.callId, pa.turnFrom) ?? pa.textOriginal,
            tStartMs: pa.tStartMs,
          );
        }(),
    ];
  }

  String? _firstTurn(int callId, int idx) {
    final rows = memory.db.select('SELECT text_original FROM turn WHERE call_id = ? AND idx = ?', [callId, idx]);
    return rows.isEmpty ? null : rows.first['text_original'] as String;
  }

  /// People whose name, role, org or aliases match (the fast path).
  List<PersonRow> searchPeople(String query, {int limit = 5}) {
    if (!memory.info.fts5) {
      final ids = likeSearch(
        memory.db,
        table: 'person_fts',
        columns: personLikeColumns,
        texts: [query],
        limit: limit,
      );
      if (ids.isEmpty) return const [];
      final rows = memory.db.select(
        'SELECT $_personCols FROM person p WHERE p.id IN (SELECT value FROM json_each(?))',
        [jsonEncode(ids)],
      );
      final byId = {for (final r in rows) r['p_id'] as int: r};
      return [for (final id in ids) if (byId[id] case final r?) _person(r)];
    }
    final match = ftsQuery(query);
    if (match == null) return const [];
    final rows = memory.db.select(
      '''
      SELECT $_personCols FROM person_fts f JOIN person p ON p.id = f.rowid
      WHERE person_fts MATCH ? ORDER BY bm25(person_fts) LIMIT ?''',
      [match, limit],
    );
    return [for (final r in rows) _person(r)];
  }

  /// Turns user words into a safe FTS5 query: quoted terms joined by OR.
  /// Combining marks (\p{M}) stay inside the word, so a Hindi word such as
  /// "पैसे" is one term and not split at its vowel signs. A one-letter ASCII
  /// word ("a", "5") is dropped as noise; a one-letter word in another script
  /// ("क") is kept.
  static String? ftsQuery(String q) {
    final terms = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true)
        .allMatches(q.toLowerCase())
        .map((m) => m.group(0)!)
        .where((t) => (t.length > 1 || t.codeUnitAt(0) > 0x7f) && !_stop.contains(t))
        .toSet();
    if (terms.isEmpty) return null;
    return terms.map((t) => '"${t.replaceAll('"', '""')}"').join(' OR ');
  }

  static const _stop = {
    'the',
    'what',
    'did',
    'do',
    'does',
    'is',
    'are',
    'was',
    'a',
    'an',
    'of',
    'to',
    'me',
    'my',
    'i',
    'who',
    'how',
    'much',
    'for',
    'and',
    'in',
    'on',
  };

  String? getMeta(String key) => memory.getMeta(key);

  // ---------------------------------------------------------------- writes

  /// Confirms the Task for a Promise the User owes (draft -> confirmed).
  /// [task] is the title and day the User confirmed in Ask, saved as shown.
  void confirmTask(int promiseId, {required bool toCalendar, ({String title, int? dueAt})? task}) {
    memory.transaction(() {
      final rows = memory.db.select('SELECT what, due_at, owed_by, status FROM promise WHERE id = ?', [promiseId]);
      // Only an open Promise the User owes becomes a confirmed Task: a done or
      // cancelled one is never brought back this way.
      if (rows.isEmpty || rows.first['owed_by'] != 'user' || rows.first['status'] != 'open') return;
      // The core's confirm: lifts a Possible one, runs the Task rules, and
      // refreshes the Caller brief.
      _core.promises.confirm(promiseId);
      memory.db.execute(
        '''INSERT INTO task(promise_id, title, due_at, state, target) VALUES (?, ?, ?, 'confirmed', ?)
           ON CONFLICT(promise_id) DO UPDATE SET state = 'confirmed', target = excluded.target
           ${task == null ? '' : ', title = excluded.title, due_at = excluded.due_at'}''',
        [
          promiseId,
          task?.title ?? rows.first['what'],
          task == null ? rows.first['due_at'] : task.dueAt,
          toCalendar ? 'calendar' : 'local',
        ],
      );
    });
  }

  /// "Yes, this was agreed" on a Possible Promise the Other party owes: it
  /// moves to "Owed to you". (One the User owes goes through [confirmTask].)
  void confirmPromise(int promiseId) => _core.promises.confirm(promiseId);

  /// The home-screen widget's counts and next three, after a User action.
  Future<void> refreshWidget(WidgetRefresher widget) => _core.promises.refreshWidget(widget);

  /// The User opened the calendar composer for this Task's Event.
  void markTaskOnCalendar(int taskId) {
    memory.db.execute(
      "UPDATE task SET target = 'calendar', state = CASE WHEN state = 'done' THEN state ELSE 'confirmed' END WHERE id = ?",
      [taskId],
    );
  }

  /// Each Task's state before its Promise was marked done, so "Undo"
  /// restores it. Kept per store (the repo is rebuilt on every refresh, the
  /// store is not), so the sample and real Memory never share entries.
  static final _taskStateBeforeDoneByStore = Expando<Map<int, String>>();
  Map<int, String> get _taskStateBeforeDone => _taskStateBeforeDoneByStore[memory] ??= <int, String>{};

  /// open | done | cancelled. Cancelling goes through the core, which also
  /// removes the Promise's Task.
  ///
  /// Marking done also settles whether a dated Promise owed to the User came
  /// on time ([settleOutcome]). Returns true when it was overdue, so the
  /// screen can ask "Did it come on time?". Opening it again drops the
  /// outcome (a database trigger).
  bool setPromiseStatus(int promiseId, String status) {
    if (status == 'cancelled') {
      _taskStateBeforeDone.remove(promiseId);
      _core.promises.cancel(promiseId);
      return false;
    }
    var overdue = false;
    memory.transaction(() {
      final task = memory.db.select('SELECT state, target, external_ref FROM task WHERE promise_id = ?', [promiseId]);
      // Done is the User's own word on it, so it also counts as confirmed:
      // a later digest of the Call keeps the row and never brings it back
      // as open. Mark done shows only on firm Promises, so Undo leaving it
      // confirmed changes nothing the User sees.
      memory.db.execute(
        "UPDATE promise SET status = ?, user_confirmed = CASE WHEN ? = 'done' THEN 1 ELSE user_confirmed END WHERE id = ?",
        [status, status, promiseId],
      );
      if (status == 'done') {
        final now = appNow().millisecondsSinceEpoch;
        noteSettled(memory, promiseId, now);
        overdue = settleOutcome(memory, promiseId, now);
      }
      // The Caller brief lists open Promises: rebuild it either way.
      final owner = memory.db.select('SELECT person_id FROM promise WHERE id = ?', [promiseId]);
      if (owner.isNotEmpty) _core.refresher.refresh(owner.first['person_id'] as int);
      if (task.isEmpty) return;
      final state = task.first['state'] as String;
      if (status == 'done') {
        if (state != 'done') _taskStateBeforeDone[promiseId] = state;
        memory.db.execute("UPDATE task SET state = 'done' WHERE promise_id = ?", [promiseId]);
      } else if (status == 'open' && state == 'done') {
        // Undo: back to what it was; else confirmed if it reached the calendar.
        final restored =
            _taskStateBeforeDone.remove(promiseId) ??
            (task.first['external_ref'] != null || task.first['target'] == 'calendar' ? 'confirmed' : 'draft');
        memory.db.execute('UPDATE task SET state = ? WHERE promise_id = ?', [restored, promiseId]);
      }
    });
    return overdue;
  }

  /// The User's answer to "Did it come on time?": [late] days after the due
  /// day, 0 for on time.
  void recordPromiseOutcome(int promiseId, {required int late}) =>
      recordOutcome(memory, promiseId, late: late, nowMs: appNow().millisecondsSinceEpoch);

  /// What a one-tap Promise action ("Keep", "Not agreed", "Add to Tasks")
  /// is about to change, so its Undo puts back exactly that. Null when the
  /// Promise is gone.
  PromiseUndo? promiseUndo(int promiseId) {
    final p = memory.db.select('SELECT status, user_confirmed, needs_review FROM promise WHERE id = ?', [promiseId]);
    if (p.isEmpty) return null;
    final t = memory.db.select('SELECT state, target, external_ref FROM task WHERE promise_id = ?', [promiseId]);
    final o = memory.db.select(
      'SELECT days_late, source, decided_at FROM promise_outcome WHERE promise_id = ?',
      [promiseId],
    );
    return PromiseUndo._(
      promiseId,
      status: p.first['status'] as String,
      userConfirmed: p.first['user_confirmed'] as int,
      needsReview: p.first['needs_review'] as int,
      task: t.isEmpty
          ? null
          : (
              state: t.first['state'] as String,
              target: t.first['target'] as String,
              externalRef: t.first['external_ref'] as String?,
            ),
      outcome: o.isEmpty
          ? null
          : (
              daysLate: o.first['days_late'] as int,
              source: o.first['source'] as String,
              decidedAt: o.first['decided_at'] as int,
            ),
    );
  }

  /// Undo for [promiseUndo]: the Promise, its Task and its on-time outcome as
  /// they were, and the Caller brief rebuilt.
  void undoPromise(PromiseUndo u) {
    memory.transaction(() {
      final owner = memory.db.select('SELECT person_id, what, due_at FROM promise WHERE id = ?', [u.promiseId]);
      if (owner.isEmpty) return;
      memory.db.execute(
        'UPDATE promise SET status = ?, user_confirmed = ?, needs_review = ? WHERE id = ?',
        [u.status, u.userConfirmed, u.needsReview, u.promiseId],
      );
      final outcome = u.outcome;
      if (outcome != null && u.status == 'done') {
        memory.db.execute(
          'INSERT INTO promise_outcome(promise_id, days_late, source, decided_at) VALUES (?, ?, ?, ?) '
          'ON CONFLICT(promise_id) DO UPDATE SET days_late = excluded.days_late, source = excluded.source, '
          'decided_at = excluded.decided_at',
          [u.promiseId, outcome.daysLate, outcome.source, outcome.decidedAt],
        );
      } else if (u.status == 'done') {
        memory.db.execute('DELETE FROM promise_outcome WHERE promise_id = ?', [u.promiseId]);
      }
      _taskStateBeforeDone.remove(u.promiseId);
      final task = u.task;
      if (task == null) {
        memory.db.execute('DELETE FROM task WHERE promise_id = ?', [u.promiseId]);
      } else {
        memory.db.execute(
          '''INSERT INTO task(promise_id, title, due_at, state, target, external_ref) VALUES (?, ?, ?, ?, ?, ?)
             ON CONFLICT(promise_id) DO UPDATE SET state = excluded.state, target = excluded.target,
               external_ref = excluded.external_ref''',
          [u.promiseId, owner.first['what'], owner.first['due_at'], task.state, task.target, task.externalRef],
        );
      }
      _core.refresher.refresh(owner.first['person_id'] as int);
    });
  }

  /// "Swap speakers", the core's one update: relabels the turns (also the
  /// "unknown" ones of a low-confidence Call), flips who owes each Promise,
  /// clears the review flags, re-runs the Task rules and refreshes the brief.
  SwapSpeakersUndo? swapSpeakers(int callId) => _core.promises.swapSpeakers(callId);

  /// The Call as it was before [swapSpeakers].
  void undoSwapSpeakers(SwapSpeakersUndo undo) => _core.promises.undoSwapSpeakers(undo);

  /// New, Followed up or Not a lead. Not a lead takes it off the list.
  void setInquiryState(int callId, InquiryState state) => _core.inquiries.setState(callId, state);

  /// Whether a Proof clip had pinned it: an Undo passes that back as [byClip].
  bool setPinned(int callId, bool pinned, {bool byClip = false}) =>
      _core.calls.setPinned(callId, pinned, byClip: byClip);

  /// "This was a mistake" (feeds the next calibration).
  void setTrustMistake(int callId, bool mistake) =>
      memory.db.execute('UPDATE call SET trust_mistake = ? WHERE id = ?', [mistake ? 1 : 0, callId]);

  void saveRecap(int callId, String text) =>
      memory.db.execute('UPDATE call SET recap_draft = ? WHERE id = ?', [text, callId]);

  /// A User edit outranks anything inferred. The core's edits also rebuild
  /// the Caller brief (so the next ring shows the new name), search and the
  /// profile embedding. Pass only what the User changed: an untouched inferred
  /// role must stay inferred.
  /// The User saved this Unsaved person in Contacts: the contact's name
  /// replaces a guessed one (never a name the User typed).
  void linkSavedContact(int personId, SavedContactInfo contact) => _core.people.linkSavedContact(personId, contact);

  void editPerson(int personId, {String? name, String? role}) {
    memory.transaction(() {
      if (name != null) _core.people.editName(personId, name);
      if (role != null) _core.people.editRole(personId, role);
    });
  }

  /// Erases a Person through the core PersonLifecycle: jobs cancelled,
  /// audio and Proof-clip files deleted (failures go to a cleanup job),
  /// cascade delete, deletion cutoff per number, vectors evicted, widget
  /// refreshed. [DeletionResult.mentionDialerCopies] says the dialer keeps
  /// its own copies.
  Future<DeletionResult> deletePerson(int personId) async => (await _lifecycleOrDefault()).deletePerson(personId);

  /// "Mark as Private" later: erases the Person as [deletePerson] does, then
  /// keeps only the HMAC of each of their numbers and their Saved-contact key.
  Future<DeletionResult> markPrivate(int personId) async => (await _lifecycleOrDefault()).markPrivate(personId);

  Future<PersonLifecycle> _lifecycleOrDefault() async {
    final make = _lifecycle;
    if (make != null) return make();
    // The labelled sample and tests: a throwaway Private-gate key and a blob
    // scan (no vectors are cached, so eviction is a no-op).
    final rnd = Random.secure();
    final key = Uint8List.fromList(List<int>.generate(32, (_) => rnd.nextInt(256)));
    return PersonLifecycle(
      store: MemoryStore(memory, gate: PrivateGate.withKey(memory, key)),
      files: AudioVault.device,
      vectors: BlobScanIndex(memory, reason: 'sample store'),
    );
  }

  /// People in Memory who become Private with these Saved contacts
  /// ([privatePersonCandidates]): linked by lookup key, or Unsaved with
  /// every number among [numbers]. A Saved contact who only shares a number
  /// is not offered. Used before they become Private, so what Memory
  /// already has about them can be erased.
  List<int> personIdsForContacts({Iterable<String> lookupKeys = const [], Iterable<String> numbers = const []}) =>
      privatePersonCandidates(memory, lookupKeys: lookupKeys, numbers: numbers);

  void addPrivateLookupKeys(Iterable<String> keys) {
    for (final k in keys) {
      memory.db.execute('INSERT OR IGNORE INTO private_contact(lookup_key) VALUES (?)', [k]);
    }
  }

  /// A new Note through the core: it is split into sections, indexed for
  /// search and queued for embedding, so Ask and Pitch mode can find it.
  int addNote({required String body, String? title, int? personId, int? callId, String kind = 'general'}) =>
      _core.notes.create(kind: kind, body: body, title: title, personId: personId, callId: callId);

  /// The User's edit of a Note: its sections, search entries and embedding
  /// are rebuilt from the new text.
  void updateNote(int noteId, {required String body, String? title}) =>
      _core.notes.update(noteId, body: body, title: title);

  /// Deletes a Note. Its sections go with it, and their search entries and
  /// vectors with them (schema triggers).
  void deleteNote(int noteId) => _core.notes.delete(noteId);

  /// Records a Proof clip for one turn through the core: the quote is the
  /// turn's original words, the Passage and its English rewrite are linked,
  /// and the clip and its Call are pinned. Cutting the audio file is done by
  /// the platform layer (file_path null until then).
  int makeProofClip(int callId, TurnRow turn) =>
      _core.proofClips.create(callId: callId, tStartMs: turn.tStartMs, tEndMs: turn.tEndMs).id;

  /// Proof clips whose audio is being cut by this process right now. A clip
  /// with no file that is not in here was left by a cut that failed or by a
  /// process that was killed mid-cut: it shows as failed, with Retry and
  /// Delete, and never as "Cutting" forever. Kept per store, and empty on
  /// every app start, so nothing from a dead process counts as still cutting.
  static final _cuttingByStore = Expando<Set<int>>();
  Set<int> get _cutting => _cuttingByStore[memory] ??= <int>{};

  bool isCuttingProofClip(int id) => _cutting.contains(id);
  void startCuttingProofClip(int id) => _cutting.add(id);
  void endCuttingProofClip(int id) => _cutting.remove(id);

  /// Deletes a Proof clip row. If it was the last pinned clip of a Call that a
  /// clip pinned, the Call is unpinned again (as when it is unpinned). Returns
  /// the clip's file path, for the caller to delete, or null.
  String? deleteProofClip(int id) => memory.transaction(() {
    final rows = memory.db.select('SELECT file_path FROM proof_clip WHERE id = ?', [id]);
    if (rows.isEmpty) return null;
    _core.proofClips.setPinned(id, false);
    memory.db.execute('DELETE FROM proof_clip WHERE id = ?', [id]);
    _cutting.remove(id);
    return rows.first['file_path'] as String?;
  });

  /// Story 80: an unpinned clip goes with its Call's audio after 30 days.
  /// Unpinning the last pinned clip also unpins a Call that a clip pinned.
  void setProofClipPinned(int id, bool pinned) => _core.proofClips.setPinned(id, pinned);

  /// The User shared Proof clip [id].
  void markProofClipShared(int id) => _core.proofClips.markShared(id);

  /// Where the cut audio of Proof clip [id] is stored.
  bool setProofClipFile(int id, String path, {String? source, int? callId}) {
    // A Person may have been erased while the platform was cutting audio.
    memory.db.execute(
      'UPDATE proof_clip SET file_path = ? WHERE id = ? AND file_path IS NULL '
      'AND (? IS NULL OR call_id IN (SELECT id FROM call WHERE id = ? AND audio_path = ?))',
      [path, id, source, callId, source],
    );
    return memory.db.updatedRows == 1;
  }

  /// Debug: VoiceGuard threshold overrides for one model id.
  static const policyOverrideKey = 'policy_override';

  Map<String, Object?> policyOverrides() => memory.getMetaJson(policyOverrideKey) ?? const {};

  void setPolicyOverride(String modelId, {required double tLo, required double tHi}) {
    final all = Map<String, Object?>.of(policyOverrides());
    all[modelId] = {'t_lo': tLo, 't_hi': tHi};
    memory.setMetaJson(policyOverrideKey, all);
  }

  void clearPolicyOverride(String modelId) {
    final all = Map<String, Object?>.of(policyOverrides())..remove(modelId);
    memory.setMetaJson(policyOverrideKey, all);
  }

  static Map<String, Object?> _jsonMap(Object? v) {
    if (v is! String || v.isEmpty) return const {};
    try {
      final d = jsonDecode(v);
      return d is Map ? d.cast<String, Object?>() : const {};
    } on FormatException {
      return const {};
    }
  }
}

/// A Promise and its Task before a one-tap action, for its Undo
/// ([MemoryRepo.promiseUndo]).
class PromiseUndo {
  const PromiseUndo._(
    this.promiseId, {
    required this.status,
    required this.userConfirmed,
    required this.needsReview,
    required this.task,
    this.outcome,
  });
  final int promiseId;
  final String status;
  final int userConfirmed;
  final int needsReview;
  final ({String state, String target, String? externalRef})? task;
  final ({int daysLate, String source, int decidedAt})? outcome;
}
