import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

/// A local stand-in for Sarvam's realtime endpoint.
class FakeSarvamServer {
  late HttpServer _server;
  final List<Uri> uris = [];
  final List<String?> keys = [];
  final List<WebSocket> sockets = [];
  final List<Map<String, dynamic>> received = [];
  final _connections = StreamController<WebSocket>.broadcast();

  Stream<WebSocket> get connections => _connections.stream;
  String get endpoint => 'ws://127.0.0.1:${_server.port}/speech-to-text-realtime/ws';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen((req) async {
      uris.add(req.uri);
      keys.add(req.headers.value('api-subscription-key'));
      final ws = await WebSocketTransformer.upgrade(req);
      sockets.add(ws);
      ws.listen((m) => received.add((jsonDecode(m as String) as Map).cast()));
      _connections.add(ws);
      ws.add(jsonEncode({'event': 'session.begin'}));
    });
  }

  Iterable<Map<String, dynamic>> get audio => received.where((m) => m['event'] == 'audio_input');

  Future<void> stop() async {
    for (final s in sockets) {
      await s.close();
    }
    await _server.close(force: true);
  }
}

Future<void> until(bool Function() cond, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (!cond()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late FakeSarvamServer server;
  late SarvamRealtimeTranscriber client;
  late FakeClock clock;
  late List<TranscriptEvent> events;
  late List<bool> connected;

  setUp(() async {
    server = FakeSarvamServer();
    await server.start();
    clock = FakeClock();
    client = SarvamRealtimeTranscriber(
      apiKey: 'test-key',
      clock: clock,
      endpoint: server.endpoint,
      backoff: const [Duration(milliseconds: 20), Duration(milliseconds: 40), Duration(milliseconds: 80)],
    );
    events = [];
    connected = [];
    client.events.listen(events.add);
    client.connected.listen(connected.add);
  });

  tearDown(() async {
    await client.dispose();
    await server.stop();
  });

  test('connects with the documented query and the subscription-key header', () async {
    await client.start(languageCode: 'hi-IN', keyterms: ['OTP', 'UPI', 'KYC', 'Raju courier']);
    await until(() => server.uris.isNotEmpty);
    final q = server.uris.single.queryParameters;
    expect(server.uris.single.path, '/speech-to-text-realtime/ws');
    expect(q['model'], 'saaras:v4');
    expect(q['mode'], 'codemix');
    expect(q['language_code'], 'hi-IN');
    expect(q['encoding'], 'linear16');
    expect(q['sample_rate'], '16000');
    expect(q['return_timestamps'], 'true');
    expect(jsonDecode(q['keyterms']!), ['OTP', 'UPI', 'KYC', 'Raju courier']);
    expect(server.keys.single, 'test-key');
    expect(connected, [true]);
  });

  test('keyterms: at most 50, each at most 64 characters', () {
    final uri = client.buildUri(languageCode: 'mr-IN', keyterms: [
      'x' * 65,
      for (var i = 0; i < 60; i++) 'term$i',
    ]);
    final terms = jsonDecode(uri.queryParameters['keyterms']!) as List;
    expect(terms, hasLength(50));
    expect(terms.every((t) => (t as String).length <= 64), isTrue);
    expect(terms.first, 'term0');
  });

  test('sends audio_input per 100 ms of audio and end at hang-up', () async {
    await client.start(languageCode: 'hi-IN', keyterms: const []);
    final pcm = Uint8List.fromList(List.generate(7000, (i) => i % 256));
    client.addPcm(Uint8List.sublistView(pcm, 0, 1000));
    client.addPcm(Uint8List.sublistView(pcm, 1000));
    await until(() => server.audio.length == 2);
    final frames = server.audio.map((m) => base64Decode(m['audio'] as String)).toList();
    expect(frames.every((f) => f.length == 3200), isTrue);
    expect(frames.expand((f) => f).toList(), pcm.sublist(0, 6400));
    await client.stop();
    await until(() => server.received.any((m) => m['event'] == 'end'));
    expect(server.audio.length, 3, reason: 'the remainder is flushed before end');
  });

  test('turns transcript.partial and transcript.final into events', () async {
    await client.start(languageCode: 'hi-IN', keyterms: const []);
    await until(() => server.sockets.isNotEmpty);
    clock.advance(const Duration(seconds: 3));
    server.sockets.single
      ..add(jsonEncode({'event': 'transcript.partial', 'text': 'OTP ba'}))
      ..add(jsonEncode({'event': 'transcript.final', 'text': 'OTP bata dijiye', 'start_s': 1.2, 'end_s': 2.6}));
    await until(() => events.length == 2);
    expect(events[0].isFinal, isFalse);
    expect(events[1].isFinal, isTrue);
    expect(events[1].text, 'OTP bata dijiye');
    expect(events[1].startS, 1.2);
    expect(events[1].endS, 2.6);
    expect(events[1].receivedAtMs, clock.nowMs());
  });

  test('reconnects after a drop, without replaying audio', () async {
    await client.start(languageCode: 'hi-IN', keyterms: const []);
    await until(() => server.sockets.length == 1);
    await server.sockets.first.close(1011, 'internal');
    await until(() => connected.contains(false));
    client.addPcm(Uint8List(3200 * 3)); // while disconnected: dropped
    await until(() => server.sockets.length == 2);
    await until(() => client.isConnected);
    expect(connected, [true, false, true]);
    expect(server.audio, isEmpty);
    client.addPcm(Uint8List(3200));
    await until(() => server.audio.length == 1);
  });

  test('retries on the 1, 2, 4 s schedule, then gives up', () async {
    final attempts = <DateTime>[];
    final flaky = SarvamRealtimeTranscriber(
      apiKey: 'k',
      clock: clock,
      backoff: const [Duration(milliseconds: 20), Duration(milliseconds: 40), Duration(milliseconds: 80)],
      connector: (uri, headers) async {
        attempts.add(DateTime.now());
        throw const SocketException('unreachable');
      },
    );
    await flaky.start(languageCode: 'hi-IN', keyterms: const []);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(attempts, hasLength(4), reason: 'the first try plus 3 retries');
    final gaps = [for (var i = 1; i < attempts.length; i++) attempts[i].difference(attempts[i - 1]).inMilliseconds];
    expect(gaps[0], greaterThanOrEqualTo(18));
    expect(gaps[1], greaterThanOrEqualTo(38));
    expect(gaps[2], greaterThanOrEqualTo(78));
    expect(flaky.isConnected, isFalse);
    await flaky.dispose();
  });

  test('the default schedule is 1, 2 and 4 s', () {
    expect(SarvamRealtimeTranscriber(apiKey: 'k', clock: clock).backoff,
        const [Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 4)]);
  });

  test('a fatal close (bad key) is not retried', () async {
    await client.start(languageCode: 'hi-IN', keyterms: const []);
    await until(() => server.sockets.length == 1);
    server.sockets.first.add(jsonEncode({'event': 'error', 'code': 'invalid_subscription_key', 'is_fatal': true}));
    await server.sockets.first.close(1003);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(server.sockets, hasLength(1));
    expect(client.isConnected, isFalse);
  });

  test('feeds a TrustSession end to end', () async {
    final session = TrustSession(party: PartyKind.unsavedPerson, userName: 'Asha', clock: clock, speakerOn: true);
    client.events.listen(session.addTranscript);
    await client.start(languageCode: 'hi-IN', keyterms: const []);
    await until(() => server.sockets.isNotEmpty);
    server.sockets.single.add(jsonEncode({'event': 'transcript.final', 'text': 'barah hazaar', 'start_s': 0, 'end_s': 1}));
    await until(() => session.state.chips.isNotEmpty);
    expect(session.state.chips.single.valueNum, 12000);
    await session.close();
  });
}
