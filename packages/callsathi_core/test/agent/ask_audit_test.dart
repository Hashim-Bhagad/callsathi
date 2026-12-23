import 'dart:convert';

import 'package:callsathi_core/ask.dart';
import 'package:test/test.dart';

import 'agent_test.dart' show Harness;

/// What Ask must not let through, found in the audit of 23 December. Every
/// reply here is one a real model could give; the checks are in code. The
/// tests use only what Ask offered before the audit, so they can be run on
/// the older code as well.
void main() {
  late Harness h;
  setUp(() => h = Harness());
  tearDown(() => h.close());

  String cite() => '[[p:${h.demo.pTileQuote}]]';

  /// The model searches, then replies with [reply].
  Future<AskAnswer> reply(String question, String reply) {
    h.llm
      ..enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tiles quote'}},
      ])
      ..enqueueText(reply);
    return h.service.ask(question).answer;
  }

  List<Map<String, dynamic>> results() => [
        for (final m in h.toolMessages(h.llm.requests.length - 1)) jsonDecode(m['content'] as String) as Map<String, dynamic>,
      ];

  test('a reply cut off while thinking shows none of the thinking', () async {
    final a = await reply('What did Ramesh quote?', 'Ramesh quoted 12,000 ${cite()}. <think>The user wants SECRET PLAN');
    expect(a.text, isNot(contains('SECRET')));
  });

  group('drafts', () {
    Map<String, Object?> message(String body, {int? to}) =>
        {'name': 'draft_message', 'args': {'person_id': to ?? h.demo.ramesh, 'channel': 'whatsapp', 'body_en': body}};

    test('the same draft is made once', () async {
      h.llm
        ..enqueueToolCalls([message('See you soon.'), message('See you soon.')])
        ..enqueueText('ok');
      expect((await h.service.ask('Message Ramesh see you soon').answer).drafts, hasLength(1));
    });
  });

  group('tools', () {
    test('a database error ends the call, not the answer', () async {
      h.mdb.db.execute('ALTER TABLE promise RENAME TO promise_gone');
      h.llm
        ..enqueueToolCalls([
          {'name': 'get_promises', 'args': {}},
          {'name': 'search_calls', 'args': {'query': 'tiles quote'}},
        ])
        ..enqueueText('Ramesh quoted 12,000 for 20 boxes.');
      await h.service.ask('What is open with Ramesh?').answer;
      expect(h.llm.requests, hasLength(greaterThan(1)));
      expect(jsonEncode(results().first), isNot(contains('promise_gone')));
      expect(results().first['error'], isNotNull);
    });

    test('one reply cannot start fifty reads', () async {
      h.llm
        ..enqueueToolCalls([
          for (var i = 0; i < 50; i++) {'name': 'search_calls', 'args': {'query': 'tiles $i'}},
        ])
        ..enqueueText('ok');
      await h.service.ask('tile quote?').answer;
      expect(results().where((r) => !r.containsKey('error')), hasLength(lessThanOrEqualTo(6)));
    });

    test('a very long call is cut to whole items, and says so', () async {
      h.mdb.db.execute("UPDATE passage SET text_original = ? WHERE call_id = ?", ['tile ' * 40000, h.demo.rameshCall1]);
      h.llm
        ..enqueueToolCalls([
          {'name': 'get_call', 'args': {'call_id': h.demo.rameshCall1}},
        ])
        ..enqueueText('ok');
      await h.service.ask('Show me that call').answer;
      expect(h.toolMessages(1).single['content'] as String, hasLength(lessThan(30000)));
    });

    test('a made-up tool name is not repeated at any length', () async {
      h.llm
        ..enqueueToolCalls([
          {'name': 'x' * 5000, 'args': {}},
        ])
        ..enqueueText('ok');
      await h.service.ask('tile quote?').answer;
      expect(jsonEncode(results().single).length, lessThan(300));
    });
  });
}
