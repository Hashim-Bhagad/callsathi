library;

import 'database.dart';

/// Runs [body] in a transaction unless one is already open on this connection
/// (the frozen [MemoryDatabase.transaction] uses BEGIN IMMEDIATE, which cannot
/// nest).
T inTx<T>(MemoryDatabase m, T Function() body) => m.db.autocommit ? m.transaction(body) : body();

/// Runs [body] inside one read transaction (BEGIN DEFERRED), so every read
/// in it sees the same snapshot: another engine's delete cannot land between
/// two of them. Inside an open transaction it just runs [body].
T readSnapshot<T>(MemoryDatabase m, T Function() body) {
  if (!m.db.autocommit) return body();
  m.db.execute('BEGIN DEFERRED');
  try {
    return body();
  } finally {
    if (!m.db.autocommit) m.db.execute('COMMIT');
  }
}

const String _ingestRevSeqKey = 'ingest_rev_seq';

/// The next value for `call.ingest_rev`, from a counter in `meta` that only
/// grows. SQLite can reuse the row id of a deleted Call, so a rev is never
/// handed out twice: a late job result for a deleted Call can never match a
/// new Call that got the same id. Call inside a transaction.
int nextIngestRev(MemoryDatabase m) {
  final stored = int.tryParse(m.getMeta(_ingestRevSeqKey) ?? '') ?? 0;
  final maxRev = (m.db.select('SELECT max(ingest_rev) AS r FROM call').first['r'] as int?) ?? 0;
  final next = (stored > maxRev ? stored : maxRev) + 1;
  m.setMeta(_ingestRevSeqKey, '$next');
  return next;
}
