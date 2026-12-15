import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

/// FTS failures are logged at warn by exception type and SQLite code only.
/// `SqliteException.message` can quote the search text (an FTS syntax error
/// does), so it must never reach the log.
void main() {
  late MemoryDatabase mdb;
  late DemoMemory demo;
  late MemoryLog log;
  final emb = FakeEmbeddingApi();

  setUp(() {
    mdb = MemoryDatabase.inMemory();
    demo = DemoMemory.build(mdb, embeddings: emb, index: BlobScanIndex(mdb));
    log = MemoryLog();
  });
  tearDown(() => mdb.close());

  void expectSafe(String what, String query) {
    final line = log.lines.singleWhere((l) => l.contains('$what FTS failed'));
    expect(line, contains('warn'));
    expect(line, contains('SqliteException'));
    expect(line, isNot(contains('no such table')), reason: 'no SQLite message text');
    expect(line.toLowerCase(), isNot(contains(query.toLowerCase())), reason: 'no search text');
  }

  test('person and passage FTS failures log no message and no search text', () {
    final search = CallSearch(
      db: mdb,
      index: BlobScanIndex(mdb),
      embeddings: emb,
      connectivity: FakeConnectivity(),
      log: log,
    );
    mdb.db.execute('DROP TABLE person_fts');
    mdb.db.execute('DROP TABLE passage_fts');
    expect(search.findPeople(nameOrRole: 'Sharmaji'), isEmpty);
    expectSafe('person', 'Sharmaji');
    expectSafe('passage', 'Sharmaji');
  });

  test('note FTS failure logs no message and no search text', () async {
    final search = CallSearch(
      db: mdb,
      index: BlobScanIndex(mdb),
      embeddings: emb,
      connectivity: FakeConnectivity(),
      log: log,
    );
    mdb.db.execute('DROP TABLE note_fts');
    await search.searchNotes('godown rent');
    expectSafe('note', 'godown');
  });

  test('pitch FTS failure logs no message and no search text', () async {
    final m = PitchMatcher(mdb, clock: FakeClock(AskSeed.at(12, 10)), personId: demo.ramesh, log: log);
    expect(m.hasPitch, isTrue);
    mdb.db.execute('DROP TABLE note_fts');
    expect(await m.onFinalSegment('bulk discount please'), isNull);
    expectSafe('pitch', 'discount');
  });
}
