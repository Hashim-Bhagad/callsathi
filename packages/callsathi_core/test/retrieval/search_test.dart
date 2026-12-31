import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

/// A VectorIndex that returns scripted ids (best first), so fusion can be
/// checked exactly. Candidate ids are honoured like the real adapters.
class ScriptedIndex implements VectorIndex {
  List<int> passageOrder = [];

  /// After so many hits the rest is about something else.
  int? near;
  @override
  String get name => 'scripted';
  @override
  String get reason => 'test';
  @override
  void upsert(VectorKind kind, int id, Float32List vector) {}
  @override
  Future<List<VectorHit>> knn(VectorKind kind, Float32List query, int k, {Iterable<int>? candidateIds}) async {
    if (kind != VectorKind.passage) return const [];
    final c = candidateIds?.toSet();
    final ids = passageOrder.where((id) => c == null || c.contains(id)).take(k).toList();
    return [for (var i = 0; i < ids.length; i++) VectorHit(ids[i], (near != null && i >= near! ? 0.7 : 1) - i / 100)];
  }

  @override
  Future<void> rebuild(VectorKind kind) async {}
  @override
  void evict() {}
}

double rrf(PassageHit h) =>
    (h.ftsRank == null ? 0 : 1 / (60 + h.ftsRank!)) + (h.vectorRank == null ? 0 : 1 / (60 + h.vectorRank!));

void main() {
  for (final fts5 in [true, false]) {
    group(fts5 ? 'FTS5' : 'LIKE fallback', () => _runSearchTests(fts5: fts5));
  }
}

void _runSearchTests({required bool fts5}) {
  late MemoryDatabase mdb;
  late DemoMemory demo;
  late FakeEmbeddingApi emb;
  late FakeConnectivity net;

  CallSearch searchWith(VectorIndex index) =>
      CallSearch(db: mdb, index: index, embeddings: emb, connectivity: net);

  setUp(() {
    mdb = MemoryDatabase.inMemory(fts5Available: fts5);
    emb = FakeEmbeddingApi();
    net = FakeConnectivity();
    demo = DemoMemory.build(mdb, embeddings: emb);
  });
  tearDown(() => mdb.close());

  group('reciprocal rank fusion', () {
    test('score is the sum of 1/(60 + rank) over both lists, best first', () async {
      final idx = ScriptedIndex()..passageOrder = [demo.pTileOld, demo.pTileQuote, demo.pPlumber];
      final res = await searchWith(idx).search(const SearchRequest(query: 'tiles'));
      expect(res.offline, isFalse);
      for (final h in res.hits) {
        expect(h.score, closeTo(rrf(h), 1e-12), reason: 'passage ${h.passageId}');
      }
      for (var i = 1; i < res.hits.length; i++) {
        expect(res.hits[i - 1].score, greaterThanOrEqualTo(res.hits[i].score));
      }
      // In both lists beats a top rank in one list only.
      final both = res.hits.where((h) => h.ftsRank != null && h.vectorRank != null).map((h) => h.passageId);
      expect(both, containsAll([demo.pTileOld, demo.pTileQuote]));
      expect(res.hits.first.passageId, isIn(both));
      final plumber = res.hits.singleWhere((h) => h.passageId == demo.pPlumber);
      expect(plumber.ftsRank, isNull);
      expect(plumber.vectorRank, 3);
    });

    test('equal scores: the newer Call first', () async {
      // Vector-only hits at the same rank cannot tie, so use two FTS-less
      // queries with each Passage alone at rank 1 in turn.
      final idx = ScriptedIndex()..passageOrder = [demo.pPlumber];
      final a = await searchWith(idx).search(const SearchRequest(query: 'zzzz', rawQuery: 'designs'));
      // pTileOld: FTS rank 1 (designs). pPlumber: vector rank 1. Same score.
      expect([for (final h in a.hits) h.passageId], [demo.pPlumber, demo.pTileOld]);
      expect(a.hits[0].score, a.hits[1].score);
      // Sunil's call (8 Dec) is newer than Ramesh's (20 Nov).
      expect(a.hits[0].callStartedAt, greaterThan(a.hits[1].callStartedAt));
    });

    test('x1.3 for a Passage that holds the requested entity kind', () async {
      final idx = ScriptedIndex()..passageOrder = [demo.pTileDelivery, demo.pTileQuote];
      final res = await searchWith(idx).search(SearchRequest(query: 'tiles', personId: demo.ramesh, hasKind: 'amount'));
      final quote = res.hits.singleWhere((h) => h.passageId == demo.pTileQuote);
      final delivery = res.hits.singleWhere((h) => h.passageId == demo.pTileDelivery);
      expect(quote.score, closeTo(rrf(quote) * 1.3, 1e-12));
      expect(delivery.score, closeTo(rrf(delivery), 1e-12));
      expect(res.hits.first.passageId, demo.pTileQuote);
    });

    test('x1.2 for an exact role or alias match', () async {
      final idx = ScriptedIndex();
      final res = await searchWith(idx).search(const SearchRequest(query: 'pipe leak', role: 'plumber'));
      expect(res.hits, isNotEmpty);
      for (final h in res.hits) {
        expect(h.score, closeTo(rrf(h) * 1.2, 1e-12));
      }
      // A partial role filter still matches, without the exact-match boost.
      final partial = await searchWith(idx).search(const SearchRequest(query: 'tiles', role: 'tile'));
      expect(partial.hits.map((h) => h.personId).toSet(), {demo.ramesh});
      for (final h in partial.hits) {
        expect(h.score, closeTo(rrf(h), 1e-12));
      }
      // An alias said in the query counts too ("dakiya").
      final alias = await searchWith(idx).search(const SearchRequest(query: 'dakiya'));
      expect(alias.hits.first.passageId, demo.pDakiya);
      expect(alias.hits.first.score, closeTo(rrf(alias.hits.first) * 1.2, 1e-12));
    });

    test('"last time" questions sort newest Call first; others by score', () async {
      final idx = ScriptedIndex()..passageOrder = [demo.pTileOld];
      final s = searchWith(idx);
      final normal = await s.search(SearchRequest(query: 'designs showroom tiles', personId: demo.ramesh));
      expect(normal.hits.first.passageId, demo.pTileOld);
      final last = await s.search(
          SearchRequest(query: 'designs showroom tiles', rawQuery: 'when did Ramesh last call?', personId: demo.ramesh, lastTime: null));
      expect(last.hits.first.passageId, isNot(demo.pTileOld));
      final dates = [for (final h in last.hits) h.callStartedAt];
      expect(dates, [...dates]..sort((a, b) => b.compareTo(a)));
    });
  });

  group('on a phone with many calls', () {
    late int older, newer;
    late List<int> loose;

    /// Two calls about the generator, and 40 newer ones that share a word.
    setUp(() {
      final seed = AskSeed(mdb);
      int say(String who, int day, String words) {
        final p = seed.person(name: who, role: 'shop', phones: ['+9197${'$day${who.length}'.padLeft(8, '0')}'], embed: false);
        final call = seed.call(personId: p, startedAt: AskSeed.at(1, 9) + day * Duration.millisecondsPerDay);
        return seed.passage(callId: call, idx: 0, textOriginal: words, rewriteEn: words, keywords: const [], embed: false);
      }

      older = say('Volt', 1, 'The generator rental is 4,000 a day.');
      newer = say('Volts', 2, 'The generator rental is 3,500 a day now.');
      loose = [for (var i = 0; i < 40; i++) say('Shop ${'x' * i}', 3 + i, 'The rental number $i is on the board.')];
    });

    test('"last time" is the newest that fits, not the newest of all', () async {
      final s = searchWith(ScriptedIndex()
        ..passageOrder = [older, newer, ...loose]
        ..near = 2);
      for (final raw in ['What was the generator rental last time?', 'पिछली बार generator rental कितना था?']) {
        final hits = (await s.search(SearchRequest(query: 'generator rental', rawQuery: raw))).hits;
        expect([for (final h in hits.take(2)) h.passageId], [newer, older], reason: raw);
      }
      net.online = false;
      final offline = await s.search(const SearchRequest(query: 'latest generator rental'));
      expect(offline.offline, isTrue);
      expect([for (final h in offline.hits.take(2)) h.passageId], [newer, older]);
      net.online = true;
      final other = (await s.search(const SearchRequest(query: 'generator rental'))).hits;
      expect(other.first.passageId, older, reason: 'by score');
    });

    test('the best by meaning is returned, however many share a word', () async {
      final plumber = demo.pPlumber;
      final s = searchWith(ScriptedIndex()..passageOrder = [plumber, ...loose]);
      final res = await s.search(const SearchRequest(query: 'rental board'));
      expect(res.hits, hasLength(8));
      expect([for (final h in res.hits) h.passageId], contains(plumber));
      expect([for (final h in res.hits) h.score], [for (final h in res.hits) h.score]..sort((a, b) => b.compareTo(a)));
    });

    test('a small k returns the best of each list, not the weakest', () async {
      final byWords = searchWith(ScriptedIndex());
      final words = [
        for (final h in (await byWords.search(const SearchRequest(query: 'rental board', k: 6))).hits) h.passageId,
      ];
      final middling = words.sublist(3);
      final s = searchWith(ScriptedIndex()..passageOrder = [demo.pPlumber, demo.pDakiya, demo.pTileQuote, ...middling]);
      Future<List<PassageHit>> top(int k) async => (await s.search(SearchRequest(query: 'rental board', k: k))).hits;

      const bestRanks = {
        1: [1],
        2: [1, 1],
        3: [1, 1, 2],
        5: [1, 1, 2, 2, 3],
      };
      for (final MapEntry(key: k, value: ranks) in bestRanks.entries) {
        final got = [for (final h in await top(k)) math.min(h.ftsRank ?? 99, h.vectorRank ?? 99)]..sort();
        expect(got, ranks, reason: 'k $k');
      }
      expect(
        {for (final h in await top(8)) h.passageId},
        {demo.pPlumber, demo.pDakiya, demo.pTileQuote, ...words.take(5)},
        reason: 'room for the best of each list and two that are middling in both',
      );
    });

    test('words that are in every call do not count, unless there are no others', () async {
      final s = searchWith(ScriptedIndex());
      final hits = (await s.search(const SearchRequest(query: 'how much is one generator'))).hits;
      expect({for (final h in hits) h.passageId}, {older, newer});
      expect(ftsTokens('जनरेटर का किराया कितना है'), ['जनरेटर', 'किराया']);
      expect(ftsTokens('much'), ['much']);
    });
  });

  group('filters', () {
    late CallSearch s;
    setUp(() => s = searchWith(BlobScanIndex(mdb)));

    test('person_id', () async {
      final res = await s.search(SearchRequest(query: 'tiles parcel pipe money', personId: demo.ramesh));
      expect(res.hits, isNotEmpty);
      expect(res.hits.map((h) => h.personId).toSet(), {demo.ramesh});
    });

    test('role, including aliases', () async {
      final res = await s.search(const SearchRequest(query: 'parcel tiles pipe', role: 'dakiya'));
      expect(res.hits.map((h) => h.passageId), [demo.pDakiya]);
    });

    test('date range on the Call date', () async {
      final res = await s.search(SearchRequest(query: 'tiles', dateFrom: AskSeed.at(11, 1), dateTo: AskSeed.at(11, 30)));
      expect(res.hits.map((h) => h.passageId), [demo.pTileOld]);
      final none = await s.search(SearchRequest(query: 'tiles', dateFrom: AskSeed.at(12, 20)));
      expect(none.hits, isEmpty);
    });

    test('has_kind keeps Calls with that entity kind', () async {
      final res = await s.search(const SearchRequest(query: 'tiles delivery designs', hasKind: 'amount'));
      final ids = res.hits.map((h) => h.passageId).toSet();
      expect(ids, containsAll([demo.pTileQuote, demo.pTileDelivery]));
      expect(ids, isNot(contains(demo.pTileOld)));
      expect(ids, isNot(contains(demo.pDakiya)));
    });

    test('k defaults to 8 and is capped at 12', () async {
      AskSeed(mdb, embeddings: emb).randomPassages(30);
      for (final pid in mdb.db.select("SELECT id FROM passage WHERE text_original LIKE 'bulk %'").map((r) => r['id'])) {
        mdb.db.execute('INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) '
            "VALUES (?, 'bulk', 'bulk', '', 'bulk')", [pid]);
      }
      expect((await s.search(const SearchRequest(query: 'bulk'))).hits, hasLength(8));
      expect((await s.search(const SearchRequest(query: 'bulk', k: 50))).hits, hasLength(12));
    });
  });

  group('results', () {
    late CallSearch s;
    setUp(() => s = searchWith(BlobScanIndex(mdb)));

    test('carry Person, date, offset, entities and neighbouring Passages', () async {
      final res = await s.search(const SearchRequest(query: 'tile price quote boxes'));
      final h = res.hits.first;
      expect(h.passageId, demo.pTileQuote);
      expect(h.personName, 'Ramesh');
      expect(h.chipLabel, 'Ramesh · 3 Dec · 02:14');
      expect(h.seekMs, 133000);
      expect(h.entities.map((e) => e.kind), ['amount', 'quantity']);
      expect(h.neighbours.map((n) => n.passageId), [demo.pTileDelivery]);
      final json = h.toToolJson();
      expect(json['offset'], '02:14');
      expect(json['text_original'], contains('barah hazaar'));
    });

    test("the User's raw words are searched too (any language)", () async {
      final res = await s.search(const SearchRequest(query: 'qqqq', rawQuery: 'barah hazaar'));
      expect(res.hits.first.passageId, demo.pTileQuote);
    });

    test('FTS5 syntax in the query is searched as plain words', () async {
      for (final q in ['tiles"', 'tiles AND', 'NEAR(tiles', 'rewrite_en:tiles', 'tiles*', '^tiles', '(tiles)', '"']) {
        final res = await s.search(SearchRequest(query: q));
        if (q != '"') expect(res.hits, isNotEmpty, reason: q);
      }
    });
  });

  group('offline', () {
    test('no network: FTS-only results flagged "Offline results"', () async {
      net.online = false;
      final res = await searchWith(BlobScanIndex(mdb)).search(const SearchRequest(query: 'tile price quote'));
      expect(res.offline, isTrue);
      expect(res.label, 'Offline results');
      expect(emb.calls, 0);
      expect(res.hits.first.passageId, demo.pTileQuote);
      expect(res.hits.every((h) => h.vectorRank == null), isTrue);
    });

    test('an embedding failure also falls back to FTS only', () async {
      emb.failWith = ApiTimeout('embed');
      final res = await searchWith(BlobScanIndex(mdb)).search(const SearchRequest(query: 'tile price quote'));
      expect(res.offline, isTrue);
      expect(res.hits, isNotEmpty);
    });

    test('online results use vectors and are not flagged', () async {
      final res = await searchWith(BlobScanIndex(mdb)).search(const SearchRequest(query: 'tile price quote'));
      expect(res.offline, isFalse);
      expect(res.label, isNull);
      expect(res.hits.any((h) => h.vectorRank != null), isTrue);
      expect(emb.batches.single.single, startsWith(EmbedText.queryInstruction));
    });
  });

  group('fast path', () {
    test('which queries skip the agent', () {
      for (final q in ['mailman', 'tile guy', 'Raju courier', 'dakiya', 'राजू कूरियर', 'राजू का नंबर', 'சிமெண்ட் விலை']) {
        expect(isFastQuery(q), isTrue, reason: q);
      }
      for (final q in ['what did the tile guy quote', 'mailman?', 'kitna bola plumber', 'when is the delivery', 'tile guy quote price', //
        'भाव क्या था', 'सामान कहाँ है', 'राजू कधी येणार', 'விலை என்ன', 'cement rate kitni', 'Raju kidhar hai', 'kyu nahi aaya']) {
        expect(isFastQuery(q), isFalse, reason: q);
      }
    });

    test('"mailman" finds the dakiya through keywords_en, at once', () async {
      final s = searchWith(BlobScanIndex(mdb));
      final fast = s.fast('mailman');
      expect(fast.immediate.people.map((p) => p.personId), contains(demo.dakiya));
      expect(fast.immediate.people.first.name, 'Dakiya');
      expect(fast.immediate.passages.first.passageId, demo.pDakiya);
      expect(fast.immediate.withVectors, isFalse);
      final merged = await fast.merged;
      expect(merged.withVectors, isTrue);
      expect(merged.offline, isFalse);
      expect(merged.people.first.personId, demo.dakiya);
      expect(merged.passages.first.passageId, demo.pDakiya);
    });

    test('a prefix works while typing', () async {
      final fast = searchWith(BlobScanIndex(mdb)).fast('mailm');
      expect(fast.immediate.people.map((p) => p.personId), contains(demo.dakiya));
      await fast.merged;
    });

    test('People match by name and role in person_fts', () async {
      final fast = searchWith(BlobScanIndex(mdb)).fast('plumber');
      expect(fast.immediate.people.first.personId, demo.sunil);
      await fast.merged;
    });

    test('offline: the merged result is the keyword result, flagged', () async {
      net.online = false;
      final fast = searchWith(BlobScanIndex(mdb)).fast('mailman');
      final merged = await fast.merged;
      expect(merged.offline, isTrue);
      expect(merged.people.first.personId, demo.dakiya);
    });
  });
}
