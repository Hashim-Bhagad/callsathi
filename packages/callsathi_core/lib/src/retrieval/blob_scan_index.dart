/// BlobScanIndex: exact dot products over the BLOB columns, in Dart
/// (ADR-0008 amendment, the fallback adapter).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../memory/database.dart';
import '../memory/vector_index.dart';
import 'vector_math.dart';

/// `meta` key holding the monotonic write generation for one [VectorKind].
/// Incremented in the writer's transaction whenever a BLOB in that owner table
/// is inserted, replaced, cleared, or deleted, so separate connections (app UI,
/// Guard, overlay) detect stale caches in one primary-key lookup.
String vectorGenMetaKey(VectorKind kind) => 'vector_gen:${kind.ownerTable}';

const _vecGenTriggerNames = [
  'vector_gen_passage_ai',
  'vector_gen_passage_au',
  'vector_gen_passage_ad',
  'vector_gen_person_ai',
  'vector_gen_person_au',
  'vector_gen_person_ad',
  'vector_gen_note_section_ai',
  'vector_gen_note_section_au',
  'vector_gen_note_section_ad',
];

const _vecGenTriggerListSql =
    "'vector_gen_passage_ai','vector_gen_passage_au','vector_gen_passage_ad',"
    "'vector_gen_person_ai','vector_gen_person_au','vector_gen_person_ad',"
    "'vector_gen_note_section_ai','vector_gen_note_section_au','vector_gen_note_section_ad'";

/// Ensures the lightweight `vector_gen_*` triggers exist on `passage`,
/// `person` and `note_section`. Schema v4 creates them; this is a safety net
/// for a database whose triggers were dropped by hand. They only update
/// `meta`, so they never depend on sqlite-vec and are left intact by
/// `dropVecTriggers`.
///
/// Checks `sqlite_master` with a pure read first so already-initialized
/// databases take no write lock on open. Returns `false` only if the database
/// is read-only and cannot install missing triggers.
bool ensureVectorGenTriggers(MemoryDatabase mdb) {
  final db = mdb.db;
  final existing = db
      .select("SELECT count(*) AS n FROM sqlite_master WHERE type = 'trigger' AND name IN ($_vecGenTriggerListSql)")
      .first['n'] as int;
  if (existing == _vecGenTriggerNames.length) return true;

  final inTx = !db.autocommit;
  if (!inTx) db.execute('BEGIN IMMEDIATE');
  try {
    for (final kind in VectorKind.values) {
      final t = kind.ownerTable;
      final c = kind.blobColumn;
      final k = vectorGenMetaKey(kind);
      final bump =
          "INSERT INTO meta(key, value) VALUES ('$k', '1') "
          'ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT);';
      db.execute(
        'CREATE TRIGGER IF NOT EXISTS vector_gen_${t}_ai AFTER INSERT ON $t '
        'WHEN NEW.$c IS NOT NULL BEGIN $bump END',
      );
      db.execute(
        'CREATE TRIGGER IF NOT EXISTS vector_gen_${t}_au AFTER UPDATE OF $c ON $t '
        'WHEN OLD.$c IS NOT NULL OR NEW.$c IS NOT NULL BEGIN $bump END',
      );
      db.execute(
        'CREATE TRIGGER IF NOT EXISTS vector_gen_${t}_ad AFTER DELETE ON $t '
        'WHEN OLD.$c IS NOT NULL BEGIN $bump END',
      );
    }
    if (!inTx) db.execute('COMMIT');
    return true;
  } on SqliteException catch (e) {
    if (!inTx && !db.autocommit) db.execute('ROLLBACK');
    if (e.resultCode == SqlError.SQLITE_READONLY) return false;
    rethrow;
  } catch (_) {
    if (!inTx && !db.autocommit) db.execute('ROLLBACK');
    rethrow;
  }
}

/// Atomically bumps the `meta` generation counter for [kind]. Normally driven
/// by the `vector_gen_*` triggers; used as a fallback if triggers are absent.
void bumpVectorGen(MemoryDatabase mdb, VectorKind kind) {
  mdb.db.execute(
    "INSERT INTO meta(key, value) VALUES (?, '1') "
    'ON CONFLICT(key) DO UPDATE SET value = CAST(COALESCE(CAST(value AS INTEGER), 0) + 1 AS TEXT)',
    [vectorGenMetaKey(kind)],
  );
}

/// How long an idle background scan worker stays alive before shutting itself
/// down to release cached vector memory (and allow test processes to exit).
const _workerIdleTimeout = Duration(seconds: 2);

/// Chunks streamed into the worker isolate during load (1024 * 3 KB = 3 MB).
const _streamChunkRows = 1024;

class BlobScanIndex implements VectorIndex {
  BlobScanIndex(
    this._mdb, {
    this.reason = 'chosen',
    this.dimensions = 768,
    this.isolateAbove = 10000,
    this.fullScanMax = 20000,
    this.scanRowsMax = 40000,
    int Function()? nowMs,
  })  : _nowMs = nowMs ?? _wallMs,
        _triggersInstalled = ensureVectorGenTriggers(_mdb);

  static int _wallMs() => DateTime.now().millisecondsSinceEpoch;
  static const _dayMs = 24 * 60 * 60 * 1000;

  final MemoryDatabase _mdb;
  final int dimensions;
  final bool _triggersInstalled;

  /// Scans with more vectors than this run in a background worker isolate.
  final int isolateAbove;

  /// ADR-0008: tested to 20,000 Passages (about 60 MB). Above this many, a
  /// full Passage scan covers the last 12 months of Calls only, so memory
  /// stays bounded. Candidate scans (from a SQL filter) are never capped.
  final int fullScanMax;

  /// A full scan never loads more than this many vectors (about 120 MB),
  /// even when 12 months hold more (100 calls a day): the newest win.
  final int scanRowsMax;
  final int Function() _nowMs;

  @override
  final String reason;

  @override
  String get name => 'blob-scan';

  /// Number of full BLOB reloads from SQLite performed by this instance
  /// (diagnostics and tests).
  int get reloadCount => _reloadCount;
  int _reloadCount = 0;

  final Map<VectorKind, _KindCache> _cache = {};
  final Map<VectorKind, String> _workerSigs = {};
  _ScanWorker? _worker;
  Future<_ScanWorker>? _spawning;

  @override
  void upsert(VectorKind kind, int id, Float32List vector) {
    // Triggers already bump the meta generation on the preceding BLOB write;
    // bump explicitly only if triggers could not be installed.
    if (!_triggersInstalled) bumpVectorGen(_mdb, kind);
    _cache.remove(kind);
    if (_workerSigs.remove(kind) != null) {
      _worker?.drop(kind.index);
    }
  }

  @override
  Future<List<VectorHit>> knn(VectorKind kind, Float32List query, int k, {Iterable<int>? candidateIds}) async {
    if (k <= 0 || query.length != dimensions) return const [];
    if (candidateIds != null) return _scanCandidates(kind, query, k, candidateIds);

    final base = _signature(kind);
    final sinceMs = _sinceFor(kind, base);
    // The window moves once a day, so a cached set reloads at most daily.
    final sig = sinceMs == null ? base : '$base|since:${sinceMs ~/ _dayMs}';

    // Fast path: cache hit on local or worker cache using the per-kind
    // generation counter in `meta` (one O(1) primary-key lookup).
    final localCached = _cache[kind];
    if (localCached != null && localCached.signature == sig) {
      if (localCached.ids.isEmpty) return const [];
      return scanTopK(localCached.flat, localCached.ids, dimensions, query, k);
    }
    if (_workerSigs[kind] == sig && _worker != null && !_worker!.maybeExpired) {
      try {
        return await _worker!.scan(kind.index, query, k);
      } on _WorkerExited {
        _worker = null;
        _workerSigs.clear();
      }
    }

    // Cache miss: count valid embeddings once and load into local cache or worker.
    // Even inside 12 months a busy year can hold far more than fits in
    // memory: at most scanRowsMax rows load, the newest first.
    final inWindow = _validCount(kind, sinceMs: sinceMs);
    final validCount = inWindow > scanRowsMax ? scanRowsMax : inWindow;
    if (validCount == 0) {
      _cache[kind] = _KindCache(sig, Int64List(0), Float32List(0));
      if (_workerSigs.remove(kind) != null) _worker?.drop(kind.index);
      return const [];
    }

    final meta = _KindMeta(validCount, sig, sinceMs);
    if (meta.count > isolateAbove) {
      // Keep large vector sets ONLY in the worker isolate (single copy in RAM,
      // zero per-query isolate serialization copy).
      _cache.remove(kind);
      return _knnInWorker(kind, meta, query, k);
    }

    if (_workerSigs.remove(kind) != null) _worker?.drop(kind.index);
    final cache = _loadLocal(kind, meta);
    return scanTopK(cache.flat, cache.ids, dimensions, query, k);
  }

  @override
  Future<void> rebuild(VectorKind kind) async {
    _cache.remove(kind);
    if (_workerSigs.remove(kind) != null) _worker?.drop(kind.index);
  }

  @override
  void evict() {
    _cache.clear();
    _workerSigs.clear();
    _worker?.shutdown();
    _worker = null;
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
        final id = r['id'] as int;
        final v = float32ViewOf(r['v'] as Uint8List);
        collector.add(id, dotProduct64(v, q64));
      }
    } finally {
      stmt.close();
    }
    return collector.toHits();
  }

  _KindCache _loadLocal(VectorKind kind, _KindMeta meta) {
    final cached = _cache[kind];
    if (cached != null && cached.signature == meta.signature) return cached;

    _reloadCount++;
    final bytesPerVec = dimensions * 4;
    final ids = Int64List(meta.count);
    final flat = Float32List(meta.count * dimensions);
    final flatBytes = flat.buffer.asUint8List();

    final stmt = _mdb.db.prepare(
      'SELECT id, ${kind.blobColumn} AS v FROM ${kind.ownerTable} WHERE ${_validWhere(kind, meta.sinceMs)} ${_order(meta.sinceMs)}',
    );
    var r = 0;
    try {
      final cursor = stmt.selectCursor(_validArgs(meta.sinceMs));
      while (cursor.moveNext() && r < meta.count) {
        final row = cursor.current;
        ids[r] = row['id'] as int;
        final blob = row['v'] as Uint8List;
        flatBytes.setRange(r * bytesPerVec, (r + 1) * bytesPerVec, blob);
        r++;
      }
    } finally {
      stmt.close();
    }
    final finalIds = r == meta.count ? ids : Int64List.sublistView(ids, 0, r);
    final finalFlat = r == meta.count ? flat : Float32List.sublistView(flat, 0, r * dimensions);
    return _cache[kind] = _KindCache(meta.signature, finalIds, finalFlat);
  }

  Future<List<VectorHit>> _knnInWorker(VectorKind kind, _KindMeta meta, Float32List query, int k) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      var worker = _worker;
      if (worker == null || worker.maybeExpired) {
        // Two queries at once share one spawn, never two isolates.
        final old = worker;
        worker = await (_spawning ??= () async {
          old?.shutdown();
          try {
            final w = await _ScanWorker.spawn();
            _worker = w;
            _workerSigs.clear();
            return w;
          } finally {
            _spawning = null;
          }
        }());
      }
      try {
        if (_workerSigs[kind] != meta.signature) {
          await _streamToWorker(worker, kind, meta);
          _workerSigs[kind] = meta.signature;
        }
        return await worker.scan(kind.index, query, k);
      } on _WorkerExited {
        // Worker closed on idle timeout right before our message; retry once.
        _worker = null;
        _workerSigs.clear();
      }
    }
    // Fallback if worker could not stay alive.
    final cache = _loadLocal(kind, meta);
    return scanTopK(cache.flat, cache.ids, dimensions, query, k);
  }

  /// Streams BLOBs from SQLite into the worker in 3 MiB chunks so peak RSS
  /// stays close to 1x the vector table instead of 3-4x.
  Future<void> _streamToWorker(_ScanWorker worker, VectorKind kind, _KindMeta meta) async {
    _reloadCount++;
    final bytesPerVec = dimensions * 4;
    final total = meta.count;
    worker.beginLoad(kind.index, total, dimensions);

    final stmt = _mdb.db.prepare(
      'SELECT id, ${kind.blobColumn} AS v FROM ${kind.ownerTable} WHERE ${_validWhere(kind, meta.sinceMs)} ${_order(meta.sinceMs)}',
    );
    try {
      final chunkIds = Int64List(_streamChunkRows);
      final chunkBytes = Uint8List(_streamChunkRows * bytesPerVec);
      var offset = 0;
      var inChunk = 0;
      final cursor = stmt.selectCursor(_validArgs(meta.sinceMs));
      while (cursor.moveNext() && offset + inChunk < total) {
        final row = cursor.current;
        chunkIds[inChunk] = row['id'] as int;
        final blob = row['v'] as Uint8List;
        chunkBytes.setRange(inChunk * bytesPerVec, (inChunk + 1) * bytesPerVec, blob);
        inChunk++;
        if (inChunk == _streamChunkRows) {
          worker.sendChunk(
            kind.index,
            offset,
            inChunk,
            TransferableTypedData.fromList([chunkIds.buffer.asUint8List(0, inChunk * 8)]),
            TransferableTypedData.fromList([Uint8List.sublistView(chunkBytes, 0, inChunk * bytesPerVec)]),
          );
          offset += inChunk;
          inChunk = 0;
        }
      }
      if (inChunk > 0) {
        worker.sendChunk(
          kind.index,
          offset,
          inChunk,
          TransferableTypedData.fromList([chunkIds.buffer.asUint8List(0, inChunk * 8)]),
          TransferableTypedData.fromList([Uint8List.sublistView(chunkBytes, 0, inChunk * bytesPerVec)]),
        );
        offset += inChunk;
      }
      await worker.finishLoad(kind.index, offset);
    } finally {
      stmt.close();
    }
  }

  /// Per-kind generation signature from `meta` (one O(1) primary-key lookup).
  /// Maintained in the writer's transaction by `vector_gen_*` triggers on every
  /// BLOB insert, update, clear, or delete across all connections.
  String _signature(VectorKind kind) {
    final gen = _mdb.getMeta(vectorGenMetaKey(kind)) ?? '0';
    if (_triggersInstalled) return gen;
    // Read-only fallback when triggers could not be installed on this DB.
    final n = _mdb.db.select('SELECT count(*) AS n FROM ${kind.ownerTable}').first['n'] as int;
    if (n == 0) return '$gen:0:null';
    final m = _mdb.db.select('SELECT max(id) AS m FROM ${kind.ownerTable}').first['m'];
    return '$gen:$n:$m';
  }

  int _validCount(VectorKind kind, {int? sinceMs}) => _mdb.db
      .select('SELECT count(*) AS n FROM ${kind.ownerTable} WHERE ${_validWhere(kind, sinceMs)}', _validArgs(sinceMs))
      .first['n'] as int;

  /// Rows with a full-size vector, and with [sinceMs] only Passages from
  /// Calls that started then or later.
  String _validWhere(VectorKind kind, int? sinceMs) =>
      '${kind.blobColumn} IS NOT NULL AND length(${kind.blobColumn}) = ?'
      '${sinceMs == null ? '' : ' AND call_id IN (SELECT id FROM call WHERE started_at >= ?)'}';

  /// Newest first, so the rows read up to [scanRowsMax] are the newest.
  String _order(int? sinceMs) => 'ORDER BY id DESC';

  List<Object> _validArgs(int? sinceMs) => [dimensions * 4, ?sinceMs];

  /// The 12-month window start when a full Passage scan would exceed
  /// [fullScanMax]; null otherwise (other kinds are never capped). The
  /// count runs only when the vectors changed ([baseSig]).
  int? _sinceFor(VectorKind kind, String baseSig) {
    if (kind != VectorKind.passage) return null;
    final known = _capped;
    final capped = known != null && known.$1 == baseSig
        ? known.$2
        : (_capped = (baseSig, _validCount(kind) > fullScanMax)).$2;
    return capped ? _nowMs() - 365 * _dayMs : null;
  }

  (String, bool)? _capped;
}

class _KindMeta {
  _KindMeta(this.count, this.signature, [this.sinceMs]);
  final int count;
  final String signature;
  final int? sinceMs;
}

class _KindCache {
  _KindCache(this.signature, this.ids, this.flat);
  final String signature;
  final Int64List ids;
  final Float32List flat;
}

class _WorkerExited implements Exception {}

/// Persistent worker isolate with automatic idle shutdown. Holds ZERO open
/// ReceivePorts on the main isolate between calls.
class _ScanWorker {
  _ScanWorker(this._isolate, this._sendPort) : _lastActive = DateTime.now();

  final Isolate _isolate;
  final SendPort _sendPort;
  DateTime _lastActive;
  bool _closed = false;

  bool get maybeExpired =>
      _closed || DateTime.now().difference(_lastActive) >= (_workerIdleTimeout - const Duration(milliseconds: 250));

  static Future<_ScanWorker> spawn() async {
    final ready = ReceivePort();
    final isolate = await Isolate.spawn(_workerMain, ready.sendPort, debugName: 'callsathi_blob_scan');
    final sendPort = await ready.first as SendPort;
    ready.close();
    return _ScanWorker(isolate, sendPort);
  }

  void beginLoad(int kindIdx, int total, int dims) {
    _lastActive = DateTime.now();
    _sendPort.send(['begin', kindIdx, total, dims]);
  }

  void sendChunk(int kindIdx, int offset, int count, TransferableTypedData ids, TransferableTypedData vecs) {
    _lastActive = DateTime.now();
    _sendPort.send(['chunk', kindIdx, offset, count, ids, vecs]);
  }

  Future<void> finishLoad(int kindIdx, int actualCount) async {
    await _rpc(['finish', kindIdx, actualCount]);
  }

  Future<List<VectorHit>> scan(int kindIdx, Float32List query, int k) async {
    final res = await _rpc(['scan', kindIdx, query, k]) as List<Object?>;
    final ids = res[0] as Int64List;
    final scores = res[1] as Float64List;
    return [for (var i = 0; i < ids.length; i++) VectorHit(ids[i], scores[i])];
  }

  void drop(int kindIdx) {
    if (_closed) return;
    _sendPort.send(['drop', kindIdx]);
  }

  void shutdown() {
    if (_closed) return;
    _closed = true;
    _sendPort.send(['shutdown']);
  }

  Future<Object?> _rpc(List<Object?> msg) async {
    if (_closed) throw _WorkerExited();
    final reply = ReceivePort();
    final exit = ReceivePort();
    _isolate.addOnExitListener(exit.sendPort);
    final completer = Completer<Object?>();
    late final StreamSubscription<dynamic> replySub;
    late final StreamSubscription<dynamic> exitSub;
    replySub = reply.listen((data) {
      if (!completer.isCompleted) completer.complete(data);
    });
    exitSub = exit.listen((_) {
      _closed = true;
      if (!completer.isCompleted) completer.completeError(_WorkerExited());
    });
    _lastActive = DateTime.now();
    _sendPort.send([...msg, reply.sendPort]);
    try {
      final result = await completer.future;
      _lastActive = DateTime.now();
      return result;
    } finally {
      _isolate.removeOnExitListener(exit.sendPort);
      await replySub.cancel();
      await exitSub.cancel();
      reply.close();
      exit.close();
    }
  }
}

class _WorkerKindData {
  _WorkerKindData(this.ids, this.flat, this.dims);
  Int64List ids;
  Float32List flat;
  final int dims;
}

void _workerMain(SendPort initPort) {
  final port = ReceivePort();
  initPort.send(port.sendPort);

  final store = <int, _WorkerKindData>{};
  Timer? idleTimer;

  void resetIdle() {
    idleTimer?.cancel();
    idleTimer = Timer(_workerIdleTimeout, () {
      store.clear();
      port.close();
    });
  }

  resetIdle();

  port.listen((raw) {
    resetIdle();
    final msg = raw as List<Object?>;
    switch (msg[0] as String) {
      case 'begin':
        final kind = msg[1] as int;
        final total = msg[2] as int;
        final dims = msg[3] as int;
        store[kind] = _WorkerKindData(Int64List(total), Float32List(total * dims), dims);
      case 'chunk':
        final kind = msg[1] as int;
        final offset = msg[2] as int;
        final count = msg[3] as int;
        final idsTtd = msg[4] as TransferableTypedData;
        final vecsTtd = msg[5] as TransferableTypedData;
        final data = store[kind];
        if (data != null) {
          final bytesPerVec = data.dims * 4;
          final srcIds = idsTtd.materialize().asInt64List(0, count);
          final srcBytes = vecsTtd.materialize().asUint8List(0, count * bytesPerVec);
          data.ids.setRange(offset, offset + count, srcIds);
          data.flat.buffer.asUint8List().setRange(offset * bytesPerVec, (offset + count) * bytesPerVec, srcBytes);
        }
      case 'finish':
        final kind = msg[1] as int;
        final actual = msg[2] as int;
        final reply = msg[3] as SendPort;
        final data = store[kind];
        if (data != null && actual < data.ids.length) {
          data.ids = Int64List.sublistView(data.ids, 0, actual);
          data.flat = Float32List.sublistView(data.flat, 0, actual * data.dims);
        }
        reply.send(null);
      case 'scan':
        final kind = msg[1] as int;
        final query = msg[2] as Float32List;
        final k = msg[3] as int;
        final reply = msg[4] as SendPort;
        final data = store[kind];
        if (data == null || data.ids.isEmpty) {
          reply.send([Int64List(0), Float64List(0)]);
        } else {
          final hits = scanTopK(data.flat, data.ids, data.dims, query, k);
          final outIds = Int64List(hits.length);
          final outScores = Float64List(hits.length);
          for (var i = 0; i < hits.length; i++) {
            outIds[i] = hits[i].id;
            outScores[i] = hits[i].score;
          }
          reply.send([outIds, outScores]);
        }
      case 'drop':
        store.remove(msg[1] as int);
      case 'shutdown':
        idleTimer?.cancel();
        store.clear();
        port.close();
    }
  });
}
