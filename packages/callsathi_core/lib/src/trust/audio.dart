/// VoiceGuard audio windows: the 8 s PCM ring, the quality gates and the
/// pre-processing that matches training (FINAL_PLAN 2.2 and 6.1).
library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Audio constants shared by the ring, the gates and the model.
abstract final class VoiceAudio {
  static const sampleRate = 16000;

  /// One model window: 64,600 contiguous samples (4.04 s).
  static const windowSamples = 64600;

  /// The RAM ring holds 8 s.
  static const ringSamples = 8 * sampleRate;

  /// 20 ms gate frames.
  static const frameSamples = 320;

  /// A frame is voiced when its RMS (float scale) is above this.
  static const voicedRms = 0.015;

  /// At least 1.5 s of voiced frames per window.
  static const minVoicedMs = 1500;

  /// Under 2% clipped samples.
  static const maxClippedFraction = 0.02;

  /// A sample at or beyond this magnitude counts as clipped.
  static const clipLevel = 32700;

  /// Indian ringback tone.
  static const ringbackHz = 400.0;

  /// Pre-processing (as `preprocess.normalize`).
  static const targetRms = 0.1;
  static const maxGain = 5.0;

  /// The shortest audio a window can be cut from (it is then repeat-padded).
  static const minWindowSamples = 2 * sampleRate;
}

/// An 8 s ring of PCM16 samples. Everything in it is contiguous: call
/// [reset] on any gap (speaker toggled, capture restarted) so a window never
/// stitches non-adjacent audio.
class PcmRing {
  PcmRing({this.capacity = VoiceAudio.ringSamples}) : _buf = Int16List(capacity);

  final int capacity;
  final Int16List _buf;
  int _write = 0;
  int _length = 0;
  int _total = 0;
  int? _oddByte;

  /// Samples available (at most [capacity]).
  int get length => _length;

  /// Samples written since the last [reset].
  int get totalWritten => _total;

  /// Appends PCM16 little-endian mono bytes. An odd trailing byte is kept
  /// for the next call.
  void addBytes(Uint8List pcm16le) {
    final len = pcm16le.length;
    if (len == 0) return;
    var i = 0;
    if (_oddByte != null) {
      _push(_s16(_oddByte!, pcm16le[0]));
      _oddByte = null;
      i = 1;
    }
    final remaining = len - i;
    final sampleCount = remaining >> 1;
    if (sampleCount > 0) {
      if (Endian.host == Endian.little && ((pcm16le.offsetInBytes + i) & 1) == 0) {
        final view = pcm16le.buffer.asInt16List(pcm16le.offsetInBytes + i, sampleCount);
        addSamples(view);
      } else {
        final end = i + (sampleCount << 1);
        for (var j = i; j < end; j += 2) {
          _push(_s16(pcm16le[j], pcm16le[j + 1]));
        }
      }
      i += sampleCount << 1;
    }
    if (i < len) _oddByte = pcm16le[i];
  }

  void addSamples(Int16List samples) {
    final count = samples.length;
    if (count == 0) return;
    _total += count;
    if (count >= capacity) {
      _buf.setRange(0, capacity, samples, count - capacity);
      _write = 0;
      _length = capacity;
      return;
    }
    final first = math.min(count, capacity - _write);
    _buf.setRange(_write, _write + first, samples, 0);
    final rest = count - first;
    if (rest > 0) {
      _buf.setRange(0, rest, samples, first);
    }
    _write = (_write + count) % capacity;
    _length = math.min(capacity, _length + count);
  }

  static int _s16(int lo, int hi) {
    final v = lo | (hi << 8);
    return v >= 0x8000 ? v - 0x10000 : v;
  }

  void _push(int s) {
    _buf[_write] = s;
    final next = _write + 1;
    _write = next == capacity ? 0 : next;
    if (_length < capacity) _length++;
    _total++;
  }

  /// The newest [n] samples in order, or fewer if the ring holds fewer.
  Int16List latest(int n) {
    final count = math.min(n, _length);
    final out = Int16List(count);
    if (count == 0) return out;
    var start = _write - count;
    if (start < 0) start += capacity;
    final first = math.min(count, capacity - start);
    out.setRange(0, first, _buf, start);
    if (first < count) {
      out.setRange(first, count, _buf, 0);
    }
    return out;
  }

  /// Erases the ring (also at hang-up).
  void reset() {
    _buf.fillRange(0, capacity, 0);
    _write = 0;
    _length = 0;
    _total = 0;
    _oddByte = null;
  }
}

/// Why a window was rejected.
enum GateFailure { tooShort, notEnoughVoice, clipped, ringback }

/// The quality-gate result for one window.
class GateResult {
  const GateResult({
    required this.voicedMs,
    required this.clippedFraction,
    required this.ringbackFraction,
    this.failure,
  });

  final int voicedMs;
  final double clippedFraction;

  /// Share of frames dominated by a 400 Hz tone (0 when not checked).
  final double ringbackFraction;
  final GateFailure? failure;

  bool get passed => failure == null;

  @override
  String toString() =>
      'GateResult(${failure?.name ?? 'ok'}, voiced ${voicedMs}ms, '
      'clipped ${(clippedFraction * 100).toStringAsFixed(1)}%)';
}

/// The quality gates (FINAL_PLAN 2.2): at least 1.5 s voiced, under 2%
/// clipped, and, on outgoing calls, no ringback tone.
abstract final class WindowGates {
  /// A frame counts as ringback when this share of its energy sits at 400 Hz.
  static const toneEnergyShare = 0.6;

  /// A window is ringback when this share of its voiced frames is tone.
  static const ringbackFrameShare = 0.25;

  static const double _inv32768 = 1.0 / 32768.0;
  static const double _inv32768Sq = _inv32768 * _inv32768;
  // Minimum integer sum-of-squares over 320 samples to exceed voicedRms = 0.015:
  // sumSq / (320 * 32768^2) > 0.015^2  <=>  sumSq > 0.015^2 * 320 * 32768^2.
  static const double _voicedSumSqThreshold =
      VoiceAudio.voicedRms * VoiceAudio.voicedRms * VoiceAudio.frameSamples * 32768.0 * 32768.0;
  // Precomputed Goertzel coefficient for 400 Hz at 16 kHz, 320-sample frame (k = 8).
  static final double _ringbackCoeff = 2.0 * math.cos(2.0 * math.pi * 8 / VoiceAudio.frameSamples);

  static GateResult check(Int16List samples, {bool checkRingback = false}) {
    final total = samples.length;
    if (total < VoiceAudio.minWindowSamples) {
      return GateResult(voicedMs: 0, clippedFraction: 0, ringbackFraction: 0, failure: GateFailure.tooShort);
    }

    const n = VoiceAudio.frameSamples;
    final frames = total ~/ n;
    var clipped = 0;
    var voiced = 0;
    var tone = 0;
    final coeff = _ringbackCoeff;

    for (var f = 0; f < frames; f++) {
      final off = f * n;
      final end = off + n;
      var sumSq = 0;
      for (var i = off; i < end; i++) {
        final s = samples[i];
        if (s >= VoiceAudio.clipLevel || s <= -VoiceAudio.clipLevel) clipped++;
        sumSq += s * s;
      }
      if (sumSq <= _voicedSumSqThreshold) continue;
      voiced++;
      if (checkRingback) {
        var s1 = 0.0, s2 = 0.0;
        for (var i = off; i < end; i++) {
          final s0 = samples[i] + coeff * s1 - s2;
          s2 = s1;
          s1 = s0;
        }
        final power = s1 * s1 + s2 * s2 - coeff * s1 * s2;
        final share = (2.0 * power / (n * sumSq)).clamp(0.0, 1.0);
        if (share >= toneEnergyShare) tone++;
      }
    }
    // Check any trailing samples beyond full 20 ms frames for clipping.
    for (var i = frames * n; i < total; i++) {
      final s = samples[i];
      if (s >= VoiceAudio.clipLevel || s <= -VoiceAudio.clipLevel) clipped++;
    }

    final clippedFraction = clipped / total;
    final voicedMs = voiced * 20;
    final ringbackFraction = voiced == 0 ? 0.0 : tone / voiced;

    GateFailure? failure;
    if (clippedFraction >= VoiceAudio.maxClippedFraction) {
      failure = GateFailure.clipped;
    } else if (checkRingback && ringbackFraction >= ringbackFrameShare) {
      failure = GateFailure.ringback;
    } else if (voicedMs < VoiceAudio.minVoicedMs) {
      failure = GateFailure.notEnoughVoice;
    }
    return GateResult(
      voicedMs: voicedMs,
      clippedFraction: clippedFraction,
      ringbackFraction: ringbackFraction,
      failure: failure,
    );
  }

  /// Share of a frame's energy at [hz] (about 1.0 for a pure tone), by the
  /// Goertzel algorithm. [energy] is the frame's sum of squares (float scale).
  static double goertzelShare(Int16List s, int offset, int n, double hz, double energy) {
    if (energy <= 0) return 0;
    final k = (n * hz / VoiceAudio.sampleRate).round();
    final w = 2 * math.pi * k / n;
    final coeff = 2 * math.cos(w);
    var s1 = 0.0, s2 = 0.0;
    final end = offset + n;
    for (var i = offset; i < end; i++) {
      final s0 = s[i] + coeff * s1 - s2;
      s2 = s1;
      s1 = s0;
    }
    final power = (s1 * s1 + s2 * s2 - coeff * s1 * s2) * _inv32768Sq;
    return (2 * power / (n * energy)).clamp(0.0, 1.0);
  }
}

/// Pre-processing exactly as in training: int16 to float32 (/32768),
/// RMS-normalise to 0.1 with the gain capped at 5x, repeat-pad to 64,600.
abstract final class VoicePreprocess {
  static const double _inv32768 = 1.0 / 32768.0;
  static const double _inv32768Sq = _inv32768 * _inv32768;

  static Float32List toFloat(Int16List pcm) {
    final n = pcm.length;
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = pcm[i] * _inv32768;
    }
    return out;
  }

  /// As `preprocess.normalize`: gain = min(5, 0.1 / rms); silence unchanged.
  static Float32List normalise(Float32List x) {
    final n = x.length;
    if (n == 0) return x;
    var sum = 0.0;
    for (var i = 0; i < n; i++) {
      final v = x[i];
      sum += v * v;
    }
    final rms = math.sqrt(sum / n + 1e-12);
    if (rms < 1e-6) return Float32List.fromList(x);
    final gain = math.min(VoiceAudio.maxGain, VoiceAudio.targetRms / rms);
    final out = Float32List(n);
    for (var i = 0; i < n; i++) {
      out[i] = x[i] * gain;
    }
    return out;
  }

  /// Repeats [x] until it is [length] long (never zero-pads); truncates longer input.
  static Float32List repeatPad(Float32List x, [int length = VoiceAudio.windowSamples]) {
    final srcLen = x.length;
    if (srcLen == 0) throw ArgumentError('cannot pad an empty window');
    final out = Float32List(length);
    var dst = 0;
    while (dst < length) {
      final chunk = math.min(srcLen, length - dst);
      out.setRange(dst, dst + chunk, x, 0);
      dst += chunk;
    }
    return out;
  }

  /// The model input for one window of raw PCM16 (fused single-allocation
  /// equivalent of `repeatPad(normalise(toFloat(pcm)))`).
  static Float32List window(Int16List pcm) {
    final n = pcm.length;
    if (n == 0) throw ArgumentError('cannot pad an empty window');
    var sumSq = 0;
    for (var i = 0; i < n; i++) {
      final s = pcm[i];
      sumSq += s * s;
    }
    final rms = math.sqrt((sumSq * _inv32768Sq) / n + 1e-12);
    final scale = rms < 1e-6 ? _inv32768 : math.min(VoiceAudio.maxGain, VoiceAudio.targetRms / rms) * _inv32768;

    const target = VoiceAudio.windowSamples;
    final out = Float32List(target);
    final first = math.min(n, target);
    for (var i = 0; i < first; i++) {
      out[i] = pcm[i] * scale;
    }
    var dst = first;
    while (dst < target) {
      final chunk = math.min(first, target - dst);
      out.setRange(dst, dst + chunk, out, 0);
      dst += chunk;
    }
    return out;
  }
}
