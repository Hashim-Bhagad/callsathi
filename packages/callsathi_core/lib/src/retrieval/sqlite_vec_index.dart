/// SqliteVecIndex: KNN in C through sqlite-vec `vec0` tables inside the same
/// encrypted Memory file (ADR-0008 and its amendment).
///
/// The BLOB columns stay the source of truth. This adapter keeps
/// `passage_vec`, `person_vec` and `note_vec` (rowid = owner id) in step with
/// them and creates their AFTER DELETE triggers itself, because a trigger
/// that names a vec0 table breaks every delete when sqlite-vec is not loaded.
/// [dropVecTriggers] removes them again when the app falls back.
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../memory/database.dart';
import '../memory/vector_index.dart';
import 'blob_scan_index.dart';
import 'vector_math.dart';

/// `meta` key set while vec0 may be out of step with the BLOBs (the app ran
/// on BlobScanIndex, so deletes and new vectors did not reach vec0).
const vecIndexStaleMetaKey = 'vector_index_stale';

final Set<String> _registered = {};

/// Registers sqlite-vec as an auto extension for every connection opened
/// AFTER this call (sqlite3_auto_extension). Idempotent per path.
///
/// Call this before `MemoryDatabase.open`: an already-open connection does
/// not get the extension. Throws when the library or its entry point is
/// missing.
void registerSqliteVec(String libraryPath) {
  if (_registered.contains(libraryPath)) return;
  final lib = DynamicLibrary.open(libraryPath);
  sqlite3.ensureExtensionLoaded(SqliteExtension.inLibrary(lib, 'sqlite3_vec_init'));
  _registered.add(libraryPath);
}

/// `vec_version()` on this connection, or the error.
({String? version, String? error}) probeVecVersion(MemoryDatabase mdb) {
  try {
    return (version: mdb.db.select('SELECT vec_version() AS v').first['v'] as String?, error: null);
  } on SqliteException catch (e) {
    return (version: null, error: e.message);
  }
}

/// Drops the vec0 triggers (no module needed). Used when falling back to
/// BlobScanIndex so deletes keep working without sqlite-vec.
void dropVecTriggers(MemoryDatabase mdb) {
  for (final t in _triggerNames) {
    mdb.db.execute('DROP TRIGGER IF EXISTS $t');
  }
}

const _triggerNames = ['passage_vec_ad', 'passage_vec_au_person', 'person_vec_ad', 'note_vec_ad'];

class SqliteVecIndex implements VectorIndex {
  SqliteVecIndex._(this._mdb, this.version, this.reason, this.dimensions, this.personMetadata, this._triggersInstalled);

  /// Creates (if needed) the vec0 tables and triggers. Throws
  /// [SqliteException] when sqlite-vec is not loaded on this connection.
  factory SqliteVecIndex.open(MemoryDatabase mdb, {int dimensions = 768, String? reason}) {
    final version = mdb.db.select('SELECT vec_version() AS v').first['v'] as String;
    final db = mdb.db;
    var personMetadata = true;
    try {
      db.execute('CREATE VIRTUAL TABLE IF NOT EXISTS passage_vec USING vec0('
          'embedding float[$dimensions] distance_metric=cosine, person_id integer)');
    } on SqliteException {
      // Older sqlite-vec without metadata columns.
      personMetadata = false;
      db.execute('CREATE VIRTUAL TABLE IF NOT EXISTS passage_vec USING vec0('
          'embedding float[$dimensions] distance_metric=cosine)');
    }
    if (personMetadata) {
      // The table may predate this build: check the column really exists.
      try {
        db.select('SELECT person_id FROM passage_vec LIMIT 0');
      } on SqliteException {
        personMetadata = false;
      }
    }
    db.execute('CREATE VIRTUAL TABLE IF NOT EXISTS person_vec USING vec0('
        'embedding float[$dimensions] distance_metric=cosine)');
    db.execute('CREATE VIRTUAL TABLE IF NOT EXISTS note_vec USING vec0('
        'embedding float[$dimensions] distance_metric=cosine)');

    db.execute('CREATE TRIGGER IF NOT EXISTS passage_vec_ad AFTER DELETE ON passage BEGIN '
        'DELETE FROM passage_vec WHERE rowid = old.id; END');
    if (personMetadata) {
      // A Person merge moves Passages; keep the metadata column in step.
      db.execute('CREATE TRIGGER IF NOT EXISTS passage_vec_au_person AFTER UPDATE OF person_id ON passage BEGIN '
          'UPDATE passage_vec SET person_id = coalesce(new.person_id, 0) WHERE rowid = new.id; END');
    }
    db.execute('CREATE TRIGGER IF NOT EXISTS person_vec_ad AFTER DELETE ON person BEGIN '
        'DELETE FROM person_vec WHERE rowid = old.id; END');
    db.execute('CREATE TRIGGER IF NOT EXISTS note_vec_ad AFTER DELETE ON note_section BEGIN '
        'DELETE FROM note_vec WHERE rowid = old.id; END');

    final triggersInstalled = ensureVectorGenTriggers(mdb);

    return SqliteVecIndex._(
        mdb, version, reason ?? 'sqlite-vec $version loaded', dimensions, personMetadata, triggersInstalled);
  }

  final MemoryDatabase _mdb;
  final bool _triggersInstalled;

  /// e.g. `v0.1.9`.
  final String version;
  final int dimensions;

  /// Whether `passage_vec` carries a `person_id` metadata column (NULL is
  /// stored as 0, since vec0 metadata columns reject NULL).
  final bool personMetadata;

  @override
  final String reason;

  @override
  String get name => 'sqlite-vec';

  /// Extra rows fetched beyond k, then rescored from the BLOBs in double
  /// precision so ids, order and scores match BlobScanIndex exactly.
  static const _slack = 8;

  @override
  void upsert(VectorKind kind, int id, Float32List vector) {
    if (vector.length != dimensions) {
      throw ArgumentError('vector has ${vector.length} dimensions, expected $dimensions');
    }
    final db = _mdb.db;
    db.execute('DELETE FROM ${kind.vecTable} WHERE rowid = ?', [id]);
    if (kind == VectorKind.passage && personMetadata) {
      db.execute(
        'INSERT INTO passage_vec(rowid, embedding, person_id) '
        'VALUES (?, ?, coalesce((SELECT person_id FROM passage WHERE id = ?), 0))',
        [id, vectorToBlob(vector), id],
      );
    } else {
      db.execute('INSERT INTO ${kind.vecTable}(rowid, embedding) VALUES (?, ?)', [id, vectorToBlob(vector)]);
    }
    if (!_triggersInstalled) bumpVectorGen(_mdb, kind);
  }

  @override
  Future<List<VectorHit>> knn(VectorKind kind, Float32List query, int k, {Iterable<int>? candidateIds}) async {
    if (k <= 0 || query.length != dimensions) return const [];
    if (candidateIds != null) {
      // sqlite-vec does not index `rowid IN (SELECT value FROM json_each(?))`
      // inside vec0, turning filtered KNN into a full scan + repeated subquery
      // checks (200-400 ms at 20k). Streaming the candidate BLOBs directly from
      // the owner table by PRIMARY KEY is exact and orders of magnitude faster.
      return _scanCandidates(kind, query, k, candidateIds);
    }
    final rows = _mdb.db.select(
      'SELECT rowid AS id FROM ${kind.vecTable} WHERE embedding MATCH ? AND k = ?',
      [vectorToBlob(query), k + _slack],
    );
    if (rows.isEmpty) return const [];
    final ids = [for (final r in rows) r['id'] as int];
    final q64 = widenQuery(query);
    final blobs = _mdb.db.select(
      'SELECT id, ${kind.blobColumn} AS v FROM ${kind.ownerTable} '
      'WHERE id IN (SELECT value FROM json_each(?)) AND ${kind.blobColumn} IS NOT NULL',
      [jsonEncode(ids)],
    );
    final hits = [
      for (final r in blobs) VectorHit(r['id'] as int, dotProduct64(float32ViewOf(r['v'] as Uint8List), q64)),
    ]..sort(compareHits);
    return hits.length > k ? hits.sublist(0, k) : hits;
  }

  List<VectorHit> _scanCandidates(VectorKind kind, Float32List query, int k, Iterable<int> candidateIds) {
    final ids = candidateIds.toSet().toList();
    if (ids.isEmpty) return const [];
    final q64 = widenQuery(query);
    final collector = TopKCollector(k < ids.length ? k : ids.length);
    final stmt = _mdb.db.prepare(
      'SELECT id, ${kind.blobColumn} AS v FROM ${kind.ownerTable} '
      'WHERE id IN (SELECT value FROM json_each(?)) AND ${kind.blobColumn} IS NOT NULL AND length(${kind.blobColumn}) = ?',
    );
    try {
      final cursor = stmt.selectCursor([jsonEncode(ids), dimensions * 4]);
      while (cursor.moveNext()) {
        final r = cursor.current;
        collector.add(r['id'] as int, dotProduct64(float32ViewOf(r['v'] as Uint8List), q64));
      }
    } finally {
      stmt.close();
    }
    return collector.toHits();
  }

  @override
  Future<void> rebuild(VectorKind kind) async {
    final db = _mdb.db;
    final cols = kind == VectorKind.passage && personMetadata ? 'rowid, embedding, person_id' : 'rowid, embedding';
    final sel = kind == VectorKind.passage && personMetadata
        ? 'id, ${kind.blobColumn}, coalesce(person_id, 0)'
        : 'id, ${kind.blobColumn}';
    final inTx = !db.autocommit;
    if (!inTx) db.execute('BEGIN IMMEDIATE');
    try {
      db.execute('DELETE FROM ${kind.vecTable}');
      db.execute('INSERT INTO ${kind.vecTable}($cols) SELECT $sel FROM ${kind.ownerTable} '
          'WHERE ${kind.blobColumn} IS NOT NULL AND length(${kind.blobColumn}) = ${dimensions * 4}');
      if (!inTx) db.execute('COMMIT');
    } catch (_) {
      if (!inTx && !db.autocommit) db.execute('ROLLBACK');
      rethrow;
    }
  }

  /// Rows in the vec0 table and BLOBs on the owner table.
  ({int vec, int blobs}) counts(VectorKind kind) {
    final v = _mdb.db.select('SELECT count(*) AS n FROM ${kind.vecTable}').first['n'] as int;
    final b = _mdb.db
        .select('SELECT count(*) AS n FROM ${kind.ownerTable} WHERE ${kind.blobColumn} IS NOT NULL')
        .first['n'] as int;
    return (vec: v, blobs: b);
  }

  @override
  void evict() {}
}
