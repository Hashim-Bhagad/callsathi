import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

const _vecPath = 'native/linux-x64/vec0.so';
final _vecAvailable = File(_vecPath).existsSync();

({Directory dir, String path, Uint8List key}) _tempDbLocation() {
  final dir = Directory.systemTemp.createTempSync('cs_vec_fresh');
  final path = '${dir.path}/callsathi.db';
  final key = Uint8List.fromList(List.generate(32, (i) => (i * 13 + 7) % 256));
  return (dir: dir, path: path, key: key);
}

({int count, int? maxId}) _tableShape(MemoryDatabase mdb, VectorKind kind) {
  final count = mdb.db.select('SELECT count(*) AS n FROM ${kind.ownerTable}').first['n'] as int;
  final maxId = mdb.db.select('SELECT max(id) AS m FROM ${kind.ownerTable}').first['m'] as int?;
  return (count: count, maxId: maxId);
}

void main() {
  if (_vecAvailable) registerSqliteVec(_vecPath);

  group('BlobScanIndex cross-connection freshness', () {
    late Directory dir;
    late MemoryDatabase appDb;
    late MemoryDatabase guardDb;
    late BlobScanIndex appIndex;
    late BlobScanIndex guardIndex;
    late DemoMemory demo;
    late FakeEmbeddingApi emb;

    setUp(() {
      final loc = _tempDbLocation();
      dir = loc.dir;
      appDb = MemoryDatabase.open(loc.path, key: loc.key);
      guardDb = MemoryDatabase.open(loc.path, key: loc.key);
      emb = FakeEmbeddingApi();
      appIndex = BlobScanIndex(appDb);
      guardIndex = BlobScanIndex(guardDb);
      demo = DemoMemory.build(guardDb, embeddings: emb, index: guardIndex);
    });

    tearDown(() {
      appIndex.evict();
      guardIndex.evict();
      appDb.close();
      guardDb.close();
      dir.deleteSync(recursive: true);
    });

    test('replaced vector on an existing row from another connection is seen', () async {
      final q = randomUnitVector(math.Random(101), 768);
      final beforeHits = await appIndex.knn(VectorKind.passage, q, 1);
      expect(appIndex.reloadCount, 1);
      expect(beforeHits.first.id, isNot(demo.pDakiya));
      final beforeShape = _tableShape(guardDb, VectorKind.passage);

      // Guard replaces the embedding on an existing passage row in place.
      guardDb.transaction(() {
        guardDb.db.execute(
          'UPDATE passage SET embedding = ? WHERE id = ?',
          [vectorToBlob(q), demo.pDakiya],
        );
        guardIndex.upsert(VectorKind.passage, demo.pDakiya, q);
      });

      // Row count and max(id) are unchanged — the old signature missed this.
      expect(_tableShape(guardDb, VectorKind.passage), beforeShape);

      final afterHits = await appIndex.knn(VectorKind.passage, q, 1);
      expect(appIndex.reloadCount, 2);
      expect(afterHits.single.id, demo.pDakiya);
      expect(afterHits.single.score, closeTo(1.0, 1e-5));
    });

    test('filling a NULL embedding and clearing a vector on existing rows are both seen', () async {
      // Digest inserts a passage row with embedding = NULL first.
      guardDb.db.execute(
        'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
        "VALUES (?, ?, 99, 0, 0, 0, 1000, 'pending embed', NULL)",
        [demo.rameshCall1, demo.ramesh],
      );
      final pendingId = guardDb.db.lastInsertRowId;

      final q = randomUnitVector(math.Random(202), 768);
      // App warms its cache while that row has embedding = NULL.
      final warm = await appIndex.knn(VectorKind.passage, q, 10);
      expect(warm.map((h) => h.id), isNot(contains(pendingId)));
      expect(appIndex.reloadCount, 1);
      final shape = _tableShape(guardDb, VectorKind.passage);

      // Guard finishes embedding the existing row (NULL -> BLOB).
      guardDb.transaction(() {
        guardDb.db.execute(
          'UPDATE passage SET embedding = ? WHERE id = ?',
          [vectorToBlob(q), pendingId],
        );
        guardIndex.upsert(VectorKind.passage, pendingId, q);
      });
      expect(_tableShape(guardDb, VectorKind.passage), shape);

      final filled = await appIndex.knn(VectorKind.passage, q, 1);
      expect(appIndex.reloadCount, 2);
      expect(filled.single.id, pendingId);

      // Clearing the embedding (BLOB -> NULL) on another connection is also seen.
      guardDb.db.execute('UPDATE passage SET embedding = NULL WHERE id = ?', [pendingId]);
      final cleared = await appIndex.knn(VectorKind.passage, q, 20);
      expect(appIndex.reloadCount, 3);
      expect(cleared.map((h) => h.id), isNot(contains(pendingId)));
    });

    test('delete + insert at the same count and max(id) is seen (with or without upsert)', () async {
      final qNew = randomUnitVector(math.Random(303), 768);
      final beforeShape = _tableShape(guardDb, VectorKind.passage);
      final topId = beforeShape.maxId!;

      // Warm app cache.
      await appIndex.knn(VectorKind.passage, qNew, 1);
      expect(appIndex.reloadCount, 1);

      // Delete the highest-id passage and insert a replacement. SQLite reuses
      // INTEGER PRIMARY KEY `topId`, preserving both count(*) and max(id).
      final replacementId = guardDb.transaction(() {
        guardDb.db.execute('DELETE FROM passage WHERE id = ?', [topId]);
        guardDb.db.execute(
          'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
          "VALUES (?, ?, 77, 0, 0, 0, 1000, 'replaced row', ?)",
          [demo.rameshCall1, demo.ramesh, vectorToBlob(qNew)],
        );
        final id = guardDb.db.lastInsertRowId;
        guardIndex.upsert(VectorKind.passage, id, qNew);
        return id;
      });
      expect(replacementId, topId);
      expect(_tableShape(guardDb, VectorKind.passage), beforeShape);

      final hits = await appIndex.knn(VectorKind.passage, qNew, 1);
      expect(appIndex.reloadCount, 2);
      expect(hits.single.id, topId);
      expect(hits.single.score, closeTo(1.0, 1e-5));

      // Now simulate re-digest: delete `topId` and insert a fresh unembedded row
      // (embedding = NULL, no upsert called). Count and max(id) still match,
      // yet the deleted row's vector must not linger in appIndex.
      guardDb.transaction(() {
        guardDb.db.execute('DELETE FROM passage WHERE id = ?', [topId]);
        guardDb.db.execute(
          'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
          "VALUES (?, ?, 78, 0, 0, 0, 1000, 're-digested unembedded', NULL)",
          [demo.rameshCall1, demo.ramesh],
        );
      });
      expect(_tableShape(guardDb, VectorKind.passage), beforeShape);

      final afterRedigest = await appIndex.knn(VectorKind.passage, qNew, 20);
      expect(appIndex.reloadCount, 3);
      expect(afterRedigest.map((h) => h.id), isNot(contains(topId)));
    });

    test('unrelated writes on another connection do not force a full reload', () async {
      final q = emb.vectorFor(EmbedText.query('tiles quote price boxes Ramesh'));
      final first = await appIndex.knn(VectorKind.passage, q, 3);
      expect(first.first.id, demo.pTileQuote);
      expect(appIndex.reloadCount, 1);

      // Guard writes to jobs, calls, trust_events, meta, non-vector columns on
      // person/passage, an unembedded passage row, and a different VectorKind.
      final newPersonVec = randomUnitVector(math.Random(404), 768);
      guardDb.transaction(() {
        guardDb.db.execute(
          "INSERT INTO job(kind, call_id, state, next_run_at, created_at) VALUES ('digest', ?, 'queued', 1000, 1000)",
          [demo.rameshCall1],
        );
        guardDb.db.execute("UPDATE call SET ingest_state = 'done' WHERE id = ?", [demo.rameshCall1]);
        guardDb.db.execute(
          "INSERT INTO trust_event(call_id, t_ms, kind, value) VALUES (?, 500, 'voice', 'ok')",
          [demo.rameshCall1],
        );
        guardDb.setMeta('call_log_watermark', '1765000099999');
        guardDb.db.execute(
          "UPDATE person SET display_name = 'Ramesh Ji', call_count = call_count + 1 WHERE id = ?",
          [demo.ramesh],
        );
        guardDb.db.execute(
          "UPDATE passage SET embed_text = 'updated text only' WHERE id = ?",
          [demo.pTileQuote],
        );
        guardDb.db.execute(
          'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, embedding) '
          "VALUES (?, ?, 88, 0, 0, 0, 1000, 'not yet embedded', NULL)",
          [demo.rameshCall1, demo.ramesh],
        );
        // Updating person.profile_vec must bump only person's generation, not passage's.
        guardDb.db.execute(
          'UPDATE person SET profile_vec = ? WHERE id = ?',
          [vectorToBlob(newPersonVec), demo.ramesh],
        );
        guardIndex.upsert(VectorKind.person, demo.ramesh, newPersonVec);
      });

      final second = await appIndex.knn(VectorKind.passage, q, 3);
      expect(second.first.id, demo.pTileQuote);
      expect(appIndex.reloadCount, 1, reason: 'unrelated writes must not reload passage cache');

      // Person search still picks up the new person vector.
      final personHit = await appIndex.knn(VectorKind.person, newPersonVec, 1);
      expect(personHit.single.id, demo.ramesh);
      expect(personHit.single.score, closeTo(1.0, 1e-5));
    });

    test('cascading person delete on another connection invalidates all affected kinds', () async {
      final qPlumber = emb.vectorFor('pipe leak plumber');
      final qPerson = emb.vectorFor('Sunil plumber');
      final qNote = emb.vectorFor('bulk discount boxes');
      expect((await appIndex.knn(VectorKind.passage, qPlumber, 5)).map((h) => h.id), contains(demo.pPlumber));
      expect((await appIndex.knn(VectorKind.person, qPerson, 5)).map((h) => h.id), contains(demo.sunil));
      expect((await appIndex.knn(VectorKind.noteSection, qNote, 5)).map((h) => h.id), contains(demo.noteSections.first));

      // Guard deletes Sunil (cascades to calls -> passages) and Ramesh's note.
      guardDb.transaction(() {
        guardDb.db.execute('DELETE FROM person WHERE id = ?', [demo.sunil]);
        guardDb.db.execute('DELETE FROM note WHERE person_id = ?', [demo.ramesh]);
      });

      expect((await appIndex.knn(VectorKind.passage, qPlumber, 20)).map((h) => h.id), isNot(contains(demo.pPlumber)));
      expect((await appIndex.knn(VectorKind.person, qPerson, 20)).map((h) => h.id), isNot(contains(demo.sunil)));
      expect(await appIndex.knn(VectorKind.noteSection, qNote, 20), isEmpty);
    });

    test('worker isolate cache also stays fresh across connections without thrashing', () async {
      final workerIndex = BlobScanIndex(appDb, isolateAbove: 3);
      addTearDown(workerIndex.evict);

      final q = randomUnitVector(math.Random(505), 768);
      await workerIndex.knn(VectorKind.passage, q, 1);
      expect(workerIndex.reloadCount, 1);

      // Unrelated write: worker cache stays warm.
      guardDb.db.execute(
        "INSERT INTO job(kind, call_id, state, next_run_at, created_at) VALUES ('embed', ?, 'queued', 2000, 2000)",
        [demo.rameshCall1],
      );
      await workerIndex.knn(VectorKind.passage, q, 1);
      expect(workerIndex.reloadCount, 1);

      // In-place replace on Guard: worker cache reloads and returns updated vector.
      guardDb.db.execute('UPDATE passage SET embedding = ? WHERE id = ?', [vectorToBlob(q), demo.pPlumber]);
      final hits = await workerIndex.knn(VectorKind.passage, q, 1);
      expect(workerIndex.reloadCount, 2);
      expect(hits.single.id, demo.pPlumber);
      expect(hits.single.score, closeTo(1.0, 1e-5));
    });

    test('a search just after the idle worker stopped still answers', () async {
      final workerIndex = BlobScanIndex(appDb, isolateAbove: 3);
      addTearDown(workerIndex.evict);

      final q = randomUnitVector(math.Random(808), 768);
      final first = await workerIndex.knn(VectorKind.passage, q, 3);

      // The worker answers at once, but the reply is handled a second later:
      // the worker stops 2 s after its own last message, a second before this
      // side expects it to.
      final late = workerIndex.knn(VectorKind.passage, q, 3);
      sleep(const Duration(seconds: 1));
      await late;
      expect(workerIndex.reloadCount, 1);
      await Future<void>.delayed(const Duration(milliseconds: 1400));

      final hits = await workerIndex.knn(VectorKind.passage, q, 3).timeout(const Duration(seconds: 5));
      expect([for (final h in hits) h.id], [for (final h in first) h.id]);
      expect(workerIndex.reloadCount, 2);
    });

    test('dropVecTriggers preserves vector_gen triggers; sqlite-vec writes invalidate blob-scan', () async {
      final q = randomUnitVector(math.Random(606), 768);
      await appIndex.knn(VectorKind.passage, q, 1);
      expect(appIndex.reloadCount, 1);

      dropVecTriggers(guardDb);
      guardDb.db.execute('UPDATE passage SET embedding = ? WHERE id = ?', [vectorToBlob(q), demo.pTileOld]);
      expect((await appIndex.knn(VectorKind.passage, q, 1)).single.id, demo.pTileOld);
      expect(appIndex.reloadCount, 2);

      if (_vecAvailable) {
        final vecGuard = SqliteVecIndex.open(guardDb);
        final q2 = randomUnitVector(math.Random(607), 768);
        guardDb.transaction(() {
          guardDb.db.execute('UPDATE passage SET embedding = ? WHERE id = ?', [vectorToBlob(q2), demo.pTileDelivery]);
          vecGuard.upsert(VectorKind.passage, demo.pTileDelivery, q2);
        });
        expect((await appIndex.knn(VectorKind.passage, q2, 1)).single.id, demo.pTileDelivery);
        expect(appIndex.reloadCount, 3);
      }
    });

    test('freshness check is cheap per search on a warm cache', () async {
      AskSeed(guardDb, index: guardIndex).randomPassages(1000, seed: 19);
      final q = randomUnitVector(math.Random(707), 768);

      // Warm cache once.
      await appIndex.knn(VectorKind.passage, q, 10);
      final warmedReloads = appIndex.reloadCount;

      // Measure 1,000 generation lookups directly (the exact freshness check).
      final key = vectorGenMetaKey(VectorKind.passage);
      final swCheck = Stopwatch()..start();
      for (var i = 0; i < 1000; i++) {
        appDb.getMeta(key);
      }
      swCheck.stop();
      final usPerCheck = swCheck.elapsedMicroseconds / 1000.0;
      printOnFailure('freshness check: ${usPerCheck.toStringAsFixed(1)} us/query');
      // Single primary-key lookup in meta should be well under 1 ms even on
      // a slow/busy laptop (typically 10-50 us).
      expect(usPerCheck, lessThan(1000.0));

      // 50 warm searches should never reload.
      for (var i = 0; i < 50; i++) {
        await appIndex.knn(VectorKind.passage, q, 10);
      }
      expect(appIndex.reloadCount, warmedReloads);
    });
  });
}
