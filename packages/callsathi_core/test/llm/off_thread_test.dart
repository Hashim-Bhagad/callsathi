import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/src/llm/off_thread.dart' show decodeJsonOffThread, offThreadJsonBytes;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// Top-level parsers, so they can be sent to the worker isolate.
String _whereParsed(Object? json) => Isolate.current.debugName ?? '';
Object? _same(Object? json) => json;

Uint8List _jsonBytes(Object? value) => Uint8List.fromList(utf8.encode(jsonEncode(value)));

/// A big JSON body: [n] entries of padded text.
Map<String, Object?> _big(int n) => {
      'items': [for (var i = 0; i < n; i++) 'entry $i ${'x' * 200}'],
    };

/// Plain values only, so its tear-off can be sent to the worker isolate.
final class _Spawn {
  _Spawn(this.base);
  final String base;
  FireworksClient call() => FireworksClient(apiKey: 'k', baseUrl: base);
}

/// Counts the batches that stay on the direct client.
final class _Counting implements EmbeddingApi {
  _Counting(this.inner);
  final FireworksClient inner;
  int calls = 0;
  @override
  String get modelId => inner.modelId;
  @override
  int get dimensions => inner.dimensions;
  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) {
    calls++;
    return inner.embed(texts, timeout: timeout);
  }
}

void main() {
  group('decodeJsonOffThread', () {
    test('a small body decodes inline, a large one in a worker isolate', () async {
      final small = _jsonBytes({'a': 1});
      final large = _jsonBytes(_big(400));
      expect(large.length, greaterThanOrEqualTo(offThreadJsonBytes));
      final here = Isolate.current.debugName ?? '';
      expect(await decodeJsonOffThread(small, _whereParsed), here);
      expect(await decodeJsonOffThread(large, _whereParsed), 'callsathi_json');
    });

    test('both paths give the same value; an empty body is null', () async {
      final large = _jsonBytes(_big(400));
      expect(await decodeJsonOffThread(large, _same), await decodeJsonOffThread(large, _same, threshold: 1 << 30));
      expect(await decodeJsonOffThread(Uint8List(0), _same), isNull);
    });

    test('bad JSON in the worker still throws a FormatException', () async {
      final bad = Uint8List.fromList(utf8.encode('{"items": [${'"x",' * 20000}'));
      expect(bad.length, greaterThanOrEqualTo(offThreadJsonBytes));
      await expectLater(decodeJsonOffThread(bad, _same), throwsA(isA<FormatException>()));
    });

    test('a long diarized transcript downloads through the worker', () async {
      final entries = [
        for (var i = 0; i < 900; i++)
          {
            'transcript': 'Line $i: ${'haan ji ' * 10}',
            'start_time_seconds': i * 2.0,
            'end_time_seconds': i * 2.0 + 1.5,
            'speaker_id': 'SPEAKER_0${i % 2}',
          },
      ];
      final body = jsonEncode({
        'diarized_transcript': {'entries': entries},
      });
      expect(body.length, greaterThanOrEqualTo(offThreadJsonBytes));
      final stt = SarvamBatchClient(
        apiKey: 'k',
        client: MockClient((req) async {
          if (req.url.host == 'blob.example') return http.Response(body, 200);
          return http.Response(
            jsonEncode({
              'download_urls': {
                '0.json': {'file_url': 'https://blob.example/0.json?sig=1'},
              },
            }),
            200,
          );
        }),
      );
      final turns = await stt.download('job-1');
      expect(turns, hasLength(900));
      expect(turns[899].startMs, 1798000);
      expect(turns[899].speakerId, 'SPEAKER_01');
      expect(turns.first.text, startsWith('Line 0: haan ji'));
    });
  });

  group('OffThreadEmbeddings', () {
    late HttpServer server;
    late String base;
    var status = 200;
    var requests = 0;
    var size = 0; // 0: the size asked for

    setUp(() async {
      status = 200;
      requests = 0;
      size = 0;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://127.0.0.1:${server.port}/v1';
      server.listen((req) async {
        requests++;
        final body = jsonDecode(await utf8.decodeStream(req)) as Map;
        final input = (body['input'] as List).cast<String>();
        final dims = size > 0 ? size : body['dimensions'] as int;
        req.response.statusCode = status;
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          status != 200
              ? jsonEncode({
                  'error': {'message': 'nope'},
                })
              : jsonEncode({
                  // The shape Fireworks returns (object and model are
                  // required by the typed client). Out of order on purpose:
                  // the client sorts by index.
                  'object': 'list',
                  'model': 'accounts/fireworks/models/qwen3-embedding-8b',
                  'data': [
                    for (var i = input.length - 1; i >= 0; i--)
                      {
                        'object': 'embedding',
                        'index': i,
                        'embedding': [for (var k = 0; k < dims; k++) ((input[i].length + k * (i + 1)) % 7) - 3],
                      },
                  ],
                }),
        );
        await req.response.close();
      });
    });

    tearDown(() => server.close(force: true));

    List<String> texts(int n) => [for (var i = 0; i < n; i++) 'Passage $i about the rate of ${i * 12} boxes'];

    test('a large batch runs in the worker and matches the direct client', () async {
      final direct = _Counting(FireworksClient(apiKey: 'k', baseUrl: base));
      final api = OffThreadEmbeddings(direct, spawn: _Spawn(base).call);
      final off = await api.embed(texts(12));
      expect(direct.calls, 0, reason: 'twelve texts must not use the direct client');
      final on = await direct.inner.embed(texts(12));
      expect(off, hasLength(12));
      for (var i = 0; i < 12; i++) {
        expect(off[i], orderedEquals(on[i]));
        expect(off[i].length, 768);
      }
      expect(requests, 2);
      direct.inner.close();
    });

    test('a small batch stays on the direct client', () async {
      final direct = _Counting(FireworksClient(apiKey: 'k', baseUrl: base));
      final api = OffThreadEmbeddings(direct, spawn: _Spawn(base).call);
      expect(await api.embed(texts(3)), hasLength(3));
      expect(direct.calls, 1);
      expect(api.modelId, direct.modelId);
      expect(api.dimensions, 768);
      direct.inner.close();
    });

    test('an API error from the worker keeps its status and retry flag', () async {
      final direct = _Counting(FireworksClient(apiKey: 'k', baseUrl: base));
      final api = OffThreadEmbeddings(direct, spawn: _Spawn(base).call);
      status = 503;
      await expectLater(
        api.embed(texts(10)),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 503).having((e) => e.retryable, 'retryable', isTrue)),
      );
      status = 401;
      await expectLater(
        api.embed(texts(10)),
        throwsA(isA<ApiError>().having((e) => e.retryable, 'retryable', isFalse)),
      );
      expect(direct.calls, 0);
      direct.inner.close();
    });

    test('M8: vectors of another size throw a non-retryable ApiError, on both paths', () async {
      final direct = _Counting(FireworksClient(apiKey: 'k', baseUrl: base));
      final api = OffThreadEmbeddings(direct, spawn: _Spawn(base).call);
      size = 1024;
      final wrongSize = isA<ApiError>().having((e) => e.retryable, 'retryable', isFalse).having((e) => e.message, 'message', contains('1024'));
      await expectLater(api.embed(texts(3)), throwsA(wrongSize), reason: 'the direct client');
      await expectLater(api.embed(texts(10)), throwsA(wrongSize), reason: 'the worker');
      direct.inner.close();
    });
  });
}
