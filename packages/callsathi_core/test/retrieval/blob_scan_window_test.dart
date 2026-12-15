import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

/// ADR-0008: BlobScanIndex is tested to 20,000 Passages; beyond that a full
/// scan covers the last 12 months only. The cap is lowered here so the test
/// stays small.
void main() {
  const day = 24 * 60 * 60 * 1000;
  final now = DateTime.utc(2026, 12, 15).millisecondsSinceEpoch;
  late MemoryDatabase mdb;
  late int oldPassage, newPassage;
  late Float32List q;

  late AskSeed seed;
  late int person;

  int addCall(int startedAt, Float32List v) {
    final callId = seed.call(personId: person, startedAt: startedAt);
    mdb.db.execute(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
      'VALUES (?, ?, 0, 0, 0, 0, 1000, ?, ?)',
      [callId, person, 'p$startedAt', vectorToBlob(v)],
    );
    return mdb.db.lastInsertRowId;
  }

  setUp(() {
    mdb = MemoryDatabase.inMemory();
    seed = AskSeed(mdb);
    person = seed.person(name: 'Ramesh', embed: false);
    final r = math.Random(7);
    q = randomUnitVector(r, 768);
    // The best match is 400 days old; a weaker one is from last week.
    oldPassage = addCall(now - 400 * day, q);
    newPassage = addCall(now - 7 * day, randomUnitVector(r, 768));
    for (var i = 0; i < 3; i++) {
      addCall(now - (20 + i) * day, randomUnitVector(r, 768));
    }
  });
  tearDown(() => mdb.close());

  test('under the cap, a full scan sees every Passage', () async {
    final idx = BlobScanIndex(mdb, fullScanMax: 10, nowMs: () => now);
    final hits = await idx.knn(VectorKind.passage, q, 5);
    expect(hits.first.id, oldPassage);
    expect(hits, hasLength(5));
  });

  test('over the cap, a full scan covers the last 12 months only', () async {
    final idx = BlobScanIndex(mdb, fullScanMax: 3, nowMs: () => now);
    final hits = await idx.knn(VectorKind.passage, q, 5);
    expect(hits.map((h) => h.id), isNot(contains(oldPassage)));
    expect(hits.map((h) => h.id), contains(newPassage));
    expect(hits, hasLength(4));
  });

  test('a candidate scan from a SQL filter is never capped', () async {
    final idx = BlobScanIndex(mdb, fullScanMax: 3, nowMs: () => now);
    final hits = await idx.knn(VectorKind.passage, q, 2, candidateIds: [oldPassage, newPassage]);
    expect(hits.first.id, oldPassage);
  });
}
