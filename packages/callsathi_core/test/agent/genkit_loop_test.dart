/// The Ask loop on Genkit: what reaches the model, what reaches Genkit, and
/// what happens when a reply is late. The visible behaviour is covered in
/// agent_test.dart.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:genkit/genkit.dart' show FinishReason, Genkit;
import 'package:genkit/telemetry.dart';
import 'package:test/test.dart';

import 'agent_test.dart' show Harness, rawToolCall;

/// Keeps every span. Parents come from the zone, as in Genkit's own
/// developer-page instrumentation.
class RecordedSpans implements Instrumentation {
  static const _parent = #recordedSpan;
  final spans = <RecordedSpan>[];

  @override
  Future<O> runInNewSpan<O>(SpanMetadata metadata, Future<O> Function([SpanContext? span]) next) {
    final span = RecordedSpan(metadata, Zone.current[_parent] as RecordedSpan?);
    spans.add(span);
    return runZoned(() async {
      try {
        final out = await next(span);
        span.output = jsonEncode(out);
        return out;
      } catch (e) {
        span.error = '$e';
        rethrow;
      }
    }, zoneValues: {_parent: span});
  }

  /// All that any span holds, as one text.
  String get text => spans.map((s) => s.text).join('\n');
}

class RecordedSpan implements SpanContext {
  RecordedSpan(SpanMetadata m, this.parent)
      : name = '${m.actionType}:${m.name}',
        input = jsonEncode(m.input),
        attributes = {...m.attributes};

  final String name;
  final RecordedSpan? parent;
  final String input;
  final Map<String, Object?> attributes;
  String output = '';
  String error = '';

  String get text => '$name $input $output $error ${jsonEncode(attributes)}';

  @override
  String get traceId => '';
  @override
  String get spanId => '';
  @override
  void setMetadata(Map<String, Object?> metadata) => attributes.addAll(metadata);
}

/// An [ApiError] that notices when someone reads its text.
class PrivateError extends ApiError {
  PrivateError() : super(0, 'a quote from a call');
  var read = false;

  @override
  String toString() {
    read = true;
    return super.toString();
  }
}

Future<String> askInThisIsolate() async {
  final h = Harness();
  try {
    final id = h.demo.pTileQuote;
    h.llm
      ..enqueueToolCalls([
        {'name': 'get_clip', 'args': {'passage_id': id}}
      ])
      ..enqueueText('Here [[p:$id]].');
    return (await h.service.ask('tile quote?').answer).outcome.name;
  } finally {
    h.close();
  }
}

void main() {
  // Genkit has no public way to take an instrumentation out again, so one
  // recorder stays in for the whole file.
  final recorded = RecordedSpans();
  setUpAll(() => configureInstrumentation(recorded));
  setUp(recorded.spans.clear);

  late Harness h;

  group('what reaches the model', () {
    setUp(() => h = Harness());
    tearDown(() => h.close());

    test('raw arguments, provider fields and repeated or empty call ids go back unchanged', () async {
      final id = h.demo.pTileQuote;
      final args = '  { "passage_id": "$id", "extra": 1 }  ';
      final first = rawToolCall('same', 'get_clip', args);
      final message = ((first['choices'] as List).first as Map)['message'] as Map<String, dynamic>;
      message['reasoning_content'] = 'Check the audio.';
      message['provider_data'] = {
        'k': [1, 2]
      };
      h.llm
        ..enqueueRaw(first)
        ..enqueueRaw(rawToolCall('same', 'get_clip', '{oops'))
        ..enqueueToolCalls([
          {'id': '', 'name': 'get_clip', 'args': {'passage_id': id}},
          {'id': '', 'name': 'get_call', 'args': {'call_id': h.demo.rameshCall1}},
        ])
        ..enqueueText('Here [[p:$id]].');
      final a = await h.service.ask('tile quote?').answer;
      expect(a.outcome, AskOutcome.answered);

      final sent = h.llm.requests.last.messages;
      expect([for (final m in sent) m['role']],
          ['system', 'user', 'assistant', 'tool', 'assistant', 'tool', 'assistant', 'tool', 'tool']);
      expect(jsonEncode(sent[2]), jsonEncode(message));
      expect(jsonDecode(sent[3]['content'] as String)['passage_id'], id);
      expect(((sent[4]['tool_calls'] as List).single as Map)['function'], {'name': 'get_clip', 'arguments': '{oops'});
      expect(jsonDecode(sent[5]['content'] as String)['error'], startsWith('invalid arguments'));
      // Two calls with the same empty id still get their own results, in order.
      expect([sent[7]['tool_call_id'], sent[8]['tool_call_id']], ['', '']);
      expect(jsonDecode(sent[7]['content'] as String)['passage_id'], id);
      expect(jsonDecode(sent[8]['content'] as String), isNot(contains('error')));
      // Every request repeats the earlier ones exactly.
      for (final r in h.llm.requests) {
        expect(jsonEncode(r.messages), jsonEncode(sent.sublist(0, r.messages.length)));
        expect(jsonEncode(r.tools), jsonEncode(AskTools.definitions));
      }
    });

    test('a made-up tool name is an error the model can read, and never an info log', () async {
      final id = h.demo.pTileQuote;
      const names = ['tools/get_clip', 'unknown_request', 'call_ramesh_now', ''];
      h.llm
        ..enqueueToolCalls([
          for (final n in names) {'name': n, 'args': {'passage_id': id}},
        ])
        ..enqueueRaw(rawToolCall('c', 'call_ramesh_now', '[]'))
        ..enqueueText('Here [[p:$id]].');
      final a = await h.service.ask('tile quote?').answer;

      final results = h.toolMessages(2);
      expect([for (final m in results.take(4)) jsonDecode(m['content'] as String)], [
        for (final n in names) {'error': 'unknown tool "$n"'},
      ]);
      expect(jsonDecode(results.last['content'] as String)['error'], startsWith('invalid arguments'));

      // The visible steps and the debug lines still name what was asked for.
      expect([for (final s in a.steps) if (s.kind == AgentStepKind.toolCall) s.tool], [...names, 'call_ramesh_now']);
      final lines = h.log.withTag(AgentStep.logTag);
      final info = lines.where((l) => l.startsWith('[${AgentStep.logTag}] info: ')).join('\n');
      for (final n in names.where((n) => n.isNotEmpty)) {
        expect(info, isNot(contains(n)));
      }
      expect(info, contains('toolCall unknown'));
      expect(recorded.text, isNot(contains('call_ramesh_now')));
    });

    test('tools run one at a time: a draft can use what the search before it found', () async {
      h.emb.delay = const Duration(milliseconds: 40);
      final id = h.demo.pTileQuote;
      h.llm
        ..enqueueToolCalls([
          {'name': 'search_calls', 'args': {'query': 'tile quote'}},
          {
            'name': 'draft_message',
            'args': {
              'person_id': h.demo.ramesh,
              'channel': 'sms',
              'body_en': 'ok',
              'passage_ids': [id],
            },
          },
        ])
        ..enqueueText('Drafted [[p:$id]].');
      final a = await h.service.ask('tell Ramesh ok').answer;
      expect((a.drafts.single as MessageDraft).passageIds, [id]);
      expect([for (final s in a.steps) s.kind.name],
          ['planning', 'toolCall', 'toolResult', 'toolCall', 'toolResult', 'answer']);
    });
  });

  test('no tool rounds: one request without tools, and its tool calls are not run', () async {
    h = Harness(budget: const AgentBudget(maxToolRounds: 0));
    addTearDown(h.close);
    h.llm.enqueueToolCalls([
      {'name': 'get_contact', 'args': {'name_or_role': 'tiles'}}
    ], content: 'Here [[p:${h.demo.pTileQuote}]].');
    final a = await h.service.ask('tile quote?').answer;
    expect(h.llm.requests.single.tools, isNull);
    expect([for (final s in a.steps) s.label], contains('Used all 0 search rounds'));
    expect(a.steps.where((s) => s.kind == AgentStepKind.toolCall), isEmpty);
    expect(a.outcome, AskOutcome.notFound);
  });

  group('errors', () {
    setUp(() => h = Harness());
    tearDown(() => h.close());

    for (final (error, outcome, text) in [
      (ApiError(0, 'x'), AskOutcome.offline, AskAnswer.offlineText),
      (ApiError(503, 'x', retryable: true), AskOutcome.fallback, AskAnswer.errorText),
      (ApiTimeout('x'), AskOutcome.fallback, AskAnswer.timedOutText),
      (StateError('x'), AskOutcome.fallback, AskAnswer.errorText),
    ]) {
      test('$error leads to ${outcome.name}, after one request', () async {
        h.llm.enqueueError(error);
        final a = await h.service.ask('tile quote?').answer;
        expect(a.outcome, outcome);
        expect(a.text, text);
        expect(a.canRetry, isTrue);
        expect(h.llm.requests, hasLength(1));
      });
    }

    test('an error after a tool round keeps its type too', () async {
      h.llm
        ..enqueueToolCalls([
          {'name': 'get_contact', 'args': {'name_or_role': 'tiles'}}
        ])
        ..enqueueError(ApiError(0, 'x'));
      final a = await h.service.ask('tile quote?').answer;
      expect(a.outcome, AskOutcome.offline);
      expect(a.steps.last.detail, {'error': 'ApiError'});
    });

    for (final traceText in [false, true]) {
      test('the text of an error is never read (traceText: $traceText)', () async {
        final e = PrivateError();
        h.llm.enqueueError(e);
        final a = await _service(h, traceText: traceText).ask('tile quote?').answer;
        expect(a.outcome, AskOutcome.offline);
        expect(a.steps.last.detail, {'error': 'PrivateError'});
        expect(e.read, isFalse);
        expect(recorded.spans.map((s) => s.error), contains(contains('Ask step failed')));
        expect(recorded.text, isNot(contains('a quote from a call')));
      });
    }
  });

  test('40 turns at the same time on two services share nothing', () async {
    final services = [Harness(), Harness()];
    for (final s in services) {
      addTearDown(s.close);
      s.llm.responder = (r) async {
        final question = r.messages[1]['content'] as String;
        final i = int.parse(question);
        await Future<void>.delayed(Duration(milliseconds: i % 7));
        if (r.messages.length == 2) {
          final id = (i ~/ 2).isOdd ? s.demo.pTileQuote : s.demo.pPlumber;
          return parseChatResponse(rawToolCall(question, 'get_clip', '{"passage_id":$id}'));
        }
        if (r.messages.length != 4 || r.messages.last['tool_call_id'] != question) throw StateError('mixed history');
        return parseChatResponse(
            FakeLlmClient.textResponse('[[p:${s.demo.pTileQuote}]] [[p:${s.demo.pPlumber}]]'));
      };
    }
    final answers = await Future.wait([for (var i = 0; i < 40; i++) services[i % 2].service.ask('$i').answer]);
    for (final (i, a) in answers.indexed) {
      final d = services[i % 2].demo;
      // Only the Passage this turn read can be cited.
      expect(a.citations.single.id, (i ~/ 2).isOdd ? d.pTileQuote : d.pPlumber, reason: 'turn $i');
    }
  });

  test('it works in a background isolate', () async {
    expect(await Isolate.run(askInThisIsolate), 'answered');
  });

  group('after the deadline', () {
    setUp(() => h = Harness(
        budget:
            const AgentBudget(fallbackAfter: Duration(milliseconds: 40), hardLimit: Duration(milliseconds: 120))));
    tearDown(() => h.close());

    Future<void> expectNothingNew(AskRun run, Completer<void> late, {required int toolCalls}) async {
      final steps = <AgentStep>[];
      run.steps.listen(steps.add);
      final a = await run.answer;
      expect(a.text, AskAnswer.timedOutText);
      expect(a.canRetry, isTrue);
      final logged = h.log.withTag(AgentStep.logTag).length;

      late.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.llm.requests, hasLength(1));
      expect(steps.where((s) => s.kind == AgentStepKind.toolCall), hasLength(toolCalls));
      expect(steps, hasLength(a.steps.length));
      expect(h.log.withTag(AgentStep.logTag), hasLength(logged));
      expect(await run.answer, same(a));
    }

    test('a late model reply starts no tool and no request', () async {
      final late = Completer<void>();
      h.llm.responder = (_) async {
        await late.future;
        return parseChatResponse(rawToolCall('c', 'get_contact', '{"name_or_role":"tiles"}'));
      };
      await expectNothingNew(h.service.ask('tile quote?'), late, toolCalls: 0);
    });

    test('a late tool result starts no other tool and no request', () async {
      final late = Completer<void>();
      final service = _service(h, embeddings: _Gated(late.future), budget: h.service.agent.budget);
      h.llm.enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tile quote'}},
        {'name': 'get_promises', 'args': {}},
      ]);
      await expectNothingNew(service.ask('tile quote?'), late, toolCalls: 1);
    });
  });

  group('after Stop', () {
    setUp(() => h = Harness());
    tearDown(() => h.close());

    /// Stops [run] once [ready], lets the late reply arrive, and checks that
    /// it starts nothing.
    Future<void> expectStopped(AskRun run, Future<void> ready, Completer<void> late, {required int toolCalls}) async {
      final steps = <AgentStep>[];
      run.steps.listen(steps.add);
      await ready;
      run.cancel();
      await expectLater(run.answer, throwsA(isA<AskCancelled>()));
      final logged = h.log.withTag(AgentStep.logTag).length;

      late.complete();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(h.llm.requests, hasLength(1));
      expect(steps.where((s) => s.kind == AgentStepKind.toolCall), hasLength(toolCalls));
      expect(steps.where((s) => s.kind == AgentStepKind.toolResult), isEmpty);
      expect(h.log.withTag(AgentStep.logTag), hasLength(logged));
    }

    test('a late model reply starts no tool and no request', () async {
      final asked = Completer<void>(), late = Completer<void>();
      h.llm.responder = (_) async {
        asked.complete();
        await late.future;
        return parseChatResponse(rawToolCall('c', 'get_contact', '{"name_or_role":"tiles"}'));
      };
      await expectStopped(h.service.ask('tile quote?'), asked.future, late, toolCalls: 0);
    });

    test('a late tool result starts no other tool and no request', () async {
      final late = Completer<void>(), searching = Completer<void>();
      final service = _service(h, embeddings: _Gated(late.future, onCall: searching.complete));
      h.llm.enqueueToolCalls([
        {'name': 'search_calls', 'args': {'query': 'tile quote'}},
        {'name': 'get_promises', 'args': {}},
      ]);
      await expectStopped(service.ask('tile quote?'), searching.future, late, toolCalls: 1);
    });
  });

  group('Genkit traces', () {
    const question = 'What did the tile guy quote?';
    const answer = 'Ramesh quoted twelve thousand';
    const search = 'price quote rate';

    setUp(() => h = Harness());
    tearDown(() => h.close());

    /// One turn inside a flow of another Genkit, as in tools/ask_lab.
    Future<List<LlmRequest>> askInFlow({required bool traceText}) async {
      recorded.spans.clear();
      final before = h.llm.requests.length;
      h.llm
        ..enqueueToolCalls([
          {'name': 'search_calls', 'args': {'query': search}},
          {'name': 'get_clip', 'args': {'passage_id': h.demo.pTileQuote}},
        ])
        ..enqueueText('$answer [[p:${h.demo.pTileQuote}]].');
      final service = _service(h, traceText: traceText);
      final lab = Genkit(isDevEnv: false, promptDir: null);
      final flow = lab.defineFlow(
        name: 'lab',
        inputSchema: .string(),
        outputSchema: .string(),
        fn: (_, _) async => (await service.ask(question).answer).outcome.name,
      );
      expect(await flow('made-up'), AskOutcome.answered.name);
      return h.llm.requests.sublist(before);
    }

    test('by default hold names and positions, and no text', () async {
      await askInFlow(traceText: false);
      expect(recorded.spans.map((s) => s.name), contains('tool.v2:search_calls'));
      final quote = h.mdb.db.select('SELECT text_original FROM passage WHERE id = ?', [h.demo.pTileQuote]);
      for (final private in [
        question,
        answer,
        search,
        '[[p:',
        'Ramesh',
        'passage_id',
        'has_audio',
        ...(quote.single['text_original'] as String).split('\n').where((l) => l.isNotEmpty),
      ]) {
        expect(recorded.text, isNot(contains(private)));
      }
      final tools = recorded.spans.where((s) => s.name.startsWith('tool.v2:')).toList();
      expect(tools.map((s) => s.input), ['{"position":0}', '{"position":1}']);
      expect(tools.map((s) => s.output), ['{"output":{"ok":true}}', '{"output":{"ok":true}}']);
    });

    test('with traceText hold the question, arguments, results and answer', () async {
      await askInFlow(traceText: true);
      RecordedSpan only(String name) => recorded.spans.singleWhere((s) => s.name == name);
      expect(only('util:generate').input, contains(question));
      expect(only('util:generate').output, contains(answer));
      final tool = only('tool.v2:search_calls');
      expect(jsonDecode(tool.input), {'position': 0, 'arguments': '{"query":"$search"}'});
      expect((jsonDecode(tool.output) as Map)['output'], {
        'ok': true,
        'content': h.toolMessages(1).first['content'],
      });
      expect(only('tool.v2:get_clip').output, contains('has_audio'));
    });

    test('traceText changes nothing that is sent to the model', () async {
      String wire(List<LlmRequest> requests) => jsonEncode([
            for (final r in requests) {'messages': r.messages, 'tools': r.tools, 'model': r.model},
          ]).replaceAll(RegExp(r'call_\d+'), 'call');
      final off = await askInFlow(traceText: false);
      final on = await askInFlow(traceText: true);
      expect(wire(on), wire(off));
      expect(on, hasLength(2));
    });

    test("a turn's spans sit under the flow that asked", () async {
      await askInFlow(traceText: true);
      expect([for (final s in recorded.spans) '${s.parent?.name} > ${s.name}'], [
        'null > flow:lab',
        'flow:lab > util:generate',
        'util:generate > model:ask',
        'util:generate > tool.v2:search_calls',
        'util:generate > tool.v2:get_clip',
        'util:generate > model:ask',
      ]);
      expect(recorded.spans.last.output, contains(FinishReason.stop.value));
    });
  });
}

AskService _service(Harness h,
        {bool traceText = false, EmbeddingApi? embeddings, AgentBudget budget = const AgentBudget()}) =>
    AskService(
      db: h.mdb,
      index: h.index,
      embeddings: embeddings ?? h.emb,
      llm: h.llm,
      connectivity: h.net,
      clock: h.clock,
      log: h.log,
      budget: budget,
      traceText: traceText,
    );

/// Embeddings that wait for [gate].
class _Gated extends FakeEmbeddingApi {
  _Gated(this.gate, {this.onCall});
  final Future<void> gate;
  final void Function()? onCall;

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    onCall?.call();
    await gate;
    return super.embed(texts, timeout: timeout);
  }
}
