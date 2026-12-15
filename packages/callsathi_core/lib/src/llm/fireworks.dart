/// Fireworks AI over its OpenAI-compatible REST API (ADR-0009). Text only.
///
/// Chat goes through `langchain_openai`'s [lco.ChatOpenAI]. Embeddings go
/// through `openai_dart` (the client `langchain_openai` is built on), because
/// `OpenAIEmbeddings` drops each vector's `index` and this adapter must order
/// by it. Only the HTTP client is LangChain: the agent loop, tools,
/// retrieval and guardrails stay plain Dart (ADR-0009).
///
/// Callers still speak raw OpenAI-format maps. [FireworksClient.chat] maps
/// the messages into LangChain messages and the reply back into an
/// OpenAI-format assistant map (role, content, tool_calls and the reasoning
/// fields `reasoning_content` / `reasoning` / `reasoning_details`), so the
/// agent's history rule keeps working. Other provider fields on the reply
/// (for example a tool call's `index`) are not kept.
///
/// Every request passes through [_FireworksHttp], which turns any non-200
/// answer and any network failure into a private exception before the SDK
/// sees it. That keeps the old error semantics ([ApiError] with the server's
/// own error text) and stops the SDK's built-in 429 retries, which
/// `ChatOpenAI` cannot switch off: callers own retries.
///
/// Fireworks keeps no prompt or output data for open models by default. Never
/// call the Batch API or the Responses API, which do.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:langchain_core/chat_models.dart' as lc;
import 'package:langchain_core/language_models.dart' as lc;
import 'package:langchain_core/prompts.dart' as lc;
import 'package:langchain_core/tools.dart' as lc;
import 'package:langchain_openai/langchain_openai.dart' as lco;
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

  /// Wraps the injected (or default) client; both SDK clients send through it.
  final _FireworksHttp _http;
  final String baseUrl;
  final String embeddingModel;
  @override
  final int dimensions;
  final Duration defaultTimeout;

  late final lco.ChatOpenAI _chat = lco.ChatOpenAI(apiKey: _apiKey, baseUrl: baseUrl, client: _http);

  late final oai.OpenAIClient _embeddings = oai.OpenAIClient(
    config: oai.OpenAIConfig(
      authProvider: oai.ApiKeyProvider(_apiKey),
      baseUrl: baseUrl,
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
    lco.ChatOpenAIReasoningEffort? effort;
    if (reasoningEffort != null) {
      effort = lco.ChatOpenAIReasoningEffort.values.asNameMap()[reasoningEffort];
      // The same answer Fireworks gives an effort it does not know.
      if (effort == null) throw ApiError(400, '$what failed: unsupported reasoning_effort "$reasoningEffort"');
    }
    final options = lco.ChatOpenAIOptions(
      model: model,
      temperature: temperature,
      // Sent as `max_completion_tokens`, which Fireworks documents as an
      // alias of `max_tokens`.
      maxTokens: maxTokens,
      tools: tools == null || tools.isEmpty ? null : [for (final t in tools) _toolSpec(t)],
      toolChoice: tools == null || tools.isEmpty ? null : lc.ChatToolChoice.auto,
      responseFormat: jsonSchema == null
          ? null
          : lco.ChatOpenAIResponseFormat.jsonSchema(
              lco.ChatOpenAIJsonSchema(name: schemaName, schema: jsonSchema, strict: true),
            ),
      reasoningEffort: effort,
    );
    final prompt = lc.PromptValue.chat([for (final m in messages) _chatMessage(m)]);
    final res = await _guard(what, timeout, () => _chat.invoke(prompt, options: options));
    return _chatResult(res);
  }

  @override
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout}) async {
    if (texts.isEmpty) return const [];
    final res = await _guard(
      'embed',
      timeout,
      () => _embeddings.embeddings.create(oai.EmbeddingRequest(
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
  /// No message here ever holds the request body (transcript text).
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
    } on lco.OpenAIRefusalException {
      throw ApiError(200, '$what: the model refused');
    } on StateError catch (e) {
      // `choices.first` on an empty list inside ChatOpenAI.
      if (e.message.contains('No element')) throw ApiError(200, 'no choices in response');
      rethrow;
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
    _chat.close();
    _embeddings.close();
    // Neither SDK client closes an injected client, so close it here.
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

/// The one transport under both SDK clients. It reads the whole answer,
/// rejects anything but 200, and labels the body UTF-8 so the SDK never
/// falls back to Latin-1 when a server or test omits the charset.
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

/// `{type: 'function', function: {name, description, parameters}}` as a
/// LangChain tool. `strict` on a tool is not carried: ChatOpenAI never sends
/// it (CallSathi's tools do not set it).
lc.ToolSpec _toolSpec(Map<String, dynamic> tool) {
  final fn = ((tool['function'] as Map?) ?? const {}).cast<String, dynamic>();
  return lc.ToolSpec(
    name: fn['name'] as String? ?? '',
    description: fn['description'] as String? ?? '',
    inputJsonSchema: ((fn['parameters'] as Map?) ?? const {'type': 'object', 'properties': {}}).cast<String, dynamic>(),
  );
}

const _reasoningKeys = ['reasoning_content', 'reasoning', 'reasoning_details'];

/// One OpenAI-format message (system, user, assistant, tool) as a LangChain
/// message. An assistant message's reasoning fields ride along in the
/// provider-data slot ChatOpenAI reads back into `reasoning_content`.
lc.ChatMessage _chatMessage(Map<String, dynamic> m) {
  final role = m['role'] as String?;
  final content = m['content'];
  String text() {
    if (content == null) return '';
    if (content is String) return content;
    throw ArgumentError.value(content.runtimeType, 'content', 'only text content is supported');
  }

  switch (role) {
    case 'system':
      return lc.SystemChatMessage(content: text());
    case 'user':
      return lc.HumanChatMessage(content: lc.ChatMessageContent.text(text()));
    case 'tool':
      return lc.ToolChatMessage(toolCallId: m['tool_call_id'] as String? ?? '', content: text());
    case 'assistant':
      final reasoning = {
        for (final k in _reasoningKeys)
          if (m[k] != null) k: m[k],
      };
      final calls = <lc.AIChatMessageToolCall>[];
      for (final tc in (m['tool_calls'] as List?) ?? const []) {
        final t = (tc as Map).cast<String, dynamic>();
        final fn = ((t['function'] as Map?) ?? const {}).cast<String, dynamic>();
        final raw = fn['arguments'];
        final argsRaw = raw is String ? raw : jsonEncode(raw ?? const {});
        Map<String, dynamic> args;
        try {
          args = (jsonDecode(argsRaw) as Map).cast<String, dynamic>();
        } catch (_) {
          args = const {};
        }
        calls.add(lc.AIChatMessageToolCall(
          id: t['id'] as String? ?? '',
          name: fn['name'] as String? ?? '',
          argumentsRaw: argsRaw,
          arguments: args,
        ));
      }
      return lc.AIChatMessage(content: [
        if (reasoning.isNotEmpty)
          lc.AIChatMessageProviderMetadataBlock(providerData: {
            'openai': {
              'chatCompletions': {'reasoning': reasoning},
            },
          }),
        if (text().isNotEmpty) lc.AIChatMessageTextBlock(text: text()),
        ...calls,
      ]);
    default:
      throw ArgumentError.value(role, 'role', 'unsupported message role');
  }
}

/// A ChatOpenAI result as CallSathi's [ChatResult], with an OpenAI-format
/// assistant `message` for the history rule.
ChatResult _chatResult(lc.ChatResult res) {
  final out = res.output;
  final text = out.content.whereType<lc.AIChatMessageTextBlock>().map((b) => b.text).join();
  Map<String, dynamic> reasoning = const {};
  for (final block in out.content) {
    final openai = block.providerData['openai'];
    final cc = openai is Map ? openai['chatCompletions'] : null;
    final r = cc is Map ? cc['reasoning'] : null;
    if (r is Map) {
      reasoning = r.cast<String, dynamic>();
      break;
    }
  }
  final calls = out.toolCalls;
  final message = <String, dynamic>{
    'role': 'assistant',
    'content': text.isEmpty ? null : text,
    if (calls.isNotEmpty)
      'tool_calls': [
        for (final c in calls)
          {
            'id': c.id,
            'type': 'function',
            'function': {'name': c.name, 'arguments': c.argumentsRaw},
          },
      ],
    ...reasoning,
  };
  final u = res.usage;
  final usage = <String, dynamic>{
    'prompt_tokens': ?u.promptTokens,
    'completion_tokens': ?u.responseTokens,
    'total_tokens': ?u.totalTokens,
  };
  return ChatResult(
    message: message,
    content: text.isEmpty ? null : text,
    toolCalls: [for (final c in calls) ToolCall(id: c.id, name: c.name, argumentsJson: c.argumentsRaw)],
    finishReason: switch (res.finishReason) {
      lc.FinishReason.stop => 'stop',
      lc.FinishReason.length => 'length',
      lc.FinishReason.toolCalls => 'tool_calls',
      lc.FinishReason.contentFilter => 'content_filter',
      _ => null,
    },
    usage: usage.isEmpty ? null : usage,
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
