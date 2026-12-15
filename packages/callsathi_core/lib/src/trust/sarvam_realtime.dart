/// Sarvam realtime speech-to-text over WebSocket (FINAL_PLAN 2.2,
/// docs.sarvam.ai "Realtime Streaming"). Implements [RealtimeTranscriber].
///
/// - URL: `wss://api.sarvam.ai/speech-to-text-realtime/ws?model=saaras:v4&mode=codemix&language_code=..&encoding=linear16&sample_rate=16000&return_timestamps=true&keyterms=<JSON array>`
/// - Header: `Api-Subscription-Key`.
/// - Sends `{"event":"audio_input","audio":"<base64>"}` per 100 ms of audio
///   and `{"event":"end"}` at hang-up.
/// - Receives `transcript.partial` and `transcript.final` (`text`,
///   `start_s`, `end_s`).
/// - On a drop: reconnects after 1, 2 and 4 s. Audio sent while
///   disconnected is dropped, never replayed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../dto/dtos.dart';
import '../ports/ports.dart';

/// Opens a socket. Tests swap in a local server URL; the default uses
/// `IOWebSocketChannel` with the subscription-key header.
typedef SocketConnector = Future<WebSocketChannel> Function(Uri uri, Map<String, String> headers);

class SarvamRealtimeTranscriber implements RealtimeTranscriber {
  SarvamRealtimeTranscriber({
    required this._apiKey,
    required this.clock,
    this.endpoint = 'wss://api.sarvam.ai/speech-to-text-realtime/ws',
    this.model = 'saaras:v4',
    this.mode = 'codemix',
    this.backoff = const [Duration(seconds: 1), Duration(seconds: 2), Duration(seconds: 4)],
    this.connectTimeout = const Duration(seconds: 5),
    SocketConnector? connector,
    this.log = const NullLog(),
  }) : _connector = connector ?? _defaultConnector;

  static const maxKeyterms = 50;
  static const maxKeytermLength = 64;

  /// 100 ms of 16 kHz mono PCM16.
  static const frameBytes = 3200;

  /// Close codes after which reconnecting cannot help (bad key, bad params).
  static const fatalCloseCodes = {1003, 4000};
  static const _tag = 'sarvam';

  final String _apiKey;
  final Clock clock;
  final String endpoint;
  final String model;
  final String mode;
  final List<Duration> backoff;
  final Duration connectTimeout;
  final Log log;
  final SocketConnector _connector;

  final _events = StreamController<TranscriptEvent>.broadcast();
  final _connected = StreamController<bool>.broadcast();
  final BytesBuilder _pending = BytesBuilder(copy: false);

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Uri? _uri;
  bool _open = false;
  bool _stopping = false;
  bool _fatal = false;
  bool _keyRefused = false;
  int _attempt = 0;
  Timer? _retry;

  @override
  Stream<TranscriptEvent> get events => _events.stream;

  @override
  Stream<bool> get connected => _connected.stream;

  bool get isConnected => _open;

  /// Reconnecting cannot help: a fatal error or close code, or the server
  /// refused the key (HTTP 401 or 403). The owner must not open another
  /// transcriber for the rest of the call (L-N3).
  bool get fatal => _fatal;

  static Future<WebSocketChannel> _defaultConnector(Uri uri, Map<String, String> headers) async {
    final ch = IOWebSocketChannel.connect(uri, headers: headers, connectTimeout: const Duration(seconds: 5));
    await ch.ready;
    return ch;
  }

  /// The HTTP status of a refused handshake, if the error carries one.
  static int? _httpStatus(Object e) {
    Object? x = e;
    for (var i = 0; i < 3 && x != null; i++) {
      if (x is WebSocketException) return x.httpStatusCode;
      x = x is WebSocketChannelException ? x.inner : null;
    }
    return null;
  }

  /// The connection URL. Keyterms: at most 50, each at most 64 characters.
  Uri buildUri({required String languageCode, required List<String> keyterms}) {
    final terms = <String>[];
    for (final k in keyterms) {
      final t = k.trim();
      if (t.isEmpty || t.length > maxKeytermLength || terms.contains(t)) continue;
      terms.add(t);
      if (terms.length == maxKeyterms) break;
    }
    final base = Uri.parse(endpoint);
    return base.replace(
      queryParameters: {
        ...base.queryParameters,
        'model': model,
        'mode': mode,
        'language_code': languageCode,
        'encoding': 'linear16',
        'sample_rate': '16000',
        'return_timestamps': 'true',
        if (terms.isNotEmpty) 'keyterms': jsonEncode(terms),
      },
    );
  }

  @override
  Future<void> start({required String languageCode, required List<String> keyterms}) async {
    _stopping = false;
    _fatal = false;
    _keyRefused = false;
    _attempt = 0;
    _uri = buildUri(languageCode: languageCode, keyterms: keyterms);
    await _connect();
  }

  Future<void> _connect() async {
    final uri = _uri;
    if (uri == null || _stopping || _fatal) return;
    try {
      final ch = await _connector(uri, {'Api-Subscription-Key': _apiKey}).timeout(connectTimeout);
      if (_stopping) {
        await ch.sink.close();
        return;
      }
      _channel = ch;
      _open = true;
      _attempt = 0;
      _pending.clear(); // never replay audio from before the drop
      _connected.add(true);
      log.log(_tag, LogLevel.info, 'connected');
      _sub = ch.stream.listen(_onMessage, onDone: () => _onDrop(ch.closeCode), onError: (Object e) => _onDrop(null));
    } catch (e) {
      final status = _httpStatus(e);
      if (status == 401 || status == 403) {
        // A bad or revoked key: no retry will work. One line, no key (L-N3).
        _fatal = true;
        _keyRefused = true;
        log.log(_tag, LogLevel.warn, 'key refused (HTTP $status), no more retries');
      } else {
        log.log(_tag, LogLevel.warn, 'connect failed: ${e.runtimeType}');
      }
      // Say so: until now a first connect that failed left the call looking
      // online, and Looks real could show with no scam-talk check (H4).
      if (!_connected.isClosed && !_stopping) _connected.add(false);
      _scheduleRetry();
    }
  }

  void _onMessage(dynamic raw) {
    if (raw is! String) return;
    Map<String, dynamic> m;
    try {
      m = (jsonDecode(raw) as Map).cast<String, dynamic>();
    } catch (_) {
      return;
    }
    final event = m['event'] ?? m['type'];
    switch (event) {
      case 'transcript.partial' || 'transcript.final':
        final text = (m['text'] as String?) ?? '';
        _events.add(
          TranscriptEvent(
            text: text,
            startS: (m['start_s'] as num?)?.toDouble() ?? 0,
            endS: (m['end_s'] as num?)?.toDouble() ?? 0,
            isFinal: event == 'transcript.final',
            receivedAtMs: clock.nowMs(),
          ),
        );
      case 'error':
        final fatal = m['is_fatal'] == true;
        final code = m['code'];
        log.log(_tag, LogLevel.warn, 'error $code${fatal ? ' (fatal)' : ''}');
        if (fatal && (code == 'invalid_subscription_key' || code == 'invalid_request' || code == 'invalid_model')) {
          _fatal = true;
        }
    }
  }

  void _onDrop(int? closeCode) {
    if (!_open && _channel == null) return;
    _open = false;
    _channel = null;
    unawaited(_sub?.cancel());
    _sub = null;
    _pending.clear();
    if (!_connected.isClosed) _connected.add(false);
    if (_stopping) return;
    if (closeCode != null && fatalCloseCodes.contains(closeCode)) _fatal = true;
    log.log(_tag, LogLevel.warn, 'dropped (${closeCode ?? 'error'})');
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (_stopping) return;
    if (_fatal || _attempt >= backoff.length) {
      // A refused key was logged already.
      if (!_keyRefused) {
        log.log(_tag, LogLevel.warn, _fatal ? 'gave up (fatal)' : 'gave up after ${backoff.length} retries');
      }
      _giveUp();
      return;
    }
    final delay = backoff[_attempt++];
    _retry?.cancel();
    _retry = Timer(delay, () => unawaited(_connect()));
  }

  /// No more reconnects: [connected] ends, so the owner can drop this
  /// transcriber and open a fresh one later (H4).
  bool get gaveUp => _gaveUp;
  bool _gaveUp = false;

  void _giveUp() {
    if (_gaveUp) return;
    _gaveUp = true;
    if (!_connected.isClosed) unawaited(_connected.close());
  }

  @override
  void addPcm(Uint8List pcm16le) {
    final ch = _channel;
    if (!_open || ch == null) return; // dropped while disconnected
    _pending.add(pcm16le);
    if (_pending.length < frameBytes) return;
    final bytes = _pending.takeBytes();
    var off = 0;
    for (; off + frameBytes <= bytes.length; off += frameBytes) {
      _send(ch, Uint8List.sublistView(bytes, off, off + frameBytes));
    }
    if (off < bytes.length) _pending.add(Uint8List.fromList(bytes.sublist(off)));
  }

  void _send(WebSocketChannel ch, Uint8List frame) =>
      ch.sink.add(jsonEncode({'event': 'audio_input', 'audio': base64Encode(frame)}));

  @override
  Future<void> stop() async {
    _stopping = true;
    _retry?.cancel();
    _retry = null;
    final ch = _channel;
    if (ch != null) {
      if (_pending.length > 0) _send(ch, _pending.takeBytes());
      ch.sink.add(jsonEncode({'event': 'end'}));
      await ch.sink.close(WebSocketStatus.normalClosure);
    }
    _open = false;
    _channel = null;
    await _sub?.cancel();
    _sub = null;
    if (!_connected.isClosed) _connected.add(false);
  }

  Future<void> dispose() async {
    await stop();
    await _events.close();
    if (!_connected.isClosed) await _connected.close();
  }
}
