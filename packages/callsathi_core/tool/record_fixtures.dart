/// Records the real Fireworks and Sarvam responses that the replay tests use
/// (SPEC TD-21). Run from packages/callsathi_core:
///
///     FIREWORKS_API_KEY=... SARVAM_API_KEY=... \
///       dart run tool/record_fixtures.dart [path/to/synthetic.wav]
///
/// It goes through the real adapters (FireworksClient, ScamConfirmer,
/// SarvamBatchClient) with a recording http.Client, and writes only response
/// bodies plus a short summary of each request body to
/// test/fixtures/recorded/. Headers are never stored or printed, and signed
/// URLs lose their query string. Each step is sent once (no retries) so a
/// run costs about 12 API calls. Use synthetic text and audio only.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/trust.dart';
import 'package:http/http.dart' as http;

import '../test/fixtures/recorded/scenarios.dart';

/// One HTTP exchange, without headers.
class Exchange {
  Exchange(this.method, this.url, this.request, this.status, this.body, this.elapsedMs);
  final String method;
  final String url;
  final Object? request;
  final int status;
  final Object? body;
  final int elapsedMs;

  Map<String, Object?> toJson() => {
    'method': method,
    'url': url,
    'request': request,
    'status': status,
    'elapsed_ms': elapsedMs,
    'body': body,
  };
}

/// Keeps scheme, host and path; drops the query (signatures, tokens).
String redactUrl(String url) {
  final u = Uri.tryParse(url);
  if (u == null || !u.hasScheme) return url;
  return u.replace(query: u.hasQuery ? 'REDACTED' : null).toString();
}

/// Every URL-looking string in a JSON value, with its query redacted.
Object? redactUrls(Object? v) => switch (v) {
  String s when s.startsWith('http') => redactUrl(s),
  Map m => {for (final e in m.entries) e.key: redactUrls(e.value)},
  List l => [for (final x in l) redactUrls(x)],
  _ => v,
};

/// A short, key-free summary of a JSON request body.
Object? summariseRequest(Object? body) {
  if (body is! Map) return body;
  final out = <String, Object?>{};
  for (final e in body.entries) {
    out[e.key as String] = switch (e.key) {
      'messages' => [
        for (final m in e.value as List)
          {
            'role': (m as Map)['role'],
            if (m['content'] is String) 'content_chars': (m['content'] as String).length,
            if (m['tool_calls'] != null) 'tool_calls': (m['tool_calls'] as List).length,
          },
      ],
      'tools' => [for (final t in e.value as List) ((t as Map)['function'] as Map)['name']],
      'response_format' => {
        'type': (e.value as Map)['type'],
        'json_schema_name': ((e.value as Map)['json_schema'] as Map?)?['name'],
      },
      'input' => [for (final t in e.value as List) {'chars': (t as String).length}],
      _ => e.value,
    };
  }
  return out;
}

class RecordingClient extends http.BaseClient {
  RecordingClient(this._inner);
  final http.Client _inner;
  final List<Exchange> log = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    Object? req;
    if (request is http.Request) {
      final ct = request.headers['content-type'] ?? '';
      if (ct.contains('json') && request.body.isNotEmpty) {
        req = summariseRequest(jsonDecode(request.body));
      } else if (request.bodyBytes.isNotEmpty) {
        req = {'bytes': request.bodyBytes.length, 'content_type': ct};
      }
    }
    final sw = Stopwatch()..start();
    final res = await _inner.send(request);
    final bytes = await res.stream.toBytes();
    sw.stop();
    Object? body;
    if (bytes.isNotEmpty) {
      final text = utf8.decode(bytes, allowMalformed: true);
      try {
        body = redactUrls(jsonDecode(text));
      } on FormatException {
        body = text.length > 2000 ? '${text.substring(0, 2000)}...' : text;
      }
    }
    log.add(Exchange(request.method, redactUrl(request.url.toString()), req, res.statusCode, body, sw.elapsedMilliseconds));
    // Headers are not passed on: the adapters do not read response headers.
    return http.StreamedResponse(Stream.value(bytes), res.statusCode, request: request, reasonPhrase: res.reasonPhrase);
  }

  @override
  void close() => _inner.close();
}

final _recordedAt = DateTime.now().toUtc().toIso8601String();

void writeFixture(String name, Map<String, Object?> meta, List<Exchange> exchanges) {
  final json = {
    'recorded_at': _recordedAt,
    ...meta,
    if (exchanges.length == 1) ...exchanges.single.toJson() else 'steps': [for (final e in exchanges) e.toJson()],
  };
  File('$recordedDir/$name').writeAsStringSync('${const JsonEncoder.withIndent('  ').convert(json)}\n');
  // Only the shape goes to the console: no bodies, no headers.
  stdout.writeln('wrote $name: ${[for (final e in exchanges) '${e.method} ${Uri.parse(e.url).path} ${e.status} ${e.elapsedMs}ms'].join(', ')}');
}

Future<void> step(String name, Future<void> Function() run) async {
  try {
    await run();
  } catch (e) {
    // Error types only: ApiError messages never hold keys or request bodies.
    stdout.writeln('$name failed: ${e.runtimeType}${e is ApiError ? ' ${e.status}' : ''}');
  }
}

Future<void> main(List<String> args) async {
  final fwKey = Platform.environment['FIREWORKS_API_KEY'] ?? '';
  final svKey = Platform.environment['SARVAM_API_KEY'] ?? '';
  if (fwKey.isEmpty || svKey.isEmpty) {
    stderr.writeln('Set FIREWORKS_API_KEY and SARVAM_API_KEY.');
    exitCode = 64;
    return;
  }
  final only = Platform.environment['RECORD_ONLY']?.split(',').toSet();
  bool want(String s) => only == null || only.contains(s);
  Directory(recordedDir).createSync(recursive: true);

  // 1 + 2: two Ask rounds (a tool call, then a final answer).
  if (want('ask')) {
    final rec = RecordingClient(http.Client());
    final fw = FireworksClient(apiKey: fwKey, client: rec);
    await step('ask', () async {
      final first = await fw.chat(
        model: FireworksModels.deepseekFlash,
        messages: askFirstMessages(),
        tools: AskTools.definitions,
        temperature: 0.2,
      );
      if (first.toolCalls.isEmpty) return;
      await fw.chat(model: FireworksModels.deepseekFlash, messages: askSecondMessages(first.message), temperature: 0.2);
    });
    const meta = {'model': FireworksModels.deepseekFlash};
    if (rec.log.isNotEmpty) writeFixture('ask_tool_call.json', meta, [rec.log[0]]);
    if (rec.log.length > 1) writeFixture('ask_final_answer.json', meta, [rec.log[1]]);
    fw.close();
  }

  // 3: the after-call digest (one attempt, the DigestRunner parameters).
  if (want('digest')) {
    final rec = RecordingClient(http.Client());
    final fw = FireworksClient(apiKey: fwKey, client: rec);
    await step('digest', () async {
      final input = digestInput();
      await fw.chat(
        model: FireworksModels.deepseekFlash,
        messages: buildDigestMessages(input),
        jsonSchema: digestJsonSchema(input.speakerIds),
        schemaName: 'call_digest',
        temperature: 0.1,
        reasoningEffort: 'low',
        timeout: const Duration(seconds: 90),
      );
    });
    if (rec.log.isNotEmpty) writeFixture('digest.json', {'model': FireworksModels.deepseekFlash}, rec.log);
    fw.close();
  }

  // 4: embeddings for 2 texts.
  if (want('embed')) {
    final rec = RecordingClient(http.Client());
    final fw = FireworksClient(apiKey: fwKey, client: rec);
    await step('embed', () => fw.embed(embedTexts));
    if (rec.log.isNotEmpty) {
      writeFixture('embeddings.json', {'model': fw.embeddingModel, 'dimensions': fw.dimensions}, rec.log);
    }
    fw.close();
  }

  // 5: the Live-check confirmation (longer timeout than live, to record
  // the latency rather than fail on it).
  if (want('confirm')) {
    final rec = RecordingClient(http.Client());
    final fw = FireworksClient(apiKey: fwKey, client: rec);
    final confirmer = ScamConfirmer(llm: fw, timeout: const Duration(seconds: 20));
    await step('confirm', () => confirmer.confirm(userName: confirmUserName, segments: confirmSegments()));
    if (rec.log.isNotEmpty) writeFixture('confirm.json', {'model': FireworksModels.glmFlash}, rec.log);
    fw.close();
  }

  // 6: Sarvam Batch on a short synthetic clip.
  if (want('stt')) {
    final wav = args.isNotEmpty ? args.first : '';
    if (wav.isEmpty || !File(wav).existsSync()) {
      stdout.writeln('stt skipped: pass a WAV path');
    } else {
      final rec = RecordingClient(http.Client());
      final stt = SarvamBatchClient(apiKey: svKey, client: rec, readFile: (_) => File(wav).readAsBytes());
      await step('stt', () async {
        final id = await stt.createJob(languageCode: sttLanguageCode, keyterms: sttKeyterms);
        await stt.upload(id, '/synthetic/$sttFileName');
        await stt.start(id);
        await Future<void>.delayed(const Duration(seconds: 25));
        var polls = 0;
        while (true) {
          final s = await stt.status(id);
          polls++;
          if (s.state == SttJobState.completed || s.state == SttJobState.failed || polls >= 4) break;
          await Future<void>.delayed(const Duration(seconds: 15));
        }
        await stt.download(id);
      });
      if (rec.log.isNotEmpty) writeFixture('sarvam_batch.json', {'model': SarvamBatchClient.model}, rec.log);
      stt.close();
    }
  }
}
