/// After-call speech-to-text for when Sarvam is down or out of credit: the
/// key proxy passes the recording to Microsoft, then to ElevenLabs (ADR-0003).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../llm/off_thread.dart';
import '../ports/ports.dart';
import 'stt.dart';

/// One request per recording. There is no job to store or poll, so a retry
/// starts over.
abstract interface class SttBackup {
  /// The recording at [filePath] as turns. Throws when no backup could do it.
  Future<List<SttTurn>> transcribe(String filePath, {required List<String> keyterms});
}

/// Streams a file as base64, which the backup's JSON request needs.
class _Base64Post extends http.BaseRequest {
  _Base64Post(Uri url, this.file) : super('POST', url);
  final File file;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(file.openRead().transform(base64.encoder).transform(ascii.encoder));
  }
}

/// The proxy's `/speech-to-text/backup/1` and `/2`. The proxy picks the models
/// and asks for hosts that don't keep the audio.
class SttBackupClient implements SttBackup {
  SttBackupClient({
    required this._apiKey,
    required this.baseUrl,
    http.Client? client,
    this.timeout = const Duration(minutes: 10),
  }) : _client = client ?? http.Client();

  final String _apiKey;
  final String baseUrl;
  final http.Client _client;

  /// For each model, upload included: 13 minutes of WAV is 32 MB as base64,
  /// over four minutes at 1 Mbps.
  final Duration timeout;

  static const _choices = 2;

  /// What the models take in one request.
  static const maxBytes = 24 * 1024 * 1024;

  static const _formats = {
    '.wav': 'wav', '.m4a': 'm4a', '.mp4': 'm4a', '.mp3': 'mp3', '.aac': 'aac', //
    '.ogg': 'ogg', '.opus': 'ogg', '.flac': 'flac', '.webm': 'webm',
  };

  @override
  Future<List<SttTurn>> transcribe(String filePath, {required List<String> keyterms}) async {
    final format = _formats[p.extension(filePath).toLowerCase()];
    if (format == null) throw ApiError(415, 'stt backup: audio format');
    final file = File(filePath);
    final size = await file.length();
    if (size > maxBytes) throw ApiError(413, 'stt backup: recording too long');
    // In a header, not the address: these are names.
    final options = Uri.encodeComponent(jsonEncode({'format': format, 'keyterms': keyterms}));
    Object? error;
    for (var choice = 1; choice <= _choices; choice++) {
      try {
        final request = _Base64Post(Uri.parse('$baseUrl/speech-to-text/backup/$choice'), file)
          ..headers.addAll({'api-subscription-key': _apiKey, 'content-type': 'text/plain', 'x-stt-options': options})
          ..contentLength = (size + 2) ~/ 3 * 4;
        final res = await _client.send(request).then(http.Response.fromStream).timeout(timeout);
        if (res.statusCode != 200) throw ApiError(res.statusCode, 'stt backup $choice failed');
        return await decodeJsonOffThread(res.bodyBytes, _verboseFromJson);
      } on TimeoutException {
        error = ApiTimeout('stt backup $choice');
      } on http.ClientException catch (e) {
        error = ApiError(0, 'stt backup $choice: ${e.message}', retryable: true);
      } on ApiError catch (e) {
        error = e;
      }
    }
    throw error!;
  }

  void close() => _client.close();
}

/// Top-level so [decodeJsonOffThread] can send it to a worker isolate.
List<SttTurn> _verboseFromJson(Object? json) =>
    parseVerboseTranscript(((json ?? const <String, dynamic>{}) as Map).cast<String, dynamic>());

/// A silence this long inside one speaker's words starts a new turn.
const _turnGapMs = 1000;

/// Parses `verbose_json`. Microsoft labels each segment with its speaker.
/// ElevenLabs labels only the words, with the whole call as one segment.
List<SttTurn> parseVerboseTranscript(Map<String, dynamic> json) {
  List<Map<String, dynamic>> list(String key) => [
    for (final e in (json[key] as List?) ?? const [])
      if (e is Map) e.cast<String, dynamic>(),
  ];
  int ms(Object? seconds) => (((seconds as num?) ?? 0) * 1000).round();

  final segments = list('segments');
  final words = list('words');
  final out = <SttTurn>[];
  if (words.isEmpty || segments.any((s) => s['speaker'] != null)) {
    for (final s in segments) {
      final text = ((s['text'] as String?) ?? '').trim();
      if (text.isEmpty) continue;
      out.add(
        SttTurn(speakerId: s['speaker']?.toString(), startMs: ms(s['start']), endMs: ms(s['end']), text: text),
      );
    }
  } else {
    for (final w in words) {
      final text = ((w['word'] as String?) ?? '').trim();
      if (text.isEmpty) continue;
      final speaker = w['speaker']?.toString();
      final start = ms(w['start']), end = ms(w['end']);
      final last = out.lastOrNull;
      if (last != null && last.speakerId == speaker && start - last.endMs < _turnGapMs) {
        out.last = SttTurn(speakerId: speaker, startMs: last.startMs, endMs: end, text: '${last.text} $text');
      } else {
        out.add(SttTurn(speakerId: speaker, startMs: start, endMs: end, text: text));
      }
    }
  }
  final whole = ((json['text'] as String?) ?? '').trim();
  if (out.isEmpty && whole.isNotEmpty) out.add(SttTurn(speakerId: null, startMs: 0, endMs: 0, text: whole));
  return out;
}
