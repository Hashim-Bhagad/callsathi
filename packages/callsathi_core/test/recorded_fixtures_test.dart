/// Replays the recorded Fireworks and Sarvam responses (SPEC TD-21) through
/// the real adapters: FireworksClient, validateDigest, ScamConfirmer and
/// SarvamBatchClient, each on an injected MockClient. Offline.
/// Re-record with `dart run tool/record_fixtures.dart` (see the README in
/// test/fixtures/recorded/).
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/trust.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fixtures/recorded/scenarios.dart';

Map<String, dynamic> fixture(String name) => (readFixture(name) as Map).cast<String, dynamic>();

/// A Fireworks client whose one endpoint answers with the recorded body and
/// status, and which keeps the request bodies it was sent.
(FireworksClient, List<Map<String, dynamic>>) replay(String name, {String path = '/inference/v1/chat/completions'}) {
  final f = fixture(name);
  final sent = <Map<String, dynamic>>[];
  final client = FireworksClient(
    apiKey: 'test-key',
    client: MockClient((req) async {
      expect(req.url.path, path);
      sent.add((jsonDecode(req.body) as Map).cast<String, dynamic>());
      return http.Response.bytes(utf8.encode(jsonEncode(f['body'])), f['status'] as int);
    }),
  );
  return (client, sent);
}

void main() {
  test('every fixture is a recorded response with no headers or keys', () {
    for (final name in [
      'ask_tool_call.json',
      'ask_final_answer.json',
      'digest.json',
      'embeddings.json',
      'confirm.json',
      'confirm_default_effort_truncated.json',
      'confirm_effort_none_rejected.json',
      'sarvam_batch.json',
    ]) {
      final text = jsonEncode(readFixture(name));
      expect(text, isNot(contains('Bearer')), reason: name);
      expect(text, isNot(contains('api-subscription-key')), reason: name);
      expect(text, isNot(contains('headers')), reason: name);
      expect(text, isNot(contains('X-Amz-')), reason: '$name keeps a signed URL');
    }
  });

  group('Fireworks chat (Ask agent)', () {
    test('a tool-call round parses into real tool names and JSON arguments', () async {
      final (fw, sent) = replay('ask_tool_call.json');
      final r = await fw.chat(
        model: FireworksModels.deepseekFlash,
        messages: askFirstMessages(),
        tools: AskTools.definitions,
        temperature: 0.2,
      );
      expect(sent.single['tool_choice'], 'auto');
      expect(r.finishReason, 'tool_calls');
      expect(r.content, isNull);
      expect(r.toolCalls, isNotEmpty);
      for (final tc in r.toolCalls) {
        expect(AskTools.names, contains(tc.name));
        expect(tc.id, isNotEmpty);
        expect(jsonDecode(tc.argumentsJson), isA<Map<String, dynamic>>());
      }
      final byName = {for (final tc in r.toolCalls) tc.name: jsonDecode(tc.argumentsJson) as Map};
      expect(byName['search_calls']?['query'], isA<String>());
      // DeepSeek V4.1 Flash returns its reasoning; the history rule keeps it.
      expect(r.message['reasoning_content'], isA<String>());
      expect(askSecondMessages(r.message)[2]['reasoning_content'], r.message['reasoning_content']);
      expect(r.usage?['total_tokens'], isA<int>());
    });

    test('the final round is a plain answer with a passage citation', () async {
      final first = parseChatResponse((fixture('ask_tool_call.json')['body'] as Map).cast<String, dynamic>());
      final (fw, sent) = replay('ask_final_answer.json');
      final r = await fw.chat(model: FireworksModels.deepseekFlash, messages: askSecondMessages(first.message));
      expect(sent.single.containsKey('tools'), isFalse);
      final roles = [for (final m in sent.single['messages'] as List) (m as Map)['role']];
      expect(roles, ['system', 'user', 'assistant', for (final _ in first.toolCalls) 'tool']);
      expect(r.toolCalls, isEmpty);
      expect(r.finishReason, 'stop');
      expect(r.content, contains('[[p:88]]'));
      expect(r.content, contains('450'));
    });

    test('a 400 error body becomes a non-retryable ApiError with the API message', () async {
      final (fw, _) = replay('confirm_effort_none_rejected.json');
      await expectLater(
        fw.chat(model: FireworksModels.glmFlash, messages: const [], reasoningEffort: 'none'),
        throwsA(isA<ApiError>()
            .having((e) => e.status, 'status', 400)
            .having((e) => e.retryable, 'retryable', isFalse)
            .having((e) => e.message, 'message', contains('thinking-only'))),
      );
    });
  });

  test('the recorded digest passes validateDigest', () async {
    final input = digestInput();
    final (fw, sent) = replay('digest.json');
    final res = await fw.chat(
      model: FireworksModels.deepseekFlash,
      messages: buildDigestMessages(input),
      jsonSchema: digestJsonSchema(input.speakerIds),
      schemaName: 'call_digest',
      temperature: 0.1,
      reasoningEffort: 'low',
    );
    expect((sent.single['response_format'] as Map)['type'], 'json_schema');
    final d = validateDigest(res.content, input);
    expect(d.userSpeakerId, 'SPEAKER_00');
    expect(d.summary, hasLength(3));
    expect([for (final p in d.passages) p.id], [0, 1]);
    expect(d.passages.every((p) => p.keywordsEn.isNotEmpty), isTrue);
    expect(d.entities.where((e) => e.kind == EntityKind.amount).map((e) => e.valueNum), containsAll([45000, 500000]));
    expect(d.promises, isNotEmpty);
    expect(d.promises.map((p) => p.owedBy), containsAll([OwedBy.user, OwedBy.other]));
    expect(d.recapDraft, startsWith('As discussed:'));
    expect(d.scamSignals, isEmpty);
  });

  test('recorded embeddings: one unit vector of the configured dimension per text', () async {
    final f = fixture('embeddings.json');
    final (fw, sent) = replay('embeddings.json', path: '/inference/v1/embeddings');
    final vs = await fw.embed(embedTexts);
    expect(sent.single['dimensions'], fw.dimensions);
    expect(f['dimensions'], fw.dimensions);
    expect(vs, hasLength(2));
    for (final v in vs) {
      expect(v.length, fw.dimensions);
      var n = 0.0;
      for (final x in v) {
        n += x * x;
      }
      expect(math.sqrt(n), closeTo(1, 1e-4));
    }
    var dot = 0.0;
    for (var i = 0; i < vs[0].length; i++) {
      dot += vs[0][i] * vs[1][i];
    }
    expect(dot, greaterThan(0.3), reason: 'the tile-rate query should be close to the tile-rate passage');
  });

  group('Live check (ScamConfirmer on GLM Flash)', () {
    test('the recorded answer confirms the Other party and cancels the User', () async {
      final (fw, sent) = replay('confirm.json');
      final c = await ScamConfirmer(llm: fw).confirm(userName: confirmUserName, segments: confirmSegments());
      expect(sent.single['reasoning_effort'], 'low');
      expect(c.byOtherParty.map((s) => s.categoryCode), containsAll(['fake_kyc', 'credential_request']));
      expect(c.signals.where((s) => !s.saidByOtherParty).map((s) => s.categoryCode), contains('credential_request'));
      expect(c.signals.every((s) => s.quoteFound), isTrue);
      expect(c.credentialRequest, isTrue);
      expect(c.moneyRequest, isFalse);
      expect(c.claimedIdentity, contains('SBI'));
      const otpAsk = LexiconHit(
        category: ScamCategory.credentialRequest,
        term: 'otp',
        quote: 'woh OTP bata dijiye',
        segmentIndex: 4,
      );
      expect(c.confirms(otpAsk), isTrue);
    });

    test('regression: the default effort with 600 tokens ran out while thinking', () async {
      final body = (fixture('confirm_default_effort_truncated.json')['body'] as Map).cast<String, dynamic>();
      final r = parseChatResponse(body);
      expect(r.finishReason, 'length');
      expect(r.content, isNull);
      expect(r.message['reasoning_content'], isNotEmpty);
      final (fw, _) = replay('confirm_default_effort_truncated.json');
      await expectLater(
        ScamConfirmer(llm: fw).confirm(userName: confirmUserName, segments: confirmSegments()),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('Sarvam Batch (saaras:v4, codemix, diarization)', () {
    final steps = [
      for (final s in (fixture('sarvam_batch.json')['steps'] as List)) (s as Map).cast<String, dynamic>(),
    ];

    http.Response answer(Map<String, dynamic> s) =>
        http.Response.bytes(s['body'] == null ? const [] : utf8.encode(jsonEncode(s['body'])), s['status'] as int);

    test('create, upload, start, status and download replay into diarized turns', () async {
      final seen = <String>[];
      final client = MockClient((req) async {
        final key = '${req.method} ${req.url.host}${req.url.path}';
        seen.add(key);
        final s = steps.firstWhere((s) {
          final u = Uri.parse(s['url'] as String);
          return '${s['method']} ${u.host}${u.path}' == key;
        }, orElse: () => {'status': 404, 'body': null});
        return answer(s);
      });
      final stt = SarvamBatchClient(apiKey: 'test-key', client: client, readFile: (_) async => Uint8List(8));
      final id = await stt.createJob(languageCode: sttLanguageCode, keyterms: sttKeyterms);
      expect(id, (steps.first['body'] as Map)['job_id']);
      await stt.upload(id, '/synthetic/$sttFileName');
      await stt.start(id);
      final st = await stt.status(id);
      expect(st.state, SttJobState.completed);
      final turns = await stt.download(id);
      expect(seen, hasLength(steps.length));

      expect(turns, hasLength(greaterThanOrEqualTo(2)));
      // Sarvam's real speaker ids are "0" and "1" (not "SPEAKER_00").
      expect({for (final t in turns) t.speakerId}, {'0', '1'});
      for (final t in turns) {
        expect(t.text.trim(), isNotEmpty);
        expect(t.endMs, greaterThan(t.startMs));
      }
      for (var i = 1; i < turns.length; i++) {
        expect(turns[i].startMs, greaterThanOrEqualTo(turns[i - 1].endMs));
      }
      expect(turns.last.endMs, lessThanOrEqualTo(20000), reason: 'the clip is 19.7 s');
      expect(turns.map((t) => t.text).join(' '), allOf(contains('450'), contains('5000')));
    });

    test('the "Pending" state from start maps to pending', () async {
      final start = steps.firstWhere((s) => (s['url'] as String).endsWith('/start'));
      final stt = SarvamBatchClient(apiKey: 'test-key', client: MockClient((_) async => answer(start)));
      expect((start['body'] as Map)['job_state'], 'Pending');
      expect((await stt.status('job')).state, SttJobState.pending);
    });
  });
}
