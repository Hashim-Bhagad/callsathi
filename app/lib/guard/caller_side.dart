import 'dart:math' as math;

/// Which channel of the call-audio stereo stream carries the Other party.
///
/// Phones differ: a vivo I2011 puts the Other party on the left, a OnePlus
/// CPH2613 (Android 16) on the right. [auto] decides per call from the audio.
enum CallerSide {
  auto('Auto'),
  left('Other party on the left'),
  right('Other party on the right');

  const CallerSide(this.label);
  final String label;

  static CallerSide? parse(String? name) => name == null ? null : values.asNameMap()[name];
}

/// Per-call choice of the Other party's channel, pure Dart so it runs in tests.
///
/// Feed it one 20 ms frame (320 samples) per side at a time with the frame's
/// sum of squares. A frame is speech when it is voiced by the Trust check's
/// gate rule (RMS above 0.015 full scale) and also stands well above that
/// side's own noise floor, so steady room or street noise does not count.
///
/// In [CallerSide.auto] the choice starts on [start] (the side learned for
/// this phone, else left) and moves to the other side only when, over the
/// last [windowFrames], that side has at least [minSpeechFrames] of speech and
/// [ratio] times as much as the current side. It never moves twice within
/// [dwellFrames]. A side of near-silent room noise therefore never wins over
/// a side with speech, and normal turn taking does not flip the choice.
class CallerSideChooser {
  CallerSideChooser({this.mode = CallerSide.auto, CallerSide start = CallerSide.left})
    : _right = switch (mode) {
        CallerSide.right => true,
        CallerSide.left => false,
        CallerSide.auto => start == CallerSide.right,
      },
      _startedRight = mode == CallerSide.auto && start == CallerSide.right;

  /// 20 ms frames.
  static const frameSamples = 320;

  /// The Trust check gate's voiced rule: RMS above 0.015 full scale.
  static const double voicedSumSq = 0.015 * 0.015 * frameSamples * 32768.0 * 32768.0;

  /// Speech must stand this far above the side's noise floor (in energy: 3x
  /// in RMS, about 10 dB).
  static const double floorEnergyRatio = 9;

  /// The floor follows quieter frames at once and creeps up slowly
  /// (x1.1 per second in energy) so it never rises into speech.
  static const double floorRise = 1.002;

  /// Below this the floor stops (digital silence would pin it at zero).
  static const double minFloorSumSq = 1e-3 * 1e-3 * frameSamples * 32768.0 * 32768.0;

  /// 30 s rolling window.
  static const windowFrames = 1500;

  /// 1.5 s of speech, the same as the gate needs for one window.
  static const minSpeechFrames = 75;

  static const ratio = 2.0;

  /// 5 s between moves.
  static const dwellFrames = 250;

  /// Learning for this phone needs this much speech on the winning side over
  /// the call (20 s) and this ratio over the other side.
  static const learnSpeechFrames = 1000;
  static const learnRatio = 3.0;

  final CallerSide mode;
  final bool _startedRight;
  bool _right;

  final _speechL = List<bool>.filled(windowFrames, false);
  final _speechR = List<bool>.filled(windowFrames, false);
  int _slot = 0;
  int _windowL = 0, _windowR = 0;
  double _floorL = double.infinity, _floorR = double.infinity;
  int _sinceMove = 0;

  /// Whole-call totals, for the log and for learning.
  int frames = 0;
  int voicedL = 0, voicedR = 0;
  int speechL = 0, speechR = 0;
  double sumSqL = 0, sumSqR = 0;
  int moves = 0;

  /// Chunks whose two sides were identical (one mix sent twice), and all.
  int sameChunks = 0, chunks = 0;

  /// True while the Other party is taken from the right channel.
  bool get right => _right;
  CallerSide get side => _right ? CallerSide.right : CallerSide.left;

  void addFrame(int sumSqLeft, int sumSqRight) {
    frames++;
    sumSqL += sumSqLeft;
    sumSqR += sumSqRight;
    final vl = sumSqLeft > voicedSumSq, vr = sumSqRight > voicedSumSq;
    if (vl) voicedL++;
    if (vr) voicedR++;
    final sl = vl && sumSqLeft > _floorL * floorEnergyRatio;
    final sr = vr && sumSqRight > _floorR * floorEnergyRatio;
    _floorL = _nextFloor(_floorL, sumSqLeft.toDouble());
    _floorR = _nextFloor(_floorR, sumSqRight.toDouble());
    if (sl) speechL++;
    if (sr) speechR++;

    if (_speechL[_slot]) _windowL--;
    if (_speechR[_slot]) _windowR--;
    _speechL[_slot] = sl;
    _speechR[_slot] = sr;
    if (sl) _windowL++;
    if (sr) _windowR++;
    _slot = _slot + 1 == windowFrames ? 0 : _slot + 1;

    _sinceMove++;
    if (mode != CallerSide.auto || (moves > 0 && _sinceMove < dwellFrames)) return;
    final (mine, other) = _right ? (_windowR, _windowL) : (_windowL, _windowR);
    if (other >= minSpeechFrames && other >= ratio * mine) {
      _right = !_right;
      moves++;
      _sinceMove = 0;
    }
  }

  static double _nextFloor(double floor, double e) =>
      math.max(minFloorSumSq, math.min(floor == double.infinity ? e : floor * floorRise, e));

  /// The side this call showed clearly enough to learn for the phone, or
  /// null. Only in [CallerSide.auto] and only from two different sides.
  CallerSide? get learned {
    if (mode != CallerSide.auto || sameChunks == chunks) return null;
    if (speechR >= learnSpeechFrames && speechR >= learnRatio * speechL) return CallerSide.right;
    if (speechL >= learnSpeechFrames && speechL >= learnRatio * speechR) return CallerSide.left;
    return null;
  }

  /// One info line per call: numbers only, never audio or text.
  String summary() {
    String rms(double sumSq) => frames == 0 ? '0' : (math.sqrt(sumSq / (frames * frameSamples)) / 32768).toStringAsFixed(4);
    String s(int f) => (f * 0.02).toStringAsFixed(1);
    final how = mode == CallerSide.auto ? 'auto' : 'forced';
    return 'call audio: Other party ${side.name} ($how, start ${_startedRight ? 'right' : 'left'}, '
        '$moves moves); voiced s L ${s(voicedL)} R ${s(voicedR)}; speech s L ${s(speechL)} R ${s(speechR)}; '
        'rms L ${rms(sumSqL)} R ${rms(sumSqR)}; same chunks $sameChunks/$chunks';
  }
}

/// The side learned for this phone, kept as a vote count in preferences:
/// positive for right, negative for left, capped at +-[cap]. A side counts as
/// learned at [learnedAt] votes, so one odd call does not undo it.
abstract final class LearnedSide {
  static const cap = 3;
  static const learnedAt = 2;

  static CallerSide? of(int votes) => votes >= learnedAt
      ? CallerSide.right
      : votes <= -learnedAt
      ? CallerSide.left
      : null;

  static int vote(int votes, CallerSide side) =>
      (votes + (side == CallerSide.right ? 1 : -1)).clamp(-cap, cap);
}
