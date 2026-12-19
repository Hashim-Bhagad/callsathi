// `tools/mock_cloud --script demo2`, through the real digest commit and the
// real CallBrain: the mock's own answers (digest, scam check, draft summary)
// answer the core's own requests. Pins the second mentor demo's call scenes
// so a change on either side shows here. Offline.
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../../../../tools/mock_cloud/bin/mock_cloud.dart' as mock;
import 'script.dart';

const ramesh = '+12025550123';
const caller = '+12025550124';

/// Routes each request to the mock builder the server would pick.
ChatResult answer(LlmRequest r) {
  final system = r.messages.where((m) => m['role'] == 'system').map((m) => '${m['content']}').join('\n');
  final Map<String, dynamic> body;
  if (system.contains('You read the last 60 seconds of a live phone call')) {
    body = mock.scamConfirmation(r.messages);
  } else if (system.contains('You write a quick draft summary of a phone call')) {
    body = mock.liveDraft(r.messages);
  } else if (system.startsWith('One phone call between')) {
    body = mock.digest(r.messages, r.jsonSchema);
  } else {
    throw StateError('unexpected request');
  }
  return response(body);
}

void main() {
  late Script h;
  final assists = <LiveAssist>[];
  final research = <ResearchSuggestion>[];
  setUp(() async {
    mock.scriptName = 'demo2';
    h = Script();
    h.llm.responder = answer;
    await h.init();
    assists.clear();
    research.clear();
    h.brain.assists.listen(assists.add);
    h.brain.researchSuggestions.listen(research.add);
  });
  tearDown(() async {
    mock.scriptName = 'scam';
    await h.close();
  });

  Iterable<LiveAssist> kind(LiveAssistKind k) => assists.where((x) => x.kind == k);

  /// Call 1 as the after-call pipeline commits it: the mock's transcript,
  /// chunked by the core, digested by the mock.
  Future<int> callOne() async {
    final person = h.store.people.ensureForNumber(ramesh);
    final start = h.now - 2 * Duration.millisecondsPerDay;
    final call = h.store.calls.insertCall(
      personId: person,
      sourceKey: 'log:demo2:1',
      e164: ramesh,
      direction: CallDirection.incoming,
      startedAtMs: start,
      endedAtMs: start + 40000,
      durationS: 40,
      ingestState: IngestState.digesting,
    );
    final turns = [
      for (final (spk, t0, t1, text) in mock.demo2DiarizedScripts[0])
        SttTurn(speakerId: spk, startMs: (t0 * 1000).round(), endMs: (t1 * 1000).round(), text: text),
    ];
    expect(h.pipeline.committer.storeTurns(call, h.store.calls.byId(call)!.ingestRev, turns), isTrue);
    expect(await h.pipeline.digestCall(call, queueEmbed: false, notify: false), isTrue, reason: 'the mock digest validates');
    return call;
  }

  /// One live call: each line a final in its own 4 s slot, as the mock sends,
/// with audio flowing as on a call.
  Future<void> live(String number, List<String> lines) async {
    await h.active(number: number);
    for (final (i, line) in lines.indexed) {
      if (line.isNotEmpty) h.sockets.last.emitFinal(line, startS: i * 4.0 + 0.3);
      await flush();
      // A real call keeps sending audio: two 2 s chunks a slot.
      await h.audio(2);
    }
  }

  test('call 1: two Passages, one price each, and its Promises', () async {
    final call = await callOne();
    final rows = h.db.db.select(
      "SELECT p.id, (SELECT count(*) FROM entity e WHERE e.passage_id = p.id AND e.kind = 'amount') AS n "
      'FROM passage p WHERE p.call_id = ? ORDER BY p.idx',
      [call],
    );
    expect([for (final r in rows) r['n']], [1, 1], reason: 'the live lookup skips a Passage with two prices');
    final promises = h.db.db.select('SELECT owed_by, what, due_at FROM promise WHERE call_id = ?', [call]);
    expect(promises.map((r) => r['what']), contains('Confirm the tile and steel order with Ramesh'));
  });

  test('call 2: last time ₹59 per sq ft, steel flagged against ₹60, and a Pune lookup offered', () async {
    await callOne();
    await live(ramesh, mock.demo2RealtimeScripts[1]);
    final a = kind(LiveAssistKind.answer).first;
    expect(a.answer!.source, AssistSource.quote);
    expect(a.answer!.text, '₹59 per sq ft');
    final flag = kind(LiveAssistKind.quote).where((x) => x.changedQuote != null).single;
    expect((flag.changedQuote!.amountPaise, flag.changedQuote!.unit), (6000, 'kg'));
    final s = research.single;
    expect((s.item, s.location), ('TMT', 'Pune'));
    expect(kind(LiveAssistKind.research).single.research!.id, s.id, reason: 'the slot asks "Look this up?"');
    expect(h.levels, isNot(contains(TrustLevel.beCareful)), reason: 'a supplier quoting a price is not a warning');
    expect(h.levels, isNot(contains(TrustLevel.likelyScam)));
  });

  test('call 3: a changed bank account and a push to pay now is a warning', () async {
    await live(caller, mock.demo2RealtimeScripts[2]);
    final last = h.states.last;
    expect(last.level, anyOf(TrustLevel.beCareful, TrustLevel.likelyScam));
    expect(last.reasons.map((r) => r.code), contains('payment_change'));
  });

  test('the same answers every run', () {
    List<Map<String, dynamic>> req(List<String> lines) => [
      {'role': 'system', 'content': 'You read the last 60 seconds of a live phone call transcript.'},
      {
        'role': 'user',
        'content': '{"transcript": [${lines.where((l) => l.isNotEmpty).map((l) => '{"text": "$l"}').join(',')}]}',
      },
    ];
    final once = mock.scamConfirmation(req(mock.demo2RealtimeScripts[2]));
    expect(mock.scamConfirmation(req(mock.demo2RealtimeScripts[2])), once);
    expect(once['scenario'], 'payment_change');
    expect((once['ask'] as Map)['code'], 'transfer_money');
    expect(mock.scamConfirmation(req(mock.demo2RealtimeScripts[1]))['money_request'], isFalse,
        reason: 'a quoted price is not a request for money');
  });
}
