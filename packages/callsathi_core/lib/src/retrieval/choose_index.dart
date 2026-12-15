/// Picks the VectorIndex adapter at startup (ADR-0008 amendment,
/// "Choosing at startup").
library;

import '../memory/database.dart';
import '../memory/vector_index.dart';
import '../ports/ports.dart';
import 'blob_scan_index.dart';
import 'sqlite_vec_index.dart';

const vectorLogTag = 'CallSathiVector';

/// Returns [SqliteVecIndex] when sqlite-vec is loaded on [db] and
/// `vec_version()` works, otherwise [BlobScanIndex] with the reason.
///
/// - [extensionPath]: the sqlite-vec library (`libsqlite_vec.so` from
///   jniLibs, or `native/linux-x64/vec0.so`). It is registered as an auto
///   extension, which only reaches connections opened afterwards, so call
///   [registerSqliteVec] before `MemoryDatabase.open` (passing the path here
///   as well is harmless).
/// - [forceBlob]: mirrors `--dart-define=VECTOR_INDEX=blob`.
///
/// When vec0 is empty while BLOBs exist, or the app last ran on the
/// fallback, the vec0 tables are rebuilt before this returns. Falling back
/// drops the vec0 triggers so deletes never depend on the extension.
Future<VectorIndex> chooseVectorIndex(
  MemoryDatabase db, {
  String? extensionPath,
  bool forceBlob = false,
  int dimensions = 768,
  Log log = const NullLog(),
}) async {
  VectorIndex fallback(String reason) {
    dropVecTriggers(db);
    // A new value each time, so an engine rebuilding meanwhile does not
    // clear a fallback that came after its read.
    db.setMeta(vecIndexStaleMetaKey, '1:${DateTime.now().microsecondsSinceEpoch}');
    log.log(vectorLogTag, LogLevel.warn, 'using blob-scan: $reason');
    return BlobScanIndex(db, reason: reason, dimensions: dimensions);
  }

  if (forceBlob) return fallback('VECTOR_INDEX=blob is set');

  String? registerError;
  if (extensionPath != null) {
    try {
      registerSqliteVec(extensionPath);
    } catch (e) {
      registerError = 'could not load $extensionPath: $e';
    }
  }
  final probe = probeVecVersion(db);
  if (probe.version == null) {
    final why = registerError ??
        'vec_version() failed: ${probe.error}'
            '${extensionPath != null ? ' (register sqlite-vec before opening Memory)' : ''}';
    return fallback(why);
  }

  final SqliteVecIndex index;
  try {
    index = SqliteVecIndex.open(db, dimensions: dimensions, reason: 'sqlite-vec ${probe.version} loaded');
  } catch (e) {
    return fallback('vec0 setup failed: $e');
  }

  final staleMark = db.getMeta(vecIndexStaleMetaKey);
  final stale = staleMark != null && staleMark.startsWith('1');
  for (final kind in VectorKind.values) {
    final c = index.counts(kind);
    // Any drift, not only an empty vec0 (deletes made while another engine
    // ran without the vec0 triggers leave extra rows).
    if (stale || c.vec != c.blobs) {
      await index.rebuild(kind);
      log.log(vectorLogTag, LogLevel.info, 'rebuilt ${kind.vecTable} from ${c.blobs} BLOBs');
    }
  }
  if (stale) db.db.execute('DELETE FROM meta WHERE key = ? AND value = ?', [vecIndexStaleMetaKey, staleMark]);
  log.log(vectorLogTag, LogLevel.info, 'using sqlite-vec ${index.version} '
      '(person_id metadata: ${index.personMetadata ? 'yes' : 'no'})');
  return index;
}
