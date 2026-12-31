/// The heard audio as a pixel line, and the verdict stamped across it once.
/// When the Trust check comes into view, the line fills from the left
/// behind a read head (amber as it arrives, the hot amber once heard), then
/// the verdict colour spreads back from the head across everything heard.
/// About 1.3 s, then it stops, once per call: seen again (the User comes
/// back to the call) it is drawn stamped and still. No haptic: the call is
/// over, so there is nothing to act on. A person's voice is drawn irregular;
/// when the voice check found an AI-made voice it keeps one beat. Shown only
/// where a voice check ran (Call detail decides).
///
/// Decorative: the Trust panel beside it says the verdict in words, so this
/// is left out of semantics. Under the motion gate it draws the stamped line
/// still.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart' show TrustLevel;
import 'package:material_ui/material_ui.dart';

import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'pixel_motion.dart';

class VerdictStamp extends StatefulWidget {
  const VerdictStamp({
    super.key,
    required this.level,
    this.seed = 0,
    this.callId,
    this.rigid = false,
    this.levels = const [],
  });

  /// Only a verdict is stamped (Looks real, Be careful, Likely scam).
  final TrustLevel level;

  /// Picks the shape of the line, so one call always draws the same.
  final int seed;

  /// The call it belongs to: it plays once per call while the app runs.
  final int? callId;

  /// Calls whose stamp has played.
  static final _played = <int>{};

  /// Forgets which calls have played (tests).
  @visibleForTesting
  static void resetPlayed() => _played.clear();

  /// An AI-made voice: one steady beat.
  final bool rigid;

  /// The call's own meter readings in [0, 1], when it kept them.
  final List<double> levels;

  static bool stamps(TrustLevel level) =>
      level == TrustLevel.looksReal || level == TrustLevel.beCareful || level == TrustLevel.likelyScam;

  @override
  State<VerdictStamp> createState() => VerdictStampState();
}

/// Public for tests: [done].
class VerdictStampState extends State<VerdictStamp> with SingleTickerProviderStateMixin, PixelTicker {
  static const pitch = 6.0;
  static const gapPx = 2.0;
  static const rowsEachSide = 3;
  static const height = pitch * rowsEachSide * 2;
  static const fillSeconds = 0.75;
  static const stampSeconds = 0.5;

  double _t = 0;
  bool _started = false;
  bool _still = false;
  ScrollPosition? _scroll;

  /// The line has been stamped and holds.
  bool get done => _still || _t >= fillSeconds + stampSeconds;

  /// Played for this call before: drawn stamped, no animation.
  bool get _seen => widget.callId != null && VerdictStamp._played.contains(widget.callId) && !_started;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = PixelMotion.still(context) || _seen;
    if (_still) {
      sleep();
      _detach();
      if (_started && _t < fillSeconds + stampSeconds) {
        _t = fillSeconds + stampSeconds;
        frame.value++;
      }
    } else {
      _scheduleStart();
    }
  }

  @override
  void didUpdateWidget(VerdictStamp oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.level == widget.level || _still || !VerdictStamp.stamps(widget.level)) return;
    if (_started) {
      // A new verdict (the call ended while open) is stamped again.
      _t = fillSeconds;
      wake();
    } else {
      _scheduleStart();
    }
  }

  void _scheduleStart() {
    if (_started || !VerdictStamp.stamps(widget.level)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _startWhenSeen());
  }

  /// Starts once the line is on screen; until then it waits on the page's scroll.
  void _startWhenSeen() {
    if (!mounted || _started || _still || !VerdictStamp.stamps(widget.level)) return;
    if (_onScreen()) {
      _start();
      return;
    }
    if (_scroll == null) {
      _scroll = Scrollable.maybeOf(context)?.position;
      _scroll?.addListener(_onScroll);
      // Not in a scroll view and not on screen: play anyway.
      if (_scroll == null) _start();
    }
  }

  void _start() {
    _started = true;
    final id = widget.callId;
    if (id != null) VerdictStamp._played.add(id);
    _detach();
    wake();
  }

  bool _onScreen() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize || !box.attached) return false;
    final top = box.localToGlobal(Offset.zero).dy;
    final screen = MediaQuery.sizeOf(context).height;
    return top + box.size.height * 0.5 < screen && top + box.size.height > 0;
  }

  /// The page moved: look again once it is laid out at the new offset.
  void _onScroll() {
    if (_checkPending) return;
    _checkPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkPending = false;
      _startWhenSeen();
    });
  }

  bool _checkPending = false;

  void _detach() {
    _scroll?.removeListener(_onScroll);
    _scroll = null;
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  bool advance(double dt) {
    _t += wallDt;
    return _t < fillSeconds + stampSeconds;
  }

  @override
  Widget build(BuildContext context) {
    if (!VerdictStamp.stamps(widget.level)) return const SizedBox.shrink();
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: SizedBox(
          height: height,
          width: double.infinity,
          child: CustomPaint(
            painter: _StampPainter(
              this,
              TrustColors.of(context).forLevel(widget.level),
              widget.seed,
              widget.rigid,
              widget.levels,
            ),
          ),
        ),
      ),
    );
  }
}

class _StampPainter extends CustomPainter {
  _StampPainter(this.state, this.verdict, this.seed, this.rigid, this.levels) : super(repaint: state.frame);
  final VerdictStampState state;
  final Color verdict;
  final int seed;
  final bool rigid;
  final List<double> levels;
  final _paint = Paint()..isAntiAlias = false;
  Float32List? _amps;

  static double _hash(int n) {
    final s = math.sin(n * 127.1) * 43758.5453;
    return s - s.floorToDouble();
  }

  /// Loudness of each column, 0..1.
  Float32List _shape(int cols) {
    final cached = _amps;
    if (cached != null && cached.length == cols) return cached;
    final a = Float32List(cols);
    for (var i = 0; i < cols; i++) {
      double v;
      if (levels.isNotEmpty) {
        v = levels[(i * levels.length / cols).floor().clamp(0, levels.length - 1)];
      } else if (rigid) {
        // A made voice: the same beat, heights snapped to coarse steps.
        v = ((0.5 + 0.5 * math.sin(i * 0.55)) * 4).round() / 4 * 0.8 + 0.12;
      } else {
        // A person: syllables of varying length, short pauses, some grain.
        final t = i * 0.11 + seed * 0.37;
        final syll = math.sin(t * 7.3 + math.sin(t * 1.9) * 2.4).abs() * (math.sin(t * 0.8) > -0.7 ? 1 : 0.3);
        v = 0.12 + 0.72 * syll * (0.55 + 0.45 * _hash(i * 7 + seed)) + _hash(i + seed * 31) * 0.2;
      }
      a[i] = v.clamp(0.06, 1.0);
    }
    return _amps = a;
  }

  @override
  void paint(Canvas canvas, Size size) {
    const pitch = VerdictStampState.pitch, gap = VerdictStampState.gapPx, rows = VerdictStampState.rowsEachSide;
    const cell = pitch - gap;
    final cols = ((size.width + gap) / pitch).floor();
    if (cols < 2) return;
    final amps = _shape(cols);
    final s = state;
    // Nothing until it starts (it waits to be on screen).
    if (!s._still && !s._started) return;
    final t = s._still ? double.infinity : s._t;
    // Fill: the read head sweeps left to right.
    final fill = (t / VerdictStampState.fillSeconds).clamp(0.0, 1.0);
    final head = (fill * (cols - 1)).round();
    // Stamp: the verdict spreads back from the head, in steps of 4 columns.
    final stampT = t - VerdictStampState.fillSeconds;
    final reach = stampT <= 0 ? -1 : ((stampT / VerdictStampState.stampSeconds).clamp(0.0, 1.0) * cols / 4).ceil() * 4;
    final mid = size.height / 2;
    for (var i = 0; i <= head && i < cols; i++) {
      final stamped = reach >= 0 && head - i < reach;
      final front = stamped && head - i >= reach - 4 && reach < cols;
      final color = stamped ? verdict : (head - i < 2 ? Palette.amber500 : Palette.amber600);
      final n = math.max(1, (amps[i] * rows).round());
      final x = i * pitch;
      for (var k = 0; k < n; k++) {
        // Brighter towards the centre line, like signal over noise.
        final alpha = front ? 1.0 : 0.92 - k / rows * 0.6;
        _paint.color = (front ? Color.lerp(verdict, Palette.paper, 0.5)! : color).withValues(alpha: alpha);
        canvas.drawRect(Rect.fromLTWH(x, mid - (k + 1) * pitch + gap / 2, cell, cell), _paint);
        canvas.drawRect(Rect.fromLTWH(x, mid + k * pitch + gap / 2, cell, cell), _paint);
      }
    }
  }

  @override
  bool shouldRepaint(_StampPainter old) =>
      old.state != state || old.verdict != verdict || old.seed != seed || old.rigid != rigid || old.levels != levels;
}
