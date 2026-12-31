/// Hybrid retrieval: `search_calls`, the fast path, Person lookup and Note
/// search (SPEC "Agentic RAG", FINAL_PLAN 5.3).
///
/// 1. SQL filters (Person, role, date range, entity kind) give candidate ids.
/// 2. FTS5 BM25 top 30 over `passage_fts`, for the English query and the
///    User's raw words.
/// 3. VectorIndex KNN top 30 for `EmbedText.query(query)`.
/// 4. Reciprocal rank fusion, score = sum 1 / (60 + rank), times 1.3 when the
///    Passage has an entity of the requested kind and 1.2 for an exact role
///    or alias match. Recency breaks ties. A "last time" question puts those
///    that fit it about as well as the best one newest Call first.
/// 5. Top k (default 8, max 12) with neighbouring Passages.
///
/// Without network, or when the embedding fails, results are FTS-only and
/// flagged "Offline results".
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:collection/collection.dart' show mergeSort;
import 'package:sqlite3/sqlite3.dart';

import '../llm/fireworks.dart';
import '../memory/database.dart';
import '../memory/vector_index.dart';
import '../ports/ports.dart';
import 'fts_query.dart';
import 'like_search.dart';
import 'models.dart';

const retrievalLogTag = 'CallSathiSearch';

/// Entity kinds `has_kind` accepts (schema v1 CHECK).
const entityKinds = ['amount', 'quantity', 'date', 'place', 'phone', 'role', 'org', 'item', 'name'];

class SearchRequest {
  const SearchRequest({
    required this.query,
    this.rawQuery,
    this.embeddingQuery,
    this.personId,
    this.role,
    this.dateFrom,
    this.dateTo,
    this.hasKind,
    this.k = defaultK,
    this.lastTime,
    this.keywordOnly = false,
  });

  static const defaultK = 8;
  static const maxK = 12;

  /// English search words (the agent writes these).
  final String query;

  /// The User's own words, searched by FTS as well (any language).
  final String? rawQuery;

  /// Safe words for the embedding service when FTS uses restored Stand-ins.
  /// An empty string means there are no words to send.
  final String? embeddingQuery;
  final int? personId;
  final String? role;

  /// Unix ms, inclusive, on `call.started_at`.
  final int? dateFrom;
  final int? dateTo;

  /// Only Calls with an entity of this kind; Passages that hold one get x1.3.
  final String? hasKind;
  final int k;

  /// Sort newest first. Null: detect from the words ("last time", "latest").
  final bool? lastTime;

  /// Skip the vector half (the 6 s fallback needs results at once).
  final bool keywordOnly;

  int get clampedK => k < 1 ? defaultK : (k > maxK ? maxK : k);
}

final _lastTimeRe = RegExp(
  r'\b(last time|last call|latest|most recent|recently|pichh?li (?:baar|bar)|aa?khh?ri (?:baar|bar))\b|'
  // \b knows no Indian letters.
  r'(?:पिछली|आख़?िरी|मागच्या|शेवटच्या) (?:बार|वेळी|वेळेस|कॉल)|(?:கடைசி|போன)(?:யாக|யா| முறை| தடவை| கால்)',
  caseSensitive: false,
);

/// Fast path: 3 words or fewer and no question word or "?".
bool isFastQuery(String query) {
  final q = query.trim();
  if (q.isEmpty || q.contains('?')) return false;
  final words = q.split(RegExp(r'\s+'));
  if (words.length > 3) return false;
  const questionWords = {
    'what',
    'who',
    'whom',
    'whose',
    'when',
    'where',
    'why',
    'how',
    'which',
    'did',
    'does',
    'do',
    'is',
    'are',
    'was',
    'were',
    'can',
    'could',
    'should',
    'will',
    'would',
    'tell',
    'show',
    'find',
    'list',
    'kya',
    'kab',
    'kaun',
    'kitna',
    'kitne',
    'kahan',
    'kyun',
    'kaise',
    'kisne',
    'kisko',
    'kitni', 'kahaan', 'kidhar', 'kyu', 'kyon', 'kaisa', 'kaisi', 'kon', 'kaunsa', 'kaunsi', 'konsa', 'konsi', //
    'kis', 'kise', 'kiska', 'kiski', 'kiske',
    'क्या', 'कब', 'कौन', 'कौनसा', 'कौनसी', 'कितना', 'कितनी', 'कितने', 'कहाँ', 'कहां', 'किधर', 'क्यों', 'कैसे', 'कैसा', 'कैसी', //
    'किस', 'किसे', 'किसने', 'किसको', 'किसका', 'किसकी', 'किसके',
    'काय', 'कधी', 'केव्हा', 'कोण', 'कोणी', 'कोणता', 'कोणती', 'किती', 'कुठे', 'कसा', 'कशी', 'कसे', 'कसं', //
    'என்ன', 'எப்போது', 'எப்போ', 'யார்', 'எவ்வளவு', 'எத்தனை', 'எங்கே', 'ஏன்', 'எப்படி', 'எந்த',
  };
  // With \p{M}: vowel signs are part of an Indian word.
  return !words.any((w) => questionWords.contains(w.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{M}]', unicode: true), '')));
}

class CallSearch {
  CallSearch({
    required this.db,
    required this.index,
    required this.embeddings,
    this.connectivity,
    this.log = const NullLog(),
    this.embedTimeout = const Duration(seconds: 3),
    this.minVectorScore = 0.0,
  });

  final MemoryDatabase db;
  final VectorIndex index;
  final EmbeddingApi embeddings;
  final Connectivity? connectivity;
  final Log log;
  final Duration embedTimeout;

  /// Vector hits at or below this similarity are ignored.
  final double minVectorScore;

  static const listDepth = 30;
  static const rrfK = 60;

  /// What counts as about the same thing for a "last time" question: in both
  /// lists (one alone has at most half the score), and nearly as close in
  /// meaning as the closest. Real vectors leave a gap there: the same subject
  /// is above 0.87 of the best, another subject mostly below 0.82
  /// (`tools/ask_lab/evals/rag`).
  static const lastTimeFit = 0.6, lastTimeClose = 0.85;

  /// So many of the best by words, and by meaning, are always returned.
  static const sureOfEach = 3;
  static const kindBoost = 1.3;
  static const roleBoost = 1.2;

  Database get _db => db.db;
  bool _loggedLikeFallback = false;

  void _warnLikeFallbackOnce() {
    if (_loggedLikeFallback) return;
    _loggedLikeFallback = true;
    log.log(retrievalLogTag, LogLevel.warn, 'FTS5 unavailable; using LIKE search fallback');
  }

  // -------------------------------------------------------------------------
  // search_calls
  // -------------------------------------------------------------------------

  Future<SearchResult> search(SearchRequest r) async {
    final candidates = _candidates(r);
    if (candidates != null && candidates.isEmpty) return const SearchResult(hits: [], offline: false);

    final ftsIds = _passageFts([r.query, if (r.rawQuery != null) r.rawQuery!], candidates);
    final embeddingQuery = r.embeddingQuery ?? r.query;
    final q = r.keywordOnly ? (vector: null, error: 'keyword only') : await _embedQuery(embeddingQuery);
    var vecHits = const <VectorHit>[];
    if (q.vector != null) {
      vecHits = (await index.knn(
        VectorKind.passage,
        q.vector!,
        listDepth,
        candidateIds: candidates,
      )).where((h) => h.score > minVectorScore).toList();
    }
    final lastTime = r.lastTime ?? (_lastTimeRe.hasMatch(r.query) || _lastTimeRe.hasMatch(r.rawQuery ?? ''));
    final hits = _fuse(
      ftsIds,
      [for (final h in vecHits) h.id],
      closeness: {for (final h in vecHits) h.id: h.score},
      words: {...ftsTokens(r.query), if (r.rawQuery != null) ...ftsTokens(r.rawQuery!)},
      hasKind: r.hasKind,
      roleTerms: {
        if (r.role != null) r.role!.trim().toLowerCase(),
        r.query.trim().toLowerCase(),
        ...ftsTokens(r.query),
        if (r.rawQuery != null) ...ftsTokens(r.rawQuery!),
      },
      lastTime: lastTime,
      onePerson: r.personId != null,
      k: r.clampedK,
    );
    _attachNeighbours(hits);
    log.log(
      retrievalLogTag,
      LogLevel.debug,
      'search: fts ${ftsIds.length}, vec ${vecHits.length}, returned ${hits.length}${q.vector == null ? ' (offline)' : ''}',
    );
    // A blank query was never sent anywhere: it is not "offline".
    final blank = embeddingQuery.trim().isEmpty;
    return SearchResult(hits: hits, offline: q.vector == null && !r.keywordOnly && !blank, offlineReason: blank ? null : q.error);
  }

  /// Candidate Passage ids from the SQL filters, or null for "all".
  Set<int>? _candidates(SearchRequest r) {
    final conds = <String>[];
    final args = <Object?>[];
    if (r.personId != null) {
      conds.add('c.person_id = ?');
      args.add(r.personId);
    }
    final role = r.role?.trim().toLowerCase();
    if (role != null && role.isNotEmpty) {
      final like = '%${escapeLike(role)}%';
      conds.add(
        r"(lower(pe.role) LIKE ? ESCAPE '\' OR EXISTS (SELECT 1 FROM json_each(pe.aliases_json) a "
        r"WHERE lower(a.value) LIKE ? ESCAPE '\'))",
      );
      args.addAll([like, like]);
    }
    if (r.dateFrom != null) {
      conds.add('c.started_at >= ?');
      args.add(r.dateFrom);
    }
    if (r.dateTo != null) {
      conds.add('c.started_at <= ?');
      args.add(r.dateTo);
    }
    if (r.hasKind != null) {
      conds.add('EXISTS (SELECT 1 FROM entity e WHERE e.call_id = p.call_id AND e.kind = ?)');
      args.add(r.hasKind);
    }
    if (conds.isEmpty) return null;
    final rows = _db.select(
      'SELECT p.id FROM passage p JOIN call c ON c.id = p.call_id JOIN person pe ON pe.id = c.person_id '
      'WHERE ${conds.join(' AND ')}',
      args,
    );
    return {for (final row in rows) row['id'] as int};
  }

  List<int> _passageFts(List<String> texts, Set<int>? candidates, {bool prefixLast = false}) {
    if (!db.info.fts5) {
      _warnLikeFallbackOnce();
      try {
        return likeSearch(
          _db,
          table: 'passage_fts',
          columns: passageLikeColumns,
          texts: texts,
          candidates: candidates,
          limit: listDepth,
        );
      } on SqliteException catch (e) {
        log.log(retrievalLogTag, LogLevel.warn, 'passage LIKE search failed: ${e.runtimeType} ${e.extendedResultCode}');
        return const [];
      }
    }
    final match = ftsOrQuery(texts, prefixLast: prefixLast);
    if (match == null) return const [];
    try {
      if (candidates == null) {
        final rows = _db.select(
          'SELECT rowid AS id FROM passage_fts WHERE passage_fts MATCH ? '
          'ORDER BY bm25(passage_fts, 1.0, 2.0, 1.0, 1.0), rowid LIMIT $listDepth',
          [match],
        );
        return [for (final row in rows) row['id'] as int];
      }
      if (candidates.isEmpty) return const [];
      // SQLite evaluates `rowid IN (SELECT value FROM json_each(?))` on FTS5
      // virtual tables as a linear scan per matching row (~300 ms at 20k).
      // Streaming FTS5 matches and filtering against the Dart Set<int> is O(1)
      // per row and keeps exact BM25 + rowid ordering.
      return _ftsFilteredTopK(
        'SELECT rowid AS id, bm25(passage_fts, 1.0, 2.0, 1.0, 1.0) AS s FROM passage_fts WHERE passage_fts MATCH ?',
        match,
        candidates,
        listDepth,
      );
    } on SqliteException catch (e) {
      log.log(retrievalLogTag, LogLevel.warn, 'passage FTS failed: ${e.runtimeType} ${e.extendedResultCode}');
      return const [];
    }
  }

  /// Streams `(id, bm25_score)` rows from an FTS5 query, keeps only rows in
  /// [candidates], and returns the top [limit] ids ordered by `(score ASC, id ASC)`
  /// (SQLite FTS5 `bm25()` is negative; more negative is a better match).
  List<int> _ftsFilteredTopK(String sql, String match, Set<int> candidates, int limit) {
    final topScores = Float64List(limit);
    final topIds = Int64List(limit);
    var size = 0;
    var worstScore = double.infinity;
    var worstId = -1;

    final stmt = _db.prepare(sql);
    try {
      final cursor = stmt.selectCursor([match]);
      while (cursor.moveNext()) {
        final row = cursor.current;
        final id = row['id'] as int;
        if (!candidates.contains(id)) continue;
        final s = (row['s'] as num).toDouble();
        if (size == limit && (s > worstScore || (s == worstScore && id >= worstId))) continue;
        var pos = size < limit ? size++ : limit - 1;
        while (pos > 0) {
          final prevS = topScores[pos - 1];
          if (s < prevS || (s == prevS && id < topIds[pos - 1])) {
            topScores[pos] = prevS;
            topIds[pos] = topIds[pos - 1];
            pos--;
          } else {
            break;
          }
        }
        topScores[pos] = s;
        topIds[pos] = id;
        if (size == limit) {
          worstScore = topScores[limit - 1];
          worstId = topIds[limit - 1];
        }
      }
    } finally {
      stmt.close();
    }
    return [for (var i = 0; i < size; i++) topIds[i]];
  }

  Future<({Float32List? vector, String? error})> _embedQuery(String englishQuery) async {
    if (englishQuery.trim().isEmpty) return (vector: null, error: 'empty query');
    if (connectivity != null && !connectivity!.isOnline) return (vector: null, error: 'no network');
    try {
      final v = await embeddings.embed([EmbedText.query(englishQuery)], timeout: embedTimeout).timeout(embedTimeout);
      if (v.isEmpty) return (vector: null, error: 'no embedding returned');
      return (vector: v.first, error: null);
    } catch (e) {
      log.log(retrievalLogTag, LogLevel.warn, 'query embedding failed: ${e.runtimeType}');
      return (vector: null, error: 'embedding failed');
    }
  }

  List<PassageHit> _fuse(
    List<int> ftsIds,
    List<int> vecIds, {
    Map<int, double> closeness = const {},
    Set<String> words = const {},
    String? hasKind,
    Set<String> roleTerms = const {},
    bool lastTime = false,
    bool onePerson = false,
    required int k,
  }) {
    final rrf = <int, double>{};
    final ftsRank = <int, int>{}, vecRank = <int, int>{};
    for (var i = 0; i < ftsIds.length; i++) {
      rrf[ftsIds[i]] = (rrf[ftsIds[i]] ?? 0) + 1 / (rrfK + i + 1);
      ftsRank[ftsIds[i]] = i + 1;
    }
    for (var i = 0; i < vecIds.length; i++) {
      rrf[vecIds[i]] = (rrf[vecIds[i]] ?? 0) + 1 / (rrfK + i + 1);
      vecRank[vecIds[i]] = i + 1;
    }
    if (rrf.isEmpty) return [];
    final rows = _loadPassageRows(rrf.keys);
    final Set<int>? hasKindIds = hasKind == null
        ? null
        : {
            for (final r in _db.select(
              'SELECT DISTINCT passage_id FROM entity '
              'WHERE passage_id IN (SELECT value FROM json_each(?)) AND kind = ?',
              [jsonEncode(rrf.keys.toList()), hasKind],
            ))
              r['passage_id'] as int,
          };
    final hits = <PassageHit>[];
    for (final p in rows) {
      var s = rrf[p.passageId]!;
      if (hasKindIds != null && hasKindIds.contains(p.passageId)) s *= kindBoost;
      if (roleTerms.isNotEmpty && _roleOrAliasMatch(p, roleTerms)) s *= roleBoost;
      hits.add(p.withScore(s, ftsRank[p.passageId], vecRank[p.passageId]));
    }
    int newestFirst(PassageHit a, PassageHit b) => b.callStartedAt.compareTo(a.callStartedAt);
    int byScore(PassageHit a, PassageHit b) {
      final c = b.score.compareTo(a.score);
      if (c != 0) return c;
      final t = newestFirst(a, b);
      return t != 0 ? t : a.passageId.compareTo(b.passageId);
    }

    hits.sort(byScore);
    var top = hits;
    if (hits.length > k) {
      // The best few of each list stay, also when many hits that are middling
      // in both lists add up to more: the words of a question are often not
      // the words of the call. A small k has no room for all of them: the
      // best go first.
      bool best(PassageHit h) => (h.ftsRank ?? listDepth) <= sureOfEach || (h.vectorRank ?? listDepth) <= sureOfEach;
      final sure = hits.skip(k).where(best).toList();
      top = hits.sublist(0, k);
      for (var i = k - 1; i >= 0 && sure.isNotEmpty; i--) {
        if (!best(top[i])) top[i] = sure.removeAt(0);
      }
      top.sort(byScore);
    }
    if (lastTime) {
      // The newest of those that fit, not the newest of all: the two lists
      // also hold Passages that share one word with the question. About one
      // Person every hit is theirs, so all of them go by date.
      final double Function(PassageHit) how;
      if (vecIds.isEmpty) {
        how = (h) => ftsTokens('${h.textOriginal} ${h.rewriteEn ?? ''} ${h.keywordsEn ?? ''}').where(words.contains).length.toDouble();
      } else {
        how = (h) => h.score >= top.first.score * lastTimeFit ? closeness[h.passageId] ?? 0 : 0;
      }
      final fits = {for (final h in top) h.passageId: how(h)};
      final least = fits.values.fold(0.0, math.max) * (vecIds.isEmpty ? 1 : lastTimeClose);
      if (!onePerson) mergeSort(top, compare: (a, b) => (fits[a.passageId]! < least ? 1 : 0) - (fits[b.passageId]! < least ? 1 : 0));
      final fit = onePerson ? top.length : fits.values.where((v) => v >= least).length;
      mergeSort(top, end: fit, compare: newestFirst);
    }
    return _attachEntities(top);
  }

  static bool _roleOrAliasMatch(PassageHit p, Set<String> terms) {
    final role = p.personRole?.trim().toLowerCase();
    if (role != null && role.isNotEmpty && terms.contains(role)) return true;
    return p.personAliases.any((a) => terms.contains(a.trim().toLowerCase()));
  }

  /// Loads Passages with Person, Call date and entities (no neighbours).
  List<PassageHit> loadPassages(Iterable<int> ids) => _attachEntities(_loadPassageRows(ids));

  List<PassageHit> _loadPassageRows(Iterable<int> ids) {
    final list = ids.toSet().toList();
    if (list.isEmpty) return [];
    final idsJson = jsonEncode(list);
    final rows = _db.select(
      'SELECT p.id, p.call_id, p.idx, p.t_start_ms, p.t_end_ms, p.text_original, p.rewrite_en, p.keywords_en, '
      'c.person_id, c.started_at, ${personNameColumns('pe')}, pe.aliases_json '
      'FROM passage p JOIN call c ON c.id = p.call_id JOIN person pe ON pe.id = c.person_id '
      'WHERE p.id IN (SELECT value FROM json_each(?))',
      [idsJson],
    );
    final out = <PassageHit>[];
    for (final r in rows) {
      final id = r['id'] as int;
      final role = r['role'] as String?;
      out.add(
        PassageHit(
          passageId: id,
          callId: r['call_id'] as int,
          personId: r['person_id'] as int,
          personName: personShownName(r),
          personRole: role,
          personAliases: _decodeList(r['aliases_json'] as String?),
          callStartedAt: r['started_at'] as int,
          idx: r['idx'] as int,
          tStartMs: r['t_start_ms'] as int,
          tEndMs: r['t_end_ms'] as int,
          textOriginal: r['text_original'] as String,
          rewriteEn: r['rewrite_en'] as String?,
          keywordsEn: r['keywords_en'] as String?,
          entities: const [],
        ),
      );
    }
    return out;
  }

  List<PassageHit> _attachEntities(List<PassageHit> hits) {
    if (hits.isEmpty) return hits;
    final idsJson = jsonEncode([for (final h in hits) h.passageId]);
    final ents = <int, List<EntityRef>>{};
    for (final e in _db.select(
      'SELECT passage_id, kind, raw_text, value_num, unit, value_date, t_ms FROM entity '
      'WHERE passage_id IN (SELECT value FROM json_each(?)) ORDER BY id',
      [idsJson],
    )) {
      (ents[e['passage_id'] as int] ??= []).add(
        EntityRef(
          kind: e['kind'] as String,
          rawText: e['raw_text'] as String,
          valueNum: (e['value_num'] as num?)?.toDouble(),
          unit: e['unit'] as String?,
          valueDate: e['value_date'] as String?,
          tMs: e['t_ms'] as int?,
        ),
      );
    }
    if (ents.isEmpty) return hits;
    return [
      for (final h in hits)
        if (ents[h.passageId] case final list?) h.withEntities(list) else h,
    ];
  }

  void _attachNeighbours(List<PassageHit> hits) {
    if (hits.isEmpty) return;
    final stmt = _db.prepare(
      'SELECT id, idx, t_start_ms, rewrite_en, text_original FROM passage WHERE call_id = ? AND idx IN (?, ?) ORDER BY idx',
    );
    try {
      for (final h in hits) {
        final rows = stmt.select([h.callId, h.idx - 1, h.idx + 1]);
        h.neighbours = [
          for (final r in rows)
            NeighbourPassage(
              passageId: r['id'] as int,
              idx: r['idx'] as int,
              tStartMs: r['t_start_ms'] as int,
              rewriteEn: r['rewrite_en'] as String?,
              textOriginal: r['text_original'] as String,
            ),
        ];
      }
    } finally {
      stmt.close();
    }
  }

  // -------------------------------------------------------------------------
  // People (get_contact, fast path)
  // -------------------------------------------------------------------------

  /// Up to [limit] Persons by id, name or role (FTS over `person_fts`, then
  /// the Persons of matching Passages), or phone number.
  List<PersonCard> findPeople({int? personId, String? nameOrRole, String? number, int limit = 5}) {
    final order = <int>[];
    void add(Iterable<int> ids) {
      for (final id in ids) {
        if (!order.contains(id)) order.add(id);
      }
    }

    if (personId != null) add([personId]);
    if (number != null) {
      final digits = number.replaceAll(RegExp(r'\D'), '');
      if (digits.length >= 6) {
        final tail = digits.length > 10 ? digits.substring(digits.length - 10) : digits;
        add([
          for (final r in _db.select(
            'SELECT person_id FROM person_phone WHERE substr(e164, -?) = ? ORDER BY person_id',
            [tail.length, tail],
          ))
            r['person_id'] as int,
        ]);
      }
    }
    if (nameOrRole != null && nameOrRole.trim().isNotEmpty) {
      add(_personFts(nameOrRole));
      add(_personsOfPassages(_passageFts([nameOrRole], null, prefixLast: true)));
    }
    return loadPeople(order.take(limit).toList());
  }

  List<int> _personFts(String text) {
    if (!db.info.fts5) {
      _warnLikeFallbackOnce();
      try {
        return likeSearch(
          _db,
          table: 'person_fts',
          columns: personLikeColumns,
          texts: [text],
          limit: 10,
        );
      } on SqliteException catch (e) {
        log.log(retrievalLogTag, LogLevel.warn, 'person LIKE search failed: ${e.runtimeType} ${e.extendedResultCode}');
        return const [];
      }
    }
    final match = ftsOrQuery([text], prefixLast: true);
    if (match == null) return const [];
    try {
      return [
        for (final r in _db.select(
          'SELECT rowid AS id FROM person_fts WHERE person_fts MATCH ? ORDER BY bm25(person_fts), rowid LIMIT 10',
          [match],
        ))
          r['id'] as int,
      ];
    } on SqliteException catch (e) {
      log.log(retrievalLogTag, LogLevel.warn, 'person FTS failed: ${e.runtimeType} ${e.extendedResultCode}');
      return const [];
    }
  }

  List<int> _personsOfPassages(List<int> passageIds) {
    if (passageIds.isEmpty) return const [];
    final rows = _db.select(
      'SELECT p.id, c.person_id FROM passage p JOIN call c ON c.id = p.call_id WHERE p.id IN (SELECT value FROM json_each(?))',
      [jsonEncode(passageIds)],
    );
    final byPassage = {for (final r in rows) r['id'] as int: r['person_id'] as int};
    final out = <int>[];
    for (final id in passageIds) {
      final p = byPassage[id];
      if (p != null && !out.contains(p)) out.add(p);
    }
    return out;
  }

  /// Person cards in the order of [ids] (missing ids are skipped).
  List<PersonCard> loadPeople(List<int> ids, {Map<int, double> scores = const {}}) {
    if (ids.isEmpty) return [];
    final rows = _db.select(
      'SELECT id, ${personNameColumns()}, org, aliases_json, '
      'call_count, last_call_at, brief_json '
      'FROM person WHERE id IN (SELECT value FROM json_each(?))',
      [jsonEncode(ids)],
    );
    final byId = {for (final r in rows) r['id'] as int: r};
    return [
      for (final id in ids)
        if (byId[id] case final r?)
          PersonCard(
            personId: id,
            name: personShownName(r),
            nameSource: r['name_source'] as String,
            role: r['role'] as String?,
            org: r['org'] as String?,
            aliases: _decodeList(r['aliases_json'] as String?),
            callCount: r['call_count'] as int,
            lastCallAt: r['last_call_at'] as int?,
            brief: _decodeJson(r['brief_json'] as String?),
            score: scores[id] ?? 0,
          ),
    ];
  }

  // -------------------------------------------------------------------------
  // Fast path
  // -------------------------------------------------------------------------

  /// Keyword results at once (People first, then Passages); vector results
  /// merge in when the query embedding returns.
  FastSearch fast(String query, {int people = 5, int passages = SearchRequest.defaultK}) {
    final personIds = _personFts(query);
    final passageIds = _passageFts([query], null, prefixLast: true);
    final roleTerms = {...ftsTokens(query)};

    List<int> mergePeople(List<List<int>> lists) {
      final s = <int, double>{};
      for (final l in lists) {
        for (var i = 0; i < l.length; i++) {
          s[l[i]] = (s[l[i]] ?? 0) + 1 / (rrfK + i + 1);
        }
      }
      final ids = s.keys.toList()
        ..sort((a, b) {
          final c = s[b]!.compareTo(s[a]!);
          return c != 0 ? c : a.compareTo(b);
        });
      return ids.take(people).toList();
    }

    // Load passage rows once so we can both extract distinct personIds in
    // passageIds order and score the immediate passage results without an extra
    // round-trip to SQLite.
    final loadedById = <int, PassageHit>{};
    final fromPassages = <int>[];
    if (passageIds.isNotEmpty) {
      for (final p in _loadPassageRows(passageIds)) {
        loadedById[p.passageId] = p;
      }
      final seenP = <int>{};
      for (final id in passageIds) {
        final pid = loadedById[id]?.personId;
        if (pid != null && seenP.add(pid)) fromPassages.add(pid);
      }
    }

    final immediatePassages = _fusePreloaded(passageIds, const [], loadedById, roleTerms: roleTerms, k: passages);
    final immediate = FastSearchResult(
      people: loadPeople(mergePeople([personIds, fromPassages])),
      passages: immediatePassages,
      offline: false,
      withVectors: false,
    );

    // Everything below runs after an await: a Person may have been deleted
    // or marked Private meanwhile, so every row is read again, never taken
    // from the keyword snapshot above.
    ({Map<int, PassageHit> byId, List<int> people}) reload(List<int> ids) {
      final byId = <int, PassageHit>{};
      if (ids.isNotEmpty) {
        for (final p in _loadPassageRows(ids.toSet().toList())) {
          byId[p.passageId] = p;
        }
      }
      final seen = <int>{};
      final people = <int>[
        for (final id in ids)
          if (byId[id]?.personId case final pid? when seen.add(pid)) pid,
      ];
      return (byId: byId, people: people);
    }

    Future<FastSearchResult> merge() async {
      final q = await _embedQuery(query);
      if (q.vector == null) {
        final now = reload(passageIds);
        final kept = _fusePreloaded(passageIds, const [], now.byId, roleTerms: roleTerms, k: passages);
        _attachNeighbours(kept);
        return FastSearchResult(
          people: loadPeople(mergePeople([personIds, now.people])),
          passages: kept,
          offline: true,
          withVectors: false,
        );
      }
      final vp = (await index.knn(VectorKind.passage, q.vector!, listDepth)).where((h) => h.score > minVectorScore);
      final vPeople = (await index.knn(VectorKind.person, q.vector!, 10)).where((h) => h.score > minVectorScore);
      final vpIds = [for (final h in vp) h.id];
      final now = reload([...passageIds, ...vpIds]);
      final fused = _fusePreloaded(passageIds, vpIds, now.byId, roleTerms: roleTerms, k: passages);
      _attachNeighbours(fused);
      final fusedPeople = <int>[];
      final seenFp = <int>{};
      for (final h in fused) {
        if (seenFp.add(h.personId)) fusedPeople.add(h.personId);
      }
      final peopleIds = mergePeople([
        personIds,
        [for (final h in vPeople) h.id],
        fusedPeople,
      ]);
      return FastSearchResult(people: loadPeople(peopleIds), passages: fused, offline: false, withVectors: true);
    }

    _attachNeighbours(immediatePassages);
    return FastSearch(immediate: immediate, merged: merge());
  }

  List<PassageHit> _fusePreloaded(
    List<int> ftsIds,
    List<int> vecIds,
    Map<int, PassageHit> byId, {
    Set<String> roleTerms = const {},
    required int k,
  }) {
    final rrf = <int, double>{};
    final ftsRank = <int, int>{}, vecRank = <int, int>{};
    for (var i = 0; i < ftsIds.length; i++) {
      rrf[ftsIds[i]] = (rrf[ftsIds[i]] ?? 0) + 1 / (rrfK + i + 1);
      ftsRank[ftsIds[i]] = i + 1;
    }
    for (var i = 0; i < vecIds.length; i++) {
      rrf[vecIds[i]] = (rrf[vecIds[i]] ?? 0) + 1 / (rrfK + i + 1);
      vecRank[vecIds[i]] = i + 1;
    }
    if (rrf.isEmpty) return [];
    final hits = <PassageHit>[];
    for (final entry in rrf.entries) {
      final p = byId[entry.key];
      if (p == null) continue;
      var s = entry.value;
      if (roleTerms.isNotEmpty && _roleOrAliasMatch(p, roleTerms)) s *= roleBoost;
      hits.add(p.withScore(s, ftsRank[p.passageId], vecRank[p.passageId]));
    }
    hits.sort((a, b) {
      final c = b.score.compareTo(a.score);
      if (c != 0) return c;
      final t = b.callStartedAt.compareTo(a.callStartedAt);
      if (t != 0) return t;
      return a.passageId.compareTo(b.passageId);
    });
    final top = hits.length > k ? hits.sublist(0, k) : hits;
    return _attachEntities(top);
  }

  // -------------------------------------------------------------------------
  // search_notes
  // -------------------------------------------------------------------------

  Future<({List<NoteHit> hits, bool offline})> searchNotes(
    String query, {
    String? embeddingQuery,
    int? personId,
    int k = 5,
  }) async {
    Set<int>? candidates;
    if (personId != null) {
      candidates = {
        for (final r in _db.select(
          'SELECT ns.id FROM note_section ns JOIN note n ON n.id = ns.note_id WHERE n.person_id = ?',
          [personId],
        ))
          r['id'] as int,
      };
      if (candidates.isEmpty) return (hits: <NoteHit>[], offline: false);
    }
    final ftsIds = <int>[];
    if (!db.info.fts5) {
      _warnLikeFallbackOnce();
      try {
        ftsIds.addAll(
          likeSearch(
            _db,
            table: 'note_fts',
            columns: noteLikeColumns,
            texts: [query],
            candidates: candidates,
            limit: listDepth,
          ),
        );
      } on SqliteException catch (e) {
        log.log(retrievalLogTag, LogLevel.warn, 'note LIKE search failed: ${e.runtimeType} ${e.extendedResultCode}');
      }
    } else {
      final match = ftsOrQuery([query]);
      if (match != null) {
        try {
          if (candidates == null) {
            ftsIds.addAll([
              for (final r in _db.select(
                'SELECT rowid AS id FROM note_fts WHERE note_fts MATCH ? ORDER BY bm25(note_fts), rowid LIMIT $listDepth',
                [match],
              ))
                r['id'] as int,
            ]);
          } else {
            ftsIds.addAll(
              _ftsFilteredTopK(
                'SELECT rowid AS id, bm25(note_fts) AS s FROM note_fts WHERE note_fts MATCH ?',
                match,
                candidates,
                listDepth,
              ),
            );
          }
        } on SqliteException catch (e) {
          log.log(retrievalLogTag, LogLevel.warn, 'note FTS failed: ${e.runtimeType} ${e.extendedResultCode}');
        }
      }
    }
    final toEmbed = embeddingQuery ?? query;
    final q = await _embedQuery(toEmbed);
    final offline = q.vector == null && toEmbed.trim().isNotEmpty;
    final vecIds = q.vector == null
        ? const <int>[]
        : [
            for (final h in await index.knn(VectorKind.noteSection, q.vector!, listDepth, candidateIds: candidates))
              if (h.score > minVectorScore) h.id,
          ];
    final s = <int, double>{};
    for (final l in [ftsIds, vecIds]) {
      for (var i = 0; i < l.length; i++) {
        s[l[i]] = (s[l[i]] ?? 0) + 1 / (rrfK + i + 1);
      }
    }
    final ids = s.keys.toList()
      ..sort((a, b) {
        final c = s[b]!.compareTo(s[a]!);
        return c != 0 ? c : a.compareTo(b);
      });
    final top = ids.take(k).toList();
    if (top.isEmpty) return (hits: <NoteHit>[], offline: offline);
    final rows = _db.select(
      'SELECT ns.id, ns.note_id, ns.heading, ns.body, n.person_id, n.title FROM note_section ns '
      'JOIN note n ON n.id = ns.note_id WHERE ns.id IN (SELECT value FROM json_each(?))',
      [jsonEncode(top)],
    );
    final byId = {for (final r in rows) r['id'] as int: r};
    return (
      hits: [
        for (final id in top)
          if (byId[id] case final r?)
            NoteHit(
              sectionId: id,
              noteId: r['note_id'] as int,
              personId: r['person_id'] as int?,
              title: r['title'] as String?,
              heading: r['heading'] as String?,
              body: r['body'] as String,
              score: s[id]!,
            ),
      ],
      offline: offline,
    );
  }
}

extension on PassageHit {
  PassageHit withScore(double s, int? fts, int? vec) => PassageHit(
    passageId: passageId,
    callId: callId,
    personId: personId,
    personName: personName,
    personRole: personRole,
    personAliases: personAliases,
    callStartedAt: callStartedAt,
    idx: idx,
    tStartMs: tStartMs,
    tEndMs: tEndMs,
    textOriginal: textOriginal,
    rewriteEn: rewriteEn,
    keywordsEn: keywordsEn,
    entities: entities,
    score: s,
    ftsRank: fts,
    vectorRank: vec,
  );

  PassageHit withEntities(List<EntityRef> ents) => PassageHit(
    passageId: passageId,
    callId: callId,
    personId: personId,
    personName: personName,
    personRole: personRole,
    personAliases: personAliases,
    callStartedAt: callStartedAt,
    idx: idx,
    tStartMs: tStartMs,
    tEndMs: tEndMs,
    textOriginal: textOriginal,
    rewriteEn: rewriteEn,
    keywordsEn: keywordsEn,
    entities: ents,
    score: score,
    ftsRank: ftsRank,
    vectorRank: vectorRank,
  );
}

List<String> _decodeList(String? json) {
  if (json == null || json.isEmpty) return const [];
  try {
    final v = jsonDecode(json);
    return v is List ? [for (final x in v) '$x'] : const [];
  } catch (_) {
    return const [];
  }
}

Object? _decodeJson(String? json) {
  if (json == null || json.isEmpty) return null;
  try {
    return jsonDecode(json);
  } catch (_) {
    return null;
  }
}
