import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

void main() {
  group('like_search primitives', () {
    late MemoryDatabase mdb;

    setUp(() => mdb = MemoryDatabase.inMemory(fts5Available: false));
    tearDown(() => mdb.close());

    test('escapeLike escapes %, _ and \\ literally', () {
      expect(escapeLike(r'50%_off\now'), r'50\%\_off\\now');
      // Verify literal matching against a plain table using ESCAPE '\'.
      mdb.db.execute("INSERT INTO note_fts(rowid, heading, body) VALUES (1, 'discount', '50% off today')");
      mdb.db.execute("INSERT INTO note_fts(rowid, heading, body) VALUES (2, 'discount', '500 off today')");
      mdb.db.execute("INSERT INTO note_fts(rowid, heading, body) VALUES (3, 'code', 'a_b and c\\d')");
      mdb.db.execute("INSERT INTO note_fts(rowid, heading, body) VALUES (4, 'code', 'axb and cd')");

      final pct = likeWordCounts(
        mdb.db,
        table: 'note_fts',
        columns: const ['heading', 'body'],
        terms: const ['50%'],
        candidateIds: const [1, 2],
      );
      expect(pct, {1: 1});

      final esc = likeWordCounts(
        mdb.db,
        table: 'note_fts',
        columns: const ['heading', 'body'],
        terms: const ['a_b', r'c\d'],
        candidateIds: const [3, 4],
      );
      expect(esc, {3: 2});
    });

    test('column weights, multi-term sum, tie-break and NULL columns', () {
      mdb.db.execute(
        "INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) "
        "VALUES (10, 'cement quote', NULL, NULL, NULL)",
      );
      mdb.db.execute(
        "INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) "
        "VALUES (20, NULL, 'cement', NULL, NULL)",
      );
      mdb.db.execute(
        "INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) "
        "VALUES (30, 'cement delivery', 'cement quote', NULL, NULL)",
      );

      // Single term 'cement': row 20 & 30 get 2.0 (keywords_en), row 10 gets 1.0 (rewrite_en).
      // Equal scores break by rowid ASC.
      expect(
        likeSearch(mdb.db, table: 'passage_fts', columns: passageLikeColumns, texts: const ['cement'], limit: 10),
        [20, 30, 10],
      );

      // Two terms 'cement quote': row 30 gets 4.0, row 10 gets 2.0, row 20 gets 2.0 -> [30, 10, 20].
      expect(
        likeSearch(
          mdb.db,
          table: 'passage_fts',
          columns: passageLikeColumns,
          texts: const ['cement quote'],
          limit: 10,
        ),
        [30, 10, 20],
      );

      // Candidate filter keeps only allowed rowids.
      expect(
        likeSearch(
          mdb.db,
          table: 'passage_fts',
          columns: passageLikeColumns,
          texts: const ['cement quote'],
          candidates: const {10, 20},
          limit: 10,
        ),
        [10, 20],
      );
    });

    test('caps query terms at likeMaxTerms', () {
      final many = [for (var i = 1; i <= 15; i++) 'word${i.toString().padLeft(2, '0')}'].join(' ');
      expect(likeTerms([many]), hasLength(likeMaxTerms));
      mdb.db.execute(
        "INSERT INTO note_fts(rowid, heading, body) VALUES (1, 'h', 'word15 only')",
      );
      mdb.db.execute(
        "INSERT INTO note_fts(rowid, heading, body) VALUES (2, 'h', 'word01 only')",
      );
      expect(
        likeSearch(mdb.db, table: 'note_fts', columns: noteLikeColumns, texts: [many], limit: 10),
        [2],
      );
    });
  });

  group('no-FTS5 end-to-end retrieval', () {
    late MemoryDatabase mdb;
    late DemoMemory demo;
    late FakeEmbeddingApi emb;
    late FakeConnectivity net;
    late MemoryLog log;
    late CallSearch search;

    setUp(() {
      mdb = MemoryDatabase.inMemory(fts5Available: false);
      emb = FakeEmbeddingApi();
      net = FakeConnectivity();
      log = MemoryLog();
      demo = DemoMemory.build(mdb, embeddings: emb, index: BlobScanIndex(mdb));
      search = CallSearch(db: mdb, index: BlobScanIndex(mdb), embeddings: emb, connectivity: net, log: log);
    });
    tearDown(() => mdb.close());

    test('keyword-only search ranks expected passages and logs LIKE fallback once without query text', () async {
      final res = await search.search(const SearchRequest(query: 'tile price quote boxes', keywordOnly: true));
      expect(res.offline, isFalse);
      expect(res.hits, isNotEmpty);
      expect(res.hits.first.passageId, demo.pTileQuote);
      expect(res.hits.every((h) => h.vectorRank == null), isTrue);

      final designs = await search.search(const SearchRequest(query: 'designs showroom', keywordOnly: true));
      expect(designs.hits.first.passageId, demo.pTileOld);

      final rawHindi = await search.search(
        const SearchRequest(query: 'zzzz', rawQuery: 'barah hazaar', keywordOnly: true),
      );
      expect(rawHindi.hits.first.passageId, demo.pTileQuote);

      final warnLines = log.lines.where((l) => l.contains('LIKE search fallback')).toList();
      expect(warnLines, hasLength(1));
      expect(warnLines.single, contains('warn'));
      expect(warnLines.single.toLowerCase(), isNot(contains('barah')));
      expect(warnLines.single.toLowerCase(), isNot(contains('boxes')));
    });

    test('hybrid search combines LIKE and vectors when online', () async {
      final res = await search.search(const SearchRequest(query: 'tile price quote'));
      expect(res.offline, isFalse);
      expect(res.hits.first.passageId, demo.pTileQuote);
      expect(res.hits.first.ftsRank, isNotNull);
      expect(res.hits.first.vectorRank, isNotNull);
    });

    test('person lookup (get_contact path) and note search (search_notes path) work via AskTools', () async {
      final tools = AskTools(db: mdb, search: search, clock: FakeClock(AskSeed.at(12, 10)));
      final ctx = TurnContext(question: 'who is the plumber?');

      final contact = await tools.run('get_contact', '{"name_or_role": "plumber"}', ctx);
      expect(contact.isError, isFalse);
      final people = contact.result['people'] as List;
      expect(people, isNotEmpty);
      expect((people.first as Map)['person_id'], demo.sunil);

      final mailman = await tools.run('get_contact', '{"name_or_role": "mailman"}', ctx);
      expect(((mailman.result['people'] as List).first as Map)['person_id'], demo.dakiya);

      final notes = await tools.run('search_notes', '{"query": "bulk discount"}', ctx);
      expect(notes.isError, isFalse);
      final noteHits = notes.result['notes'] as List;
      expect(noteHits, isNotEmpty);
      expect((noteHits.first as Map)['note_section_id'], demo.noteSections[0]);

      final filtered = await search.searchNotes('matte grey kitchen', personId: demo.ramesh);
      expect(filtered.hits.first.sectionId, demo.noteSections[1]);
      final otherPerson = await search.searchNotes('matte grey kitchen', personId: demo.sunil);
      expect(otherPerson.hits, isEmpty);
    });

    test('pitch matching highlights via LIKE keywords without network', () async {
      emb.calls = 0;
      final matcher = PitchMatcher(
        mdb,
        clock: FakeClock(AskSeed.at(12, 10)),
        personId: demo.ramesh,
        embeddings: emb,
        log: log,
      );
      final hit = await matcher.onFinalSegment('Can you give a bulk discount on fifty boxes?');
      expect(hit, isNotNull);
      expect(hit!.section.id, demo.noteSections[0]);
      expect(hit.via, PitchMatchVia.keywords);
      expect(emb.calls, 0);
      expect(log.lines.where((l) => l.contains('LIKE pitch fallback')), hasLength(1));
    });

    test('LIKE error logs stay redacted (no SQLite message and no search text)', () async {
      mdb.db.execute('DROP TABLE passage_fts');
      mdb.db.execute('DROP TABLE person_fts');
      mdb.db.execute('DROP TABLE note_fts');

      expect(search.findPeople(nameOrRole: 'Sharmaji'), isEmpty);
      await search.searchNotes('godown rent');
      final matcher = PitchMatcher(mdb, clock: FakeClock(AskSeed.at(12, 10)), personId: demo.ramesh, log: log);
      expect(await matcher.onFinalSegment('bulk discount secretword'), isNull);

      for (final what in ['person', 'passage', 'note', 'pitch']) {
        final line = log.lines.singleWhere((l) => l.contains('$what LIKE search failed'));
        expect(line, contains('warn'));
        expect(line, contains('SqliteException'));
        expect(line, isNot(contains('no such table')));
        expect(line.toLowerCase(), isNot(contains('sharmaji')));
        expect(line.toLowerCase(), isNot(contains('godown')));
        expect(line.toLowerCase(), isNot(contains('secretword')));
      }
    });
  });
}
