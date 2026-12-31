/// Ask history (schema v5, table `ask_turn`): every Ask question and what it
/// showed, kept in the encrypted Memory file so the User can look back and so
/// follow-ups survive an app restart.
///
/// Privacy rules, the same as the in-memory `AskConversation`:
/// - Deleting a Person or marking them Private deletes every stored turn
///   that cites their Passages or Notes, shows them as a card, was scoped to
///   them, or was built from their calls ([AskTurnAnswer.evidencePeople],
///   kept even after the cited rows are gone) ([AskHistory.forgetPerson],
///   called by `PersonLifecycle` in the erase transaction). A damaged row is
///   deleted too: it can never block the erase.
/// - A turn is saved only while its scope Person and every Person its
///   evidence came from still exist ([AskHistory.check], inside the save
///   transaction), so an answer that arrives after an erase is never kept.
/// - Removing the Sample Memory removes turns that cited Sample rows
///   ([AskHistory.forgetSample]).
/// - Every such erase adds one to [AskHistory.eraseEpoch]. A question that
///   started before the latest erase is never shown or saved, even when its
///   evidence looks live (an id SQLite reused for a new row), and a turn
///   whose cited rows are gone or changed is never saved.
/// - Evidence is stored as ids plus a fingerprint. On display
///   ([AskHistory.resolve]) every cited row is loaded again; a missing row,
///   an id that now names different words (reused after a delete or a
///   reprocess), or an id with no stored fingerprint, is dropped. When any
///   source is dropped, only the sentences whose every citation still
///   matches are shown.
/// - Question and answer text are never logged.
library;

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';

import '../retrieval/models.dart' show personNameColumns, personShownName;
import '../chat/chat_search.dart';
import '../chat/chat_store.dart' show ChatApp;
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
    this.evidencePeople = const [],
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
        evidencePeople = const [],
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

  /// Every Person whose Passages or Notes the result was built from (cited
  /// or only retrieved), captured with the evidence when it arrived.
  final List<int> evidencePeople;

  /// `p:ID` / `n:ID` / `m:ID` / `f:ID` -> [AskHistory.fingerprint] of what the
  /// id named: a Passage's `text_original`, a Note section's [noteEvidence], a
  /// chat message's `ChatMessageHit.evidence`. Chat messages are listed only
  /// here ([chatKeys]).
  final Map<String, String> fingerprints;

  /// `p:ID` -> the moment the chip opens the call at.
  final Map<String, int> citeMs;
  final List<String> unverified;
  final List<AskStepRecord> steps;

  /// The chat messages it cites.
  Iterable<String> get chatKeys => fingerprints.keys.where(isChatKey);

  AskTurnAnswer withSteps(List<AskStepRecord> steps) => AskTurnAnswer(
        status: status,
        errorCode: errorCode,
        offline: offline,
        canRetry: canRetry,
        answerText: answerText,
        passageIds: passageIds,
        noteSectionIds: noteSectionIds,
        peopleIds: peopleIds,
        evidencePeople: evidencePeople,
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
    this.messages = const [],
    required this.people,
    required this.unverified,
    required this.dropped,
  });

  /// Shown for an answer whose every source has left Memory.
  static const goneText = 'The calls behind this answer are no longer in Memory.';

  /// Shown when every source behind an answer was a chat message and has left Memory.
  static const goneMessagesText = 'The messages behind this answer are no longer in Memory.';

  final AskTurnRecord record;

  /// Plain text: markers removed, claims whose sources are gone removed.
  final String text;

  /// Live Passages, in the stored order.
  final List<LiveAskPassage> passages;

  /// Live Note sections: id -> chip label, in the stored order.
  final List<({int id, String label})> notes;

  /// Live chat messages.
  final List<ChatMessageHit> messages;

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
  return {for (final r in rows) r['id'] as int: _noteLabel(r['title'], r['heading'])};
}

/// What each Note section id names now, for fingerprints: its Note, title,
/// heading and body, so an edit that keeps the title and heading (and an id
/// SQLite reused) is noticed. Also the Person the Note belongs to
/// ([personId]: the Note's own Person, else its call's), and every Person it
/// is tied to ([people]: both, the same set `AskHistory.forgetPerson` uses),
/// its chip [label] (as [noteLabels] gives it), and its plain [content]
/// for comparing claims without including row ids, all from one read.
Map<int, ({String text, String content, int? personId, Set<int> people, String label})> noteEvidence(
  MemoryDatabase db,
  List<int> ids,
) {
  if (ids.isEmpty) return const {};
  final rows = db.db.select(
    'SELECT ns.id, ns.note_id, ns.heading, ns.body, n.title, n.person_id AS note_person, c.person_id AS call_person '
    'FROM note_section ns JOIN note n ON n.id = ns.note_id LEFT JOIN call c ON c.id = n.call_id '
    'WHERE ns.id IN (SELECT value FROM json_each(?))',
    [jsonEncode(ids.toSet().toList())],
  );
  return {
    for (final r in rows)
      r['id'] as int: (
        text: jsonEncode([r['note_id'], r['id'], r['title'], r['heading'], r['body']]),
        content: [r['title'], r['heading'], r['body']].whereType<String>().join('\n'),
        personId: (r['note_person'] ?? r['call_person']) as int?,
        people: {?r['note_person'] as int?, ?r['call_person'] as int?},
        label: _noteLabel(r['title'], r['heading']),
      ),
  };
}

String _noteLabel(Object? title, Object? heading) =>
    switch ([title, heading].whereType<String>().where((s) => s.isNotEmpty).join(' · ')) {
      '' => 'Note',
      final label => label,
    };

/// Every Person the [passages] and Note sections [notes] belong to now (a
/// Passage's call Person and its own Person; a Note's Person and its call's
/// Person), the same rule `AskHistory.forgetPerson` uses to find a turn.
Set<int> evidenceOwners(MemoryDatabase db, Iterable<int> passages, Iterable<int> notes) {
  final p = passages.toSet().toList();
  return {
    if (p.isNotEmpty)
      for (final r in db.db.select(
          'SELECT c.person_id AS cp, p.person_id AS pp FROM passage p JOIN call c ON c.id = p.call_id '
          'WHERE p.id IN (SELECT value FROM json_each(?))',
          [jsonEncode(p)])) ...[?r['cp'] as int?, ?r['pp'] as int?],
    for (final e in noteEvidence(db, notes.toList()).values) ...e.people,
  };
}

/// How a stored turn's evidence stands against Memory now.
enum AskEvidence {
  /// Every cited row is there and says the same words.
  live,

  /// A cited row is gone, or its id now names different words. Shown
  /// conservatively ([AskHistory.resolve]); never follow-up context.
  stale,

  /// Its scope Person, a Person shown as a card, or a Person its evidence
  /// came from no longer exists (deleted or marked Private): never kept.
  erased,
}

final _marker = RegExp(r'\[\[\s*([pnmf])\s*:\s*(\d+)\s*\]\]');
final _key = RegExp(r'^[pnmf]:\d+$');

/// The `p:ID` / `n:ID` / `m:ID` / `f:ID` keys [s] cites, in order. An id too
/// big to be a row id reads as -1, which names no row.
List<String> citedKeys(String s) => [for (final mt in _marker.allMatches(s)) '${mt[1]}:${int.tryParse(mt[2]!) ?? -1}'];

/// Markers (and the spaces before them) that follow a sentence's end.
final _trailingMarkers = RegExp(r'(?:[ \t]*\[\[\s*[pnmf]\s*:\s*\d+\s*\]\])+');

/// Sentence ends: `.`, `!`, `?`, and the Devanagari danda and double danda.
const _enders = '.!?\u0964\u0965';

/// Closing quotes, brackets and Markdown emphasis that stay with the
/// sentence they end ("Friday.\"", "**Friday.**").
const _closers = '"\')]}*_\u201D\u2019\u00BB';

/// Words that end with a period without ending the sentence ("Rs. 500",
/// "Mr. Mehta", "approx. 20"). Single letters ("a.m.", "R. K. Sharma") are
/// handled on their own.
const _abbreviations = {
  'rs', 'mr', 'mrs', 'ms', 'dr', 'st', 'sr', 'jr', 'no', 'nos', 'vs', 'etc', 'prof', 'approx', 'dept', //
  'govt', 'ltd', 'pvt', 'co', 'inc', 'sh', 'smt', 'shri', 'am', 'pm', 'qty', 'pcs', 'kg', 'ft', 'sq', //
  'jan', 'feb', 'mar', 'apr', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec',
};

final _latin = RegExp(r'[A-Za-z]');
final _lower = RegExp(r'^[a-z]$');
final _digit = RegExp(r'^[0-9]$');

/// [marked] split into sentences, for dropping a claim whose source is gone.
/// Markers right after a sentence's end ("Friday. [[p:1]]", "Friday.[[p:1]]")
/// belong to it, and so do closing quotes, brackets and Markdown emphasis
/// ("Friday.\"", "**Friday.**").
///
/// A period does not end a sentence after an abbreviation ("Rs.", "Mr.",
/// "p.m.", "Dec.") or a single letter, or before a lowercase letter, or
/// inside a number ("12.5"). A period with a citation marker next to it
/// ("3 p.m. [[p:1]] Price", "(Friday [[p:1]]). 20 boxes") does end one,
/// unless the next word starts in lowercase, or an abbreviation is followed
/// by a digit ("Rs. [[p:1]] 500"). An ellipsis before a lowercase word ("did
/// not... agree") does not.
///
/// Where it does not split, two sentences stay as one: that one is kept
/// only when every citation in it is live (see `AskHistory.keepLiveClaims`),
/// so an uncited sentence joined to a live cited one is kept with it.
List<String> askAnswerSentences(String marked) {
  final out = <String>[];
  void add(String s) {
    if (s.trim().isNotEmpty) out.add(s);
  }

  bool space(String c) => c == ' ' || c == '\t';
  var start = 0;
  var i = 0;
  final n = marked.length;
  while (i < n) {
    final ch = marked[i];
    if (ch == '\n' || ch == '\r') {
      add(marked.substring(start, i));
      while (i < n && (marked[i] == '\n' || marked[i] == '\r')) {
        i++;
      }
      start = i;
      continue;
    }
    if (!_enders.contains(ch)) {
      i++;
      continue;
    }
    var j = i + 1;
    while (j < n && _enders.contains(marked[j])) {
      j++;
    }
    final run = marked.substring(i, j);
    while (j < n && _closers.contains(marked[j])) {
      j++;
    }
    final markers = _trailingMarkers.matchAsPrefix(marked, j);
    if (markers != null) j = markers.end;
    while (j < n && _closers.contains(marked[j])) {
      j++;
    }
    // "12.5", "Friday.Price": not a sentence end.
    if (j < n && !space(marked[j]) && marked[j] != '\n' && marked[j] != '\r') {
      i = j;
      continue;
    }
    var k = j;
    while (k < n && space(marked[k])) {
      k++;
    }
    final next = k < n ? marked[k] : '';
    // A citation marker right after the period. (One right before it
    // leaves no word there, so it never counts as an abbreviation.)
    final cited = markers != null;
    var b = i;
    while (b > 0 && _closers.contains(marked[b - 1])) {
      b--;
    }
    final ellipsis = run.length > 1 && run.split('').every((c) => c == '.');
    // The word before the period, past closing brackets ("[No].").
    var w = b;
    while (w > 0 && _latin.hasMatch(marked[w - 1])) {
      w--;
    }
    final word = marked.substring(w, b).toLowerCase();
    final abbreviation = ch == '.' && run.length == 1 && (word.length == 1 || _abbreviations.contains(word));
    final keep = ch == '.' &&
        (run.length == 1 || ellipsis) &&
        (_lower.hasMatch(next) || (abbreviation && (!cited || _digit.hasMatch(next))));
    if (keep) {
      i = j;
      continue;
    }
    add(marked.substring(start, j));
    start = j;
    i = j;
  }
  add(marked.substring(start));
  return out;
}

/// A JSON column read safely: `'[]'` (or `'{}'`) when it is not valid JSON of
/// the right type, so `json_each` never throws on a damaged row.
String _safe(String col, {String type = 'array'}) =>
    "(CASE WHEN json_valid($col) AND json_type($col) = '$type' THEN $col ELSE '${type == 'array' ? '[]' : '{}'}' END)";

/// SQL true for a row whose JSON is damaged: not the right shape, or an
/// element of the wrong type (an id that is not an integer, a fingerprint
/// or an unverified number that is not text, a moment that is not an
/// integer, a step that is not an object).
String get _damaged {
  String bad(String col, String type, String element) =>
      "NOT (CASE WHEN json_valid($col) THEN json_type($col) = '$type' ELSE 0 END) "
      "OR EXISTS (SELECT 1 FROM json_each(${_safe(col, type: type)}) j WHERE j.type <> '$element')";
  return [
    for (final c in ['passage_ids_json', 'note_ids_json', 'people_ids_json', 'evidence_people_json']) bad(c, 'array', 'integer'),
    bad('fingerprints_json', 'object', 'text'),
    bad('cite_ms_json', 'object', 'integer'),
    bad('unverified_json', 'array', 'text'),
    bad('steps_json', 'array', 'object'),
    // Each step's fields as `AskStepRecord.fromJson` reads them. CASE, so
    // json_type never sees a value that is not an object.
    "EXISTS (SELECT 1 FROM json_each(${_safe('steps_json')}) j WHERE CASE WHEN j.type <> 'object' THEN 1 "
        "WHEN COALESCE(json_type(j.value, '\$.k'), 'null') NOT IN ('null', 'text') THEN 1 "
        "WHEN COALESCE(json_type(j.value, '\$.l'), 'null') NOT IN ('null', 'text') THEN 1 "
        "WHEN COALESCE(json_type(j.value, '\$.ms'), 'null') NOT IN ('null', 'integer', 'real') THEN 1 "
        // 1e309 is a valid JSON real, but no Dart int: infinity.
        "WHEN abs(COALESCE(json_extract(j.value, '\$.ms'), 0)) > 9.0e15 THEN 1 ELSE 0 END)",
    "status NOT IN (${[for (final st in AskTurnStatus.values) "'${st.db}'"].join(', ')})",
  ].map((c) => '($c)').join(' OR ');
}

/// What [AskHistory.updateAnswer] did.
enum AskUpdate {
  /// The row now holds the new answer.
  updated,

  /// The row was already gone (a privacy erase took it). Never re-inserted.
  missing,

  /// The new answer's Person or evidence was erased: the row was deleted.
  erased,

  /// A cited row is gone or changed, or an erase came after the run started
  /// ([AskHistory.eraseEpoch]): nothing was written, and the row stays as it
  /// was.
  refused,
}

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

  /// `meta` key of the erase count ([eraseEpoch]).
  static const eraseEpochKey = 'ask_erase_epoch';

  /// How many privacy erases this Memory has had: every Person deleted or
  /// marked Private, and every Sample removal, adds one ([forgetPerson],
  /// [forgetSample], in the erase transaction). A question that started at
  /// an older count may have read rows that are gone now, so its result is
  /// never shown or saved (pass the count it started at to [add] /
  /// [updateAnswer]). Ids can be reused after a delete, so this is the only
  /// check that cannot be fooled by a new row with an old id.
  int eraseEpoch() => int.tryParse(m.getMeta(eraseEpochKey) ?? '') ?? 0;

  void _bumpEraseEpoch() => m.setMeta(eraseEpochKey, '${eraseEpoch() + 1}');

  /// Counts an erase that does not go through [forgetPerson] or
  /// [forgetSample] (a Private live call deleted by the Guard), so a
  /// question still on its way is not shown or saved. Call it in the same
  /// transaction as the delete, and only when a row was really deleted.
  void noteErase() => inTx(m, _bumpEraseEpoch);

  /// `meta` key of the highest `ask_turn` id ever handed out.
  static const _idSeqKey = 'ask_turn_id_seq';

  /// The next `ask_turn` id, never one used before: SQLite reuses the id of
  /// a deleted newest row, and a late Retry or delete for the old turn must
  /// never reach the new one. Call inside a transaction.
  int _nextId() {
    final stored = int.tryParse(m.getMeta(_idSeqKey) ?? '') ?? 0;
    final top = (m.db.select('SELECT max(id) AS n FROM ask_turn').first['n'] as int?) ?? 0;
    final next = (stored > top ? stored : top) + 1;
    m.setMeta(_idSeqKey, '$next');
    return next;
  }

  /// Stores a finished turn and keeps the newest [maxTurns]. Returns its id,
  /// or null when [check] says its evidence is not [AskEvidence.live] (a
  /// Person erased, a cited row gone or changed), or when [eraseEpoch] is no
  /// longer [startedAt] (checked in the same transaction, so a delete cannot
  /// slip in between).
  int? add(AskTurnRecord r, {int? startedAt}) => inTx(m, () {
        _validate(r.answer);
        if (startedAt != null && eraseEpoch() != startedAt) return null;
        if (check(r) != AskEvidence.live) return null;
        final a = _withLivePeople(r.answer);
        m.db.execute(
          'INSERT INTO ask_turn(id, conversation_id, question, by_voice, person_id, created_at, status, error_code, offline, '
          'can_retry, answer_text, passage_ids_json, note_ids_json, people_ids_json, evidence_people_json, fingerprints_json, '
          'cite_ms_json, unverified_json, steps_json, is_sample) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
          [
            _nextId(),
            r.conversationId,
            r.question,
            r.byVoice ? 1 : 0,
            r.personId,
            r.createdAt,
            ..._answerValues(a),
            r.isSample || _citesSample(r.personId, a) ? 1 : 0,
          ],
        );
        final id = m.db.lastInsertRowId;
        _cap();
        return id;
      });

  /// Replaces a stored turn's answer and scope together (Retry). Both are
  /// required, so a caller cannot reset the scope by leaving it out. See
  /// [AskUpdate] for what can happen instead.
  AskUpdate updateAnswer(int id, AskTurnAnswer a, {required int? personId, required bool isSample, int? startedAt}) =>
      inTx(m, () {
        _validate(a);
        final row = m.db.select('SELECT conversation_id, question, created_at FROM ask_turn WHERE id = ?', [id]).firstOrNull;
        if (row == null) return AskUpdate.missing;
        final probe = AskTurnRecord(
          conversationId: row['conversation_id'] as String,
          question: row['question'] as String,
          createdAt: row['created_at'] as int,
          personId: personId,
          answer: a,
        );
        switch (check(probe)) {
          case AskEvidence.erased:
            m.db.execute('DELETE FROM ask_turn WHERE id = ?', [id]);
            return AskUpdate.erased;
          case AskEvidence.stale:
            return AskUpdate.refused;
          case AskEvidence.live:
        }
        if (startedAt != null && eraseEpoch() != startedAt) return AskUpdate.refused;
        final full = _withLivePeople(a);
        m.db.execute(
          'UPDATE ask_turn SET status = ?, error_code = ?, offline = ?, can_retry = ?, answer_text = ?, '
          'passage_ids_json = ?, note_ids_json = ?, people_ids_json = ?, evidence_people_json = ?, fingerprints_json = ?, '
          'cite_ms_json = ?, unverified_json = ?, steps_json = ?, person_id = ?, is_sample = ? WHERE id = ?',
          [..._answerValues(full), personId, isSample || _citesSample(personId, full) ? 1 : 0, id],
        );
        return m.db.updatedRows > 0 ? AskUpdate.updated : AskUpdate.missing;
      });

  /// Deletes one stored turn.
  bool delete(int id) => inTx(m, () {
        m.db.execute('DELETE FROM ask_turn WHERE id = ?', [id]);
        return m.db.updatedRows > 0;
      });

  /// Rejects what could not be read back: evidence keys must be `p:ID` /
  /// `n:ID`. (Ids are Dart ints, so the JSON arrays hold integers only.)
  static void _validate(AskTurnAnswer a) {
    for (final k in [...a.fingerprints.keys, ...a.citeMs.keys]) {
      if (!_key.hasMatch(k)) throw ArgumentError.value(k, 'evidence key');
    }
  }

  /// [a] with the Persons its cited rows belong to now added to its
  /// evidence, so a later erase finds it even when the capture missed one.
  AskTurnAnswer _withLivePeople(AskTurnAnswer a) {
    final people = {...a.evidencePeople, ...evidenceOwners(m, a.passageIds, a.noteSectionIds)};
    // Unchanged only when nothing was added and nothing repeats.
    if (people.length == a.evidencePeople.length && a.evidencePeople.toSet().containsAll(people)) return a;
    return AskTurnAnswer(
      status: a.status,
      errorCode: a.errorCode,
      offline: a.offline,
      canRetry: a.canRetry,
      answerText: a.answerText,
      passageIds: a.passageIds,
      noteSectionIds: a.noteSectionIds,
      peopleIds: a.peopleIds,
      evidencePeople: people.toList(),
      fingerprints: a.fingerprints,
      citeMs: a.citeMs,
      unverified: a.unverified,
      steps: a.steps,
    );
  }

  /// The turn is about the Sample: its scope, a card or its evidence is a
  /// Sample Person.
  bool _citesSample(int? personId, AskTurnAnswer a) {
    final ids = {?personId, ...a.peopleIds, ...a.evidencePeople};
    if (ids.isEmpty) return false;
    return m.db.select('SELECT 1 FROM person WHERE is_sample = 1 AND id IN (SELECT value FROM json_each(?)) LIMIT 1',
        [jsonEncode(ids.toList())]).isNotEmpty;
  }

  /// How [r]'s evidence stands now: [AskEvidence.erased] when its scope
  /// Person, a card Person or an evidence Person is gone, else
  /// [AskEvidence.stale] when a cited row is gone or changed.
  AskEvidence check(AskTurnRecord r) {
    final a = r.answer;
    final people = {?r.personId, ...a.peopleIds, ...a.evidencePeople};
    if (people.isNotEmpty && _livePeople(people.toList()).length != people.length) return AskEvidence.erased;
    final keys = _keysOf(a);
    return liveKeys(r).length == keys.length ? AskEvidence.live : AskEvidence.stale;
  }

  static List<String> _keysOf(AskTurnAnswer a) =>
      {for (final id in a.passageIds) 'p:$id', for (final id in a.noteSectionIds) 'n:$id', ...a.chatKeys}.toList();

  static List<Object?> _answerValues(AskTurnAnswer a) => [
        a.status.db,
        a.errorCode,
        a.offline ? 1 : 0,
        a.canRetry ? 1 : 0,
        a.answerText,
        jsonEncode(a.passageIds),
        jsonEncode(a.noteSectionIds),
        jsonEncode(a.peopleIds),
        jsonEncode(a.evidencePeople),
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

  /// Conversations, newest first. Damaged rows are left out in SQL (only
  /// the summary columns are read), the way [conversation] leaves them out.
  List<AskConversationSummary> conversations({int limit = 200}) => [
        for (final r in m.db.select(
          'SELECT conversation_id, count(*) AS n, min(created_at) AS started, max(created_at) AS last_at, '
          '(SELECT question FROM ask_turn f WHERE f.conversation_id = a.conversation_id AND NOT ($_damaged) '
          'ORDER BY created_at, id LIMIT 1) AS first '
          'FROM ask_turn a WHERE NOT ($_damaged) GROUP BY conversation_id ORDER BY started DESC, last_at DESC LIMIT ?',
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

  /// The rows [sql] selects, read back; damaged ones skipped.
  List<AskTurnRecord> _readable(String sql, [List<Object?> args = const []]) => [
        for (final r in m.db.select(sql, args)) ?_tryRecord(r),
      ];

  /// One conversation's turns, oldest first.
  /// A damaged row (JSON of the wrong shape, an id that is not an integer)
  /// is skipped.
  List<AskTurnRecord> conversation(String id) =>
      _readable('SELECT * FROM ask_turn WHERE conversation_id = ? ORDER BY created_at, id', [id]);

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
  /// A damaged row never counts as the latest.
  /// Reads one row at a time, newest first, until one can be read.
  List<AskTurnRecord>? resumable({required int nowMs, Duration idleReset = const Duration(minutes: 10)}) {
    // One statement, read newest first, so one snapshot; it stops at the
    // first readable row, or at the first one too old to resume.
    final stmt = m.db.prepare('SELECT * FROM ask_turn ORDER BY created_at DESC, id DESC');
    AskTurnRecord? last;
    try {
      final rows = stmt.selectCursor();
      while (last == null && rows.moveNext()) {
        final at = rows.current['created_at'];
        if (at is int && nowMs - at > idleReset.inMilliseconds) return null;
        last = _tryRecord(rows.current);
      }
    } finally {
      stmt.close();
    }
    if (last == null) return null;
    final at = last.createdAt;
    if (nowMs - at > idleReset.inMilliseconds || at > nowMs + idleReset.inMilliseconds) return null;
    return conversation(last.conversationId);
  }

  int deleteConversation(String id) => inTx(m, () {
        m.db.execute('DELETE FROM ask_turn WHERE conversation_id = ?', [id]);
        return m.db.updatedRows;
      });

  /// Deletes every stored turn, and adds one to [eraseEpoch] so a turn
  /// still on its way is not saved after the Clear.
  int clear() => inTx(m, () {
        _bumpEraseEpoch();
        m.db.execute('DELETE FROM ask_turn');
        return m.db.updatedRows;
      });

  /// Deletes every turn that cites [personId]'s Passages or Notes, shows
  /// them as a card, was scoped to them, or was built from their calls
  /// ([AskTurnAnswer.evidencePeople]), and every damaged row (it cannot be
  /// read, so it cannot be shown to be about someone else). Call before
  /// their rows are deleted (the same transaction).
  ///
  /// Also adds one to [eraseEpoch], even when no turn is deleted, so an
  /// answer still on its way is never shown or saved.
  int forgetPerson(int personId) => inTx(m, () {
        _bumpEraseEpoch();
        m.db.execute(
          'DELETE FROM ask_turn WHERE $_damaged',
        );
        var n = m.db.updatedRows;
        m.db.execute(
          'DELETE FROM ask_turn WHERE person_id = ?1 '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.people_ids_json) j WHERE j.value = ?1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.evidence_people_json) j WHERE j.value = ?1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.passage_ids_json) j JOIN passage p ON p.id = j.value '
          '  JOIN call c ON c.id = p.call_id WHERE c.person_id = ?1 OR p.person_id = ?1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.note_ids_json) j JOIN note_section ns ON ns.id = j.value '
          '  JOIN note n ON n.id = ns.note_id LEFT JOIN call c ON c.id = n.call_id WHERE n.person_id = ?1 OR c.person_id = ?1)',
          [personId],
        );
        n += m.db.updatedRows;
        return n;
      });

  /// Deletes turns that cite chat messages from [app] or [sourceId] (or all
  /// chat messages when neither is given). Call before those chat rows are
  /// deleted. Adds one to [eraseEpoch].
  void forgetChats({ChatApp? app, int? sourceId}) => inTx(m, () {
        _bumpEraseEpoch();
        final fps = _safe('fingerprints_json', type: 'object');
        if (sourceId != null) {
          m.db.execute(
            "DELETE FROM ask_turn WHERE EXISTS (SELECT 1 FROM json_each($fps) j WHERE "
            "(j.key GLOB 'm:[0-9]*' AND j.key NOT GLOB 'm:*[^0-9]*' AND EXISTS (SELECT 1 FROM chat_message cm WHERE cm.id = CAST(substr(j.key, 3) AS INTEGER) AND cm.source_id = ?1)) "
            "OR (j.key GLOB 'f:[0-9]*' AND j.key NOT GLOB 'f:*[^0-9]*' AND EXISTS (SELECT 1 FROM chat_fact cf WHERE cf.id = CAST(substr(j.key, 3) AS INTEGER) AND cf.source_id = ?1)))",
            [sourceId],
          );
        } else if (app != null) {
          // Only WhatsApp stores rows in chat_message, so an orphaned m: key
          // (swept after 30 days) belongs to WhatsApp. An orphaned f: key can
          // be from either app: its answer has lost that source anyway.
          final orphanMsg = app == ChatApp.whatsapp
              ? ' OR NOT EXISTS (SELECT 1 FROM chat_message cm WHERE cm.id = CAST(substr(j.key, 3) AS INTEGER))'
              : '';
          m.db.execute(
            "DELETE FROM ask_turn WHERE EXISTS (SELECT 1 FROM json_each($fps) j WHERE "
            "(j.key GLOB 'm:[0-9]*' AND j.key NOT GLOB 'm:*[^0-9]*' AND (EXISTS (SELECT 1 FROM chat_message cm JOIN chat_source s ON s.id = cm.source_id WHERE cm.id = CAST(substr(j.key, 3) AS INTEGER) AND s.kind = ?1)$orphanMsg)) "
            "OR (j.key GLOB 'f:[0-9]*' AND j.key NOT GLOB 'f:*[^0-9]*' AND NOT EXISTS (SELECT 1 FROM chat_fact cf JOIN chat_source s ON s.id = cf.source_id WHERE cf.id = CAST(substr(j.key, 3) AS INTEGER) AND s.kind <> ?1)))",
            [app.name],
          );
        } else {
          m.db.execute(
            "DELETE FROM ask_turn WHERE EXISTS (SELECT 1 FROM json_each($fps) j WHERE j.key GLOB '[mf]:*')",
          );
        }
      });

  /// Deletes every turn asked of the Sample or citing Sample rows, and every
  /// damaged row. Call before the Sample rows are deleted. Adds one to
  /// [eraseEpoch].
  int forgetSample() => inTx(m, () {
        _bumpEraseEpoch();
        m.db.execute('DELETE FROM ask_turn WHERE $_damaged');
        final n = m.db.updatedRows;
        m.db.execute(
          'DELETE FROM ask_turn WHERE is_sample = 1 '
          'OR person_id IN (SELECT id FROM person WHERE is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.people_ids_json) j JOIN person pe ON pe.id = j.value WHERE pe.is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.evidence_people_json) j JOIN person pe ON pe.id = j.value WHERE pe.is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.passage_ids_json) j JOIN passage p ON p.id = j.value '
          '  JOIN call c ON c.id = p.call_id WHERE c.is_sample = 1) '
          'OR EXISTS (SELECT 1 FROM json_each(ask_turn.note_ids_json) j JOIN note_section ns ON ns.id = j.value '
          '  JOIN note n ON n.id = ns.note_id LEFT JOIN person pe ON pe.id = n.person_id LEFT JOIN call c ON c.id = n.call_id '
          '  WHERE pe.is_sample = 1 OR c.is_sample = 1)',
        );
        return n + m.db.updatedRows;
      });

  /// Current fingerprints (`p:ID` / `n:ID`) of the ids that still exist.
  Map<String, String> liveFingerprints({Iterable<int> passages = const [], Iterable<int> notes = const [], Iterable<String> chats = const []}) {
    final raw = {...liveText(passages: passages, notes: notes), ...liveChats(chats)};
    return {for (final e in raw.entries) e.key: fingerprint(e.value)};
  }

  /// What each id names now (`p:ID` -> `text_original`, `n:ID` ->
  /// [noteEvidence]).
  Map<String, String> liveText({Iterable<int> passages = const [], Iterable<int> notes = const []}) {
    final p = passages.toSet().toList();
    return {
      if (p.isNotEmpty)
        for (final r in m.db.select(
            'SELECT id, text_original FROM passage WHERE id IN (SELECT value FROM json_each(?))', [jsonEncode(p)]))
          'p:${r['id']}': r['text_original'] as String,
      for (final e in noteEvidence(m, notes.toSet().toList()).entries) 'n:${e.key}': e.value.text,
    };
  }

  /// The same for chat messages (`m:ID`, `f:ID`).
  Map<String, String> liveChats(Iterable<String> keys) =>
      {for (final e in ChatSearch(m).byKeys(keys.toSet()).entries) e.key: e.value.evidence};

  /// Keys of [r] whose evidence is still in Memory with the same fingerprint.
  /// A key with no stored fingerprint never counts as live.
  Set<String> liveKeys(AskTurnRecord r) {
    final a = r.answer;
    final now = liveFingerprints(passages: a.passageIds, notes: a.noteSectionIds, chats: a.chatKeys);
    return {
      for (final key in _keysOf(a))
        if (now[key] != null && a.fingerprints[key] == now[key]) key,
    };
  }

  /// [r] as Memory is now: evidence that is gone or changed is dropped. When
  /// any is, only the sentences whose every citation still matches are kept
  /// (uncited text leaned on the full set of sources, so it goes too). An
  /// answer left with nothing says [ResolvedAskTurn.goneText].
  ResolvedAskTurn resolve(AskTurnRecord r) {
    final a = r.answer;
    final live = liveKeys(r);
    final keys = _keysOf(a).toSet();
    final total = keys.length;
    var text = a.answerText ?? '';
    // The chips shown: every live one, or, when a claim was dropped, only
    // those its kept sentences cite (a chip under goneText, or under a
    // sentence that is gone, would still point at that claim's call).
    var shown = live;
    if (a.status == AskTurnStatus.answered && total > 0) {
      final kept = _keepLive(text, keys, live);
      text = kept.text.isEmpty ? (keys.every(isChatKey) ? ResolvedAskTurn.goneMessagesText : ResolvedAskTurn.goneText) : kept.text;
      shown = kept.keys;
    }
    final passages = _livePassages([
      for (final id in {...a.passageIds})
        if (shown.contains('p:$id')) id,
    ], a.citeMs);
    final labels = noteLabels(m, [for (final id in {...a.noteSectionIds}) if (shown.contains('n:$id')) id]);
    final notes = [
      for (final id in {...a.noteSectionIds})
        if (labels[id] != null) (id: id, label: labels[id]!),
    ];
    final people = _livePeople(a.peopleIds.toSet().toList());
    return ResolvedAskTurn(
      record: r,
      text: text,
      passages: passages,
      notes: notes,
      messages: ChatSearch(m).byKeys(a.chatKeys.where(shown.contains)).values.toList(),
      people: people,
      unverified: [for (final u in a.unverified) if (text.contains(u)) u],
      dropped: total - live.length + (a.peopleIds.toSet().length - people.length),
    );
  }

  /// [marked] without markers. When every [cited] key is [live], the whole
  /// text. Otherwise only the sentences that cite at least one source and
  /// whose every citation is live; uncited sentences go, and so does a
  /// sentence that leans on one dropped source among several.
  static String keepLiveClaims(String marked, Set<String> cited, Set<String> live) => _keepLive(marked, cited, live).text;

  /// [keepLiveClaims], and the keys the kept text still cites.
  static ({String text, Set<String> keys}) _keepLive(String marked, Set<String> cited, Set<String> live) {
    String clean(String s) => s
        .replaceAll(_marker, '')
        .replaceAllMapped(RegExp(r'(?<![ \t])[ \t]+([.,;:!?\u0964\u0965])'), (mt) => mt[1]!)
        .replaceAll(RegExp(r'[ \t]{2,}'), ' ')
        .trim();
    if (cited.every(live.contains)) return (text: clean(marked), keys: cited);
    final kept = <String>[];
    final keys = <String>{};
    for (final s in askAnswerSentences(marked)) {
      final refs = citedKeys(s);
      if (refs.isEmpty || !refs.every(live.contains)) continue;
      final c = clean(s);
      if (c.isEmpty) continue;
      kept.add(c);
      keys.addAll(refs);
    }
    return (text: kept.join(' '), keys: keys);
  }

  List<LiveAskPassage> _livePassages(List<int> ids, Map<String, int> citeMs) {
    if (ids.isEmpty) return const [];
    final rows = {
      for (final r in m.db.select(
        'SELECT p.id, p.call_id, p.t_start_ms, p.t_end_ms, p.text_original, c.person_id, c.started_at, c.is_sample, '
        '${personNameColumns('pe')} FROM passage p JOIN call c ON c.id = p.call_id JOIN person pe ON pe.id = c.person_id '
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
            // The app's name rule: an unproven guess is never shown (AC M12).
            personName: personShownName(r),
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

  /// [r] read back, or null when its JSON is damaged.
  static AskTurnRecord? _tryRecord(Map<String, Object?> r) {
    try {
      return _record(r);
    } on Object {
      return null;
    }
  }

  static AskTurnRecord _record(Map<String, Object?> r) {
    // A fractional or text id is damage, never truncated.
    List<int> ints(String col) => [for (final v in jsonDecode(r[col] as String) as List) v as int];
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
        evidencePeople: ints('evidence_people_json'),
        // Read eagerly with type checks (a lazy cast would throw later,
        // outside this read, on a damaged value).
        fingerprints: {
          for (final e in (jsonDecode(r['fingerprints_json'] as String) as Map).entries) e.key as String: e.value as String,
        },
        citeMs: {
          for (final e in (jsonDecode(r['cite_ms_json'] as String) as Map).entries) e.key as String: e.value as int,
        },
        unverified: [for (final v in jsonDecode(r['unverified_json'] as String) as List) v as String],
        steps: [
          for (final s in jsonDecode(r['steps_json'] as String) as List) AskStepRecord.fromJson((s as Map).cast<String, dynamic>()),
        ],
      ),
    );
  }
}
