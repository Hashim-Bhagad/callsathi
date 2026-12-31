import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

void main() {
  for (final fts5 in [true, false]) {
    group(fts5 ? 'FTS5' : 'LIKE fallback', () => _runPitchMatcherTests(fts5: fts5));
  }
}

void _runPitchMatcherTests({required bool fts5}) {
  late MemoryDatabase mdb;
  late DemoMemory demo;
  final emb = FakeEmbeddingApi();
  late FakeClock clock;

  setUp(() {
    mdb = MemoryDatabase.inMemory(fts5Available: fts5);
    demo = DemoMemory.build(mdb, embeddings: emb, index: BlobScanIndex(mdb));
    clock = FakeClock(AskSeed.at(12, 10));
    emb.calls = 0;
  });
  tearDown(() => mdb.close());

  // The fake embedder hashes words, so its cosines run lower than Qwen3's.
  PitchMatcher matcher({int? personId, EmbeddingApi? embeddings, double minCosine = 0.2}) =>
      PitchMatcher(mdb, clock: clock, personId: personId ?? demo.ramesh, embeddings: embeddings, minCosine: minCosine);

  test("loads the Person's pitch sections and the general ones only", () {
    expect(matcher().sections.map((s) => s.id), demo.noteSections);
    expect(matcher(personId: demo.sunil).hasPitch, isFalse);
  });

  test('interview questions and code get no section, whatever the Notes hold', () async {
    mdb.db.execute("UPDATE note_section SET heading = 'Tell me about yourself', body = 'I am a bulk discount expert.' WHERE id = ?", [demo.noteSections[0]]);
    expect(matcher().sections.map((s) => s.id), demo.noteSections.skip(1));
    mdb.db.execute("UPDATE note_section SET heading = 'Discount', body = 'def add(a, b): return bulk + discount' WHERE id = ?", [demo.noteSections[0]]);
    expect(matcher().sections.map((s) => s.id), demo.noteSections.skip(1));
    mdb.db.execute("UPDATE note_section SET body = 'bulk discount yourself strengths' WHERE id = ?", [demo.noteSections[0]]);
    final m = matcher(embeddings: emb);
    expect(m.sections, hasLength(demo.noteSections.length));
    expect(await m.onFinalSegment('So tell me about yourself, and what are your strengths?'), isNull);
    expect(emb.calls, 0);
    expect((await m.onFinalSegment('Is there a bulk discount?'))!.section.id, demo.noteSections[0]);
  });

  test('an arrow in front of a price or a number of days does not hide a section', () async {
    mdb.db.execute("UPDATE note_section SET heading = 'Discount', body = 'Bulk discount: 62 => 58. Delivery => 3 days' WHERE id = ?", [demo.noteSections[0]]);
    expect((await matcher().onFinalSegment('Is there a bulk discount?'))!.section.id, demo.noteSections[0]);
  });

  test('two shared words highlight a section without any network call', () async {
    final m = matcher(embeddings: emb);
    final hit = await m.onFinalSegment('Can you give a bulk discount on these boxes?');
    expect(hit!.section.id, demo.noteSections[0]);
    expect(hit.via, PitchMatchVia.keywords);
    expect(emb.calls, 0);
  });

  test('one common shared word does not move the highlight', () async {
    final m = matcher();
    await m.onFinalSegment('bulk discount please');
    final before = m.current;
    final after = await m.onFinalSegment('the kitchen lights are off today, okay');
    expect(after, same(before));
  });

  test('meaning match runs at most every 3 s and keeps the last highlight between', () async {
    final m = matcher(embeddings: emb);
    // One shared word: not enough for keywords, close enough in meaning.
    final first = await m.onFinalSegment('which colours suit');
    expect(first!.section.id, demo.noteSections[1]);
    expect(first.via, PitchMatchVia.meaning);
    expect(emb.calls, 1);
    clock.advance(const Duration(seconds: 1));
    expect(await m.onFinalSegment('zzz qqq'), same(first));
    expect(emb.calls, 1, reason: 'within 3 s of the last vector query');
    clock.advance(const Duration(seconds: 2));
    expect(await m.onFinalSegment('zzz qqq'), same(first), reason: 'no match keeps the highlight');
    expect(emb.calls, 2);
  });

  test('offline (embedding fails) falls back to keywords quietly', () async {
    final failing = FakeEmbeddingApi()..failWith = ApiTimeout('embed');
    final m = matcher(embeddings: failing);
    expect(await m.onFinalSegment('something unrelated entirely'), isNull);
    expect((await m.onFinalSegment('bulk discount for fifty boxes'))!.section.id, demo.noteSections[0]);
  });
}
