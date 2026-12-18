/// The signature element: pixel voice bars. Stacked square cells that rise and
/// fall in steps. Human speech moves them loosely; a synthetic voice makes
/// them snap rigid.
///
/// No pub.dev package fits (checked voice_anim_kit, waveform_visualizer,
/// waveform_flutter, audify: all smooth waves or FFT spectra, none take
/// external levels and draw stepped LED cells), so this is one small
/// CustomPainter. It repaints at 10 Hz through a [ValueNotifier] inside a
/// [RepaintBoundary], so the parent never rebuilds, and draws one static frame
/// when animations are disabled.
///
/// The 10 Hz step runs only while [TickerMode] is on: a meter on a hidden
/// onboarding step (IndexedStack) or on a tab the User left stops at once.
/// It is a timer rather than a Ticker on purpose: a Ticker asks for a frame
/// at the display rate (120 Hz on the iQOO) for a meter that changes ten
/// times a second, and the overlay runs this meter for the whole call.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';

class PixelVoiceBars extends StatefulWidget {
  const PixelVoiceBars({
    super.key,
    this.levels = const [],
    this.bars = 16,
    this.rows = 5,
    this.cell = 4,
    this.gap = 2,
    this.color = Palette.amber500,
    this.live = true,
    this.rigid = false,
    this.fill = false,
    this.semanticLabel,
  }) : assert(rows >= 4 && rows <= 6, 'BRAND: steps(4-6)');

  /// Display values in [0, 1] (TrustState.meter). Empty means "listening":
  /// a low idle pattern.
  final List<double> levels;
  final int bars;

  /// Number of steps per bar, 4 to 6 (the LED feel).
  final int rows;
  final double cell;
  final double gap;
  final Color color;

  /// Moves at 10 Hz. False draws a still frame.
  final bool live;

  /// A synthetic voice: no looseness, the bars snap to their level.
  final bool rigid;

  /// Fills the available width: as many bars as fit, spread edge to edge
  /// ([bars] is ignored). Needs a bounded width.
  final bool fill;
  final String? semanticLabel;

  Size get size => Size(bars * (cell + gap) - gap, rows * (cell + gap) - gap);

  @override
  State<PixelVoiceBars> createState() => _PixelVoiceBarsState();
}

class _PixelVoiceBarsState extends State<PixelVoiceBars> {
  final _tick = ValueNotifier<int>(0);
  Timer? _timer;

  bool get _animate =>
      widget.live && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false) && TickerMode.valuesOf(context).enabled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(PixelVoiceBars old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (_animate && _timer == null) {
      _timer = Timer.periodic(const Duration(milliseconds: 100), (_) => _tick.value++);
    } else if (!_animate && _timer != null) {
      _timer!.cancel();
      _timer = null;
      _tick.value = 0;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _tick.dispose();
    super.dispose();
  }

  Widget _paint(int bars, Size size, {bool spread = false}) => CustomPaint(
    size: size,
    painter: PixelBarsPainter(
      tick: _tick,
      levels: widget.levels,
      bars: bars,
      rows: widget.rows,
      cell: widget.cell,
      gap: widget.gap,
      color: widget.color,
      rigid: widget.rigid,
      spread: spread,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final w = widget;
    return Semantics(
      label: w.semanticLabel ?? 'Voice meter',
      child: RepaintBoundary(
        child: w.fill
            ? LayoutBuilder(
                builder: (context, c) {
                  final width = c.maxWidth.isFinite ? c.maxWidth : w.size.width;
                  final bars = math.max(1, ((width + w.gap) / (w.cell + w.gap)).floor());
                  return _paint(bars, Size(width, w.size.height), spread: true);
                },
              )
            : _paint(w.bars, w.size),
      ),
    );
  }
}

class PixelBarsPainter extends CustomPainter {
  PixelBarsPainter({
    required this.tick,
    required this.levels,
    required this.bars,
    required this.rows,
    required this.cell,
    required this.gap,
    required this.color,
    required this.rigid,
    this.spread = false,
  }) : super(repaint: tick);

  final ValueListenable<int> tick;
  final List<double> levels;
  final int bars;
  final int rows;
  final double cell;
  final double gap;
  final Color color;
  final bool rigid;

  /// Bars spread edge to edge across the paint width (PixelVoiceBars.fill).
  final bool spread;

  // Made once per painter, not per frame.
  late final _on = Paint()..color = color;
  late final _hot = Paint()..color = color == Palette.amber500 ? Palette.amber600 : color;
  static final _off = Paint()..color = Palette.grey700.withValues(alpha: 0.35);

  /// The listening floor: the off colour, brighter. Never amber, so it reads
  /// as "listening", not as "some AI voice".
  static final _listen = Paint()..color = Palette.grey700.withValues(alpha: 0.9);

  /// Lit cells (0..rows) for bar [i] at frame [t]. Public for tests.
  static int litCells({
    required List<double> levels,
    required int i,
    required int bars,
    required int rows,
    required int t,
    required bool rigid,
  }) {
    double v;
    if (levels.isEmpty) {
      // Listening: a slow low wave.
      v = 0.18 + 0.14 * math.sin((i * 0.7) + t * 0.6);
    } else if (levels.length < bars) {
      // Fewer readings than bars: each reading spans a run of bars, oldest
      // on the left, so the whole width shows the history.
      v = levels[(i * levels.length / bars).floor()];
    } else {
      v = levels[levels.length - bars + i];
    }
    if (!rigid && t != 0) {
      // Deterministic looseness: speech moves the bars about one step.
      final n = math.sin(i * 12.9898 + t * 78.233) * 43758.5453;
      v += ((n - n.floorToDouble()) - 0.5) * 0.28;
    }
    return (v.clamp(0.0, 1.0) * rows).round().clamp(levels.isEmpty ? 1 : 0, rows);
  }

  /// A low reading lit no cell, so a Looks real meter looked switched off.
  /// The bottom cell then shows the listening floor. Public for tests.
  static bool listeningFloor({required List<double> levels, required int lit}) => levels.isNotEmpty && lit == 0;

  @override
  void paint(Canvas canvas, Size size) {
    final t = tick.value;
    final r = Radius.circular(cell * 0.15);
    final step = spread && bars > 1 ? (size.width - cell) / (bars - 1) : cell + gap;
    for (var i = 0; i < bars; i++) {
      final lit = litCells(levels: levels, i: i, bars: bars, rows: rows, t: t, rigid: rigid);
      final floor = listeningFloor(levels: levels, lit: lit);
      final x = i * step;
      for (var row = 0; row < rows; row++) {
        final y = size.height - (row + 1) * cell - row * gap;
        final paint = row < lit ? (row == rows - 1 ? _hot : _on) : (floor && row == 0 ? _listen : _off);
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, y, cell, cell), r), paint);
      }
    }
  }

  @override
  bool shouldRepaint(PixelBarsPainter old) =>
      old.levels != levels ||
      old.color != color ||
      old.rows != rows ||
      old.bars != bars ||
      old.rigid != rigid ||
      old.spread != spread;
}
