/// A pixel field behind the main tabs, in the same pixel language as the
/// voice meter. Cells light under the thumb, including while it drags a
/// list, and cool along the brand ramp: pale gold where the thumb is, then
/// amber, then a deep orange ember as they fade. A tap on empty space sends
/// out a sonar ping: two stepped rings of cells that spread from the finger
/// like a voice leaving a speaker.
///
/// It paints between the page colour and the tab's content (the tabs'
/// Scaffolds are made see-through inside it; cards and app bars stay
/// opaque), runs only while something is lit, and stays off for reduced
/// motion and screen readers. Pointers are only watched, never taken.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import 'pixel_motion.dart';

class PixelField extends StatefulWidget {
  const PixelField({super.key, required this.child});
  final Widget child;

  @override
  State<PixelField> createState() => PixelFieldState();
}

class _Ping {
  _Ping(this.x, this.y, this.delay, this.strength);
  final double x, y, delay, strength;
  double age = 0;
}

/// Public for tests: [litCells] and [pings].
class PixelFieldState extends State<PixelField> with SingleTickerProviderStateMixin, PixelTicker {
  static const cell = 14.0;
  static const gap = 3.0;
  static const pingLife = 1.05;
  static const pingSpeed = 560.0;

  int _cols = 0, _rows = 0;
  Size _size = Size.zero;
  Float32List _heat = Float32List(0);

  /// Per-cell cooling: trail cells linger, ping cells cool fast so the ring
  /// stays a ring.
  Float32List _rate = Float32List(0);
  final _lit = <int>{};
  final _pings = <_Ping>[];
  final _rnd = math.Random();

  int? _pointer;
  Offset? _downAt;
  Duration _downTime = Duration.zero;
  bool _downOnControl = false;
  Offset? _last;
  final _clock = Stopwatch()..start();

  int get litCells => _lit.length;
  int get pings => _pings.length;

  void _layout(Size size) {
    if (size == _size) return;
    _size = size;
    _cols = (size.width / cell).ceil();
    _rows = (size.height / cell).ceil();
    _heat = Float32List(_cols * _rows);
    _rate = Float32List(_cols * _rows);
    _lit.clear();
  }

  void _lightCell(int c, int r, double amount, [double cool = 0.92]) {
    if (c < 0 || r < 0 || c >= _cols || r >= _rows) return;
    final i = r * _cols + c;
    // A trail passing over a ping cell keeps the slower cooling.
    _rate[i] = _heat[i] > 0.02 ? math.max(_rate[i], cool) : cool;
    _heat[i] = math.min(1, _heat[i] + amount);
    _lit.add(i);
  }

  void _light(Offset p, double amount) {
    final c = (p.dx / cell).floor(), r = (p.dy / cell).floor();
    for (var dy = -1; dy <= 1; dy++) {
      for (var dx = -1; dx <= 1; dx++) {
        final falloff = dx == 0 && dy == 0 ? 1.0 : (dx != 0 && dy != 0 ? 0.25 : 0.45);
        _lightCell(c + dx, r + dy, amount * falloff * (0.6 + _rnd.nextDouble() * 0.4));
      }
    }
  }

  void _stroke(Offset p, double amount) {
    final last = _last;
    if (last != null) {
      final dist = (p - last).distance;
      final steps = math.min(24, (dist / (cell * 0.75)).ceil());
      for (var s = 1; s <= steps; s++) {
        _light(Offset.lerp(last, p, s / steps)!, amount);
      }
    } else {
      _light(p, amount);
    }
    _last = p;
    wake();
  }

  /// A ring of cells at radius [rad], one sample per cell of circumference.
  void _ring(double x, double y, double rad, double amount) {
    final n = math.max(8, (math.pi * 2 * rad / (cell * 0.9)).ceil());
    int? prev;
    for (var k = 0; k < n; k++) {
      final a = k / n * math.pi * 2;
      final c = ((x + math.cos(a) * rad) / cell).floor(), r = ((y + math.sin(a) * rad) / cell).floor();
      final key = r * _cols + c;
      if (key == prev) continue;
      prev = key;
      _lightCell(c, r, amount * (0.75 + _rnd.nextDouble() * 0.25), 0.8);
    }
  }

  /// Sends a ping and its softer echo from [p] (local).
  void ping(Offset p) {
    if (PixelMotion.still(context)) return;
    _pings
      ..add(_Ping(p.dx, p.dy, 0, 1))
      ..add(_Ping(p.dx, p.dy, 0.16, 0.55));
    if (_pings.length > 8) _pings.removeRange(0, _pings.length - 8);
    wake();
  }

  @override
  bool advance(double dt) {
    for (var k = _pings.length - 1; k >= 0; k--) {
      final p = _pings[k];
      p.age += dt;
      final t = p.age - p.delay;
      if (t < 0) continue;
      if (t >= pingLife) {
        _pings.removeAt(k);
        continue;
      }
      final q = t / pingLife;
      final rad = 6 + pingSpeed * pingLife * (1 - math.pow(1 - q, 3)) * 0.55;
      _ring(p.x, p.y, rad, p.strength * math.pow(1 - q, 1.2) * dt * 30);
    }
    // Frame-rate independent cooling, so 120 Hz phones fade at the same speed.
    final k = dt * 60;
    _lit.removeWhere((i) {
      final v = _heat[i] *= math.pow(_rate[i], k);
      if (v < 0.02) {
        _heat[i] = 0;
        return true;
      }
      return false;
    });
    return _lit.isNotEmpty || _pings.isNotEmpty;
  }

  bool get _off => PixelMotion.still(context);

  void _onDown(PointerDownEvent e) {
    if (_off || e.kind == PointerDeviceKind.mouse) return;
    if (_pointer != null) {
      // A second finger: a pinch, not a trail.
      _pointer = null;
      _last = null;
      return;
    }
    _pointer = e.pointer;
    _downAt = e.localPosition;
    _downTime = _clock.elapsed;
    _downOnControl = PixelMotion.isControlAt(e.position, e.viewId);
    _last = null;
    if (!_downOnControl) _stroke(e.localPosition, 0.35);
  }

  void _onMove(PointerMoveEvent e) {
    if (e.pointer != _pointer || _off) return;
    // Keeps lighting while the list scrolls under the thumb.
    _stroke(e.localPosition, 0.42);
  }

  void _onUp(PointerUpEvent e) {
    if (e.pointer != _pointer) return;
    final at = _downAt;
    if (at != null && !_downOnControl && !_off) {
      final moved = (e.localPosition - at).distance;
      if (moved < 12 && _clock.elapsed - _downTime < const Duration(milliseconds: 400)) ping(e.localPosition);
    }
    _pointer = null;
    _downAt = null;
    _last = null;
  }

  void _onCancel(PointerCancelEvent e) {
    if (e.pointer != _pointer) return;
    _pointer = null;
    _downAt = null;
    _last = null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Reduced motion: no layer at all, and the tabs keep their own
    // backgrounds, so the screen is exactly what it was without the field.
    final still = PixelMotion.still(context);
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onCancel,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (!still)
            IgnorePointer(
              child: ExcludeSemantics(
                child: RepaintBoundary(
                  child: LayoutBuilder(
                    builder: (context, box) {
                      _layout(box.biggest);
                      return CustomPaint(size: box.biggest, painter: _FieldPainter(this));
                    },
                  ),
                ),
              ),
            ),
          // The tabs' own backgrounds step aside so the field shows between
          // the rows; the page colour is painted under it by the shell. The
          // key keeps the tabs' state when reduced motion is switched.
          Theme(
            key: const ValueKey('pixelFieldContent'),
            data: still ? theme : theme.copyWith(scaffoldBackgroundColor: Colors.transparent),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class _FieldPainter extends CustomPainter {
  _FieldPainter(this.state) : super(repaint: state.frame);
  final PixelFieldState state;
  final _paint = Paint()..isAntiAlias = false;

  @override
  void paint(Canvas canvas, Size size) {
    final s = state;
    if (s._lit.isEmpty) return;
    const cell = PixelFieldState.cell, gap = PixelFieldState.gap;
    for (final i in s._lit) {
      final v = s._heat[i];
      // Quieter than the website: text sits on top of it here.
      _paint.color = PixelMotion.heat(v).withValues(alpha: 0.12 + v * 0.4);
      canvas.drawRect(
        Rect.fromLTWH((i % s._cols) * cell + gap / 2, (i ~/ s._cols) * cell + gap / 2, cell - gap, cell - gap),
        _paint,
      );
    }
  }

  @override
  bool shouldRepaint(_FieldPainter old) => old.state != state;
}
