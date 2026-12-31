import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ask_lab/ask_lab.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show scamCategories;
import 'package:callsathi_core/testing.dart';
import 'package:genkit/genkit.dart' show GenkitException;
import 'package:genkit/telemetry.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// Keeps the input and output of every span, in order.
class _Spans implements Instrumentation {
  final spans = <({String name, Object? input, Object? output})>[];

  @override
  Future<O> runInNewSpan<O>(SpanMetadata metadata, Future<O> Function([SpanContext? span]) next) async {
    Object? copy(Object? v) => jsonDecode(jsonEncode(v));
    final input = copy(metadata.input);
    final out = await next();
    spans.add((name: '${metadata.actionType}:${metadata.name}', input: input, output: copy(out)));
    return out;
  }
}

Map<String, dynamic> _call({String? contact = 'Ramesh Tiles', List<Map<String, dynamic>>? turns}) => {
      'id': 'test',
      'callDate': '2026-12-16',
      'callTime': '11:00',
      'direction': 'in',
      'contact': contact,
      'turns': turns ??
          [
            {'spk': '0', 'text': 'Ramesh bol raha hoon. Delivery ka OTP aaya kya?'},
            {'spk': '1', 'text': 'Dhai hazaar kal shaam 6 baje tak bhej dunga. OTP kaunsa?'},
            {'spk': '0', 'text': 'Theek hai, quote Friday ko bhej dunga.'},
          ],
    };

Map<String, dynamic> _promise(String owedBy, String what, int turn, {int? paise, String? date, String? phrase}) => {
      'owed_by': owedBy, 'what': what, 'amount_paise': paise, 'due_date': date, 'due_phrase': phrase, //
      'turn_idx': turn, 'confidence': 0.9,
    };

/// A valid answer to [_call], which tests then change.
Map<String, dynamic> _digest({double confidence = 0.95}) => {
      'user_speaker_id': '1',
      'speaker_confidence': confidence,
      'summary_en': ['Ramesh called.', 'Sunil pays 2,500 rupees.', 'Ramesh sends the quote.'],
      'passages': [
        {'id': 0, 'rewrite_en': 'Sunil will send 2,500 rupees tomorrow by 6 pm.', 'keywords_en': ['payment']},
      ],
      'entities': [
        {
          'passage_id': 0, 'turn_idx': 1, 'kind': 'amount', 'raw_text': 'Dhai hazaar', //
          'value_num': 250000, 'unit': 'paise', 'value_date': null,
        },
        {
          'passage_id': 0, 'turn_idx': 2, 'kind': 'date', 'raw_text': 'Friday', //
          'value_num': null, 'unit': null, 'value_date': '2026-12-18',
        },
      ],
      'promises': [
        _promise('user', 'Send the payment', 1, paise: 250000, date: '2026-12-17', phrase: 'kal shaam 6 baje tak'),
        _promise('other', 'Send the quote', 2, date: '2026-12-18', phrase: 'Friday'),
      ],
      'other_party': {
        'name_said': 'Ramesh', 'role': 'supplier', 'org': null, 'evidence_turn_idx': 0, 'confidence': 0.9, //
      },
      'recap_draft': 'As discussed: 2,500 rupees by tomorrow evening.',
      'scam_signals': [
        {'category': 'credential_request', 'turn_idx': 0},
        {'category': 'credential_request', 'turn_idx': 1},
      ],
    };

/// Any valid answer to [request]: each Passage said back as it was.
ChatResult _echo(LlmRequest request) {
  final body = jsonDecode(request.messages[1]['content'] as String) as Map;
  final turns = body['turns'] as List;
  return parseChatResponse(FakeLlmClient.textResponse(jsonEncode({
    ..._digest(),
    'passages': [
      for (final p in body['passages'] as List)
        {
          'id': p['id'],
          'rewrite_en': [for (var i = p['turn_from'] as int; i <= (p['turn_to'] as int); i++) turns[i]['text']].join(' '),
          'keywords_en': <String>[],
        },
    ],
    'entities': <Object>[],
    'promises': <Object>[],
    'scam_signals': <Object>[],
  })));
}

void main() {
  // Genkit has no public way to take an instrumentation out again.
  final recorded = _Spans();
  setUpAll(() => configureInstrumentation(recorded));
  setUp(recorded.spans.clear);

  late FakeLlmClient llm;
  setUp(() => llm = FakeLlmClient());

  test('a good digest becomes the reply, in Indian time and paise', () async {
    llm.enqueueJson(_digest());
    final r = await runDigest(_call(), llm: llm);
    expect(r['text'], 'Ramesh called.\nSunil pays 2,500 rupees.\nRamesh sends the quote.');
    expect(r['ingestState'], 'indexed');
    expect((r['speakersKnown'], r['userSpeakerId'], r['offerSwapSpeakers']), (true, '1', false));
    expect(r['recapDraft'], startsWith('As discussed:'));
    expect((r['passages'] as List).single['rewriteEn'], contains('2,500'));
    // What was said about the Other party is not among the entities.
    expect(r['entities'], [
      {'kind': 'amount', 'rawText': 'Dhai hazaar', 'amountPaise': 250000, 'valueDate': null},
      {'kind': 'date', 'rawText': 'Friday', 'amountPaise': null, 'valueDate': '2026-12-18'},
    ]);
    expect(r['otherParty'], {'name': 'Ramesh', 'role': 'supplier', 'org': null, 'selfIntro': true});
    expect(r['person'], {'displayName': 'Ramesh Tiles', 'showableName': true});
    expect(r['promises'], unorderedEquals([
      {
        'owedBy': 'user', 'what': 'Send the payment', 'amountPaise': 250000, 'dueDate': '2026-12-17', //
        'dueTime': '18:00', 'confidence': 0.9, 'firm': true, 'needsReview': false, 'hasTask': true,
      },
      {
        'owedBy': 'other', 'what': 'Send the quote', 'amountPaise': null, 'dueDate': '2026-12-18', //
        'dueTime': null, 'confidence': 0.9, 'firm': true, 'needsReview': false, 'hasTask': false,
      },
    ]));
    expect(r['attempts'], 1);
    expect(r['validationErrors'], isEmpty);
    expect((r['usage'] as Map)['calls'], 1);
    expect(jsonDecode(jsonEncode(r)), isA<Map<String, dynamic>>());

    final system = llm.requests.single.messages.first['content'] as String;
    expect(system, contains('between the User (Sunil, tile shop) and Ramesh Tiles, a saved contact. '
        'Call date: 2026-12-16 (Wednesday). Direction: in.'));
  });

  test('a scam quote from the User is dropped, and the rest is word for word', () async {
    llm.enqueueJson(_digest());
    final r = await runDigest(_call(), llm: llm);
    expect(r['scamSignals'], [
      {
        'category': 'credential_request',
        'quote': 'Ramesh bol raha hoon. Delivery ka OTP aaya kya?',
        'speaker': 'other',
      },
    ]);
  });

  test('unsure speakers stay unknown, with a swap offered and no task', () async {
    llm.enqueueJson(_digest(confidence: 0.5));
    final r = await runDigest(_call(contact: null), llm: llm);
    expect((r['speakersKnown'], r['offerSwapSpeakers']), (false, true));
    for (final p in r['promises'] as List) {
      expect((p['needsReview'], p['hasTask']), (true, false));
    }
    expect([for (final s in r['scamSignals'] as List) s['speaker']], ['unknown', 'unknown']);
    expect(r['person'], {'displayName': 'Ramesh', 'showableName': false});
    expect(llm.requests.single.messages.first['content'], contains('and an unsaved person.'));
  });

  test('one failed validation: a second call, with the first reply sent back unchanged', () async {
    final bad = jsonEncode(_digest()..['summary_en'] = ['One line.']);
    final reply = FakeLlmClient.textResponse(bad);
    final message = ((reply['choices'] as List).single as Map)['message'] as Map<String, dynamic>;
    message['reasoning_content'] = 'Thinking.';
    llm
      ..enqueueRaw({...reply, 'usage': {'prompt_tokens': 7, 'completion_tokens': 3, 'total_tokens': 10}})
      ..enqueueJson(_digest());
    final r = await runDigest(_call(), llm: llm);
    expect((r['attempts'], r['ingestState']), (2, 'indexed'));
    expect(r['validationErrors'], ['summary_en must have exactly 3 lines']);
    expect(r['usage'], {'calls': 2, 'prompt': 7, 'completion': 3, 'total': 10});
    expect(llm.requests.last.messages[2], message);
    expect(llm.requests.last.messages.sublist(0, 2), llm.requests.first.messages);

    // Genkit's page gets both calls: the whole request and the reply.
    expect([for (final s in recorded.spans) s.name], ['model:digest', 'model:digest']);
    for (final (i, span) in recorded.spans.indexed) {
      final input = span.input as Map;
      expect(
        [for (final m in input['messages'] as List) (m['content'] as List).last['text']],
        [for (final m in llm.requests[i].messages) m['content']],
      );
      expect((input['output'] as Map)['schema'], llm.requests[i].jsonSchema);
    }
    final firstReply = (recorded.spans.first.output as Map)['message'] as Map;
    expect(firstReply['content'], [{'reasoning': 'Thinking.'}, {'text': bad}]);
  });

  test('two failed validations: rejected, with the reasons', () async {
    llm
      ..enqueueText('not JSON')
      ..enqueueJson(_digest()..['passages'] = <Object>[]);
    final r = await runDigest(_call(), llm: llm);
    expect((r['text'], r['ingestState'], r['attempts']), ('[rejected]', 'needs_reprocessing', 2));
    expect(r['validationErrors'], ['Passage ids missing: 0']);
    expect(r['summary'], isEmpty);
    expect(r['promises'], isEmpty);
    expect((r['otherParty'], r['speakersKnown']), (null, false));
  });

  test('a failed model call is an error, never a rejected reply', () async {
    llm.enqueueError(ApiTimeout('chat'));
    await expectLater(runDigest(_call(), llm: llm), throwsA(isA<ApiTimeout>()));
  });

  test('a long silence splits the call into two Passages', () async {
    llm.responder = _echo;
    final turns = [
      {'spk': '0', 'text': 'Ek minute ruko.'},
      {'spk': '1', 'text': 'Haan, boliye.', 'gapMs': 46000},
    ];
    final r = await runDigest(_call(turns: turns), llm: llm);
    expect([for (final p in r['passages'] as List) p['text']], ['Ek minute ruko.', 'Haan, boliye.']);
  });

  test('two calls at once do not mix', () async {
    final both = Completer<void>();
    llm.responder = (request) async {
      if (llm.requests.length == 2) both.complete();
      await both.future;
      return _echo(request);
    };
    final (a, b) = await (
      runDigest(_call(), llm: llm),
      runDigest(_call(contact: 'Anita', turns: [{'spk': '1', 'text': 'Hello Anita.'}]), llm: llm),
    ).wait;
    for (final (r, name, turns) in [(a, 'Ramesh Tiles', 3), (b, 'Anita', 1)]) {
      expect((r['person'] as Map)['displayName'], name);
      expect(((r['passages'] as List).single['text'] as String).split('\n'), hasLength(turns));
      expect((r['usage'] as Map)['calls'], 1);
    }
  });

  test('a broken request is refused before any model call', () async {
    final broken = [
      {'callDate': '2026-02-30'},
      {'callTime': '25:00'},
      {'direction': 'missed'},
      {'contact': ''},
      {'turns': <Object>[]},
      {'turns': [{'spk': 0, 'text': 'Hello'}]},
      {'turns': [{'spk': '0', 'text': ' '}]},
      {'turns': [{'spk': '0', 'text': 'Hello', 'gapMs': -1}]},
    ];
    for (final change in broken) {
      await expectLater(runDigest({..._call(), ...change}, llm: llm), throwsA(isA<GenkitException>()), reason: '$change');
    }
    expect(llm.requests, isEmpty);
  });

  group('evals/calls.yaml', () {
    final calls = jsonDecode(jsonEncode(loadYaml(File('evals/calls.yaml').readAsStringSync()))) as List;
    for (final call in calls) {
      final vars = call['vars'] as Map<String, dynamic>;
      test(vars['id'], () async {
        llm.responder = _echo;
        final r = await runDigest(vars, llm: llm);
        expect(r['ingestState'], 'indexed');
        expect(r['passages'], hasLength(call['metadata']['expect']['passages'] ?? 1));
        final scam = call['metadata']['expect']['scam'] as List? ?? const [];
        expect(scamCategories, containsAll(scam), reason: 'the digest stores no other code');
      });
    }
  });
}
