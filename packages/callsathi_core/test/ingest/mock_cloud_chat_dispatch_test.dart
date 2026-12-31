// The mock server (tools/mock_cloud) picks its answer from the request. The
// after-call digest and the inquiry brief open their system prompts with the
// same words, so each must get the answer its own parser accepts. Loopback
// only.
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import '../../../../tools/mock_cloud/bin/mock_cloud.dart' as mock;

void main() {
  late HttpServer server;
  late FireworksClient llm;
  var requests = 0;

  setUp(() async {
    requests = 0;
    final cloud = mock.MockCloud();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requests++;
      await cloud.handle(req);
    });
    llm = FireworksClient(apiKey: 'none', baseUrl: 'http://127.0.0.1:${server.port}/inference/v1');
  });
  tearDown(() async {
    llm.close();
    await server.close(force: true);
  });

  // An ordinary call from a number that is not saved: the tiles order.
  final turns = [
    for (final (i, (spk, t0, t1, text)) in mock.businessDiarizedScript.indexed)
      DigestTurn(idx: i, speakerId: spk, startMs: (t0 * 1000).round(), endMs: (t1 * 1000).round(), text: text),
  ];
  const callStartMs = 1765000000000;

  test('an inquiry brief request gets an answer the inquiry parser accepts', () async {
    final brief = await InquiryRunner(llm).run(InquiryInput(callStartMs: callStartMs, turns: turns));
    expect(brief, isNull, reason: 'the generic answer says it is not an inquiry');
    expect(requests, 1, reason: 'a digest in its place fails validation and is asked for again');
  });

  test('a digest request gets the scripted digest', () async {
    final result = await DigestRunner(llm).run(
      DigestInput(
        callStartMs: callStartMs,
        direction: CallDirection.incoming,
        turns: turns,
        chunks: chunkTurns([
          for (final t in turns)
            ChunkTurn(idx: t.idx, startMs: t.startMs, endMs: t.endMs, text: t.text, speakerId: t.speakerId),
        ]),
      ),
    );
    expect(result, isA<DigestOk>());
    expect((result as DigestOk).output.promises, hasLength(2), reason: 'the tiles order has a Promise each way');
    expect(requests, 1);
  });
}
