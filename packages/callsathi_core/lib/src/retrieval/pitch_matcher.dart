/// Pitch mode (SPEC story 46, FINAL_PLAN "Pitch mode"): each final segment of
/// the live transcript is matched against the User's pitch Note sections, FTS
/// first and vectors at most every 3 s, and the best section is highlighted.
///
/// Pitch Notes are few (tens of sections), so the matcher loads them once per
/// Call and keeps their embeddings in memory. It never writes.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../agent/scope.dart' show OffScope, hasCode, offScope;
import '../memory/database.dart';
import '../ports/ports.dart';
import 'fts_query.dart';
import 'like_search.dart';
import 'vector_math.dart';

/// One section of a pitch Note.
class PitchSection {
  const PitchSection({required this.id, required this.noteId, this.title, this.heading, required this.body});
  final int id;
  final int noteId;
  final String? title;
  final String? heading;
  final String body;
}

enum PitchMatchVia { keywords, meaning }

class PitchMatch {
  const PitchMatch(this.section, this.via, this.score);
  final PitchSection section;
  final PitchMatchVia via;

  /// Keywords: distinct segment words found in the section. Meaning: cosine.
  final double score;
}

class PitchMatcher {
  PitchMatcher(
    this._m, {
    required this.clock,
    this.embeddings,
    this.personId,
    this.vectorEvery = const Duration(seconds: 3),
    this.minWords = 2,
    this.minCosine = 0.45,
    this.log = const NullLog(),
  });

  final MemoryDatabase _m;
  final Clock clock;

  /// Null when offline or without a key: keyword matching only.
  final EmbeddingApi? embeddings;

  /// The Person on the call. Their pitch Notes and the general ones are used.
  final int? personId;
  final Duration vectorEvery;

  /// A keyword match needs this many distinct shared words (one is enough
  /// when the segment has only one word to search), so a single common word
  /// never moves the highlight.
  final int minWords;
  final double minCosine;
  final Log log;

  static const _tag = 'CallSathiPitch';

  /// The query instruction for Qwen3: a customer's words to a pitch section.
  static const queryInstruction =
      "Instruct: Given what a customer just said on a sales call, retrieve the section of the seller's pitch notes that answers it\nQuery: ";

  late final List<PitchSection> sections = _load();
  late final Map<int, Float32List> _vectors = _loadVectors();
  int? _lastVectorAt;
  bool _loggedLikeFallback = false;

  /// The highlighted section, if any.
  PitchMatch? current;

  bool get hasPitch => sections.isNotEmpty;

  List<PitchSection> _load() => [
    for (final r in _m.db.select(
      "SELECT ns.id, ns.note_id, ns.heading, ns.body, n.title FROM note_section ns JOIN note n ON n.id = ns.note_id "
      "WHERE n.kind = 'pitch' AND (n.person_id IS NULL OR n.person_id = ?) ORDER BY n.updated_at DESC, ns.idx",
      [personId],
    ))
      if (!_notAPitch(r['heading'] as String?, r['body'] as String))
        PitchSection(
        id: r['id'] as int,
        noteId: r['note_id'] as int,
        title: r['title'] as String?,
        heading: r['heading'] as String?,
        body: r['body'] as String,
      ),
  ];

  /// An interview answer or program code, kept in a pitch Note.
  static bool _notAPitch(String? heading, String body) =>
      hasCode(body) ||
      switch (offScope(heading ?? '', heard: true)) {
        OffScope.study || OffScope.code => true,
        _ => false,
      };

  Map<int, Float32List> _loadVectors() {
    if (sections.isEmpty) return const {};
    final out = <int, Float32List>{};
    for (final r in _m.db.select(
      'SELECT id, embedding FROM note_section WHERE embedding IS NOT NULL AND id IN (SELECT value FROM json_each(?))',
      [
        jsonEncode([for (final s in sections) s.id]),
      ],
    )) {
      out[r['id'] as int] = Float32List.fromList(float32ViewOf(r['embedding'] as Uint8List));
    }
    return out;
  }

  /// Matches one final segment and returns the section to highlight (the
  /// previous one when nothing new matches). With [remember] off the caller
  /// owns the highlight and can discard stale results before committing them.
  Future<PitchMatch?> onFinalSegment(String text, {bool remember = true}) async {
    final match = await _match(text);
    if (!remember) return match;
    if (match != null) current = match;
    return current;
  }

  /// "No.", "Okay sir": a reply, about no section at all.
  static const _replies = {
    'no', 'nope', 'nah', 'nahi', 'nahin', 'na', 'yes', 'yeah', 'yep', 'ok', 'okay', 'okk', 'haan', 'han', 'ha', 'haanji', 'hanji', 'ji', 'hmm', 'hm',
    'accha', 'acha', 'achha', 'theek', 'thik', 'sahi', 'right', 'sure', 'fine', 'good', 'great', 'nice', 'thanks', 'thank', 'hello', 'hi',
    'sir', 'madam', 'bhai', 'bhaiya', 'bilkul',
    'नहीं', 'नही', 'ना', 'हाँ', 'हां', 'जी', 'ठीक', 'अच्छा', 'सही', 'ओके', 'हम्म', 'सर', 'भाई', 'बिल्कुल', //
  };
  static const _withReply = {'hai', 'है', 'you'};
  static bool _isFiller(String w) => _replies.contains(w) || isWeakWord(w);

  Future<PitchMatch?> _match(String text) async {
    if (sections.isEmpty || text.trim().isEmpty) return null;
    if (ftsTokens(text, dropStopWords: false).every((w) => _replies.contains(w) || _withReply.contains(w))) return null;
    // Pitch mode helps to sell. In an interview or a test it shows nothing,
    // also when the answers were written into the Notes beforehand.
    if (offScope(text, heard: true) case OffScope.study || OffScope.code) return null;
    final byWords = _keywords(text);
    if (byWords != null) return byWords;
    final api = embeddings;
    final now = clock.nowMs();
    if (api == null ||
        _vectors.isEmpty ||
        (_lastVectorAt != null && now - _lastVectorAt! < vectorEvery.inMilliseconds)) {
      return null;
    }
    _lastVectorAt = now;
    try {
      final q = (await api.embed(['$queryInstruction$text'], timeout: const Duration(seconds: 2))).single;
      PitchMatch? best;
      for (final s in sections) {
        final v = _vectors[s.id];
        if (v == null || v.length != q.length) continue;
        final c = dotProduct(q, v);
        if (c >= minCosine && (best == null || c > best.score)) best = PitchMatch(s, PitchMatchVia.meaning, c);
      }
      return best;
    } catch (e) {
      // Offline or slow: keywords keep working.
      log.log(_tag, LogLevel.info, 'pitch vector match skipped: ${e.runtimeType}');
    }
    return null;
  }

  PitchMatch? _keywords(String text) {
    final words = ftsTokens(text);
    if (words.every(_isFiller)) return null;
    final Map<int, int> count;
    if (!_m.info.fts5) {
      if (!_loggedLikeFallback) {
        _loggedLikeFallback = true;
        log.log(_tag, LogLevel.warn, 'FTS5 unavailable; using LIKE pitch fallback');
      }
      try {
        count = likeWordCounts(
          _m.db,
          table: 'note_fts',
          columns: const ['heading', 'body'],
          terms: words,
          candidateIds: [for (final s in sections) s.id],
        );
      } on SqliteException catch (e) {
        log.log(_tag, LogLevel.warn, 'pitch LIKE search failed: ${e.runtimeType} ${e.extendedResultCode}');
        return null;
      }
    } else {
      final ids = jsonEncode([for (final s in sections) s.id]);
      count = <int, int>{};
      for (final w in words) {
        try {
          for (final r in _m.db.select(
            'SELECT rowid AS id FROM note_fts WHERE note_fts MATCH ? AND rowid IN (SELECT value FROM json_each(?))',
            [quoteFts(w), ids],
          )) {
            final id = r['id'] as int;
            count[id] = (count[id] ?? 0) + 1;
          }
        } on SqliteException catch (e) {
          log.log(_tag, LogLevel.warn, 'pitch FTS failed: ${e.runtimeType} ${e.extendedResultCode}');
          return null;
        }
      }
    }
    final need = words.length == 1 ? 1 : minWords;
    PitchMatch? best;
    for (final s in sections) {
      final n = count[s.id] ?? 0;
      // Sections are in display order, so the first of equals wins.
      if (n >= need && (best == null || n > best.score)) best = PitchMatch(s, PitchMatchVia.keywords, n.toDouble());
    }
    return best;
  }
}
