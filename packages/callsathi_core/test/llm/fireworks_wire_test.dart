/// The exact JSON FireworksClient sends and the replies it must survive:
/// history replay, strict schemas, refusals and broken replies. Offline, on
/// an injected MockClient.
library;

import 'dart:convert';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// A client that answers every request with [status] and [body], and keeps
/// the request bodies as text.
(FireworksClient, List<String>) _client(String body, {int status = 200}) {
  final sent = <String>[];
  final fw = FireworksClient(
    apiKey: 'k',
    client: MockClient((req) async {
      sent.add(req.body);
      return http.Response.bytes(utf8.encode(body), status);
    }),
  );
  addTearDown(fw.close);
  return (fw, sent);
}

String _reply(Map<String, dynamic> message, {String finish = 'stop'}) => jsonEncode({
      'choices': [
        {'message': message, 'finish_reason': finish},
      ],
    });

Map<String, dynamic> _json(String body) => jsonDecode(body) as Map<String, dynamic>;

const _user = {'role': 'user', 'content': 'secret transcript, ₹450, हाँ'};

const _malformed = '{ "query" : "rate", ';
const _spaced = ' {\n  "query" :\t"rate"  } ';

/// A reply that only calls tools, with everything that is easy to lose on the
/// way back: a null content, three reasoning fields, an explicit null, a field
/// nobody models yet, and argument strings that must not be parsed.
const _toolTurn = {
  'role': 'assistant',
  'content': null,
  'tool_calls': [
    {
      'id': 'call_a',
      'type': 'function',
      'function': {'name': 'search_calls', 'arguments': _malformed},
    },
    {
      'id': 'call_b',
      'type': 'function',
      'function': {'name': 'search_calls', 'arguments': _spaced},
    },
  ],
  'reasoning_content': 'look up the rate',
  'reasoning': '  two spaces stay  ',
  'reasoning_details': [
    {
      'type': 'reasoning.encrypted',
      'data': 'xyz',
      'signature': null,
      'later_field': {'n': 2},
    },
  ],
};

Matcher _apiError(int status, {required bool retryable}) => throwsA(isA<ApiError>()
    .having((e) => e.status, 'status', status)
    .having((e) => e.retryable, 'retryable', retryable)
    .having((e) => e.message, 'message', isNot(contains('secret'))));

void main() {
  group('history', () {
    for (final (name, tools) in [('with tools', AskTools.definitions), ('without tools', null)]) {
      test('a tool turn goes back byte for byte, $name', () async {
        final (fw, sent) = _client(_reply(_toolTurn, finish: 'tool_calls'));
        final first = await fw.chat(model: 'm', messages: [_user], tools: AskTools.definitions);
        expect(jsonEncode(first.message), jsonEncode(_toolTurn));
        expect([for (final t in first.toolCalls) t.argumentsJson], [_malformed, _spaced]);

        final history = [
          {'role': 'system', 'content': ''},
          _user,
          first.message,
          {'role': 'tool', 'tool_call_id': 'call_a', 'content': '{"error":"bad arguments"}'},
          {'role': 'tool', 'tool_call_id': 'call_b', 'content': '[ {"p": 88} ]'},
        ];
        final before = jsonEncode(history);
        await fw.chat(model: 'm', messages: history, tools: tools);
        expect(sent.last, contains('"messages":$before'));
        expect(jsonEncode(history), before, reason: 'the caller keeps its own list');
        expect(_json(sent.last).containsKey('tools'), tools != null);
      });
    }

    test('a message field the client does not know is sent as it is', () async {
      final (fw, sent) = _client(_reply({'role': 'assistant', 'content': 'ok'}));
      final message = {'role': 'assistant', 'content': 'hi', 'new_provider_field': {'a': null}};
      await fw.chat(model: 'm', messages: [message]);
      expect(_json(sent.single)['messages'], [message]);
    });

    test('empty text stays empty in the message and is null as content', () async {
      final (fw, _) = _client(_reply({'role': 'assistant', 'content': ''}));
      final res = await fw.chat(model: 'm', messages: [_user]);
      expect(res.content, isNull);
      expect(res.message, {'role': 'assistant', 'content': ''});
    });

    test('an unknown role or content that is not text sends nothing', () async {
      final (fw, sent) = _client(_reply({'role': 'assistant', 'content': 'x'}));
      for (final bad in <Map<String, dynamic>>[
        {'role': 'developer', 'content': 'x'},
        {'content': 'x'},
        {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'x'},
          ],
        },
      ]) {
        await expectLater(fw.chat(model: 'm', messages: [_user, bad]), throwsArgumentError);
      }
      expect(sent, isEmpty);
    });
  });

  group('options', () {
    test('a nested schema is sent whole, named and strict, with max_completion_tokens', () async {
      final schema = {
        'type': 'object',
        'properties': {
          'promises': {
            'type': 'array',
            'items': {
              'type': 'object',
              'properties': {
                'text': {'type': 'string'},
                'due': {
                  'anyOf': [
                    {'type': 'string', 'format': 'date'},
                    {'type': 'null'},
                  ],
                },
              },
              'required': ['text', 'due'],
              'additionalProperties': false,
            },
          },
        },
        'required': ['promises'],
        'additionalProperties': false,
      };
      final (fw, sent) = _client(_reply({'role': 'assistant', 'content': '{"promises":[]}'}));
      await fw.chat(model: 'm', messages: [_user], jsonSchema: schema, schemaName: 'call_digest', maxTokens: 1500);
      final body = _json(sent.single);
      expect(body['response_format'], {
        'type': 'json_schema',
        'json_schema': {'name': 'call_digest', 'schema': schema, 'strict': true},
      });
      expect(body['max_completion_tokens'], 1500);
      expect(body.containsKey('max_tokens'), isFalse);
    });

    test('null or empty tools leave out tools and tool_choice', () async {
      final (fw, sent) = _client(_reply({'role': 'assistant', 'content': 'x'}));
      await fw.chat(model: 'm', messages: [_user]);
      await fw.chat(model: 'm', messages: [_user], tools: const []);
      for (final body in sent) {
        expect(_json(body).keys, unorderedEquals(['model', 'messages', 'temperature']));
      }
    });

    test('an unknown reasoning_effort fails before any request', () async {
      final (fw, sent) = _client(_reply({'role': 'assistant', 'content': 'x'}));
      for (final effort in ['turbo', 'unknown', 'LOW', '']) {
        await expectLater(
          fw.chat(model: 'm', messages: [_user], reasoningEffort: effort),
          _apiError(400, retryable: false),
        );
      }
      expect(sent, isEmpty);
    });
  });

  group('replies', () {
    for (final (name, body) in [
      ('a refusal', _reply({'role': 'assistant', 'content': null, 'refusal': 'secret reason'})),
      ('no choices', '{"choices":[]}'),
      ('broken JSON', '{"choices":[{"message":{"content":"secret'),
      ('an empty body', ''),
      ('JSON that is not an object', '["secret"]'),
      ('content of the wrong type', '{"choices":[{"message":{"content":["secret"]}}]}'),
      ('an error object', '{"error":{"message":"secret"}}'),
    ]) {
      test('$name in a 200 reply is ApiError(200) and is asked once', () async {
        final (fw, sent) = _client(body);
        await expectLater(fw.chat(model: 'm', messages: [_user]), _apiError(200, retryable: false));
        expect(sent, hasLength(1));
      });
    }

    test('an empty refusal is not a refusal', () async {
      final (fw, _) = _client(_reply({'role': 'assistant', 'content': 'hi', 'refusal': ''}));
      expect((await fw.chat(model: 'm', messages: [_user])).content, 'hi');
    });

    test('broken JSON in a 200 embeddings reply is ApiError(200)', () async {
      for (final body in ['{"data":[', '[]', '{"data":"secret"}']) {
        final (fw, _) = _client(body);
        await expectLater(fw.embed(['a']), _apiError(200, retryable: false));
      }
    });

    for (final status in [429, 500]) {
      test('$status is asked once, for chat and for embeddings', () async {
        final (fw, sent) = _client('{"error":{"message":"busy"}}', status: status);
        await expectLater(fw.chat(model: 'm', messages: [_user]), _apiError(status, retryable: true));
        expect(sent, hasLength(1));
        await expectLater(fw.embed(['a']), _apiError(status, retryable: true));
        expect(sent, hasLength(2));
      });
    }
  });
}
