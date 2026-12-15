/// Runs all CallSathi core benchmarks in one shot and prints markdown tables
/// with machine load context.
///
/// Usage:
///   dart run tool/bench/run_all.dart [--vec=native/linux-x64/vec0.so] [--with-v2-indexes] [--plans]
library;

import 'dart:io';

import 'bench_harness.dart';
import 'ingest_bench.dart';
import 'memory_search_bench.dart';
import 'trust_bench.dart';
import 'vector_bench.dart';

Future<void> main(List<String> args) async {
  var vecPath = defaultVecLibPath;
  var withV2 = false;
  var plans = false;
  for (final a in args) {
    if (a.startsWith('--vec=')) vecPath = a.substring('--vec='.length);
    if (a == '--with-v2-indexes') withV2 = true;
    if (a == '--plans') plans = true;
  }

  stdout.writeln('CallSathi Core Benchmark Suite');
  stdout.writeln('Environment: ${Platform.operatingSystem} ${Platform.version.split(' ').first}, ${machineLoadSummary()}');
  stdout.writeln('sqlite-vec path: $vecPath (exists=${File(vecPath).existsSync()})');

  final tmpDir = Directory.systemTemp.createTempSync('callsathi_bench_all');
  try {
    final dbPath = '${tmpDir.path}/memory_2k.db';
    stdout.writeln('\nSeeding shared 2,000-Call / 20,000-Passage / 300-Person encrypted Memory...');
    final seeded = seedScaledMemory(dbPath: dbPath, buildVec0: true, vecLibPath: vecPath);
    stdout.writeln('Seeded in ${seeded.seedMs} ms (${(File(dbPath).lengthSync() / (1024 * 1024)).toStringAsFixed(1)} MB)');

    final memRows = await runMemorySearchBench(
      vecLibPath: vecPath,
      withV2Indexes: withV2,
      printPlans: plans,
      sharedSeed: seeded,
    );
    printTable('1. Memory & Search (2k calls / 20k passages / 300 people)', memRows);

    final vecRows = await runVectorBench(vecLibPath: vecPath);
    printTable('2. Vector Index (k=30, 768-d)', vecRows);

    final trustRows = await runTrustBench();
    printTable('3. Trust Check (Lexicon, Audio Gates, Preprocess, 100ms Frames)', trustRows);

    final ingestRows = await runIngestBench(withV2Indexes: withV2, sharedSeed: seeded);
    printTable('4. After-Call Digest Commit (3-min call, 60 turns, 10 passages)', ingestRows);

    // Measure BlobScanIndex 20k RSS in a fresh Dart subprocess so maxRss/VmHWM
    // reflects only opening the DB and running 20k BlobScanIndex KNN.
    final rssProc = Process.runSync(
      Platform.resolvedExecutable,
      ['run', 'tool/bench/vector_bench.dart', '--rss-20k=$dbPath'],
    );
    stdout.write(rssProc.stdout);
    if ((rssProc.stderr as String).isNotEmpty) stderr.write(rssProc.stderr);
  } finally {
    tmpDir.deleteSync(recursive: true);
  }
}
