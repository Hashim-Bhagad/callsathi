/// After-call speech-to-text: Sarvam Batch (saaras:v4, codemix, diarization
/// with 2 speakers, keyterms) behind a small port. FINAL_PLAN section 8.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../llm/off_thread.dart';
import '../ports/ports.dart';

/// One diarized entry, unchanged.
class SttTurn {
  const SttTurn({required this.speakerId, required this.startMs, required this.endMs, required this.text});
  final String? speakerId;
  final int startMs;
  final int endMs;
  final String text;

  Map<String, Object?> toJson() => {'spk': speakerId, 't0': startMs, 't1': endMs, 'text': text};
}

enum SttJobState { pending, running, completed, failed }

class SttJobStatus {
  const SttJobStatus(this.state, {this.error});
  final SttJobState state;
  final String? error;
}

/// The Batch flow, one method per remote step, so the job queue can store the
/// Sarvam job id after [createJob] and never create a second job for a Call.
abstract interface class SttBatch {
  Future<String> createJob({required String languageCode, required List<String> keyterms});

  /// Uploads the audio file at [filePath] into the job.
  Future<void> upload(String jobId, String filePath);
  Future<void> start(String jobId);
  Future<SttJobStatus> status(String jobId);

  /// Downloads the job's output file (`0.json` for one input) and returns
  /// its diarized entries as turns.
  Future<List<SttTurn>> download(String jobId);
}

/// Parses Sarvam's output JSON: `diarized_transcript.entries[]` with
/// `transcript`, `start_time_seconds`, `end_time_seconds`, `speaker_id`.
/// Each entry becomes one turn, unchanged (blank entries are skipped).
List<SttTurn> parseDiarizedTranscript(Map<String, dynamic> json) {
  final entries = ((json['diarized_transcript'] as Map?)?['entries'] as List?) ?? const [];
  final out = <SttTurn>[];
  for (final e in entries) {
    final m = (e as Map).cast<String, dynamic>();
    final text = (m['transcript'] as String?) ?? '';
    if (text.trim().isEmpty) continue;
    final spk = m['speaker_id'];
    out.add(
      SttTurn(
        speakerId: spk?.toString(),
        startMs: (((m['start_time_seconds'] as num?) ?? 0) * 1000).round(),
        endMs: (((m['end_time_seconds'] as num?) ?? 0) * 1000).round(),
        text: text,
      ),
    );
  }
  // No diarized entries but a transcript: keep the words as one turn with no
  // speaker, rather than dropping a transcribed call to call details only.
  final whole = (json['transcript'] as String?)?.trim() ?? '';
  if (out.isEmpty && whole.isNotEmpty) out.add(SttTurn(speakerId: null, startMs: 0, endMs: 0, text: whole));
  return out;
}

/// The audio type sent with an upload, from the file name. Unknown types
/// go as `application/octet-stream` and Sarvam detects the format.
String _audioContentType(String fileName) => switch (p.extension(fileName).toLowerCase()) {
  '.m4a' || '.mp4' => 'audio/mp4',
  '.aac' => 'audio/aac',
  '.mp3' => 'audio/mpeg',
  '.wav' => 'audio/wav',
  '.amr' => 'audio/amr',
  '.ogg' || '.opus' => 'audio/ogg',
  '.3gp' || '.3gpp' => 'audio/3gpp',
  '.flac' => 'audio/flac',
  '.webm' => 'audio/webm',
  _ => 'application/octet-stream',
};

/// Stream a raw PUT with backpressure and a known length for signed URLs.
class _AudioPut extends http.BaseRequest with http.Abortable {
  _AudioPut(Uri url, this.file, this.abortTrigger) : super('PUT', url);
  final File file;
  @override
  final Future<void> abortTrigger;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(file.openRead());
  }
}

/// Sarvam Batch over REST (header `api-subscription-key`).
///
/// Paths, bodies and response shapes checked against docs.sarvam.ai (Batch
/// API guide and the job initiate/upload/start/status/download reference)
/// and the `sarvamai` 0.1.50 Python SDK on 2026-12-15.
class SarvamBatchClient implements SttBatch {
  SarvamBatchClient({
    required this._apiKey,
    http.Client? client,
    this.baseUrl = 'https://api.sarvam.ai',
    this.timeout = const Duration(seconds: 60),
    this.uploadTimeout = const Duration(minutes: 10),
    this._readFile,
  }) : _client = client ?? http.Client();

  final String _apiKey;
  final http.Client _client;
  final String baseUrl;
  final Duration timeout;

  /// For the audio itself: 10 minutes of WAV is 19 MB, over two and a half
  /// minutes at 1 Mbps.
  final Duration uploadTimeout;
  final Future<Uint8List> Function(String path)? _readFile;

  /// Output file per job, from the last [status] that listed one. The
  /// pipeline downloads right after a completed status, on this client.
  final Map<String, String> _outputs = {};

  static const model = 'saaras:v4';

  Map<String, String> get _headers => {'api-subscription-key': _apiKey, 'content-type': 'application/json'};

  @override
  Future<String> createJob({required String languageCode, required List<String> keyterms}) async {
    final res = await _postJson('/speech-to-text/job/v1', {
      'job_parameters': {
        'model': model,
        'mode': 'codemix',
        'language_code': languageCode,
        'with_diarization': true,
        'num_speakers': 2,
        'keyterms': keyterms,
      },
    }, 'stt create');
    final id = res['job_id'] as String?;
    if (id == null || id.isEmpty) throw ApiError(200, 'stt create: no job_id');
    return id;
  }

  @override
  Future<void> upload(String jobId, String filePath) async {
    final name = p.basename(filePath);
    final res = await _postJson('/speech-to-text/job/v1/upload-files', {
      'job_id': jobId,
      'files': [name],
    }, 'stt upload-url');
    final url = _signedUrl(res['upload_urls'], name);
    if (url == null) throw ApiError(200, 'stt upload-url: no signed URL');
    final read = _readFile;
    // Signed URLs are usually Azure blob URLs, which need
    // `x-ms-blob-type: BlockBlob` on PUT; the SDK also sends the audio type.
    final headers = {'x-ms-blob-type': 'BlockBlob', 'content-type': _audioContentType(name)};
    // The next try sends it all again: a late upload must not share the uplink.
    final late = Completer<void>();
    final http.Response put;
    try {
      put = await _send(() async {
        final uri = Uri.parse(url);
        if (read != null) return _client.put(uri, headers: headers, body: await read(filePath));
        final file = File(filePath);
        final request = _AudioPut(uri, file, late.future)
          ..headers.addAll(headers)
          ..contentLength = await file.length();
        return http.Response.fromStream(await _client.send(request));
      }, 'stt upload', uploadTimeout);
    } on ApiTimeout {
      late.complete();
      rethrow;
    }
    if (put.statusCode < 200 || put.statusCode >= 300) {
      throw ApiError(put.statusCode, 'stt upload failed', retryable: true);
    }
  }

  @override
  Future<void> start(String jobId) async {
    await _postJson('/speech-to-text/job/v1/${Uri.encodeComponent(jobId)}/start', const {}, 'stt start');
  }

  @override
  Future<SttJobStatus> status(String jobId) async {
    final res = await _send(
      () => _client.get(
        Uri.parse('$baseUrl/speech-to-text/job/v1/${Uri.encodeComponent(jobId)}/status'),
        headers: _headers,
      ),
      'stt status',
    );
    final j = _decode(res, 'stt status');
    final s = ((j['job_state'] ?? j['status']) as String? ?? '').toLowerCase();
    // File-level results: a job can finish "Completed" with its only file
    // failed. Output names come from here, never assumed.
    final details = [
      for (final d in (j['job_details'] as List?) ?? const [])
        if (d is Map) d,
    ];
    final ok = details.where((d) => '${d['state']}'.toLowerCase() == 'success').toList();
    final out = ok.map((d) => d['outputs']).whereType<List>().expand((o) => o).whereType<Map>().firstOrNull;
    final outName = out?['file_name'] as String?;
    if (outName != null && outName.isNotEmpty) _outputs[jobId] = outName;
    final fileError = details.map((d) => d['error_message']).whereType<String>().where((e) => e.isNotEmpty).firstOrNull;
    final error = (j['error_message'] as String?)?.trim();
    return switch (s) {
      'completed' || 'partiallycompleted' when details.isNotEmpty && ok.isEmpty => SttJobStatus(
        SttJobState.failed,
        error: fileError ?? 'no file was transcribed',
      ),
      'completed' || 'partiallycompleted' => const SttJobStatus(SttJobState.completed),
      'failed' => SttJobStatus(SttJobState.failed, error: (error == null || error.isEmpty) ? fileError : error),
      // Other end states never complete: polling them for an hour helps nobody.
      'cancelled' || 'canceled' || 'expired' || 'aborted' => SttJobStatus(SttJobState.failed, error: 'job $s'),
      'running' || 'processing' => const SttJobStatus(SttJobState.running),
      _ => const SttJobStatus(SttJobState.pending),
    };
  }

  @override
  Future<List<SttTurn>> download(String jobId) async {
    final file = _outputs[jobId] ?? '0.json';
    final res = await _postJson('/speech-to-text/job/v1/download-files', {
      'job_id': jobId,
      'files': [file],
    }, 'stt download-url');
    final url = _signedUrl(res['download_urls'], file);
    if (url == null) throw ApiError(200, 'stt download-url: no signed URL');
    final get = await _send(() => _client.get(Uri.parse(url)), 'stt download');
    _check(get, 'stt download');
    // A long call's diarized transcript can be hundreds of KB.
    final turns = await decodeJsonOffThread(get.bodyBytes, _transcriptFromJson);
    // The Guard runs for days: the name is not needed once downloaded.
    _outputs.remove(jobId);
    return turns;
  }

  static String? _signedUrl(Object? urls, String name) {
    if (urls is! Map) return null;
    final entry = urls[name] ?? (urls.length == 1 ? urls.values.first : null);
    if (entry is String) return entry;
    if (entry is Map) return entry['file_url'] as String?;
    return null;
  }

  Future<Map<String, dynamic>> _postJson(String path, Map<String, Object?> body, String what) async {
    final res = await _send(
      () => _client.post(Uri.parse('$baseUrl$path'), headers: _headers, body: jsonEncode(body)),
      what,
    );
    return _decode(res, what);
  }

  Future<http.Response> _send(Future<http.Response> Function() call, String what, [Duration? limit]) async {
    try {
      return await call().timeout(limit ?? timeout);
    } on TimeoutException {
      throw ApiTimeout(what);
    } on http.ClientException catch (e) {
      throw ApiError(0, '$what: ${e.message}', retryable: true);
    }
  }

  Map<String, dynamic> _decode(http.Response res, String what) {
    _check(res, what);
    if (res.bodyBytes.isEmpty) return const {};
    return (jsonDecode(utf8.decode(res.bodyBytes)) as Map).cast<String, dynamic>();
  }

  static void _check(http.Response res, String what) {
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiError(res.statusCode, '$what failed', retryable: res.statusCode == 429 || res.statusCode >= 500);
    }
  }

  void close() => _client.close();
}

/// Top-level so [decodeJsonOffThread] can send it to a worker isolate.
List<SttTurn> _transcriptFromJson(Object? json) =>
    parseDiarizedTranscript(((json ?? const <String, dynamic>{}) as Map).cast<String, dynamic>());
