// Debug "Prepare supplier replay": seeded earlier quotes in the replay
// sandbox give a replayed supplier call the automatic answer and the
// changed-rate flag. Offline, no model calls.
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'script.dart';

void main() {
  late Script h;
  final assists = <LiveAssist>[];
  setUp(() async {
    h = Script();
    await h.init();
    assists.clear();
    h.brain.assists.listen(assists.add);
  });
  tearDown(() => h.close());

  Iterable<LiveAssist> kind(LiveAssistKind k) => assists.where((x) => x.kind == k);
  int calls(MemoryStore s) => s.m.db.select('SELECT count(*) AS n FROM call').single['n'] as int;

  Future<void> replay() async {
    h.brain.replayWav(Uint8List.fromList([...IoCaptureFiles.wavHeader(640000), ...Uint8List(640000)]), e164: replayCallerE164);
    await flush();
  }

  Future<void> say(String text, double at) async {
    h.simSockets.last.emitFinal(text, startS: at);
    await flush();
    await h.advance(CallBrain.assistDebounceMs);
  }

  test('seeds two indexed calls in the sandbox only, once', () {
    expect(seedReplaySupplierHistory(h.sandbox.memory, nowMs: h.now), 2);
    expect(seedReplaySupplierHistory(h.sandbox.memory, nowMs: h.now), 0, reason: 'pressing it again adds nothing');
    expect(calls(h.sandbox.memory), 2);
    expect(calls(h.store), 0, reason: "the User's Memory is never touched");
    final rows = h.sandbox.memory.m.db.select('SELECT source_key, started_at FROM call ORDER BY id');
    for (final r in rows) {
      expect(r['source_key'] as String, startsWith(replayDemoSourcePrefix));
      expect(h.now - (r['started_at'] as int), greaterThanOrEqualTo(7 * Duration.millisecondsPerDay));
    }
  });

  test('a replayed supplier call answers ₹59 per sq ft, labelled Replay', () async {
    seedReplaySupplierHistory(h.sandbox.memory, nowMs: h.now);
    await replay();
    await say('vitrified tile ka rate kya hai?', 3);
    final a = kind(LiveAssistKind.answer).single;
    expect(a.replay, isTrue);
    expect(a.answer!.text, '₹59 per sq ft');
  });

  test('then a new steel rate is flagged against ₹60 per kg', () async {
    seedReplaySupplierHistory(h.sandbox.memory, nowMs: h.now);
    await replay();
    await say('vitrified tile ka rate kya hai?', 3);
    await say('Fe500 TMT 65 rupaye kilo', 13);
    final q = h.views.last.lastQuote!;
    expect((q.amountPaise, q.unit, q.same), (6000, 'kg', false));
    expect(kind(LiveAssistKind.quote).last.changedQuote, q);
    expect(h.levels, isNot(contains(TrustLevel.beCareful)), reason: 'a price change alone is not a warning');
  });

  test('without the seed a replay has no earlier quote', () async {
    await replay();
    await say('vitrified tile ka rate kya hai?', 3);
    expect(kind(LiveAssistKind.answer), isEmpty);
  });
}
