/// VoiceGuard window cadence and the runner that owns the ring and the
/// engine during a call (FINAL_PLAN 2.2 "Cadence", SPEC "VoiceGuard runtime").
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import '../dto/enums.dart';
import '../ports/ports.dart';
import 'audio.dart';
import 'policy.dart';
import 'voice_state.dart';

/// The stride between windows.
///
/// - 2 s for the first 30 s of the call;
/// - 10 s once the voice has settled as human (the last 5 valid windows all
///   below T_lo and the state `human`);
/// - back to 2 s on a window at or above T_lo, or while a liveness
///   challenge runs;
/// - if inference takes over 1.6 s, at least 1.25 x the measured time.
abstract final class WindowCadence {
  static const fastMs = 2000;
  static const settledMs = 10000;
  static const warmupMs = 30000;
  static const settleWindows = 5;
  static const slowInferenceMs = 1600;

  static int strideMs({
    required int sinceCallStartMs,
    required List<VoiceWindow> recent,
    required VoiceState state,
    required bool livenessActive,
    int? lastLatencyMs,
  }) {
    var stride = fastMs;
    final settled =
        state == VoiceState.human &&
        recent.length >= settleWindows &&
        recent.sublist(recent.length - settleWindows).every((w) => !w.atOrAboveLo);
    if (sinceCallStartMs >= warmupMs && settled && !livenessActive) stride = settledMs;
    if (lastLatencyMs != null && lastLatencyMs > slowInferenceMs) {
      stride = math.max(stride, (lastLatencyMs * 1.25).ceil());
    }
    return stride;
  }
}

/// One window's VoiceGuard output: the joined logit, and the pair's halves
/// when its pack gives them.
typedef VoiceLogits = ({double logit, double? spectra, double? w2v});

/// A [VoiceGuardEngine] that can also give the pair's two halves. The port
/// itself returns one logit (and is frozen), so this is a separate seam:
/// engines and wrappers that know about halves implement it, and the runner
/// falls back to [VoiceGuardEngine.infer] for the rest.
///
/// A pair pack gives its halves as ONNX outputs named [spectraOutput] and
/// [w2vOutput]; its joined logit is [joinedOutput] if present, else the
/// first output, else the plain average of the halves.
abstract interface class PairVoiceGuardEngine implements VoiceGuardEngine {
  static const spectraOutput = 'spectra_logit';
  static const w2vOutput = 'w2v_logit';
  static const joinedOutput = 'logit';

  /// The same window rules as [infer]; [VoiceLogits.logit] equals what
  /// [infer] returns.
  Future<VoiceLogits> inferPair(Float32List window);

  /// [engine]'s output for [window], with halves when it gives them.
  static Future<VoiceLogits> run(VoiceGuardEngine engine, Float32List window) async => engine is PairVoiceGuardEngine
      ? engine.inferPair(window)
      : (logit: await engine.infer(window), spectra: null, w2v: null);
}

/// A window the gates rejected (Debug screen counts these).
class WindowRejection {
  const WindowRejection(this.atMs, this.gate);
  final int atMs;
  final GateResult gate;
}

/// Owns the 8 s ring and the [VoiceGuardEngine] for one call at a time:
/// load at ring, one inference in flight, newest valid window wins, unload
/// 30 s after the call. Scores come out on [scores]; feed them to a
/// `TrustSession` (it does so itself when given this runner).
class VoiceGuardRunner {
  VoiceGuardRunner({
    required this.engine,
    required this.clock,
    this.log = const NullLog(),
    this.fullWindowsOnly = false,
    TrustPolicy policy = TrustPolicy.seed,
  }) : _tracker = VoiceStateTracker(policy: policy);

  static const unloadAfterMs = 30000;
  static const _tag = 'voiceguard';

  final VoiceGuardEngine engine;
  final Clock clock;
  final Log log;
  final bool fullWindowsOnly;
  int _epoch = 0;
  // Live mode retains a single quality-approved, owned replacement window.
  ({Int16List samples, int at, VoiceSource source})? _pending;
  final PcmRing _ring = PcmRing();
  final VoiceStateTracker _tracker;
  late final _scores = StreamController<VoiceScore>.broadcast(sync: fullWindowsOnly);
  final _rejections = StreamController<WindowRejection>.broadcast();

  bool _inCall = false;
  bool _speakerOn = false;
  bool _checkRingback = false;
  bool _liveness = false;
  bool _inFlight = false;
  bool _available = true;
  int _callStartMs = 0;
  int? _lastWindowAtMs;
  int? _lastLatencyMs;
  int? _endedAtMs;
  Future<void>? _loading;

  /// The source of the latest PCM, and how many samples have come from it
  /// since it last changed.
  VoiceSource _source = VoiceSource.other;
  int _sourceSamples = 0;

  Stream<VoiceScore> get scores => _scores.stream;
  Stream<WindowRejection> get rejections => _rejections.stream;

  /// false once the engine failed to load or infer ("VoiceGuard could not run").
  bool get available => _available;
  bool get inFlight => _inFlight;
  int? get lastLatencyMs => _lastLatencyMs;

  set policy(TrustPolicy p) => _tracker.policy = p;

  /// The stride the next window waits for.
  int get strideMs => WindowCadence.strideMs(
    sinceCallStartMs: clock.nowMs() - _callStartMs,
    recent: _tracker.counted,
    state: VoiceStateTracker.stateOf(_tracker.counted),
    livenessActive: _liveness,
    lastLatencyMs: _lastLatencyMs,
  );

  /// At ringing: loads the model. Returns false when it cannot run.
  Future<bool> onRinging() async {
    _endedAtMs = null;
    if (engine.isLoaded) return _available = true;
    try {
      await (_loading ??= engine.load());
      _available = true;
    } catch (e) {
      _available = false;
      log.log(_tag, LogLevel.warn, 'load failed: ${e.runtimeType}');
    } finally {
      _loading = null;
    }
    return _available;
  }

  /// At off-hook. [outgoing] turns on the ringback gate.
  void startCall({required bool outgoing}) {
    resetAudio();
    _inCall = true;
    _checkRingback = outgoing;
    _callStartMs = clock.nowMs();
    _lastWindowAtMs = null;
    _lastLatencyMs = null;
    _endedAtMs = null;
  }

  void setSpeakerOn(bool on) {
    if (on == _speakerOn) return;
    _speakerOn = on;
    resetAudio();
  }

  /// A route change or a gap breaks continuity even if the mic stays open.
  void resetAudio() {
    _epoch++;
    _ring.reset();
    _tracker.rebase();
    _wipePending();
    _lastWindowAtMs = null;
  }

  void _wipePending() {
    final samples = _pending?.samples;
    samples?.fillRange(0, samples.length, 0);
    _pending = null;
  }

  void setLivenessActive(bool active) => _liveness = active;

  /// PCM16 LE mono 16 kHz from capture. [source] says where it came from,
  /// and each window carries it to pick its thresholds. A change of source
  /// does not reset the ring by itself; a window that still holds the old
  /// source's sound is scored as [VoiceSource.other].
  void addPcm(Uint8List pcm16le, {VoiceSource source = VoiceSource.other}) {
    if (!_inCall || !_speakerOn) return;
    if (source != _source) {
      _source = source;
      _sourceSamples = 0;
    }
    _sourceSamples += pcm16le.length ~/ 2;
    _ring.addBytes(pcm16le);
    _maybeInfer();
  }

  /// The source of a window of [samples] taken now.
  VoiceSource _windowSource(int samples) => _sourceSamples >= samples ? _source : VoiceSource.other;

  void _maybeInfer() {
    if ((_inFlight && !fullWindowsOnly) || !_available || !engine.isLoaded) return;
    final now = clock.nowMs();
    final last = _lastWindowAtMs;
    if (last != null && now - last < strideMs) return;
    if (_ring.length < (fullWindowsOnly ? VoiceAudio.windowSamples : VoiceAudio.minWindowSamples)) return;
    final raw = _ring.latest(VoiceAudio.windowSamples);
    final gate = WindowGates.check(raw, checkRingback: _checkRingback);
    if (!gate.passed) {
      // Not counted as a window; try again on the next audio.
      _rejections.add(WindowRejection(now, gate));
      _lastWindowAtMs = now - strideMs + 500; // re-check in 0.5 s, not every frame
      return;
    }
    _lastWindowAtMs = now;
    final source = _windowSource(raw.length);
    if (_inFlight) {
      _wipePending();
      _pending = (samples: raw, at: now, source: source);
      return;
    }
    _inFlight = true;
    unawaited(_infer(VoicePreprocess.window(raw), now, source));
  }

  Future<void> _infer(Float32List window, int startedAtMs, VoiceSource source) async {
    final epoch = _epoch;
    final launched = clock.nowMs();
    try {
      final out = await PairVoiceGuardEngine.run(engine, window);
      if (!_inCall || epoch != _epoch) return;
      final end = clock.nowMs();
      _lastLatencyMs = end - launched;
      final score = VoiceScore(
        logit: out.logit,
        modelId: engine.modelId,
        atMs: startedAtMs,
        weakFallback: engine.isWeakFallback,
        latencyMs: _lastLatencyMs,
        source: source,
        spectraLogit: out.spectra,
        w2vLogit: out.w2v,
      );
      _tracker.add(score);
      if (_inCall) _scores.add(score);
    } catch (e) {
      if (!_inCall || epoch != _epoch) return;
      log.log(_tag, LogLevel.warn, 'infer failed: ${e.runtimeType}');
      _available = false;
    } finally {
      _inFlight = false;
      final next = _pending;
      if (next != null && _inCall && _speakerOn && _available) {
        final input = VoicePreprocess.window(next.samples);
        _wipePending();
        _inFlight = true;
        unawaited(_infer(input, next.at, next.source));
      } else {
        _wipePending();
      }
    }
  }

  /// At hang-up: erases the ring; the model unloads 30 s later in [tick].
  void endCall() {
    _inCall = false;
    resetAudio();
    _endedAtMs = clock.nowMs();
  }

  /// Call often (the brain's 5 Hz loop). Unloads 30 s after the call.
  Future<void> tick() async {
    final ended = _endedAtMs;
    if (ended != null && !_inCall && clock.nowMs() - ended >= unloadAfterMs && engine.isLoaded && !_inFlight) {
      _endedAtMs = null;
      await engine.unload();
    }
  }

  Future<void> dispose({bool unload = true}) async {
    _inCall = false;
    resetAudio();
    if (unload && engine.isLoaded) await engine.unload();
    await _scores.close();
    await _rejections.close();
  }
}
