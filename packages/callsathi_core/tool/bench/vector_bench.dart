/// Benchmarks sqlite-vec KNN (5k & 20k Passages) and BlobScanIndex KNN
/// (5k & 20k Passages, cold load vs warm scan, isolate above 10k, plus peak RSS at 20k).
///
/// Usage:
///   dart run tool/bench/vector_bench.dart [--vec=native/linux-x64/vec0.so] [--rss-20k=/path/to/20k.db]
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';

import 'bench_harness.dart';

Future<List<BenchStats>> runVectorBench({String vecLibPath = defaultVecLibPath}) async {
  const dims = 768;
  const k = 30;
  final hasVec = File(vecLibPath).existsSync();
  if (hasVec) registerSqliteVec(vecLibPath);

  final results = <BenchStats>[];
  final rnd = math.Random(42);
  final queries = [for (var i = 0; i < 20; i++) randomUnitVector(rnd, dims)];

  // Build one encrypted DB on disk up to 20k Passages incrementally so we measure
  // exact encrypted file performance at 5k and 20k.
  final tmpDir = Directory.systemTemp.createTempSync('callsathi_bench_vec');
  final dbPath = '${tmpDir.path}/vectors.db';
  final key = benchDbKey();
  final mdb = MemoryDatabase.open(dbPath, key: key);

  try {
    final seed = AskSeed(mdb);
    final p1 = seed.person(name: 'Bench A', embed: false);
    final p2 = seed.person(name: 'Bench B', embed: false);
    final c1 = seed.call(personId: p1, startedAt: AskSeed.at(6, 1));
    final c2 = seed.call(personId: p2, startedAt: AskSeed.at(6, 2));

    var inserted = 0;
    final vec = hasVec && probeVecVersion(mdb).version != null ? SqliteVecIndex.open(mdb) : null;

    void growTo(int target, {required bool populateVec0}) {
      if (inserted >= target) return;
      final stmt = mdb.db.prepare(
        'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
        'VALUES (?, ?, ?, 0, 0, 0, 1000, ?, ?)',
      );
      final vecStmt = populateVec0 && vec != null
          ? mdb.db.prepare(
              vec.personMetadata
                  ? 'INSERT INTO passage_vec(rowid, embedding, person_id) VALUES (?, ?, ?)'
                  : 'INSERT INTO passage_vec(rowid, embedding) VALUES (?, ?)',
            )
          : null;
      mdb.transaction(() {
        for (var i = inserted; i < target; i++) {
          final v = randomUnitVector(rnd, dims);
          final blob = vectorToBlob(v);
          final even = i.isEven;
          stmt.execute([even ? c1 : c2, even ? p1 : p2, i, 'p$i', blob]);
          if (vecStmt != null) {
            final rowid = mdb.db.lastInsertRowId;
            if (vec!.personMetadata) {
              vecStmt.execute([rowid, blob, even ? p1 : p2]);
            } else {
              vecStmt.execute([rowid, blob]);
            }
          }
        }
      });
      stmt.close();
      vecStmt?.close();
      inserted = target;
    }

    // ---- 5,000 Passages ----
    growTo(5000, populateVec0: true);
    if (vec != null) {
      final rawStmt = mdb.db.prepare('SELECT rowid FROM passage_vec WHERE embedding MATCH ? AND k = ?');
      results.add(measureSync(
        'sqlite-vec raw KNN k=30 (5k, 768-d)',
        (i) {
          final rows = rawStmt.select([vectorToBlob(queries[i % queries.length]), k]);
          if (rows.length != k) throw StateError('unexpected count');
        },
        warmup: 3,
        iterations: 30,
        targetP50Ms: 50,
        note: 'raw vec0 MATCH on encrypted DB',
      ));
      rawStmt.close();

      results.add(await measureAsync(
        'SqliteVecIndex.knn k=30 (5k, 768-d)',
        (i) async {
          final hits = await vec.knn(VectorKind.passage, queries[i % queries.length], k);
          if (hits.length != k) throw StateError('unexpected count');
        },
        warmup: 3,
        iterations: 30,
        targetP50Ms: 50,
        note: 'vec0 k+8 + BLOB double rescore',
      ));

      final cand200 = [for (var i = 1; i <= 200; i++) i * 10];
      results.add(await measureAsync(
        'SqliteVecIndex.knn k=30 (5k, 200 cands)',
        (i) async {
          await vec.knn(VectorKind.passage, queries[i % queries.length], k, candidateIds: cand200);
        },
        warmup: 3,
        iterations: 20,
        note: 'filtered candidateIds',
      ));
    }

    // BlobScanIndex at 5k (in-isolate: <= 10k)
    final blob5k = BlobScanIndex(mdb);
    results.add(await measureAsync(
      'BlobScanIndex.knn cold load+scan (5k)',
      (i) async {
        blob5k.evict();
        await blob5k.knn(VectorKind.passage, queries[i % queries.length], k);
      },
      warmup: 1,
      iterations: 7,
      note: 'loads BLOBs + scans on main isolate',
    ));
    results.add(await measureAsync(
      'BlobScanIndex.knn warm (5k, main isolate)',
      (i) async {
        await blob5k.knn(VectorKind.passage, queries[i % queries.length], k);
      },
      warmup: 3,
      iterations: 30,
      note: '<= 10k threshold',
    ));
    blob5k.evict();

    // ---- 20,000 Passages ----
    growTo(20000, populateVec0: true);
    if (vec != null) {
      results.add(await measureAsync(
        'SqliteVecIndex.knn k=30 (20k, 768-d)',
        (i) async {
          final hits = await vec.knn(VectorKind.passage, queries[i % queries.length], k);
          if (hits.length != k) throw StateError('unexpected count');
        },
        warmup: 3,
        iterations: 20,
        note: '20k scale vec0 + rescore',
      ));
    }

    final blob20k = BlobScanIndex(mdb);
    results.add(await measureAsync(
      'BlobScanIndex.knn cold load+scan (20k)',
      (i) async {
        blob20k.evict();
        await blob20k.knn(VectorKind.passage, queries[i % queries.length], k);
      },
      warmup: 1,
      iterations: 5,
      note: 'BLOB load + isolate > 10k',
    ));
    results.add(await measureAsync(
      'BlobScanIndex.knn warm (20k, isolate)',
      (i) async {
        await blob20k.knn(VectorKind.passage, queries[i % queries.length], k);
      },
      warmup: 2,
      iterations: 15,
      note: 'isolate > 10k',
    ));
    blob20k.evict();
  } finally {
    mdb.close();
    tmpDir.deleteSync(recursive: true);
  }
  return results;
}

/// Measures BlobScanIndex peak RSS at 20,000 Passages in an isolated process.
Future<void> runBlobRss20k(String dbPath) async {
  const dims = 768;
  const k = 30;
  final rnd = math.Random(99);
  final queries = [for (var i = 0; i < 6; i++) randomUnitVector(rnd, dims)];

  final beforeOpen = readMemoryMb();
  final mdb = MemoryDatabase.open(dbPath, key: benchDbKey());
  try {
    final afterOpen = readMemoryMb();
    final blob = BlobScanIndex(mdb);
    final swCold = Stopwatch()..start();
    final hits0 = await blob.knn(VectorKind.passage, queries[0], k);
    swCold.stop();
    if (hits0.length != k) throw StateError('unexpected count: ${hits0.length}');
    final afterCold = readMemoryMb();

    final warmUs = <int>[];
    final sw = Stopwatch();
    for (var i = 1; i < queries.length; i++) {
      sw
        ..reset()
        ..start();
      await blob.knn(VectorKind.passage, queries[i], k);
      sw.stop();
      warmUs.add(sw.elapsedMicroseconds);
    }
    final afterWarm = readMemoryMb();
    blob.evict();
    final afterEvict = readMemoryMb();

    stdout.writeln('\n### BlobScanIndex 20k RSS Profile (clean process)');
    stdout.writeln('- Before DB open: current=${beforeOpen.currentMb.toStringAsFixed(1)} MiB, peak=${beforeOpen.peakMb.toStringAsFixed(1)} MiB');
    stdout.writeln('- After DB open:  current=${afterOpen.currentMb.toStringAsFixed(1)} MiB, peak=${afterOpen.peakMb.toStringAsFixed(1)} MiB');
    stdout.writeln('- After 1st knn (cold load+isolate, ${(swCold.elapsedMicroseconds / 1000).toStringAsFixed(2)} ms): '
        'current=${afterCold.currentMb.toStringAsFixed(1)} MiB, peak=${afterCold.peakMb.toStringAsFixed(1)} MiB');
    warmUs.sort();
    stdout.writeln('- After ${warmUs.length} warm knn calls (p50=${(warmUs[warmUs.length ~/ 2] / 1000).toStringAsFixed(2)} ms): '
        'current=${afterWarm.currentMb.toStringAsFixed(1)} MiB, peak=${afterWarm.peakMb.toStringAsFixed(1)} MiB');
    stdout.writeln('- After evict():  current=${afterEvict.currentMb.toStringAsFixed(1)} MiB, peak=${afterEvict.peakMb.toStringAsFixed(1)} MiB');
  } finally {
    mdb.close();
  }
}

Future<void> main(List<String> args) async {
  var vecPath = defaultVecLibPath;
  String? rssDbPath;
  for (final a in args) {
    if (a.startsWith('--vec=')) vecPath = a.substring('--vec='.length);
    if (a.startsWith('--rss-20k=')) rssDbPath = a.substring('--rss-20k='.length);
  }
  if (rssDbPath != null) {
    await runBlobRss20k(rssDbPath);
    return;
  }
  final rows = await runVectorBench(vecLibPath: vecPath);
  printTable('Vector Index Benchmarks (k=30, 768-d)', rows);
}
