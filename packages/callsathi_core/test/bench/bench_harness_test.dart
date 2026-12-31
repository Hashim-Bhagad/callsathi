// The benchmark harness (tool/bench): what a benchmark is timed on.
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:test/test.dart';

import '../../tool/bench/bench_harness.dart';

void main() {
  test('measureSync times runs the warm-up did not use', () {
    final seen = <int>[];
    final stats = measureSync('store', seen.add, warmup: 3, iterations: 5);
    expect(seen, [0, 1, 2, 3, 4, 5, 6, 7]);
    expect(stats.n, 5, reason: 'only the timed runs are samples');
  });

  test('measureAsync times runs the warm-up did not use', () async {
    final seen = <int>[];
    final stats = await measureAsync('search', (i) async => seen.add(i), warmup: 2, iterations: 4);
    expect(seen, [0, 1, 2, 3, 4, 5]);
    expect(stats.n, 4);
  });

  test('the seeded Memory has both risky Trust levels', () {
    final dir = Directory.systemTemp.createTempSync('callsathi_bench_test_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final seeded = seedScaledMemory(dbPath: '${dir.path}/bench.db', peopleCount: 2, callsCount: 101, passagesPerCall: 1);

    final db = MemoryDatabase.open(seeded.dbPath, key: seeded.key);
    addTearDown(db.close);
    final levels = {
      for (final r in db.db.select('SELECT trust_level, count(*) AS n FROM call GROUP BY trust_level'))
        r['trust_level'] as String: r['n'] as int,
    };
    // Every 25th call is risky, and every second one of those a Likely scam.
    expect(levels, {'likely_scam': 3, 'be_careful': 2, 'looks_real': 96});
  });
}
