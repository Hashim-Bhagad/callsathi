import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  test('chat keeps the assistant message exactly as returned, tool calls parsed', () async {
    late Map<String, dynamic> sent;
    final client = FireworksClient(
      apiKey: 'k',
      client: MockClient((req) async {
        sent = jsonDecode(req.body) as Map<String, dynamic>;
        expect(req.headers['authorization'], 'Bearer k');
        expect(req.url.path, '/inference/v1/chat/completions');
        return http.Response(
            jsonEncode({
              'choices': [
                {
                  'finish_reason': 'tool_calls',
                  'message': {
                    'role': 'assistant',
                    'content': null,
                    'reasoning_content': 'keep me',
                    'tool_calls': [
                      {
                        'id': 'call_1',
                        'type': 'function',
                        'function': {'name': 'search_calls', 'arguments': '{"query":"tile quote"}'}
                      }
                    ]
                  }
                }
              ]
            }),
            200);
      }),
    );
    final r = await client.chat(
      model: FireworksModels.deepseekFlash,
      messages: [
        {'role': 'user', 'content': 'What did the tile guy quote?'}
      ],
      tools: [
        {
          'type': 'function',
          'function': {'name': 'search_calls', 'parameters': {'type': 'object'}}
        }
      ],
    );
    expect(sent['tool_choice'], 'auto');
    expect(r.toolCalls.single.name, 'search_calls');
    expect(jsonDecode(r.toolCalls.single.argumentsJson), {'query': 'tile quote'});
    expect(r.message['reasoning_content'], 'keep me');
  });

  test('json schema request and errors never echo the request body', () async {
    final client = FireworksClient(
      apiKey: 'k',
      client: MockClient((req) async {
        final b = jsonDecode(req.body) as Map<String, dynamic>;
        expect((b['response_format'] as Map)['type'], 'json_schema');
        return http.Response('{"error":{"message":"rate limited"}}', 429);
      }),
    );
    await expectLater(
      client.chat(model: 'm', messages: [
        {'role': 'user', 'content': 'secret transcript'}
      ], jsonSchema: {'type': 'object'}),
      throwsA(isA<ApiError>()
          .having((e) => e.retryable, 'retryable', true)
          .having((e) => e.message, 'message', isNot(contains('secret')))),
    );
  });

  test('embeddings are normalised and ordered by index', () async {
    final client = FireworksClient(
      apiKey: 'k',
      dimensions: 2,
      client: MockClient((req) async {
        final b = jsonDecode(req.body) as Map<String, dynamic>;
        expect(b['dimensions'], 2);
        return http.Response(
            jsonEncode({
              // The shape Fireworks returns; the typed client needs object and model.
              'object': 'list',
              'model': 'accounts/fireworks/models/qwen3-embedding-8b',
              'data': [
                {'object': 'embedding', 'index': 1, 'embedding': [0, 2]},
                {'object': 'embedding', 'index': 0, 'embedding': [3, 4]},
              ]
            }),
            200);
      }),
    );
    final v = await client.embed(['a', 'b']);
    expect(v[0][0], closeTo(0.6, 1e-6));
    expect(v[1][1], closeTo(1.0, 1e-6));
  });
}
