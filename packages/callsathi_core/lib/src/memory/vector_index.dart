/// The VectorIndex port (ADR-0008 amendment).
///
/// The BLOB column on each owner row is the source of truth:
///   passage.embedding, person.profile_vec, note_section.embedding
/// (normalised float32, little-endian). The index is derived from them.
///
/// Two adapters implement this port (in `src/retrieval/`):
/// - `SqliteVecIndex`: KNN in C through vec0 tables (passage_vec, person_vec,
///   note_vec) in the same encrypted file. It creates its vec0 tables and
///   their AFTER DELETE triggers itself.
/// - `BlobScanIndex`: exact dot products over the BLOBs in Dart.
///
/// Both are exact, so one contract test expects identical ids and order.
/// Only `search_calls` (and the fast path / search_notes) read vectors.
library;

import 'dart:typed_data';

enum VectorKind {
  passage('passage', 'embedding', 'passage_vec'),
  person('person', 'profile_vec', 'person_vec'),
  noteSection('note_section', 'embedding', 'note_vec');

  const VectorKind(this.ownerTable, this.blobColumn, this.vecTable);

  /// The owner table whose `id` is the vector's rowid.
  final String ownerTable;

  /// The BLOB column on the owner row (source of truth).
  final String blobColumn;

  /// The derived vec0 table (sqlite-vec adapter only).
  final String vecTable;
}

class VectorHit {
  const VectorHit(this.id, this.score);

  /// The owner row's id.
  final int id;

  /// Cosine similarity (dot product of normalised vectors), higher is closer.
  final double score;

  @override
  String toString() => 'VectorHit($id, ${score.toStringAsFixed(4)})';
}

abstract interface class VectorIndex {
  /// `sqlite-vec` or `blob-scan`; shown on the Debug screen.
  String get name;

  /// Why this adapter was chosen (e.g. "vec_version() failed: ...").
  String get reason;

  /// Called INSIDE the ingest transaction, right after the owner's BLOB
  /// column was written with the same vector. BlobScanIndex only invalidates
  /// its cache; SqliteVecIndex also writes the vec0 row.
  void upsert(VectorKind kind, int id, Float32List vector);

  /// Exact top-[k] by cosine similarity, best first; ties broken by lower id.
  /// With [candidateIds], only those owner rows are considered.
  Future<List<VectorHit>> knn(VectorKind kind, Float32List query, int k, {Iterable<int>? candidateIds});

  /// Rebuilds the derived index from the BLOB columns (no-op for BlobScanIndex
  /// apart from dropping its cache). Run at startup when vec0 is empty while
  /// BLOBs exist.
  Future<void> rebuild(VectorKind kind);

  /// Drops any in-memory cache (after deleting a Person).
  void evict();
}
