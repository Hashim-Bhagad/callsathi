/// While a long list scrolls, its position shows as one column of the voice
/// meter down the right edge. Cells fill amber with progress; the speed of
/// the scroll drives a level above the fill head (fast attack, slow release)
/// that runs from amber to the hot amber, with a peak-hold cell, so a fling
/// reads like a shout on the meter. It fades out shortly after the list
/// stops, and draws nothing at rest. Off for reduced motion and screen
/// readers (they keep the list's own behaviour).
library;

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';
import 'pixel_motion.dart';

class ScrollMeter extends StatefulWidget {
  const ScrollMeter({super.key, required this.child, this.top = 0, this.bottom = 0});
  final Widget child;

  /// Space kept clear above and below the column (app bar, navigation bar).
  final double top;
  final double bottom;

  @override
  State<ScrollMeter> createState() => ScrollMeterState();
}

/// Public for tests: [visible].
class ScrollMeterState extends State<ScrollMeter> with SingleTickerProviderStateMixin, PixelTicker {
  static const cell = 4.0;
  static const pitch = 7.0;
  static const right = 5.0;

  double _progress = 0, _level = 0, _peak = 0, _peakHold = 0, _opacity = 0;
  double _lastPixels = 0;
  Duration _lastAt = Duration.zero;
  Duration _idleAt = Duration.zero;
  final _clock = Stopwatch()..start();

  bool get visible => _opacity > 0.01;

  bool _onScroll(ScrollNotification n) {
    final m = n.metrics;
    if (n.depth != 0 || m.axis != Axis.vertical || !m.hasContentDimensions) return false;
    // Only a list long enough to need a position.
    if (m.maxScrollExtent < m.viewportDimension * 0.75 || PixelMotion.still(context)) return false;
    if (n is! ScrollUpdateNotification && n is! OverscrollNotification) return false;
    final now = _clock.elapsed;
    final ms = math.max(8, (now - _lastAt).inMicroseconds / 1000);
    final v = (m.pixels - _lastPixels).abs() / ms; // dp per ms
    _lastPixels = m.pixels;
    _lastAt = now;
    _progress = m.maxScrollExtent <= 0 ? 0 : (m.pixels / m.maxScrollExtent).clamp(0.0, 1.0);
    // About 3 dp/ms (a firm fling) fills the level.
    final target = math.min(1.0, v / 3);
    if (target > _level) _level += (target - _level) * 0.6;
    if (_level >= _peak) {
      _peak = _level;
      _peakHold = 0.5;
    }
    _idleAt = now + const Duration(milliseconds: 900);
    wake();
    return false;
  }

  @override
  bool advance(double dt) {
    _level *= math.pow(0.88, dt * 60);
    _peakHold -= dt;
    if (_peakHold <= 0) _peak = math.max(_level, _peak - dt * 0.9);
    final shown = _clock.elapsed < _idleAt;
    // Fades in fast, out over about half a second.
    _opacity = shown ? math.min(1, _opacity + dt / 0.12) : math.max(0, _opacity - dt / 0.5);
    return shown || _opacity > 0 || _level > 0.01 || _peak > _level + 0.01;
  }

  @override
  Widget build(BuildContext context) => NotificationListener<ScrollNotification>(
    onNotification: _onScroll,
    child: Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        // Reduced motion: no layer at all.
        if (!PixelMotion.still(context))
          Positioned(
            top: widget.top,
            bottom: widget.bottom,
            right: right,
            width: cell,
            child: IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(child: CustomPaint(painter: _MeterPainter(this))),
              ),
            ),
          ),
      ],
    ),
  );
}

class _MeterPainter extends CustomPainter {
  _MeterPainter(this.state) : super(repaint: state.frame);
  final ScrollMeterState state;
  final _paint = Paint()..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final s = state;
    if (!s.visible) return;
    const pitch = ScrollMeterState.pitch, cell = ScrollMeterState.cell;
    final n = (size.height / pitch).floor();
    if (n < 4) return;
    final head = (s._progress * (n - 1)).round();
    final lvl = (s._level * 9).round(), pk = (s._peak * 9).round();
    for (var i = 0; i < n; i++) {
      Color color = Palette.grey700;
      var alpha = 0.55;
      if (i < head) {
        color = Palette.amber500;
        alpha = 0.35 + 0.45 * (i / math.max(1, head));
      } else if (i == head) {
        color = Palette.paper;
        alpha = 1;
      } else if (i - head <= lvl) {
        color = i - head > 5 ? Palette.amber600 : Palette.amber500;
        alpha = 0.95 - (i - head) * 0.06;
      } else if (pk > lvl && i - head == pk) {
        color = Palette.paper;
        alpha = 0.6;
      }
      _paint.color = color.withValues(alpha: alpha * s._opacity);
      canvas.drawRect(Rect.fromLTWH(0, i * pitch, cell, cell), _paint);
    }
  }

  @override
  bool shouldRepaint(_MeterPainter old) => old.state != state;
}
