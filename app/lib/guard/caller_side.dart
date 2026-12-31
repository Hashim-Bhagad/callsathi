import 'dart:math' as math;

/// Which channel of the call-audio stereo stream carries the Other party.
///
/// Phones differ: a vivo I2011 puts the Other party on the left, a OnePlus
/// CPH2613 (Android 16) on the right. Nothing in the sound tells which it is:
/// either person can talk more, or first. So it is [auto], not known, until
/// the User answers "Did you say this?" after a call or sets it in Debug.
enum CallerSide {
  auto,
  left,
  right;

  static CallerSide? parse(String? name) => name == null ? null : values.asNameMap()[name];

  /// The other channel; [auto] stays itself.
  CallerSide get opposite => switch (this) {
    left => right,
    right => left,
    auto => auto,
  };
}

/// Measures the two channels of one call: numbers for the log, and the Debug
/// sound check. Pure Dart so it runs in tests.
///
/// Feed it one 20 ms frame (320 samples) per side at a time with the frame's
/// sum of squares. A frame is speech when it is voiced by the Trust check's
/// gate rule (RMS above 0.015 full scale) and also stands well above that
/// side's own noise floor, so steady room or street noise does not count.
class SideMeter {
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

  /// Sound check: 3 s of speech from one side alone.
  static const aloneFrames = 150;

  double _floorL = double.infinity, _floorR = double.infinity;

  /// Whole-call totals.
  int frames = 0;
  int voicedL = 0, voicedR = 0;
  int speechL = 0, speechR = 0;
  double sumSqL = 0, sumSqR = 0;

  /// Chunks whose two sides were identical (one mix sent twice), and all.
  int sameChunks = 0, chunks = 0;

  CallerSide? _lead, _first;
  int _leadFrames = 0, _thenFrames = 0;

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
    if (sl != sr) _alone(sl ? CallerSide.left : CallerSide.right);
  }

  void _alone(CallerSide side) {
    if (_first != null) {
      if (side != _first) _thenFrames++;
      return;
    }
    // "Hello?" from the other side starts the count again.
    _leadFrames = side == _lead ? _leadFrames + 1 : 1;
    _lead = side;
    if (_leadFrames >= aloneFrames) _first = side;
  }

  static double _nextFloor(double floor, double e) =>
      math.max(minFloorSumSq, math.min(floor == double.infinity ? e : floor * floorRise, e));

  /// The side that spoke alone first, when the other side then spoke alone
  /// too. Only means something on a call made as the Debug sound check says.
  CallerSide? get firstVoice => _thenFrames >= aloneFrames ? _first : null;

  /// One info line per call: numbers only, never audio or text.
  String summary(CallerSide side) {
    String rms(double sumSq) => frames == 0 ? '0' : (math.sqrt(sumSq / (frames * frameSamples)) / 32768).toStringAsFixed(4);
    String s(int f) => (f * 0.02).toStringAsFixed(1);
    return 'call audio: Other party ${side == CallerSide.auto ? 'not known' : side.name}; '
        'voiced s L ${s(voicedL)} R ${s(voicedR)}; speech s L ${s(speechL)} R ${s(speechR)}; '
        'rms L ${rms(sumSqL)} R ${rms(sumSqR)}; same chunks $sameChunks/$chunks';
  }
}
