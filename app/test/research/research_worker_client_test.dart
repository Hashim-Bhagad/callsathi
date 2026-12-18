// The Worker adapter: status mapping, bounded parsing, and one request to a
// loopback server (127.0.0.1 only; no real network).
import 'dart:convert';
import 'dart:io';

import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/worker_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'research_doubles.dart';

Matcher fails(ResearchFailure f) => throwsA(isA<ResearchException>().having((e) => e.failure, 'failure', f));

String body({String status = 'ok', List<Map<String, Object?>>? rows}) => jsonEncode({
  'status': status,
  'checkedAt': '2026-12-19T04:30:00Z',
  'rows': rows ??
      [
        {
          'url': 'https://a.example.in/tmt',
          'publisher': 'Seller A',
          'fetchedAt': '2026-12-19T04:29:00Z',
          'span': 'Fe500 10 mm Rs 54 per kg',
          'unit': 'kg',
          'amount': 54,
          'currency': 'INR',
        },
      ],
});

void main() {
  group('interpret', () {
    test('200 parses bounded rows and drops unsafe ones', () {
      final rows = [
        for (var i = 0; i < 8; i++)
          {
            'url': 'https://s$i.example.in/p',
            'publisher': 'S$i',
            'fetchedAt': '2026-12-19T04:29:00Z',
            'span': 'x' * 900,
            'amount': 50 + i,
            'unit': 'kg',
          },
      ];
      rows.insert(0, {'url': 'http://plain.example.in', 'fetchedAt': '2026-12-19T04:29:00Z', 'span': 'no tls'});
      rows.insert(1, {'url': 'javascript:alert(1)', 'fetchedAt': '2026-12-19T04:29:00Z', 'span': 'bad'});
      final r = WorkerResearchClient.interpret(200, null, body(rows: rows));
      expect(r.status, ResearchStatus.ok);
      expect(r.rows.length, lessThanOrEqualTo(ResearchResponse.maxRows));
      expect(r.rows.every((x) => x.url.scheme == 'https'), isTrue);
      expect(r.rows.first.span.length, 400);
      expect(r.checkedAt, DateTime.utc(2026, 12, 19, 4, 30));
      expect(r.origin, ResultOrigin.live);
    });

    test('a saved result says so', () {
      final j = jsonDecode(body()) as Map<String, dynamic>..['origin'] = 'saved';
      expect(WorkerResearchClient.interpret(200, null, jsonEncode(j)).origin, ResultOrigin.saved);
    });

    test('errors map to plain states', () {
      expect(() => WorkerResearchClient.interpret(401, null, '{}'), fails(ResearchFailure.auth));
      expect(() => WorkerResearchClient.interpret(403, null, '{}'), fails(ResearchFailure.auth));
      expect(
        () => WorkerResearchClient.interpret(429, null, '{"error":"Daily limit reached"}'),
        fails(ResearchFailure.quota),
      );
      expect(() => WorkerResearchClient.interpret(429, null, '{"code":"quota"}'), fails(ResearchFailure.quota));
      expect(
        () => WorkerResearchClient.interpret(429, '120', '{"error":"Too many requests"}'),
        throwsA(isA<ResearchException>()
            .having((e) => e.failure, 'failure', ResearchFailure.busy)
            .having((e) => e.retryAfter, 'retryAfter', const Duration(minutes: 2))),
      );
      expect(() => WorkerResearchClient.interpret(503, null, '{"code":"disabled"}'), fails(ResearchFailure.disabled));
      expect(() => WorkerResearchClient.interpret(404, null, 'Not found'), fails(ResearchFailure.disabled));
      expect(() => WorkerResearchClient.interpret(503, null, '{"error":"x"}'), fails(ResearchFailure.busy));
      expect(() => WorkerResearchClient.interpret(500, null, ''), fails(ResearchFailure.busy));
      expect(() => WorkerResearchClient.interpret(400, null, '{}'), fails(ResearchFailure.refused));
      expect(() => WorkerResearchClient.interpret(200, null, '{"status":"maybe"}'), throwsFormatException);
    });
  });

  test('no Worker configured: disabled without any request', () async {
    final c = WorkerResearchClient(baseUrl: '', token: 'app-token');
    await expectLater(c.search(tmt, tmtText), fails(ResearchFailure.disabled));
  });

  group('loopback', () {
    late HttpServer server;
    late List<(String, String?, Map<String, dynamic>)> seen;
    var reply = (200, body());

    setUp(() async {
      seen = [];
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        final text = await utf8.decodeStream(req);
        seen.add((req.uri.path, req.headers.value('authorization'), jsonDecode(text) as Map<String, dynamic>));
        req.response
          ..statusCode = reply.$1
          ..headers.contentType = ContentType.json
          ..write(reply.$2);
        await req.response.close();
      });
    });
    tearDown(() => server.close(force: true));

    WorkerResearchClient client() =>
        WorkerResearchClient(baseUrl: 'http://127.0.0.1:${server.port}', token: 'app-token');

    test('posts only the four fields and the approved text, with the app token', () async {
      reply = (200, body());
      final r = await client().search(tmt, tmtText);
      expect(r.rows.single.publisher, 'Seller A');
      final (path, auth, json) = seen.single;
      expect(path, '/research/search');
      expect(auth, 'Bearer app-token');
      expect(json, {'item': 'TMT 10 mm', 'grade': 'Fe500', 'unit': 'kg', 'city': 'Pune', 'query': tmtText});
    });

    test('quota from the Worker stops', () async {
      reply = (429, '{"error":"Daily limit reached"}');
      await expectLater(client().search(tmt, tmtText), fails(ResearchFailure.quota));
    });

    test('nothing listening is offline', () async {
      final port = server.port;
      await server.close(force: true);
      final c = WorkerResearchClient(baseUrl: 'http://127.0.0.1:$port', token: 't');
      await expectLater(c.search(tmt, tmtText), fails(ResearchFailure.offline));
    });
  });
}
