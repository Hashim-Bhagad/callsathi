/// Deterministic fakes shared by tests and the Debug "Replay call" harness.
/// Domain-specific fakes live next to their domain (e.g. `trust_fakes.dart`).
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../llm/fireworks.dart';
import '../ports/ports.dart';

/// One recorded [LlmClient.chat] request.
class LlmRequest {
  LlmRequest({
    required this.model,
    required this.messages,
    required this.tools,
    required this.jsonSchema,
    required this.reasoningEffort,
  });
  final String model;

  /// Deep copy of the messages as sent, so later mutation can't rewrite it.
  final List<Map<String, dynamic>> messages;
  final List<Map<String, dynamic>>? tools;
  final Map<String, dynamic>? jsonSchema;
  final String? reasoningEffort;
}

/// A scripted [LlmClient]. Each call pops the next queued response, or asks
/// [responder] when the queue is empty. Every request is recorded.
class FakeLlmClient implements LlmClient {
  FakeLlmClient({this.responder});

  final Queue<Object> _queue = Queue();
  final List<LlmRequest> requests = [];
  int _ids = 0;

  /// Fallback when nothing is queued.
  FutureOr<ChatResult> Function(LlmRequest request)? responder;

  int get pending => _queue.length;

  /// Queue a raw OpenAI-format response body.
  void enqueueRaw(Map<String, dynamic> response) => _queue.add(response);

  /// Queue a plain assistant text answer.
  void enqueueText(String text) => enqueueRaw(textResponse(text));

  /// Queue a structured-output answer.
  void enqueueJson(Map<String, dynamic> json) => enqueueText(jsonEncode(json));

  /// Queue tool calls: `[{'name': 'search_calls', 'args': {...}}, ...]`.
  /// Ids are generated unless given as `'id'`. [extra] adds provider fields
  /// to the assistant message (e.g. `reasoning_content`) to test that history
  /// keeps them.
  void enqueueToolCalls(List<Map<String, dynamic>> calls, {String? content, Map<String, dynamic>? extra}) {
    enqueueRaw({
      'choices': [
        {
          'index': 0,
          'finish_reason': 'tool_calls',
          'message': {
            'role': 'assistant',
            'content': content,
            'tool_calls': [
              for (final c in calls)
                {
                  'id': c['id'] ?? 'call_${++_ids}',
                  'type': 'function',
                  'function': {'name': c['name'], 'arguments': jsonEncode(c['args'] ?? const {})},
                }
            ],
            ...?extra,
          },
        }
      ],
    });
  }

  /// Queue an exception (e.g. [ApiTimeout]) to be thrown.
  void enqueueError(Object error) => _queue.add(_Err(error));

  /// Queue a response that arrives after [delay] (to exercise timeouts).
  void enqueueDelayedText(Duration delay, String text) => _queue.add(_Delayed(delay, textResponse(text)));

  static Map<String, dynamic> textResponse(String text) => {
        'choices': [
          {
            'index': 0,
            'finish_reason': 'stop',
            'message': {'role': 'assistant', 'content': text},
          }
        ],
      };

  @override
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? jsonSchema,
    String schemaName = 'output',
    double temperature = 0.2,
    int? maxTokens,
    String? reasoningEffort,
    Duration? timeout,
  }) {
    final req = LlmRequest(
      model: model,
      messages: [for (final m in messages) _deep(m)],
      tools: tools == null ? null : [for (final t in tools) _deep(t)],
      jsonSchema: jsonSchema == null ? null : _deep(jsonSchema),
      reasoningEffort: reasoningEffort,
    );
    requests.add(req);

    Future<ChatResult> run() async {
      if (_queue.isNotEmpty) {
        final next = _queue.removeFirst();
        if (next is _Err) throw next.error;
        if (next is _Delayed) {
          await Future<void>.delayed(next.delay);
          return parseChatResponse(next.response);
        }
        return parseChatResponse(next as Map<String, dynamic>);
      }
      final r = responder;
      if (r == null) throw StateError('FakeLlmClient: no scripted response for $model');
      return await r(req);
    }

    if (timeout == null) return run();
    return run().timeout(timeout, onTimeout: () => throw ApiTimeout('chat($model)'));
  }

  static Map<String, dynamic> _deep(Map<String, dynamic> m) =>
      (jsonDecode(jsonEncode(m)) as Map).cast<String, dynamic>();
}

class _Err {
  _Err(this.error);
  final Object error;
}

class _Delayed {
  _Delayed(this.delay, this.response);
  final Duration delay;
  final Map<String, dynamic> response;
}

/// Deterministic bag-of-words embeddings: texts that share words are close.
/// Good enough to test hybrid retrieval offline.
class FakeEmbeddingApi implements EmbeddingApi {
  FakeEmbeddingApi({this.dimensions = 768});

  @override
  final int dimensions;
  int calls = 0;
  final List<List<String>> batches = [];

  /// Set to make every call throw (e.g. offline).
  Object? failWith;

  @override
  String get modelId => 'fake-embedding@$dimensions';

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    final f = failWith;
    if (f != null) throw f;
    calls++;
    batches.add(List.of(texts));
    return [for (final t in texts) vectorFor(t)];
  }

  Float32List vectorFor(String text) {
    // Drop any Qwen3 query instruction ("Instruct: ...\nQuery: ") so
    // documents and queries share a space.
    final q = text.startsWith('Instruct:') ? text.indexOf('\nQuery: ') : -1;
    final body = q >= 0 ? text.substring(q + '\nQuery: '.length) : text;
    final raw = List<double>.filled(dimensions, 0);
    for (final w in body.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true))) {
      if (w.length < 2 || _stop.contains(w)) continue;
      final h = _fnv(w);
      raw[h % dimensions] += 1.0;
      raw[(h ~/ dimensions) % dimensions] += 0.5;
    }
    if (raw.every((x) => x == 0)) raw[0] = 1;
    return normalise(raw);
  }

  static const _stop = {'the', 'with', 'and', 'call', 'keywords', 'what', 'did', 'of', 'to', 'in', 'on', 'for'};

  static int _fnv(String s) {
    var h = 0x811c9dc5;
    for (final c in utf8.encode(s)) {
      h ^= c;
      h = (h * 0x01000193) & 0xffffffff;
    }
    return h;
  }
}

/// Cosine similarity of two normalised vectors.
double dot(Float32List a, Float32List b) {
  var s = 0.0;
  for (var i = 0; i < math.min(a.length, b.length); i++) {
    s += a[i] * b[i];
  }
  return s;
}

/// Collects log lines for assertions.
class MemoryLog implements Log {
  final List<String> lines = [];
  @override
  void log(String tag, LogLevel level, String message) => lines.add('[$tag] ${level.name}: $message');
  Iterable<String> withTag(String tag) => lines.where((l) => l.startsWith('[$tag]'));
}

/// A [Connectivity] you can flip.
class FakeConnectivity implements Connectivity {
  FakeConnectivity({this._online = true});
  bool _online;
  final _ctl = StreamController<bool>.broadcast();
  @override
  bool get isOnline => _online;
  set online(bool v) {
    if (v == _online) return;
    _online = v;
    _ctl.add(v);
  }

  @override
  Stream<bool> get changes => _ctl.stream;
}

/// A [Notifier] that records.
class RecordingNotifier implements Notifier {
  final List<NotificationSpec> shown = [];
  @override
  Future<void> show(NotificationSpec spec) async => shown.add(spec);
}

/// Fixed keys for tests.
class FakeSecretStore implements SecretStore {
  @override
  Future<Uint8List> databaseKey() async => Uint8List.fromList(List.generate(32, (i) => i));
  @override
  Future<Uint8List> privateNumberKey() async => Uint8List.fromList(List.generate(32, (i) => 255 - i));
}
