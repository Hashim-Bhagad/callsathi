/// Ranked LIKE keyword search over plain `*_fts` rowid tables when SQLite
/// FTS5 is not compiled in (SPEC ID-M-15).
///
/// Uses [ftsTokens] from `fts_query.dart` so tokenization and stop-word removal
/// match FTS5 queries. Unlike FTS5 BM25, LIKE does substring matching without
/// Porter stemming, IDF weighting, or document-length normalisation, and is
/// case-insensitive for ASCII letters only.
library;

import 'dart:convert';

import 'package:sqlite3/sqlite3.dart';

import 'fts_query.dart';

typedef LikeColumn = ({String name, double weight});

/// Column weights matching `bm25(passage_fts, 1.0, 2.0, 1.0, 1.0)`.
const List<LikeColumn> passageLikeColumns = [
  (name: 'rewrite_en', weight: 1.0),
  (name: 'keywords_en', weight: 2.0),
  (name: 'person_text', weight: 1.0),
  (name: 'text_original', weight: 1.0),
];

/// Column weights matching `bm25(person_fts)`.
const List<LikeColumn> personLikeColumns = [
  (name: 'display_name', weight: 1.0),
  (name: 'role', weight: 1.0),
  (name: 'org', weight: 1.0),
  (name: 'aliases', weight: 1.0),
  (name: 'profile_text', weight: 1.0),
];

/// Column weights matching `bm25(note_fts)`.
const List<LikeColumn> noteLikeColumns = [
  (name: 'heading', weight: 1.0),
  (name: 'body', weight: 1.0),
];

/// Maximum number of distinct query terms scored in one LIKE statement.
const int likeMaxTerms = 12;

final _identRe = RegExp(r'^[a-zA-Z_][a-zA-Z0-9_]*$');

/// Escapes SQL LIKE wildcards (`\`, `%`, `_`) for use with `ESCAPE '\'`.
String escapeLike(String s) => s.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

/// Distinct lower-cased tokens across [texts] using [ftsTokens], capped at
/// [maxTerms].
List<String> likeTerms(Iterable<String> texts, {int maxTerms = likeMaxTerms}) {
  if (maxTerms <= 0) return const [];
  final seen = <String>{};
  final out = <String>[];
  for (final t in texts) {
    for (final w in ftsTokens(t)) {
      if (seen.add(w)) {
        out.add(w);
        if (out.length >= maxTerms) return out;
      }
    }
  }
  return out;
}

/// Ranked keyword search over a plain `*_fts` rowid table.
///
/// Each row scores `sum over terms of max over columns of weight * (col LIKE '%term%' ESCAPE '\')`.
/// Rows with `score > 0` are returned in `score DESC, rowid ASC` order up to
/// [limit]. When [candidates] is provided, only rowids in that set are scanned.
List<int> likeSearch(
  Database db, {
  required String table,
  required List<LikeColumn> columns,
  required Iterable<String> texts,
  Set<int>? candidates,
  required int limit,
  int maxTerms = likeMaxTerms,
}) {
  if (limit <= 0 || columns.isEmpty) return const [];
  if (candidates != null && candidates.isEmpty) return const [];
  _checkIdent(table);
  for (final c in columns) {
    _checkIdent(c.name);
  }

  final terms = likeTerms(texts, maxTerms: maxTerms);
  if (terms.isEmpty) return const [];

  final args = <Object?>[
    for (final t in terms) '%${escapeLike(t)}%',
  ];

  final termExprs = <String>[];
  for (var i = 0; i < terms.length; i++) {
    final p = '?${i + 1}';
    final colExprs = [
      for (final c in columns) "CASE WHEN ${c.name} LIKE $p ESCAPE '\\' THEN ${c.weight} ELSE 0.0 END",
    ];
    termExprs.add(colExprs.length == 1 ? colExprs.single : 'max(${colExprs.join(', ')})');
  }

  final whereBuf = StringBuffer();
  if (candidates != null) {
    args.add(jsonEncode(candidates.toList()));
    whereBuf.write(' WHERE rowid IN (SELECT value FROM json_each(?${args.length}))');
  }
  args.add(limit);
  final limitParam = '?${args.length}';

  final sql =
      'SELECT id FROM ('
      'SELECT rowid AS id, (${termExprs.join(' + ')}) AS score '
      'FROM $table$whereBuf'
      ') WHERE score > 0 '
      'ORDER BY score DESC, id ASC '
      'LIMIT $limitParam';

  final rows = db.select(sql, args);
  return [for (final r in rows) r['id'] as int];
}

/// Counts how many distinct [terms] match each row in [table] (across any of
/// [columns]) restricted to [candidateIds].
Map<int, int> likeWordCounts(
  Database db, {
  required String table,
  required List<String> columns,
  required List<String> terms,
  required Iterable<int> candidateIds,
  int maxTerms = likeMaxTerms,
}) {
  if (columns.isEmpty || terms.isEmpty || maxTerms <= 0) return const {};
  final ids = candidateIds.toList();
  if (ids.isEmpty) return const {};
  _checkIdent(table);
  for (final c in columns) {
    _checkIdent(c);
  }

  final capped = terms.length > maxTerms ? terms.sublist(0, maxTerms) : terms;
  final args = <Object?>[
    for (final t in capped) '%${escapeLike(t)}%',
    jsonEncode(ids),
  ];
  final idsParam = '?${args.length}';

  final termExprs = <String>[];
  for (var i = 0; i < capped.length; i++) {
    final p = '?${i + 1}';
    final cond = [for (final c in columns) "$c LIKE $p ESCAPE '\\'"].join(' OR ');
    termExprs.add('(CASE WHEN ($cond) THEN 1 ELSE 0 END)');
  }

  final sql =
      'SELECT id, count FROM ('
      'SELECT rowid AS id, (${termExprs.join(' + ')}) AS count '
      'FROM $table WHERE rowid IN (SELECT value FROM json_each($idsParam))'
      ') WHERE count > 0';

  return {
    for (final r in db.select(sql, args)) r['id'] as int: r['count'] as int,
  };
}

void _checkIdent(String name) {
  if (!_identRe.hasMatch(name)) {
    throw ArgumentError.value(name, 'name', 'invalid SQL identifier');
  }
}
