// The VectorIndex contract (SPEC "Testing Decisions"): one shared body runs
// against both adapters on the same seeded data, and both must return the
// same ids in the same order.
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

const vecPath = 'native/linux-x64/vec0.so';
final vecAvailable = File(vecPath).existsSync();
final vecSkip = vecAvailable ? null : '$vecPath is missing: run tool/fetch_sqlite_vec.sh to test the sqlite-vec half';

List<VectorHit> bruteForce(MemoryDatabase mdb, VectorKind kind, Float32List q, int k, {Set<int>? only}) {
  final rows = mdb.db.select('SELECT id, ${kind.blobColumn} AS v FROM ${kind.ownerTable} WHERE ${kind.blobColumn} IS NOT NULL');
  final hits = <VectorHit>[];
  for (final r in rows) {
    final id = r['id'] as int;
    if (only != null && !only.contains(id)) continue;
    final v = blobToVector(r['v'] as Uint8List);
    var s = 0.0;
    for (var i = 0; i < v.length; i++) {
      s += v[i] * q[i];
    }
    hits.add(VectorHit(id, s));
  }
  hits.sort((a, b) {
    final c = b.score.compareTo(a.score);
    return c != 0 ? c : a.id.compareTo(b.id);
  });
  return hits.take(k).toList();
}

List<int> ids(List<VectorHit> h) => [for (final x in h) x.id];

typedef Make = Future<VectorIndex> Function(MemoryDatabase mdb);

void contract(String name, Make make, {String? skip}) {
  group('VectorIndex contract: $name', () {
    late MemoryDatabase mdb;
    late VectorIndex index;
    late DemoMemory demo;
    final emb = FakeEmbeddingApi();
    final rnd = math.Random(42);

    setUp(() async {
      mdb = MemoryDatabase.inMemory();
      index = await make(mdb);
      demo = DemoMemory.build(mdb, embeddings: emb, index: index);
      AskSeed(mdb, index: index).randomPassages(1500);
    });
    tearDown(() => mdb.close());

    test('top k matches a brute-force scan, best first', () async {
      for (var i = 0; i < 5; i++) {
        final q = randomUnitVector(rnd, 768);
        final got = await index.knn(VectorKind.passage, q, 30);
        final want = bruteForce(mdb, VectorKind.passage, q, 30);
        expect(ids(got), ids(want));
        for (var j = 0; j < got.length; j++) {
          expect(got[j].score, closeTo(want[j].score, 1e-9));
        }
      }
    });

    test('a query that names the tile quote finds it first', () async {
      final q = emb.vectorFor(EmbedText.query('tiles quote price boxes Ramesh'));
      final got = await index.knn(VectorKind.passage, q, 3);
      expect(got.first.id, demo.pTileQuote);
    });

    test('candidate ids restrict the scan', () async {
      final only = {demo.pTileQuote, demo.pPlumber, demo.pDakiya, 100, 200};
      final q = randomUnitVector(rnd, 768);
      final got = await index.knn(VectorKind.passage, q, 3, candidateIds: only);
      expect(ids(got), ids(bruteForce(mdb, VectorKind.passage, q, 3, only: only)));
      expect(await index.knn(VectorKind.passage, q, 3, candidateIds: const []), isEmpty);
    });

    test('equal scores go to the lower id', () async {
      final v = randomUnitVector(math.Random(9), 768);
      final s = AskSeed(mdb, index: index);
      final pid = s.person(name: 'Twin', embed: false);
      final cid = s.call(personId: pid, startedAt: AskSeed.at(10, 1));
      final made = <int>[];
      for (var i = 0; i < 3; i++) {
        mdb.db.execute(
          'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
          'VALUES (?, ?, ?, 0, 0, 0, 1, ?, ?)',
          [cid, pid, i, 'twin', vectorToBlob(v)],
        );
        made.add(mdb.db.lastInsertRowId);
        index.upsert(VectorKind.passage, made.last, v);
      }
      final got = await index.knn(VectorKind.passage, v, 3);
      expect(ids(got), made);
    });

    test('a deleted owner row leaves no vector behind', () async {
      final q = emb.vectorFor(EmbedText.query('tiles quote price boxes Ramesh'));
      expect((await index.knn(VectorKind.passage, q, 1)).first.id, demo.pTileQuote);
      mdb.db.execute('DELETE FROM passage WHERE id = ?', [demo.pTileQuote]);
      expect(ids(await index.knn(VectorKind.passage, q, 30)), isNot(contains(demo.pTileQuote)));
      // A Person delete cascades to Calls and Passages, and the person vector goes too.
      mdb.db.execute('DELETE FROM person WHERE id = ?', [demo.sunil]);
      index.evict();
      final pq = emb.vectorFor('Sunil plumber');
      expect(ids(await index.knn(VectorKind.person, pq, 10)), isNot(contains(demo.sunil)));
      expect(ids(await index.knn(VectorKind.passage, emb.vectorFor('pipe leak plumber'), 30)),
          isNot(anyOf(contains(demo.pPlumber), contains(demo.pPlumberPay))));
    });

    test('an in-place re-embed is seen after upsert', () async {
      final q = randomUnitVector(math.Random(3), 768);
      mdb.db.execute('UPDATE passage SET embedding = ? WHERE id = ?', [vectorToBlob(q), demo.pDakiya]);
      index.upsert(VectorKind.passage, demo.pDakiya, q);
      expect((await index.knn(VectorKind.passage, q, 1)).single.id, demo.pDakiya);
    });

    test('person and note kinds', () async {
      final pq = emb.vectorFor('Ramesh tile supplier Shree Tiles');
      expect((await index.knn(VectorKind.person, pq, 1)).single.id, demo.ramesh);
      final nq = emb.vectorFor('bulk discount boxes');
      expect((await index.knn(VectorKind.noteSection, nq, 1)).single.id, demo.noteSections.first);
    });

    test('rebuild keeps the same results', () async {
      final q = randomUnitVector(rnd, 768);
      final before = ids(await index.knn(VectorKind.passage, q, 20));
      await index.rebuild(VectorKind.passage);
      expect(ids(await index.knn(VectorKind.passage, q, 20)), before);
    });

    test('a wrong-size query returns nothing', () async {
      expect(await index.knn(VectorKind.passage, Float32List(16), 5), isEmpty);
    });
  }, skip: skip);
}

void main() {
  if (vecAvailable) registerSqliteVec(vecPath);

  contract('blob-scan', (mdb) async => BlobScanIndex(mdb));
  contract('sqlite-vec', (mdb) async => SqliteVecIndex.open(mdb), skip: vecSkip);

  group('both adapters on one database', () {
    test('identical ids and order for 25 queries', () async {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      final emb = FakeEmbeddingApi();
      DemoMemory.build(mdb, embeddings: emb);
      AskSeed(mdb).randomPassages(3000, seed: 11);
      final blob = BlobScanIndex(mdb);
      final vec = SqliteVecIndex.open(mdb);
      await vec.rebuild(VectorKind.passage);
      final rnd = math.Random(5);
      for (var i = 0; i < 25; i++) {
        final q = randomUnitVector(rnd, 768);
        final cands = i.isEven ? null : {for (var j = 0; j < 400; j++) 1 + rnd.nextInt(3000)};
        final a = await blob.knn(VectorKind.passage, q, 30, candidateIds: cands);
        final b = await vec.knn(VectorKind.passage, q, 30, candidateIds: cands);
        expect(ids(b), ids(a), reason: 'query $i');
      }
    }, skip: vecSkip);

    test('20,000 Passages: blob-scan (in an isolate) and sqlite-vec match brute force', () async {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      AskSeed(mdb).randomPassages(20000, seed: 1);
      final blob = BlobScanIndex(mdb);
      final q = randomUnitVector(math.Random(2), 768);
      final want = ids(bruteForce(mdb, VectorKind.passage, q, 30));
      final sw = Stopwatch()..start();
      expect(ids(await blob.knn(VectorKind.passage, q, 30)), want);
      final first = sw.elapsedMilliseconds;
      sw.reset();
      expect(ids(await blob.knn(VectorKind.passage, q, 30)), want);
      printOnFailure('blob-scan 20k: first ${first}ms (load + scan), cached ${sw.elapsedMilliseconds}ms');
      if (vecAvailable) {
        final vec = SqliteVecIndex.open(mdb);
        await vec.rebuild(VectorKind.passage);
        expect(ids(await vec.knn(VectorKind.passage, q, 30)), want);
      }
    }, timeout: const Timeout(Duration(minutes: 2)));
  });

  group('chooseVectorIndex', () {
    test('forceBlob picks blob-scan and says why', () async {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      final log = MemoryLog();
      final index = await chooseVectorIndex(mdb, forceBlob: true, log: log);
      expect(index.name, 'blob-scan');
      expect(index.reason, contains('VECTOR_INDEX=blob'));
      expect(log.withTag(vectorLogTag), isNotEmpty);
    });

    test('a missing library falls back to blob-scan with the reason', () async {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      final index = await chooseVectorIndex(mdb, extensionPath: '/nonexistent/libsqlite_vec.so');
      if (vecAvailable) {
        // sqlite-vec is already registered in this process, so it still loads.
        expect(index.name, 'sqlite-vec');
      } else {
        expect(index.name, 'blob-scan');
        expect(index.reason, contains('/nonexistent/libsqlite_vec.so'));
      }
    });

    test('picks sqlite-vec and rebuilds an empty vec0 from the BLOBs', () async {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      final emb = FakeEmbeddingApi();
      final demo = DemoMemory.build(mdb, embeddings: emb); // BLOBs only, no index
      final index = await chooseVectorIndex(mdb, extensionPath: vecPath);
      expect(index.name, 'sqlite-vec');
      expect(index.reason, contains('v0.1'));
      final q = emb.vectorFor(EmbedText.query('tiles quote price boxes Ramesh'));
      expect((await index.knn(VectorKind.passage, q, 1)).single.id, demo.pTileQuote);
    }, skip: vecSkip);

    test('after running on the fallback, deletes work and sqlite-vec resyncs', () async {
      final mdb = MemoryDatabase.inMemory();
      addTearDown(mdb.close);
      final emb = FakeEmbeddingApi();
      final demo = DemoMemory.build(mdb, embeddings: emb);
      final q = emb.vectorFor(EmbedText.query('tiles quote price boxes Ramesh'));
      await chooseVectorIndex(mdb, extensionPath: vecPath); // creates vec0 + triggers
      await chooseVectorIndex(mdb, forceBlob: true); // drops the triggers, marks stale
      mdb.db.execute('DELETE FROM passage WHERE id = ?', [demo.pTileQuote]);
      final again = await chooseVectorIndex(mdb, extensionPath: vecPath);
      expect(again.name, 'sqlite-vec');
      expect(ids(await again.knn(VectorKind.passage, q, 30)), isNot(contains(demo.pTileQuote)));
      expect(mdb.db.select("SELECT count(*) AS n FROM passage_vec WHERE rowid = ${demo.pTileQuote}").first['n'], 0);
    }, skip: vecSkip);
  });
}
