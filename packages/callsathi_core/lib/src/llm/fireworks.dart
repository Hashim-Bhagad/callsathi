/// Fireworks AI over its OpenAI-compatible REST API (ADR-0009). Text only.
///
/// Callers speak raw OpenAI-format maps and `openai_dart` does the HTTP. The
/// history rule is that an assistant message goes back exactly as it came,
/// with its reasoning fields and raw argument strings, so
/// [FireworksClient.chat] never turns the message list into SDK types.
///
/// Every request passes through [_FireworksHttp], which turns any non-200
/// answer and any network failure into a private exception before the SDK
/// sees it. That keeps the server's own error text in [ApiError].
///
/// Fireworks keeps no prompt or output data for open models by default. Never
/// call the Batch API or the Responses API, which do.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:openai_dart/openai_dart.dart' as oai;

import '../ports/ports.dart';

/// Model ids, provisional until the Dec 18 evaluation [verify ids].
abstract final class FireworksModels {
  /// Digest and the Ask agent.
  static const deepseekFlash = 'accounts/fireworks/models/deepseek-v4p1-flash';

  /// Live scam confirmation and chips (under 4 s).
  static const glmFlash = 'accounts/fireworks/models/glm-5p3-flash';

  /// 768-d embeddings.
  static const qwenEmbedding = 'fireworks/qwen3-embedding-8b';

  /// Short name used in `proc_version` strings.
  static String short(String model) => model.split('/').last;
}

/// The task prefixes for Qwen3 Embedding (instruction on the query side only).
abstract final class EmbedText {
  static const queryInstruction =
      "Instruct: Given a question about the User's phone calls, retrieve the call passages that answer it\nQuery: ";

  static String query(String englishQuery) => '$queryInstruction$englishQuery';

  /// `"Call with Raju (courier, unsaved), 3 Dec 2026, incoming. <rewrite> Keywords: <kw>"`
  static String passage({required String callTitle, required String rewriteEn, required String keywords}) =>
      '$callTitle. $rewriteEn Keywords: $keywords';
}

class FireworksClient implements LlmClient, EmbeddingApi {
  FireworksClient({
    required this._apiKey,
    http.Client? client,
    this.baseUrl = 'https://api.fireworks.ai/inference/v1',
    this.embeddingModel = FireworksModels.qwenEmbedding,
    this.dimensions = 768,
    this.defaultTimeout = const Duration(seconds: 30),
  }) : _http = _FireworksHttp(client ?? http.Client());

  final String _apiKey;

  /// Wraps the injected (or default) client; the SDK sends through it.
  final _FireworksHttp _http;
  final String baseUrl;
  final String embeddingModel;
  @override
  final int dimensions;
  final Duration defaultTimeout;

  late final oai.OpenAIClient _sdk = oai.OpenAIClient(
    config: oai.OpenAIConfig(
      authProvider: oai.ApiKeyProvider(_apiKey),
      baseUrl: baseUrl,
      // Callers own retries: a hidden one would spend the live call's few
      // seconds, or send the same transcript twice.
      retryPolicy: const oai.RetryPolicy(maxRetries: 0),
    ),
    httpClient: _http,
  );

  @override
  String get modelId => '${FireworksModels.short(embeddingModel)}@$dimensions';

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
  }) async {
    final what = 'chat(${FireworksModels.short(model)})';
    final effort = reasoningEffort == null ? null : oai.ReasoningEffort.fromJson(reasoningEffort);
    if (effort == oai.ReasoningEffort.unknown) {
      // The same answer Fireworks gives an effort it does not know.
      throw ApiError(400, '$what failed: unsupported reasoning_effort "$reasoningEffort"');
    }
    messages.forEach(_checkMessage);
    final hasTools = tools != null && tools.isNotEmpty;
    final request = oai.ChatCompletionCreateRequest(
      model: model,
      messages: const [], // Replaced by extraBody below.
      temperature: temperature,
      // Fireworks documents this as an alias of `max_tokens`.
      maxCompletionTokens: maxTokens,
      tools: hasTools ? [for (final t in tools) oai.Tool.fromJson(t)] : null,
      toolChoice: hasTools ? oai.ToolChoice.auto() : null,
      responseFormat: jsonSchema == null
          ? null
          : oai.ResponseFormat.jsonSchema(name: schemaName, schema: jsonSchema, strict: true),
      reasoningEffort: effort,
    );
    final res = await _guard(
      what,
      timeout,
      // The SDK's message types drop `content: null` and any field they do not
      // know, so the list goes out as plain JSON in their place.
      () => _sdk.chat.completions.create(request, extraBody: {'messages': messages}),
    );
    return _chatResult(res, what);
  }

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    if (texts.isEmpty) return const [];
    final res = await _guard(
      'embed',
      timeout,
      () => _sdk.embeddings.create(oai.EmbeddingRequest(
        model: embeddingModel,
        input: oai.EmbeddingInput.textList(texts),
        dimensions: dimensions,
      )),
    );
    final data = [...res.data]..sort((a, b) => a.index.compareTo(b.index));
    if (data.length != texts.length) throw ApiError(200, 'embedding count ${data.length} != ${texts.length}');
    return [for (final d in data) normalise(d.embedding)];
  }

  /// Runs one SDK call and maps every failure onto [ApiError] / [ApiTimeout].
  /// Fireworks words the message, and it may repeat part of the request, so
  /// callers log only the status or the type, never the message.
  Future<T> _guard<T>(String what, Duration? timeout, Future<T> Function() call) async {
    try {
      return await call().timeout(timeout ?? defaultTimeout);
    } on TimeoutException {
      throw ApiTimeout(what);
    } on oai.RequestTimeoutException {
      throw ApiTimeout(what);
    } on _HttpStatus catch (e) {
      final retryable = e.status == 429 || e.status >= 500;
      throw ApiError(e.status, '$what failed: ${_errMessage(e.body)}', retryable: retryable);
    } on _HttpTransport catch (e) {
      throw ApiError(0, '$what: ${e.message}', retryable: true);
    } on http.ClientException catch (e) {
      throw ApiError(0, '$what: ${e.message}', retryable: true);
    } on oai.ConnectionException catch (e) {
      throw ApiError(0, '$what: ${e.message}', retryable: true);
    } on oai.ApiException catch (e) {
      // Unreachable while [_FireworksHttp] rejects every non-200 first.
      final retryable = e.statusCode == 429 || e.statusCode >= 500;
      throw ApiError(e.statusCode, '$what failed: error', retryable: retryable);
    } on FormatException {
      // The SDK does not wrap broken JSON in an embeddings reply.
      throw ApiError(200, '$what: unexpected response');
    } on oai.ParseException {
      throw ApiError(200, '$what: unexpected response');
    } on TypeError {
      throw ApiError(200, '$what: unexpected response');
    }
  }

  static String _errMessage(String body) {
    try {
      final j = jsonDecode(body) as Map;
      final e = j['error'];
      if (e is Map) return (e['message'] as String?) ?? 'error';
      if (e is String) return e;
      return 'error';
    } catch (_) {
      return 'error';
    }
  }

  void close() {
    _sdk.close();
    // The SDK does not close an injected client, so close it here.
    _http.close();
  }
}

/// A non-200 answer, raised inside the transport so the SDK neither retries
/// it nor rewrites its message.
final class _HttpStatus implements Exception {
  _HttpStatus(this.status, this.body);
  final int status;
  final String body;
}

/// A network failure, raised inside the transport for the same reason.
final class _HttpTransport implements Exception {
  _HttpTransport(this.message);
  final String message;
}

/// The transport under the SDK. It reads the whole answer, rejects anything
/// but 200, and labels the body UTF-8: the SDK reads it as Latin-1 when the
/// server sends no content type, which garbles Hindi and the rupee sign.
final class _FireworksHttp extends http.BaseClient {
  _FireworksHttp(this._inner);
  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.Response res;
    try {
      res = await http.Response.fromStream(await _inner.send(request));
    } on http.ClientException catch (e) {
      throw _HttpTransport(e.message);
    }
    if (res.statusCode != 200) throw _HttpStatus(res.statusCode, utf8.decode(res.bodyBytes, allowMalformed: true));
    return http.StreamedResponse(
      Stream.value(res.bodyBytes),
      200,
      contentLength: res.bodyBytes.length,
      request: request,
      headers: {...res.headers, 'content-type': 'application/json; charset=utf-8'},
      reasonPhrase: res.reasonPhrase,
    );
  }

  @override
  void close() => _inner.close();
}

/// Only the four known roles and plain text may go out.
void _checkMessage(Map<String, dynamic> m) {
  final role = m['role'];
  if (!const ['system', 'user', 'assistant', 'tool'].contains(role)) {
    throw ArgumentError.value(role, 'role', 'unsupported message role');
  }
  final content = m['content'];
  if (content != null && content is! String) {
    throw ArgumentError.value(content.runtimeType, 'content', 'only text content is supported');
  }
}

/// The SDK's reply as a [ChatResult], with an OpenAI-format assistant
/// `message` for the history rule. Other provider fields on the reply (for
/// example a tool call's `index`) are not kept.
ChatResult _chatResult(oai.ChatCompletion res, String what) {
  final choice = res.firstChoice;
  if (choice == null) throw ApiError(200, 'no choices in response');
  final m = choice.message;
  if (m.refusal?.isNotEmpty ?? false) throw ApiError(200, '$what: the model refused');
  final content = m.content;
  final calls = m.toolCalls ?? const <oai.ToolCall>[];
  final details = m.reasoningDetails;
  final u = res.usage;
  return ChatResult(
    message: {
      'role': 'assistant',
      'content': content,
      if (calls.isNotEmpty) 'tool_calls': [for (final c in calls) c.toJson()],
      'reasoning_content': ?m.reasoningContent,
      'reasoning': ?m.reasoning,
      if (details != null) 'reasoning_details': [for (final d in details) d.toJson()],
    },
    content: content == null || content.isEmpty ? null : content,
    toolCalls: [
      for (final c in calls) ToolCall(id: c.id, name: c.function.name, argumentsJson: c.function.arguments),
    ],
    finishReason: choice.finishReasonValue,
    usage: u == null
        ? null
        : {
            'prompt_tokens': u.promptTokens,
            'completion_tokens': ?u.completionTokens,
            'total_tokens': u.totalTokens,
          },
  );
}

/// Parses an OpenAI-format chat-completions response.
ChatResult parseChatResponse(Map<String, dynamic> res) {
  final choices = (res['choices'] as List?) ?? const [];
  if (choices.isEmpty) throw ApiError(200, 'no choices in response');
  final choice = (choices.first as Map).cast<String, dynamic>();
  final message = ((choice['message'] as Map?) ?? const {}).cast<String, dynamic>();
  final calls = <ToolCall>[];
  for (final tc in (message['tool_calls'] as List?) ?? const []) {
    final m = (tc as Map).cast<String, dynamic>();
    final fn = ((m['function'] as Map?) ?? const {}).cast<String, dynamic>();
    final args = fn['arguments'];
    calls.add(ToolCall(
      id: m['id'] as String? ?? '',
      name: fn['name'] as String? ?? '',
      argumentsJson: args is String ? args : jsonEncode(args ?? const {}),
    ));
  }
  return ChatResult(
    message: message,
    content: message['content'] as String?,
    toolCalls: calls,
    finishReason: choice['finish_reason'] as String?,
    usage: (res['usage'] as Map?)?.cast<String, dynamic>(),
  );
}

/// Decodes a structured-output answer. Tolerates a ```json fence.
Map<String, dynamic> decodeJsonContent(String? content) {
  var t = (content ?? '').trim();
  if (t.startsWith('```')) {
    t = t.replaceFirst(RegExp(r'^```(json)?\s*'), '').replaceFirst(RegExp(r'\s*```$'), '').trim();
  }
  return (jsonDecode(t) as Map).cast<String, dynamic>();
}

/// L2-normalises a raw vector into float32.
Float32List normalise(List values) {
  final v = Float32List(values.length);
  var sum = 0.0;
  for (var i = 0; i < values.length; i++) {
    final x = (values[i] as num).toDouble();
    v[i] = x;
    sum += x * x;
  }
  final n = math.sqrt(sum);
  if (n > 0) {
    for (var i = 0; i < v.length; i++) {
      v[i] = v[i] / n;
    }
  }
  return v;
}
