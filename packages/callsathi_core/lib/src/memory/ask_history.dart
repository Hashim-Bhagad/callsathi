/// Ask history (schema v5, table `ask_turn`): every Ask question and what it
/// showed, kept in the encrypted Memory file so the User can look back and so
/// follow-ups survive an app restart.
///
/// Privacy rules, the same as the in-memory `AskConversation`:
/// - Deleting a Person or marking them Private deletes every stored turn
///   that cites their Passages or Notes, shows them as a card, or was scoped
///   to them ([AskHistory.forgetPerson], called by `PersonLifecycle` in the
///   erase transaction).
/// - Removing the Sample Memory removes turns that cited Sample rows
///   ([AskHistory.forgetSample]).
/// - Evidence is stored as ids plus a fingerprint. On display
///   ([AskHistory.resolve]) every cited row is loaded again; a missing row,
///   or an id that now names different words (reused after a delete or a
///   reprocess), is dropped, with the claim it backed.
/// - Question and answer text are never logged.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../retrieval/models.dart' show personDisplayName;
import 'database.dart';
import 'tx.dart';

/// What one stored turn showed.
enum AskTurnStatus {
  /// A cited answer.
  answered('answered'),

  /// "I couldn't find that in your calls" plus the closest calls.
  noAnswer('no_answer'),

  /// The agent was slow, offline or failed: source cards ([AskTurnAnswer.errorCode] says why).
  sources('sources'),

  /// The fast path: Person cards and moments.
  people('people'),

  /// Nothing could be shown ([AskTurnAnswer.errorCode] says why).
  error('error');

  const AskTurnStatus(this.db);
  final String db;

  static AskTurnStatus of(String db) => values.firstWhere((s) => s.db == db);
}

/// Short codes stored instead of raw error text.
abstract final class AskErrorCode {
  static const timeout = 'timeout';
  static const offline = 'offline';
  static const aiFailed = 'ai_failed';
  static const memory = 'memory';
}

/// One visible agent step, as stored.
class AskStepRecord {
  const AskStepRecord({required this.kind, required this.label, required this.elapsedMs});
  final String kind;
  final String label;
  final int elapsedMs;

  Map<String, Object?> toJson() => {'k': kind, 'l': label, 'ms': elapsedMs};
  static AskStepRecord fromJson(Map<String, dynamic> j) =>
      AskStepRecord(kind: j['k'] as String? ?? 'answer', label: j['l'] as String? ?? '', elapsedMs: (j['ms'] as num?)?.toInt() ?? 0);
}

/// What a turn answered, as stored: text with citation markers and the ids
/// and fingerprints of its evidence.
class AskTurnAnswer {
  const AskTurnAnswer({
    required this.status,
    this.errorCode,
    this.offline = false,
    this.canRetry = false,
    this.answerText,
    this.passageIds = const [],
    this.noteSectionIds = const [],
    this.peopleIds = const [],
    this.fingerprints = const {},
    this.citeMs = const {},
    this.unverified = const [],
    this.steps = const [],
  });

  const AskTurnAnswer.error(String code, {this.steps = const []})
      : status = AskTurnStatus.error,
        errorCode = code,
        offline = false,
        canRetry = true,
        answerText = null,
        passageIds = const [],
        noteSectionIds = const [],
        peopleIds = const [],
        fingerprints = const {},
        citeMs = const {},
        unverified = const [];

  final AskTurnStatus status;
  final String? errorCode;
  final bool offline;
  final bool canRetry;

  /// Answered: the guarded answer with `[[p:ID]]` / `[[n:ID]]` markers and
  /// unverified numbers followed by "(unverified)", exactly as the model saw
  /// it. Otherwise the line the screen showed.
  final String? answerText;

  /// Answered: the cited Passages. Otherwise the source cards shown.
  final List<int> passageIds;
  final List<int> noteSectionIds;
  final List<int> peopleIds;

  /// `p:ID` / `n:ID` -> [AskHistory.fingerprint] of what the id named.
  final Map<String, String> fingerprints;

  /// `p:ID` -> the moment the chip opens the call at.
  final Map<String, int> citeMs;
  final List<String> unverified;
  final List<AskStepRecord> steps;

  AskTurnAnswer withSteps(List<AskStepRecord> steps) => AskTurnAnswer(
        status: status,
        errorCode: errorCode,
        offline: offline,
        canRetry: canRetry,
        answerText: answerText,
        passageIds: passageIds,
        noteSectionIds: noteSectionIds,
        peopleIds: peopleIds,
        fingerprints: fingerprints,
        citeMs: citeMs,
        unverified: unverified,
        steps: steps,
      );
}

class AskTurnRecord {
  const AskTurnRecord({
    this.id,
    required this.conversationId,
    required this.question,
    required this.createdAt,
    required this.answer,
    this.byVoice = false,
    this.personId,
    this.isSample = false,
  });

  final int? id;
  final String conversationId;
  final String question;

  /// Asked hands-free (the words only; audio is never stored).
  final bool byVoice;

  /// The Person the question was scoped to.
  final int? personId;
  final int createdAt;
  final AskTurnAnswer answer;

  /// It was asked of the Sample, or cites Sample rows.
  final bool isSample;
}

/// One row of the History list.
class AskConversationSummary {
  const AskConversationSummary({
    required this.id,
    required this.firstQuestion,
    required this.startedAt,
    required this.lastAt,
    required this.count,
  });
  final String id;
  final String firstQuestion;
  final int startedAt;
  final int lastAt;
  final int count;
}

/// A cited Passage that is still in Memory and still says the same words.
class LiveAskPassage {
  const LiveAskPassage({
    required this.passageId,
    required this.callId,
    required this.personId,
    required this.personName,
    required this.callStartedAt,
    required this.tStartMs,
    required this.textOriginal,
    required this.isSample,
  });
  final int passageId;
  final int callId;
  final int personId;
  final String personName;
  final int callStartedAt;

  /// Where the chip opens the call.
  final int tStartMs;

  /// From `text_original` only, read now.
  final String textOriginal;
  final bool isSample;
}

/// A stored turn checked against Memory as it is now.
class ResolvedAskTurn {
  const ResolvedAskTurn({
    required this.record,
    required this.text,
    required this.passages,
    required this.notes,
    required this.people,
    required this.unverified,
    required this.dropped,
  });

  /// Shown for an answer whose every source has left Memory.
  static const goneText = 'The calls behind this answer are no longer in Memory.';

  final AskTurnRecord record;

  /// Plain text: markers removed, claims whose sources are gone removed.
  final String text;

  /// Live Passages, in the stored order.
  final List<LiveAskPassage> passages;

  /// Live Note sections: id -> chip label, in the stored order.
  final List<({int id, String label})> notes;

  /// Live People shown as cards.
  final List<int> people;
  final List<String> unverified;

  /// Evidence that is gone or now names something else.
  final int dropped;

  bool get isSample => record.isSample || passages.any((p) => p.isSample);
}

/// The chip label of each Note section ("Title · Heading", or "Note"), for
/// the ids that exist.
Map<int, String> noteLabels(MemoryDatabase db, List<int> ids) {
  if (ids.isEmpty) return const {};
  final rows = db.db.select(
    'SELECT ns.id, ns.heading, n.title FROM note_section ns JOIN note n ON n.id = ns.note_id '
    'WHERE ns.id IN (${List.filled(ids.length, '?').join(',')})',
    ids,
  );
  return {
    for (final r in rows)
      r['id'] as int: switch ([r['title'], r['heading']].whereType<String>().where((s) => s.isNotEmpty).join(' · ')) {
        '' => 'Note',
        final label => label,
      },
  };
}

final _marker = RegExp(r'\[\[\s*([pn])\s*:\s*(\d+)\s*\]\]');

class AskHistory {
  AskHistory(this.m, {this.maxTurns = 500});

  final MemoryDatabase m;

  /// Only the newest this many turns are kept.
  final int maxTurns;

  static final _rnd = Random();

  /// A new conversation id: time plus a random tail, so two engines never clash.
  static String newConversationId(int nowMs) =>
      '${nowMs.toRadixString(36)}-${_rnd.nextInt(1 << 32).toRadixString(36).padLeft(7, '0')}';

  /// What an id named, without keeping its words: a SHA-256 prefix of the
  /// Passage's `text_original` or the Note section's label.
  static String fingerprint(String text) => sha256.convert(utf8.encode(text)).toString().substring(0, 32);

  /// Stores a finished turn and keeps the newest [maxTurns]. Returns its id.
  int add(AskTurnRecord r) => inTx(m, () {
        final a = r.answer;
        m.db.execute(
          'INSERT INTO ask_turn(conversation_id, question, by_voice, person_id, created_at, status, error_code, offline, '
          'can_retry, answer_text, passage_ids_json, note_ids_json, people_ids_json, fingerprints_json, cite_ms_json, '
          'unverified_json, steps_json, is_sample) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            r.conversationId,
            r.question,
            r.byVoice ? 1 : 0,
            r.personId,
            r.createdAt,
            ..._answerValues(a),
            r.isSample ? 1 : 0,
          ],
        );
        final id = m.db.lastInsertRowId;
        _cap();
        return id;
      });

  /// Replaces a stored turn's answer (Retry). Returns false when it is gone.
  bool updateAnswer(int id, AskTurnAnswer a, {bool? isSample}) => inTx(m, () {
        m.db.execute(
          'UPDATE ask_turn SET status = ?, error_code = ?, offline = ?, can_retry = ?, answer_text = ?, '
          'passage_ids_json = ?, note_ids_json = ?, people_ids_json = ?, fingerprints_json = ?, cite_ms_json = ?, '
          'unverified_json = ?, steps_json = ?, is_sample = COALESCE(?, is_sample) WHERE id = ?',
          [..._answerValues(a), isSample == null ? null : (isSample ? 1 : 0), id],
        );
        return m.db.updatedRows > 0;
      });

  static List<Object?> _answerValues(AskTurnAnswer a) => [
        a.status.db,
        a.errorCode,
        a.offline ? 1 : 0,
        a.canRetry ? 1 : 0,
        a.answerText,
        jsonEncode(a.passageIds),
        jsonEncode(a.noteSectionIds),
        jsonEncode(a.peopleIds),
        jsonEncode(a.fingerprints),
        jsonEncode(a.citeMs),
        jsonEncode(a.unverified),
        jsonEncode([for (final s in a.steps) s.toJson()]),
      ];

  void _cap() => m.db.execute(
        'DELETE FROM ask_turn WHERE id IN (SELECT id FROM ask_turn ORDER BY created_at DESC, id DESC LIMIT -1 OFFSET ?)',
        [maxTurns],
      );

  int count() => m.db.select('SELECT count(*) AS n FROM ask_turn').first['n'] as int;

  /// Conversations, newest first.
  List<AskConversationSummary> conversations({int limit = 200}) => [
        for (final r in m.db.select(
          'SELECT conversation_id, count(*) AS n, min(created_at) AS started, max(created_at) AS last_at, '
          '(SELECT question FROM ask_turn f WHERE f.conversation_id = a.conversation_id ORDER BY created_at, id LIMIT 1) AS first '
          'FROM ask_turn a GROUP BY conversation_id ORDER BY started DESC, last_at DESC LIMIT ?',
          [limit],
        ))
          AskConversationSummary(
            id: r['conversation_id'] as String,
            firstQuestion: r['first'] as String,
            startedAt: r['started'] as int,
            lastAt: r['last_at'] as int,
            count: r['n'] as int,
          ),
      ];

  /// One conversation's turns, oldest first.
  List<AskTurnRecord> conversation(String id) => [
        for (final r in m.db.select('SELECT * FROM ask_turn WHERE conversation_id = ? ORDER BY created_at, id', [id]))
          _record(r),
      ];

  /// The ids of [ids] still stored.
  Set<int> existing(Iterable<int> ids) {
    final list = ids.toSet().toList();
    if (list.isEmpty) return const {};
    return {
      for (final r in m.db.select('SELECT id FROM ask_turn WHERE id IN (SELECT value FROM json_each(?))', [jsonEncode(list)]))
        r['id'] as int,
    };
  }

  /// The latest conversation's turns, when its last turn is no older than
  /// [idleReset] (the same rule `AskConversation` uses), else null.
  List<AskTurnRecord>? resumable({required int nowMs, Duration idleReset = const Duration(minutes: 10)}) {
    final last = m.db.select('SELECT conversation_id, created_at FROM ask_turn ORDER BY created_at DESC, id DESC LIMIT 1');
    if (last.isEmpty) return null;
    final at = last.first['created_at'] as int;
    if (nowMs - at > idleReset.inMilliseconds || at > nowMs + idleReset.inMilliseconds) return null;
    return conversation(last.first['conversation_id'] as String);
  }

  int deleteConversation(String id) => inTx(m, () {
        m.db.execute('DELETE FROM ask_turn WHERE conversation_id = ?', [id]);
        return m.db.updatedRows;
      });

  int clear() => inTx(m, () {
        m.db.execute('DELETE FROM ask_turn');
        return m.db.updatedRows;
      });

  /// Deletes every turn that cites [personId]'s Passages or Notes, shows
  /// them as a card, or was scoped to them. Call before their rows are
  /// deleted (the same transaction), so the evidence can still be traced.
  int forgetPerson(int personId) => inTx(m, () {
        m.db.execute(
          'DELETE FROM ask_turn WHERE person_id = ?1 '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.people_ids_json) j WHERE j.value = ?1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.passage_ids_json) j JOIN passage p ON p.id = j.value '
          '  JOIN call c ON c.id = p.call_id WHERE c.person_id = ?1 OR p.person_id = ?1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.note_ids_json) j JOIN note_section ns ON ns.id = j.value '
          '  JOIN note n ON n.id = ns.note_id LEFT JOIN call c ON c.id = n.call_id WHERE n.person_id = ?1 OR c.person_id = ?1)',
          [personId],
        );
        return m.db.updatedRows;
      });

  /// Deletes every turn asked of the Sample or citing Sample rows. Call
  /// before the Sample rows are deleted.
  int forgetSample() => inTx(m, () {
        m.db.execute(
          'DELETE FROM ask_turn WHERE is_sample = 1 '
          'OR person_id IN (SELECT id FROM person WHERE is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.people_ids_json) j JOIN person pe ON pe.id = j.value WHERE pe.is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.passage_ids_json) j JOIN passage p ON p.id = j.value '
          '  JOIN call c ON c.id = p.call_id WHERE c.is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.note_ids_json) j JOIN note_section ns ON ns.id = j.value '
          '  JOIN note n ON n.id = ns.note_id LEFT JOIN person pe ON pe.id = n.person_id LEFT JOIN call c ON c.id = n.call_id '
          '  WHERE pe.is_sample = 1 OR c.is_sample = 1)',
        );
        return m.db.updatedRows;
      });

  /// Current fingerprints (`p:ID` / `n:ID`) of the ids that still exist.
  Map<String, String> liveFingerprints({Iterable<int> passages = const [], Iterable<int> notes = const []}) {
    final raw = liveText(passages: passages, notes: notes);
    return {for (final e in raw.entries) e.key: fingerprint(e.value)};
  }

  /// What each id names now (`p:ID` -> `text_original`, `n:ID` -> label).
  Map<String, String> liveText({Iterable<int> passages = const [], Iterable<int> notes = const []}) {
    final p = passages.toSet().toList();
    return {
      if (p.isNotEmpty)
        for (final r in m.db.select(
            'SELECT id, text_original FROM passage WHERE id IN (SELECT value FROM json_each(?))', [jsonEncode(p)]))
          'p:${r['id']}': r['text_original'] as String,
      for (final e in noteLabels(m, notes.toSet().toList()).entries) 'n:${e.key}': e.value,
    };
  }

  /// Keys of [r] whose evidence is still in Memory with the same fingerprint.
  Set<String> liveKeys(AskTurnRecord r) {
    final a = r.answer;
    final now = liveFingerprints(passages: a.passageIds, notes: a.noteSectionIds);
    return {
      for (final key in [for (final id in a.passageIds) 'p:$id', for (final id in a.noteSectionIds) 'n:$id'])
        if (now[key] != null && (a.fingerprints[key] == null || a.fingerprints[key] == now[key])) key,
    };
  }

  /// [r] as Memory is now: evidence that is gone or changed is dropped, and
  /// so is the claim it backed. An answer left with no source says
  /// [ResolvedAskTurn.goneText].
  ResolvedAskTurn resolve(AskTurnRecord r) {
    final a = r.answer;
    final live = liveKeys(r);
    final total = a.passageIds.length + a.noteSectionIds.length;
    final passages = _livePassages([for (final id in a.passageIds) if (live.contains('p:$id')) id], a.citeMs);
    final labels = noteLabels(m, [for (final id in a.noteSectionIds) if (live.contains('n:$id')) id]);
    final notes = [
      for (final id in a.noteSectionIds)
        if (labels[id] != null) (id: id, label: labels[id]!),
    ];
    final people = _livePeople(a.peopleIds);
    var text = a.answerText ?? '';
    if (a.status == AskTurnStatus.answered) {
      text = live.isEmpty ? ResolvedAskTurn.goneText : _keepLiveClaims(text, live);
    }
    return ResolvedAskTurn(
      record: r,
      text: text,
      passages: passages,
      notes: notes,
      people: people,
      unverified: [for (final u in a.unverified) if (text.contains(u)) u],
      dropped: total - live.length + (a.peopleIds.length - people.length),
    );
  }

  /// Removes markers and every text run whose own citations are all gone. A
  /// run with no citation right after it stays (it leans on the answer's
  /// other sources, as the live guard checks it).
  static String _keepLiveClaims(String marked, Set<String> live) {
    final out = StringBuffer();
    var last = 0;
    String? run;
    var runRefs = <String>[];
    var droppedLast = false;
    // A dropped claim takes the punctuation that closed it ("... [[p:1]]. Next").
    String tidy(String text) => droppedLast ? text.replaceFirst(RegExp(r'^\s*[.,;:!?]+'), '') : text;
    void flush() {
      if (run == null) return;
      final keep = runRefs.isEmpty || runRefs.any(live.contains);
      if (keep) out.write(tidy(run!));
      droppedLast = !keep;
      run = null;
      runRefs = [];
    }

    for (final mt in _marker.allMatches(marked)) {
      final between = marked.substring(last, mt.start);
      if (between.trim().isNotEmpty || run == null) {
        flush();
        run = between;
      } else {
        // Two markers in a row back the same run.
        run = run! + between;
      }
      runRefs.add('${mt.group(1)}:${mt.group(2)}');
      last = mt.end;
    }
    flush();
    out.write(tidy(marked.substring(last)));
    return out
        .toString()
        .replaceAllMapped(RegExp(r'[ \t]+([.,;:!?])'), (mt) => mt[1]!)
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
        .trim();
  }

  List<LiveAskPassage> _livePassages(List<int> ids, Map<String, int> citeMs) {
    if (ids.isEmpty) return const [];
    final rows = {
      for (final r in m.db.select(
        'SELECT p.id, p.call_id, p.t_start_ms, p.t_end_ms, p.text_original, c.person_id, c.started_at, c.is_sample, '
        'pe.display_name, pe.role FROM passage p JOIN call c ON c.id = p.call_id JOIN person pe ON pe.id = c.person_id '
        'WHERE p.id IN (SELECT value FROM json_each(?))',
        [jsonEncode(ids)],
      ))
        r['id'] as int: r,
    };
    return [
      for (final id in ids)
        if (rows[id] case final r?)
          LiveAskPassage(
            passageId: id,
            callId: r['call_id'] as int,
            personId: r['person_id'] as int,
            personName: personDisplayName(r['display_name'] as String?, r['role'] as String?),
            callStartedAt: r['started_at'] as int,
            tStartMs: _within(citeMs['p:$id'], r['t_start_ms'] as int, r['t_end_ms'] as int),
            textOriginal: r['text_original'] as String,
            isSample: (r['is_sample'] as int) == 1,
          ),
    ];
  }

  /// The stored chip moment when it is inside the Passage, else its start.
  static int _within(int? ms, int start, int end) => ms != null && ms >= start && ms <= end ? ms : start;

  List<int> _livePeople(List<int> ids) {
    if (ids.isEmpty) return const [];
    final live = {
      for (final r in m.db.select('SELECT id FROM person WHERE id IN (SELECT value FROM json_each(?))', [jsonEncode(ids)]))
        r['id'] as int,
    };
    return [for (final id in ids) if (live.contains(id)) id];
  }

  static AskTurnRecord _record(Map<String, Object?> r) {
    List<int> ints(String col) => [for (final v in jsonDecode(r[col] as String) as List) (v as num).toInt()];
    return AskTurnRecord(
      id: r['id'] as int,
      conversationId: r['conversation_id'] as String,
      question: r['question'] as String,
      byVoice: (r['by_voice'] as int) == 1,
      personId: r['person_id'] as int?,
      createdAt: r['created_at'] as int,
      isSample: (r['is_sample'] as int) == 1,
      answer: AskTurnAnswer(
        status: AskTurnStatus.of(r['status'] as String),
        errorCode: r['error_code'] as String?,
        offline: (r['offline'] as int) == 1,
        canRetry: (r['can_retry'] as int) == 1,
        answerText: r['answer_text'] as String?,
        passageIds: ints('passage_ids_json'),
        noteSectionIds: ints('note_ids_json'),
        peopleIds: ints('people_ids_json'),
        fingerprints: (jsonDecode(r['fingerprints_json'] as String) as Map).cast<String, String>(),
        citeMs: {
          for (final e in (jsonDecode(r['cite_ms_json'] as String) as Map).entries) e.key as String: (e.value as num).toInt(),
        },
        unverified: (jsonDecode(r['unverified_json'] as String) as List).cast<String>(),
        steps: [
          for (final s in jsonDecode(r['steps_json'] as String) as List) AskStepRecord.fromJson((s as Map).cast<String, dynamic>()),
        ],
      ),
    );
  }
}
