// The Worker adapter on core's contract v1: status mapping, bounded
// parsing, and one request to a loopback server (127.0.0.1 only; no real
// network).
import 'dart:convert';
import 'dart:io';

import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/worker_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'research_doubles.dart';

Matcher fails(ResearchProblem p) => throwsA(isA<ResearchException>().having((e) => e.problem, 'problem', p));

String err(String code) => jsonEncode({'error': 'x', 'code': code});

void main() {
  final request = tmt.toRequest()!;

  group('interpret', () {
    test('200 decodes core\'s fixture body', () {
      final body = jsonEncode(fixture()['response']);
      final r = WorkerResearchClient.interpret(200, null, body);
      expect(r.query, tmtText);
      expect(r.sources, hasLength(5));
      expect(r.checkedAt, DateTime.utc(2026, 12, 19, 4, 30));
    });

    test('a 200 that is not the contract is a bad answer, not a crash', () {
      expect(() => WorkerResearchClient.interpret(200, null, '{"status":"maybe"}'), fails(ResearchProblem.badAnswer));
      expect(() => WorkerResearchClient.interpret(200, null, 'not json'), fails(ResearchProblem.badAnswer));
    });

    test('core error codes map to what the app does', () {
      expect(() => WorkerResearchClient.interpret(400, null, err('invalid')), fails(ResearchProblem.refused));
      expect(() => WorkerResearchClient.interpret(413, null, err('too_large')), fails(ResearchProblem.refused));
      expect(() => WorkerResearchClient.interpret(401, null, err('unauthorized')), fails(ResearchProblem.auth));
      expect(() => WorkerResearchClient.interpret(429, '3600', err('daily_limit')), fails(ResearchProblem.quota));
      expect(
        () => WorkerResearchClient.interpret(429, '120', err('rate_limited')),
        throwsA(
          isA<ResearchException>()
              .having((e) => e.problem, 'problem', ResearchProblem.busy)
              .having((e) => e.retryAfter, 'retryAfter', const Duration(minutes: 2)),
        ),
      );
      expect(() => WorkerResearchClient.interpret(503, null, err('disabled')), fails(ResearchProblem.disabled));
      expect(() => WorkerResearchClient.interpret(502, null, err('upstream')), fails(ResearchProblem.busy));
      expect(() => WorkerResearchClient.interpret(504, null, err('upstream')), fails(ResearchProblem.busy));
      // A Worker without the route: search is off, not busy.
      expect(() => WorkerResearchClient.interpret(404, null, 'Not found'), fails(ResearchProblem.disabled));
      expect(() => WorkerResearchClient.interpret(500, null, ''), fails(ResearchProblem.busy));
    });
  });

  test('no Worker configured: disabled without any request', () async {
    final c = WorkerResearchClient(baseUrl: '', token: 'app-token');
    await expectLater(c.search(request), fails(ResearchProblem.disabled));
  });

  group('loopback', () {
    late HttpServer server;
    late List<(String, String?, Map<String, dynamic>)> seen;
    var reply = (200, '');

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

    test('posts core\'s request body with the app token, nothing else', () async {
      reply = (200, jsonEncode(fixture()['response']));
      final r = await client().search(request);
      expect(r.sources, hasLength(5));
      final (path, auth, json) = seen.single;
      expect(path, '/research/search');
      expect(auth, 'Bearer app-token');
      expect(json, fixture()['request']);
    });

    test('daily limit from the Worker stops', () async {
      reply = (429, err('daily_limit'));
      await expectLater(client().search(request), fails(ResearchProblem.quota));
    });

    test('an answer that takes too long or breaks off is busy, not offline', () async {
      final slow = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => slow.close(force: true));
      slow.listen((_) {});
      final c = WorkerResearchClient(
        baseUrl: 'http://127.0.0.1:${slow.port}',
        token: 't',
        timeout: const Duration(milliseconds: 300),
      );
      await expectLater(c.search(request), fails(ResearchProblem.busy));

      final dropped = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(dropped.close);
      dropped.listen((s) => s.listen((_) => s.close()));
      final d = WorkerResearchClient(baseUrl: 'http://127.0.0.1:${dropped.port}', token: 't');
      await expectLater(d.search(request), fails(ResearchProblem.busy));
    });

    test('nothing listening is offline', () async {
      final port = server.port;
      await server.close(force: true);
      final c = WorkerResearchClient(baseUrl: 'http://127.0.0.1:$port', token: 't');
      await expectLater(c.search(request), fails(ResearchProblem.offline));
    });
  });
}
