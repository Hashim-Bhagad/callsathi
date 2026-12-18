/// Per-call voice state from VoiceGuard windows, k of n (FINAL_PLAN 6.1).
library;

import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../dto/enums.dart';
import 'policy.dart';

/// One VoiceGuard result as the runner (or a replay) reports it.
@immutable
class VoiceScore {
  const VoiceScore({
    required this.logit,
    required this.modelId,
    required this.atMs,
    this.weakFallback = false,
    this.latencyMs,
    this.source = VoiceSource.other,
    this.spectraLogit,
    this.w2vLogit,
  });

  /// The engine's joined logit (for the pair, its graph's own average).
  final double logit;
  final String modelId;

  /// Where the window's sound came from; picks the thresholds.
  final VoiceSource source;

  /// The pair's halves, when its pack gives them; then [logitFor] weighs
  /// them instead of reading [logit].
  final double? spectraLogit;
  final double? w2vLogit;

  /// The logit that [t] judges.
  double logitFor(ModelThresholds t) => t.logit(joined: logit, spectra: spectraLogit, w2v: w2vLogit);

  /// When the window ended (clock time).
  final int atMs;

  /// Scored by AASIST-L: its `ai` never counts toward Likely scam.
  final bool weakFallback;
  final int? latencyMs;

  Map<String, Object?> toJson() => {
    'logit': logit,
    'model': modelId,
    't': atMs,
    if (weakFallback) 'weak': true,
    if (latencyMs != null) 'latency_ms': latencyMs,
    'source': source.wire,
    if (spectraLogit != null) 'spectra': spectraLogit,
    if (w2vLogit != null) 'w2v': w2vLogit,
  };
}

/// One scored window kept for the Debug histograms.
@immutable
class VoiceWindow {
  const VoiceWindow({required this.score, required this.p, required this.tLo, required this.tHi});
  final VoiceScore score;
  final double p;
  final double tLo;
  final double tHi;

  bool get atOrAboveHi => p >= tHi;
  bool get atOrAboveLo => p >= tLo;

  Map<String, Object?> toJson() => {...score.toJson(), 'p': p};
}

/// The k-of-n voice state:
///
/// | State | Rule |
/// |---|---|
/// | unknown | fewer than 3 valid windows, or the speaker is off |
/// | ai | 2 of the last 3 valid windows at or above T_hi |
/// | unsure | the median of the last 5 valid windows at or above T_lo |
/// | human | anything else |
///
/// Thresholds are applied per window with that window's model and source, so
/// a call that switches from AASIST-L to XLS-R, or from call audio to the
/// mic, stays consistent. The [meter] (EMA,
/// alpha 0.4) is display only; no decision reads it.
class VoiceStateTracker {
  VoiceStateTracker({this.policy = TrustPolicy.seed});

  static const minWindows = 3;
  static const meterAlpha = 0.4;
  static const meterLength = 12;

  TrustPolicy policy;
  final List<VoiceWindow> _windows = [];
  final List<double> _meter = [];
  bool speakerOn = true;
  int _baseline = 0;
  double? _ema;

  /// Every window this call, oldest first (Debug histograms).
  List<VoiceWindow> get history => List.unmodifiable(_windows);

  /// Windows that count for the state (since the last [rebase]).
  List<VoiceWindow> get counted => _windows.sublist(_baseline);

  int get validCount => _windows.length - _baseline;

  double get maxP => _windows.isEmpty ? 0 : _windows.map((w) => w.p).reduce(math.max);

  VoiceWindow? get last => _windows.isEmpty ? null : _windows.last;

  /// The last [meterLength] EMA values in [0, 1].
  List<double> get meter => List.unmodifiable(_meter);

  VoiceWindow add(VoiceScore s) {
    final t = policy.forWindow(s.modelId, s.source);
    final w = VoiceWindow(score: s, p: t.probability(s.logitFor(t)), tLo: t.tLo, tHi: t.tHi);
    _windows.add(w);
    _ema = _ema == null ? w.p : meterAlpha * w.p + (1 - meterAlpha) * _ema!;
    _meter.add(_ema!);
    if (_meter.length > meterLength) _meter.removeAt(0);
    return w;
  }

  /// Only windows from now on count for the state (after a passed liveness
  /// challenge, from the moment the challenge started).
  void rebase([int? fromIndex]) => _baseline = (fromIndex ?? _windows.length).clamp(0, _windows.length);

  /// Index of the next window to arrive.
  int get nextIndex => _windows.length;

  VoiceState get state => stateOf(counted, speakerOn: speakerOn);

  /// Whether the current `ai` state rests on XLS-R (not AASIST-L) windows.
  bool get aiIsStrong => aiStrong(counted);

  static VoiceState stateOf(List<VoiceWindow> ws, {bool speakerOn = true}) {
    if (!speakerOn || ws.length < minWindows) return VoiceState.unknown;
    final last3 = ws.sublist(ws.length - 3);
    if (last3.where((w) => w.atOrAboveHi).length >= 2) return VoiceState.ai;
    final last5 = ws.sublist(math.max(0, ws.length - 5));
    if (_median([for (final w in last5) w.p - w.tLo]) >= 0) return VoiceState.unsure;
    return VoiceState.human;
  }

  static bool aiStrong(List<VoiceWindow> ws) {
    if (ws.length < minWindows) return false;
    final last3 = ws.sublist(ws.length - 3);
    return last3.where((w) => w.atOrAboveHi && !w.score.weakFallback).length >= 2;
  }

  static double _median(List<double> xs) {
    final s = [...xs]..sort();
    final m = s.length ~/ 2;
    return s.length.isOdd ? s[m] : (s[m - 1] + s[m]) / 2;
  }
}
