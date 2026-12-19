/// The loader is the logo being built. One grid of square cells passes
/// through three shapes: a live voice meter, a shield, then the CallSathi
/// mark (the amber arc over four paper bars, as in
/// `assets/logo/callsathi-mark.svg`). Cells change in a ripple from the
/// centre, and a cell mid-change flickers once, so the shape reads as
/// reassembled rather than cross-faded.
///
/// One CustomPainter, one Ticker. With [loop] it cycles while it is on
/// screen (a loader, for at most a minute); otherwise it plays once, holds on the mark and calls
/// [onDone]. Under the motion gate (reduced motion, battery saver, a call
/// under way) it draws the mark still. Below 48 dp it uses a 9 x 9
/// grid (the mark at its own size), above it a 21 x 21 grid.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';
import 'pixel_motion.dart';

enum MorphPhase { wave, shield, mark }

class PixelMorph extends StatefulWidget {
  const PixelMorph({
    super.key,
    this.size = 120,
    this.loop = false,
    this.still = false,
    this.onPhase,
    this.onDone,
    this.semanticLabel,
  });

  final double size;

  /// Draws the finished mark and never moves (the short launch intro).
  final bool still;

  /// Cycles wave, shield, mark for as long as it is shown.
  final bool loop;
  final ValueChanged<MorphPhase>? onPhase;

  /// Played once: the mark has held. Called once.
  final VoidCallback? onDone;

  /// What the loader means ("Working"). Null leaves it out of semantics.
  final String? semanticLabel;

  /// Seconds per phase, then the hold on the mark (played once only).
  static const durations = {MorphPhase.wave: 0.62, MorphPhase.shield: 0.58, MorphPhase.mark: 0.5};
  static const hold = 0.32;

  /// A loader holds still on the mark after this long.
  static const maxLoopSeconds = 60.0;

  /// Seconds from the centre cell to the corner cell.
  static const ripple = 0.26;

  /// One play from the first frame to [onDone].
  static double get playSeconds => durations.values.fold(0.0, (a, b) => a + b) + hold;

  @override
  State<PixelMorph> createState() => _PixelMorphState();
}

/// The three shapes on one grid. Built once per grid size.
class MorphGrid {
  MorphGrid._(this.n, this.shield, this.mark, this.dist, this.joinRight, this.joinDown);

  static final _cache = <int, MorphGrid>{};
  static MorphGrid of(int n) => _cache.putIfAbsent(n, () => MorphGrid._build(n));

  final int n;

  /// 0 outside, 1 shield, 2 the check mark cut out of it.
  final List<int> shield;

  /// 0 empty, 1..4 the paper bars by height (opacity 0.45 to 1), 5 the amber arc.
  final List<int> mark;

  /// Distance from the centre, 0 at the centre to 1 at a corner.
  final List<double> dist;

  /// On the fine grid one mark square is 2 x 2 cells; these close the gap
  /// inside a square so the finished mark reads as the logo.
  final List<bool> joinRight;
  final List<bool> joinDown;

  // The mark from the SVG: (column, row) on its 6 x 7 grid.
  static const _arc = [(1, 0), (2, 0), (3, 0), (4, 0), (0, 1), (1, 1), (4, 1), (5, 1), (0, 2), (5, 2)];
  static const _bars = [(1, 6), (2, 6), (2, 5), (2, 4), (3, 6), (3, 5), (4, 6), (4, 5), (4, 4), (4, 3)];

  factory MorphGrid._build(int n) {
    final s = n / 15;
    final path = Path()
      ..moveTo(7.5 * s, 0.6 * s)
      ..lineTo(13.6 * s, 2.8 * s)
      ..lineTo(13.6 * s, 7.2 * s)
      ..cubicTo(13.6 * s, 11 * s, 10.8 * s, 13.2 * s, 7.5 * s, 14.5 * s)
      ..cubicTo(4.2 * s, 13.2 * s, 1.4 * s, 11 * s, 1.4 * s, 7.2 * s)
      ..lineTo(1.4 * s, 2.8 * s)
      ..close();
    double seg(double px, double py, double ax, double ay, double bx, double by) {
      final dx = bx - ax, dy = by - ay;
      final k = (((px - ax) * dx + (py - ay) * dy) / (dx * dx + dy * dy)).clamp(0.0, 1.0);
      final ex = px - ax - k * dx, ey = py - ay - k * dy;
      return math.sqrt(ex * ex + ey * ey);
    }

    bool onCheck(double x, double y) =>
        math.min(seg(x, y, 4.5 * s, 7.5 * s, 6.5 * s, 9.5 * s), seg(x, y, 6.5 * s, 9.5 * s, 10.5 * s, 5.5 * s)) <
        0.78 * s;
    final shield = List.filled(n * n, 0);
    final mark = List.filled(n * n, 0);
    final dist = List.filled(n * n, 0.0);
    final joinRight = List.filled(n * n, false);
    final joinDown = List.filled(n * n, false);
    final c0 = (n - 1) / 2;
    for (var r = 0; r < n; r++) {
      for (var c = 0; c < n; c++) {
        final i = r * n + c;
        final x = c + 0.5, y = r + 0.5;
        if (path.contains(Offset(x, y))) shield[i] = onCheck(x, y) ? 2 : 1;
        dist[i] = math.sqrt((c - c0) * (c - c0) + (r - c0) * (r - c0)) / math.sqrt(2 * c0 * c0);
      }
    }
    final fine = n >= 21;
    void put(int mc, int mr, int v) {
      if (!fine) {
        mark[(1 + mr) * n + 1 + mc] = v;
        return;
      }
      // 2 x 2 cells a square, a 1-cell gap between squares: 17 x 20 cells.
      final c = 2 + mc * 3, r = 1 + mr * 3;
      for (var dr = 0; dr < 2; dr++) {
        for (var dc = 0; dc < 2; dc++) {
          final i = (r + dr) * n + c + dc;
          mark[i] = v;
          joinRight[i] = dc == 0;
          joinDown[i] = dr == 0;
        }
      }
    }

    for (final (c, r) in _arc) {
      put(c, r, 5);
    }
    for (final (c, r) in _bars) {
      put(c, r, 7 - r); // row 6 (bottom) is 1, row 3 (top of the tallest bar) is 4
    }
    return MorphGrid._(n, shield, mark, dist, joinRight, joinDown);
  }

  static double hash(int n) {
    final s = math.sin(n * 91.7) * 43758.5453;
    return s - s.floorToDouble();
  }

  static const _barAlpha = [0.0, 0.45, 0.63, 0.82, 1.0];

  /// How lit cell [i] is in [phase] at time [t], and in which colour.
  (double, Color) goal(MorphPhase phase, int i, double t) {
    final r = i ~/ n, c = i % n;
    switch (phase) {
      case MorphPhase.wave:
        if (c.isOdd) return (0, Palette.amber500);
        final c0 = (n - 1) / 2;
        final scale = n / 15;
        final syll = 0.55 + 0.45 * math.sin(t * 5.2 + math.sin(t * 1.3) * 2);
        final h =
            (2 + (n - 3) * syll * (0.35 + 0.65 * math.sin(t * (3 + hash(c) * 3) + hash(c + 4) * 6.28).abs())) *
            math.exp(-((c - c0) * (c - c0)) / (40 * scale * scale));
        final fromBottom = n - 1 - r;
        if (fromBottom >= h.round()) return (0, Palette.amber500);
        return (
          0.45 + 0.55 * (fromBottom + 1) / math.max(3, h),
          fromBottom / n > 0.62 ? Palette.amber600 : Palette.amber500,
        );
      case MorphPhase.shield:
        return switch (shield[i]) {
          2 => (0.08, Palette.paper),
          1 => (0.5 + 0.5 * (1 - r / n), Palette.amber500),
          _ => (0, Palette.amber500),
        };
      case MorphPhase.mark:
        final m = mark[i];
        if (m == 5) return (1, Palette.amber500);
        return (_barAlpha[m], Palette.paper);
    }
  }
}

class _PixelMorphState extends State<PixelMorph> with SingleTickerProviderStateMixin, PixelTicker {
  late MorphGrid _grid;
  late Float32List _val;
  late Float32List _rgb;
  late Uint8List _shown;
  var _phase = MorphPhase.wave;
  var _t = 0.0;
  var _phaseStart = 0.0;
  var _first = true;
  var _ended = false;
  bool _still = false;
  bool _started = false;

  @override
  void initState() {
    super.initState();
    _setGrid();
  }

  void _setGrid() {
    _grid = MorphGrid.of(widget.size < 48 ? 9 : 21);
    final cells = _grid.n * _grid.n;
    _val = Float32List(cells);
    _rgb = Float32List(cells * 3);
    _shown = Uint8List(cells);
    for (var i = 0; i < cells; i++) {
      _rgb[i * 3] = Palette.amber500.r;
      _rgb[i * 3 + 1] = Palette.amber500.g;
      _rgb[i * 3 + 2] = Palette.amber500.b;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still = widget.still || PixelMotion.still(context);
    if (_started && still == _still) return;
    _started = true;
    _still = still;
    if (still) {
      sleep();
      _settle();
    } else {
      // After this frame: the parent may rebuild on it.
      final phase = _phase;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onPhase?.call(phase);
      });
      wake();
    }
  }

  @override
  void didUpdateWidget(PixelMorph old) {
    super.didUpdateWidget(old);
    if ((old.size < 48) != (widget.size < 48)) {
      _setGrid();
      if (_still) _settle();
    }
    if (widget.loop && !old.loop && !_still) wake();
  }

  /// The still frame: the finished mark.
  void _settle() {
    for (var i = 0; i < _val.length; i++) {
      final (v, c) = _grid.goal(MorphPhase.mark, i, 0);
      _val[i] = v;
      _rgb[i * 3] = c.r;
      _rgb[i * 3 + 1] = c.g;
      _rgb[i * 3 + 2] = c.b;
      _shown[i] = MorphPhase.mark.index;
    }
    frame.value++;
    if (!_ended && widget.onDone != null) {
      _ended = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onDone?.call();
      });
    }
  }

  @override
  bool advance(double dt) {
    // Phases run on real time; easing on the capped step.
    _t += wallDt;
    // A wait that outlasts a minute (a call stuck in a queue) holds still
    // on the mark: no loader animates for ever.
    if (widget.loop && _t > PixelMorph.maxLoopSeconds) {
      _settle();
      return false;
    }
    final local = _t - _phaseStart;
    if (local > PixelMorph.durations[_phase]!) {
      if (_phase != MorphPhase.mark || widget.loop) {
        _phase = MorphPhase.values[(_phase.index + 1) % 3];
        _phaseStart = _t;
        _first = false;
        widget.onPhase?.call(_phase);
      } else if (!_ended && local > PixelMorph.durations[_phase]! + PixelMorph.hold) {
        _ended = true;
        widget.onDone?.call();
      }
    }
    final prev = MorphPhase.values[(_phase.index + 2) % 3];
    final since = _t - _phaseStart;
    final g = _grid;
    final kc = 1 - math.exp(-dt * 16);
    for (var i = 0; i < _val.length; i++) {
      // The ripple: a cell keeps the old shape until the front reaches it.
      final delay = g.dist[i] * PixelMorph.ripple + MorphGrid.hash(i) * 0.06;
      final use = _first || since >= delay ? _phase : prev;
      var (v, rgb) = g.goal(use, i, _t);
      // One flicker as the front passes, only on cells in either shape.
      final d = since - delay;
      if (!_first && d > -0.04 && d < 0.06 && MorphGrid.hash(i + (_t * 30).floor()) > 0.5) {
        final other = g.goal(use == _phase ? prev : _phase, i, _t).$1;
        if (v > 0.05 || other > 0.05) v = math.max(v, 0.95);
      }
      final k = 1 - math.exp(-dt * (use == MorphPhase.wave ? 40 : 16));
      _val[i] += (v - _val[i]) * k;
      _rgb[i * 3] += (rgb.r - _rgb[i * 3]) * kc;
      _rgb[i * 3 + 1] += (rgb.g - _rgb[i * 3 + 1]) * kc;
      _rgb[i * 3 + 2] += (rgb.b - _rgb[i * 3 + 2]) * kc;
      _shown[i] = use.index;
    }
    // Played once: stop after the hold. A loader runs while it is shown.
    return widget.loop || !_ended;
  }

  @override
  Widget build(BuildContext context) {
    final paint = RepaintBoundary(
      child: CustomPaint(
        size: Size.square(widget.size),
        painter: _MorphPainter(this, MediaQuery.maybeDevicePixelRatioOf(context) ?? 1),
      ),
    );
    final label = widget.semanticLabel;
    return label == null
        ? ExcludeSemantics(child: paint)
        : Semantics(
            label: label,
            child: ExcludeSemantics(child: paint),
          );
  }
}

class _MorphPainter extends CustomPainter {
  _MorphPainter(this.state, this.dpr) : super(repaint: state.frame);
  final _PixelMorphState state;
  final double dpr;
  final _paint = Paint()..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final s = state;
    final n = s._grid.n;
    final pitch = size.width / n;
    final gap = math.max(1 / dpr, pitch * 0.2);
    final cell = pitch - gap;
    final markIndex = MorphPhase.mark.index;
    for (var i = 0; i < s._val.length; i++) {
      final v = s._val[i];
      if (v < 0.02) continue;
      final r = i ~/ n, c = i % n;
      var w = cell, h = cell;
      if (s._shown[i] == markIndex && s._grid.mark[i] != 0) {
        if (s._grid.joinRight[i]) w += gap;
        if (s._grid.joinDown[i]) h += gap;
      }
      _paint.color = Color.from(
        alpha: v.clamp(0.0, 1.0),
        red: s._rgb[i * 3].clamp(0.0, 1.0),
        green: s._rgb[i * 3 + 1].clamp(0.0, 1.0),
        blue: s._rgb[i * 3 + 2].clamp(0.0, 1.0),
      );
      // Snap both edges, so joined cells meet without a hairline.
      final x = c * pitch + gap / 2, y = r * pitch + gap / 2;
      canvas.drawRect(
        Rect.fromLTRB(
          PixelMotion.snap(x, dpr),
          PixelMotion.snap(y, dpr),
          PixelMotion.snap(x + w, dpr),
          PixelMotion.snap(y + h, dpr),
        ),
        _paint,
      );
    }
  }

  @override
  bool shouldRepaint(_MorphPainter old) => old.state != state || old.dpr != dpr;
}
