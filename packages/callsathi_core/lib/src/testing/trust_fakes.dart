/// Deterministic fakes for the Trust check: VoiceGuard with scripted logits
/// and measured latency, an SMS gateway and a realtime transcriber.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../dto/dtos.dart';
import '../ports/ports.dart';

/// A [VoiceGuardEngine] that returns scripted logits. When given a
/// [FakeClock], each inference advances it by [latency], so the runner
/// measures that latency. Set [gate] to hold inferences until completed.
class FakeVoiceGuardEngine implements VoiceGuardEngine {
  FakeVoiceGuardEngine({
    this.modelId = 'xlsr-aasist-indic-v0.1-int8',
    this.isWeakFallback = false,
    this.clock,
    this.latency = Duration.zero,
    Iterable<double> logits = const [],
    this.defaultLogit = -3.0,
    this.loadError,
    this.executionProvider = 'CPU',
    this.modelSha256,
  }) : _logits = Queue.of(logits);

  @override
  final String modelId;
  @override
  final bool isWeakFallback;
  @override
  final String executionProvider;
  @override
  final String? modelSha256;

  final FakeClock? clock;
  Duration latency;
  double defaultLogit;
  Object? loadError;
  Object? inferError;
  final Queue<double> _logits;

  /// When set, [infer] waits for it.
  Completer<void>? gate;

  bool _loaded = false;
  int loads = 0;
  int unloads = 0;
  final List<Float32List> windows = [];

  void enqueue(Iterable<double> logits) => _logits.addAll(logits);

  @override
  bool get isLoaded => _loaded;

  @override
  Future<void> load() async {
    loads++;
    final e = loadError;
    if (e != null) throw e;
    _loaded = true;
  }

  @override
  Future<double> infer(Float32List window) async {
    if (!_loaded) throw StateError('not loaded');
    if (window.length != 64600) throw ArgumentError('window must be 64,600 samples, got ${window.length}');
    windows.add(window);
    final g = gate;
    if (g != null) await g.future;
    clock?.advance(latency);
    final e = inferError;
    if (e != null) throw e;
    return _logits.isEmpty ? defaultLogit : _logits.removeFirst();
  }

  @override
  Future<void> unload() async {
    unloads++;
    _loaded = false;
  }
}

class SentSms {
  const SentSms(this.to, this.body);
  final String to;
  final String body;
}

/// An [SmsGateway] that records and returns [result].
class FakeSmsGateway implements SmsGateway {
  FakeSmsGateway({this.result = SmsSendResult.sent});
  SmsSendResult result;
  final List<SentSms> sent = [];

  @override
  Future<SmsSendResult> send(String toE164, String body) async {
    sent.add(SentSms(toE164, body));
    return result;
  }
}

/// A [RealtimeTranscriber] you script: [emitFinal], [emitPartial], [setConnected].
class FakeRealtimeTranscriber implements RealtimeTranscriber {
  FakeRealtimeTranscriber({Clock? clock}) : _clock = clock ?? FakeClock();

  final Clock _clock;
  final _events = StreamController<TranscriptEvent>.broadcast(sync: true);
  final _connected = StreamController<bool>.broadcast(sync: true);
  final BytesBuilder _audio = BytesBuilder();

  String? languageCode;
  List<String> keyterms = const [];
  bool started = false;
  bool stopped = false;

  int get audioBytes => _audio.length;

  @override
  Stream<TranscriptEvent> get events => _events.stream;

  @override
  Stream<bool> get connected => _connected.stream;

  @override
  Future<void> start({required String languageCode, required List<String> keyterms}) async {
    this.languageCode = languageCode;
    this.keyterms = List.of(keyterms);
    started = true;
    _connected.add(true);
  }

  @override
  void addPcm(Uint8List pcm16le) {
    if (started && !stopped) _audio.add(pcm16le);
  }

  @override
  Future<void> stop() async {
    stopped = true;
    _connected.add(false);
  }

  void setConnected(bool v) => _connected.add(v);

  TranscriptEvent emitFinal(String text, {required double startS, double? endS}) =>
      _emit(text, startS, endS ?? startS + 2, true);

  TranscriptEvent emitPartial(String text, {required double startS, double? endS}) =>
      _emit(text, startS, endS ?? startS + 1, false);

  TranscriptEvent _emit(String text, double s, double e, bool isFinal) {
    final ev = TranscriptEvent(text: text, startS: s, endS: e, isFinal: isFinal, receivedAtMs: _clock.nowMs());
    _events.add(ev);
    return ev;
  }
}
