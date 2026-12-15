/// FireworksClient on langchain_openai: the request bodies, the reply
/// mapping back to OpenAI-format maps, and the error mapping. Offline, on an
/// injected MockClient.
library;

import 'dart:convert';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

Map<String, dynamic> _completion(Map<String, dynamic> message, {String finish = 'stop', Map<String, dynamic>? usage}) => {
      'id': 'chatcmpl-1',
      'object': 'chat.completion',
      'created': 1765700000,
      'model': 'accounts/fireworks/models/glm-5p3-flash',
      'choices': [
        {'index': 0, 'finish_reason': finish, 'message': message, 'logprobs': null},
      ],
      'usage': ?usage,
    };

/// A client that answers every request with [reply] and keeps the bodies.
(FireworksClient, List<Map<String, dynamic>>) _client(http.Response Function() reply) {
  final sent = <Map<String, dynamic>>[];
  final fw = FireworksClient(
    apiKey: 'k',
    client: MockClient((req) async {
      sent.add((jsonDecode(req.body) as Map).cast<String, dynamic>());
      return reply();
    }),
  );
  return (fw, sent);
}

http.Response _ok(Map<String, dynamic> body) => http.Response.bytes(utf8.encode(jsonEncode(body)), 200);

const _user = [
  {'role': 'user', 'content': 'secret transcript'},
];

void main() {
  group('request body', () {
    test('plain chat sends model, messages and temperature only', () async {
      final (fw, sent) = _client(() => _ok(_completion({'role': 'assistant', 'content': 'hi'})));
      await fw.chat(model: 'm', messages: [
        {'role': 'system', 'content': 's'},
        {'role': 'user', 'content': 'u'},
      ]);
      expect(sent.single, {
        'model': 'm',
        'messages': [
          {'role': 'system', 'content': 's'},
          {'role': 'user', 'content': 'u'},
        ],
        'temperature': 0.2,
      });
    });

    test('json schema becomes response_format json_schema with strict, max tokens is sent', () async {
      final (fw, sent) = _client(() => _ok(_completion({'role': 'assistant', 'content': '{}'})));
      await fw.chat(
        model: 'm',
        messages: _user,
        jsonSchema: {'type': 'object', 'properties': <String, dynamic>{}},
        schemaName: 'call_digest',
        maxTokens: 1500,
      );
      expect(sent.single['response_format'], {
        'type': 'json_schema',
        'json_schema': {
          'name': 'call_digest',
          'schema': {'type': 'object', 'properties': <String, dynamic>{}},
          'strict': true,
        },
      });
      // ChatOpenAI writes max_tokens as max_completion_tokens (a Fireworks alias).
      expect(sent.single['max_completion_tokens'], 1500);
      expect(sent.single.containsKey('max_tokens'), isFalse);
      expect(sent.single.containsKey('tools'), isFalse);
    });

    test('reasoning_effort is sent as given', () async {
      final (fw, sent) = _client(() => _ok(_completion({'role': 'assistant', 'content': 'x'})));
      await fw.chat(model: FireworksModels.glmFlash, messages: _user, reasoningEffort: 'low');
      await fw.chat(model: FireworksModels.glmFlash, messages: _user, reasoningEffort: 'none');
      expect([for (final b in sent) b['reasoning_effort']], ['low', 'none']);
      await fw.chat(model: FireworksModels.glmFlash, messages: _user);
      expect(sent.last.containsKey('reasoning_effort'), isFalse);
    });

    test('an unknown reasoning_effort is a 400 ApiError and sends nothing', () async {
      final (fw, sent) = _client(() => _ok(_completion({'role': 'assistant', 'content': 'x'})));
      await expectLater(
        fw.chat(model: 'm', messages: _user, reasoningEffort: 'turbo'),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 400).having((e) => e.retryable, 'retryable', isFalse)),
      );
      expect(sent, isEmpty);
    });

    test('tools are sent unchanged with tool_choice auto', () async {
      final (fw, sent) = _client(() => _ok(_completion({'role': 'assistant', 'content': 'x'})));
      final tool = {
        'type': 'function',
        'function': {
          'name': 'search_calls',
          'description': 'Search the calls',
          'parameters': {
            'type': 'object',
            'properties': {
              'query': {'type': 'string'},
            },
            'required': ['query'],
          },
        },
      };
      await fw.chat(model: 'm', messages: _user, tools: [tool]);
      expect(sent.single['tools'], [tool]);
      expect(sent.single['tool_choice'], 'auto');
      await fw.chat(model: 'm', messages: _user, tools: const []);
      expect(sent.last.containsKey('tools'), isFalse);
      expect(sent.last.containsKey('tool_choice'), isFalse);
    });
  });

  group('tool_calls round trip', () {
    test('the reply maps to an OpenAI-format assistant message that goes back unchanged', () async {
      final replies = [
        _completion(
          {
            'role': 'assistant',
            'content': null,
            'reasoning_content': 'look up the tile guy',
            'tool_calls': [
              {
                'index': 0,
                'id': 'call_a',
                'type': 'function',
                'function': {'name': 'get_contact', 'arguments': '{"name_or_role":"tiles"}'},
              },
              {
                'index': 1,
                'id': 'call_b',
                'type': 'function',
                'function': {'name': 'search_calls', 'arguments': '{"query":"rate"}'},
              },
            ],
          },
          finish: 'tool_calls',
          usage: {'prompt_tokens': 10, 'completion_tokens': 5, 'total_tokens': 15},
        ),
        _completion({'role': 'assistant', 'content': 'Rs 450 a box [[p:88]]'}),
      ];
      var n = 0;
      final (fw, sent) = _client(() => _ok(replies[n++]));
      final first = await fw.chat(model: 'm', messages: _user, tools: AskTools.definitions);

      expect(first.finishReason, 'tool_calls');
      expect(first.content, isNull);
      expect(first.usage, {'prompt_tokens': 10, 'completion_tokens': 5, 'total_tokens': 15});
      expect([for (final t in first.toolCalls) (t.id, t.name, t.argumentsJson)], [
        ('call_a', 'get_contact', '{"name_or_role":"tiles"}'),
        ('call_b', 'search_calls', '{"query":"rate"}'),
      ]);
      expect(first.message, {
        'role': 'assistant',
        'content': null,
        'tool_calls': [
          {
            'id': 'call_a',
            'type': 'function',
            'function': {'name': 'get_contact', 'arguments': '{"name_or_role":"tiles"}'},
          },
          {
            'id': 'call_b',
            'type': 'function',
            'function': {'name': 'search_calls', 'arguments': '{"query":"rate"}'},
          },
        ],
        'reasoning_content': 'look up the tile guy',
      });

      final second = await fw.chat(model: 'm', messages: [
        ..._user,
        first.message,
        {'role': 'tool', 'tool_call_id': 'call_a', 'content': '[]'},
        {'role': 'tool', 'tool_call_id': 'call_b', 'content': '[{"p":88}]'},
      ]);
      final history = (sent.last['messages'] as List).cast<Map>();
      expect([for (final m in history) m['role']], ['user', 'assistant', 'tool', 'tool']);
      expect(history[1]['reasoning_content'], 'look up the tile guy');
      expect(history[1]['tool_calls'], first.message['tool_calls']);
      expect(history[2], {'role': 'tool', 'tool_call_id': 'call_a', 'content': '[]'});
      expect(second.content, 'Rs 450 a box [[p:88]]');
      expect(second.toolCalls, isEmpty);
      expect(second.message.containsKey('tool_calls'), isFalse);
      expect(second.finishReason, 'stop');
    });

    test('a UTF-8 reply with no charset header keeps Hindi and the rupee sign', () async {
      final (fw, _) = _client(() => _ok(_completion({'role': 'assistant', 'content': '₹450, हाँ जी'})));
      expect((await fw.chat(model: 'm', messages: _user)).content, '₹450, हाँ जी');
    });

    test('a reply with no choices is an ApiError', () async {
      final (fw, _) = _client(() => _ok({'id': 'x', 'object': 'chat.completion', 'model': 'm', 'choices': []}));
      await expectLater(fw.chat(model: 'm', messages: _user), throwsA(isA<ApiError>().having((e) => e.status, 'status', 200)));
    });
  });

  group('errors', () {
    for (final (code, retryable) in [(429, true), (500, true), (503, true), (400, false), (401, false), (404, false)]) {
      test('$code is ApiError($code), retryable $retryable, one request only, server text only', () async {
        final (fw, sent) =
            _client(() => http.Response(jsonEncode({'error': {'message': 'server says $code'}}), code));
        await expectLater(
          fw.chat(model: 'm', messages: _user),
          throwsA(isA<ApiError>()
              .having((e) => e.status, 'status', code)
              .having((e) => e.retryable, 'retryable', retryable)
              .having((e) => e.message, 'message', contains('server says $code'))
              .having((e) => e.message, 'message', isNot(contains('secret')))),
        );
        // The SDK's own retries are off: callers decide.
        expect(sent, hasLength(1));
      });
    }

    test('a non-JSON error body never reaches the message', () async {
      final (fw, _) = _client(() => http.Response('<html>secret transcript</html>', 502));
      await expectLater(
        fw.chat(model: 'm', messages: _user),
        throwsA(isA<ApiError>()
            .having((e) => e.status, 'status', 502)
            .having((e) => e.message, 'message', isNot(contains('secret')))),
      );
    });

    test('embed errors map the same way', () async {
      final (fw, _) = _client(() => http.Response('{"error":"busy"}', 429));
      await expectLater(
        fw.embed(['a']),
        throwsA(isA<ApiError>().having((e) => e.retryable, 'retryable', isTrue).having((e) => e.message, 'm', contains('busy'))),
      );
    });

    test('a network failure is ApiError(0), retryable', () async {
      final fw = FireworksClient(apiKey: 'k', client: MockClient((_) async => throw http.ClientException('no route')));
      await expectLater(
        fw.chat(model: 'm', messages: _user),
        throwsA(isA<ApiError>().having((e) => e.status, 'status', 0).having((e) => e.retryable, 'retryable', isTrue)),
      );
      await expectLater(fw.embed(['a']), throwsA(isA<ApiError>().having((e) => e.status, 'status', 0)));
    });

    test('a slow answer is ApiTimeout', () async {
      final fw = FireworksClient(
        apiKey: 'k',
        client: MockClient((_) async {
          await Future<void>.delayed(const Duration(milliseconds: 300));
          return _ok(_completion({'role': 'assistant', 'content': 'late'}));
        }),
      );
      await expectLater(
        fw.chat(model: 'm', messages: _user, timeout: const Duration(milliseconds: 20)),
        throwsA(isA<ApiTimeout>()),
      );
      await expectLater(fw.embed(['a'], timeout: const Duration(milliseconds: 20)), throwsA(isA<ApiTimeout>()));
    });
  });

  group('embeddings', () {
    Map<String, dynamic> reply(List<(int, List<num>)> rows) => {
          'object': 'list',
          'model': 'accounts/fireworks/models/qwen3-embedding-8b',
          'data': [
            for (final (i, v) in rows) {'object': 'embedding', 'index': i, 'embedding': v},
          ],
        };

    test('sends model, input and dimensions; orders by index; unit vectors', () async {
      final (fw, sent) = _client(() => _ok(reply([(2, [0, 0, 5]), (0, [2, 0, 0]), (1, [0, 3, 0])])));
      final v = await fw.embed(['a', 'b', 'c']);
      expect(sent.single, {'model': FireworksModels.qwenEmbedding, 'input': ['a', 'b', 'c'], 'dimensions': 768});
      expect([for (final x in v) x.toList()], [
        [1, 0, 0],
        [0, 1, 0],
        [0, 0, 1],
      ]);
    });

    test('a count mismatch is an ApiError, empty input sends nothing', () async {
      final (fw, sent) = _client(() => _ok(reply([(0, [1, 0])])));
      await expectLater(fw.embed(['a', 'b']), throwsA(isA<ApiError>()));
      sent.clear();
      expect(await fw.embed(const []), isEmpty);
      expect(sent, isEmpty);
    });
  });

  test('close() closes the injected client', () async {
    final inner = _Closable();
    FireworksClient(apiKey: 'k', client: inner).close();
    expect(inner.closed, isTrue);
  });
}

final class _Closable extends http.BaseClient {
  bool closed = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => throw UnimplementedError();
  @override
  void close() => closed = true;
}
