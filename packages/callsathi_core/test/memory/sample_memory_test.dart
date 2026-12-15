import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _tables = ['person', 'person_phone', 'call', 'turn', 'passage', 'passage_fts', 'entity', 'promise', 'task', 'person_fts', 'job', 'meta'];

Map<String, int> _counts(MemoryDatabase m) =>
    {for (final t in _tables) t: m.db.select('SELECT count(*) AS n FROM $t').first['n'] as int};

void main() {
  group('Sample Memory', () {
    test('seeds about 25 Calls through the real commit path, every row tagged is_sample = 1', () async {
      final m = MemoryDatabase.inMemory();
      final llm = FakeLlmClient();
      final vectors = RecordingVectorIndex();
      final sample = await seedSampleMemory(m, llm: llm, embeddings: FakeEmbeddingApi(dimensions: 64), vectors: vectors, clock: FakeClock());

      int n(String sql) => m.db.select(sql).first['n'] as int;
      expect(sample.callIds, hasLength(25));
      expect(n('SELECT count(*) AS n FROM call'), 25);
      expect(n('SELECT count(*) AS n FROM call WHERE is_sample = 1'), 25);
      expect(n('SELECT count(*) AS n FROM person'), sample.personIds.length);
      expect(n('SELECT count(*) AS n FROM person WHERE is_sample = 1'), sample.personIds.length);
      expect(n("SELECT count(*) AS n FROM call WHERE ingest_state = 'indexed'"), 25);

      // The real path wrote everything: turns, Passages, FTS, Promises, Tasks, vectors.
      expect(llm.requests, hasLength(25));
      expect(llm.pending, 0);
      expect(n('SELECT count(*) AS n FROM turn'), greaterThan(50));
      expect(n('SELECT count(*) AS n FROM passage'), n('SELECT count(*) AS n FROM passage_fts'));
      expect(n('SELECT count(*) AS n FROM passage WHERE embedding IS NULL'), 0);
      expect(n('SELECT count(*) AS n FROM promise'), greaterThan(0));
      expect(n("SELECT count(*) AS n FROM task t JOIN promise p ON p.id = t.promise_id WHERE p.owed_by != 'user'"), 0);
      expect(vectors.upserts.where((u) => u.kind == VectorKind.passage), hasLength(n('SELECT count(*) AS n FROM passage')));

      // The story the demo tells.
      final store = sample.store;
      final ramesh = store.people.byId(sample.personIds['ramesh']!)!;
      expect(ramesh.displayName, 'Ramesh Tiles');
      expect(m.db.select("SELECT rowid FROM passage_fts WHERE passage_fts MATCH 'tiles'"), isNotEmpty);
      expect(store.people.byId(sample.personIds['raju']!)!.isSavedContact, isFalse);
      final lists = store.promises.openLists();
      expect(lists.youOwe, isNotEmpty);
      expect(lists.owedToYou, isNotEmpty);
      expect(briefForNumber(m, '+919812345678').title, startsWith('Probably: Raju'));

      // Clearing it removes every Sample row.
      expect(clearSampleMemory(store, vectors: vectors), sample.personIds.length);
      for (final t in ['person', 'call', 'turn', 'passage', 'passage_fts', 'promise', 'task', 'person_fts']) {
        expect(n('SELECT count(*) AS n FROM $t'), 0, reason: t);
      }
    });
  });

  group('migrations', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('callsathi_mig'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('a populated v1 database opens again with every row intact', () async {
      final path = p.join(dir.path, 'memory.db');
      final first = MemoryDatabase.open(path, requireCipher: false);
      expect(first.schemaVersion, latestSchemaVersion);
      await seedSampleMemory(first, llm: FakeLlmClient(), embeddings: FakeEmbeddingApi(dimensions: 64), clock: FakeClock());
      first.setMeta('call_log_watermark', '1765000000000');
      final before = _counts(first);
      first.close();

      final again = MemoryDatabase.open(path, requireCipher: false);
      expect(again.schemaVersion, latestSchemaVersion);
      expect(_counts(again), before);
      MemoryDatabase.migrate(again.db); // a second run is a no-op
      expect(_counts(again), before);
      expect(again.getMeta('call_log_watermark'), '1765000000000');
      expect(again.db.select("SELECT rowid FROM passage_fts WHERE passage_fts MATCH 'tiles'"), isNotEmpty);

      // The stores work on the reopened file: a new Call gets a fresh ingest_rev.
      final store = MemoryStore(again, gate: await PrivateGate.open(again, FakeSecretStore()), clock: FakeClock());
      final maxRev = again.db.select('SELECT max(ingest_rev) AS r FROM call').first['r'] as int;
      final id = store.calls.insertLiveCall(LiveCallRecord(
        e164: '+919000000001',
        direction: CallDirection.incoming,
        startedAtMs: 1765000000000,
        endedAtMs: 1765000030000,
        answered: true,
        trust: const TrustState(level: TrustLevel.looksReal),
      ))!;
      expect(store.calls.byId(id)!.ingestRev, greaterThan(maxRev));
      again.close();
    });
  });
}
