/// Press feedback in the app's own material: a tap on a control throws a few
/// square pixels out of the touch point and leaves a stepped ring, like one
/// tick of the meter, with a light haptic. One painter over the whole app,
/// drawn only while something is in flight (about 350 ms).
///
/// It watches pointers through a translucent [Listener] and draws under an
/// [IgnorePointer], so it never takes a tap from the control underneath.
/// It fires on the tap (pointer up without a drag), so scrolling a list of
/// rows throws nothing. Reduced motion and screen readers get the haptic
/// only.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart' show PointerDeviceKind, kPrimaryButton, kTouchSlop;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';
import 'pixel_motion.dart';

class TapBurst extends StatefulWidget {
  const TapBurst({super.key, required this.child, this.haptics = true});
  final Widget child;

  /// A selection click on each tap of a control.
  final bool haptics;

  @override
  State<TapBurst> createState() => TapBurstState();
}

class _Bit {
  _Bit(this.x, this.y, this.vx, this.vy, this.size, this.color, this.life);
  double x, y, vx, vy;
  final double size;
  final int color;
  final double life;
  double age = 0;
}

class _Ring {
  _Ring(this.x, this.y);
  final double x, y;
  double age = 0;
}

class _Down {
  _Down(this.position, this.at, this.control);
  final Offset position;
  final Duration at;
  final bool control;
}

/// Public for tests: [burstAt] and [inFlight].
class TapBurstState extends State<TapBurst> with SingleTickerProviderStateMixin, PixelTicker {
  static const ringLife = 0.36;
  static const ringFrom = 6.0;
  static const ringTo = 26.0;
  static const maxBits = 40;

  final _bits = <_Bit>[];
  final _rings = <_Ring>[];
  final _downs = <int, _Down>{};
  final _rnd = math.Random();
  final _stopwatch = Stopwatch()..start();

  /// Something is still on screen.
  bool get inFlight => _bits.isNotEmpty || _rings.isNotEmpty;

  /// Throws one burst at [p] (local to this widget).
  void burstAt(Offset p) {
    if (PixelMotion.still(context)) return;
    for (var i = 0; i < 8; i++) {
      final a = _rnd.nextDouble() * math.pi * 2;
      final v = 110 + _rnd.nextDouble() * 190;
      _bits.add(
        _Bit(
          p.dx,
          p.dy,
          math.cos(a) * v,
          math.sin(a) * v - 60,
          3 + _rnd.nextInt(3).toDouble(),
          i % 5 == 4 ? 2 : (i % 3 == 0 ? 1 : 0),
          0.26 + _rnd.nextDouble() * 0.16,
        ),
      );
    }
    if (_bits.length > maxBits) _bits.removeRange(0, _bits.length - maxBits);
    _rings.add(_Ring(p.dx, p.dy));
    if (_rings.length > 4) _rings.removeAt(0);
    wake();
  }

  @override
  bool advance(double dt) {
    for (var i = _bits.length - 1; i >= 0; i--) {
      final b = _bits[i];
      b.age += dt;
      if (b.age >= b.life) {
        _bits.removeAt(i);
        continue;
      }
      final drag = math.pow(0.9, dt * 60).toDouble();
      b.vx *= drag;
      b.vy = b.vy * drag + 520 * dt;
      b.x += b.vx * dt;
      b.y += b.vy * dt;
    }
    for (var i = _rings.length - 1; i >= 0; i--) {
      _rings[i].age += dt;
      if (_rings[i].age >= ringLife) _rings.removeAt(i);
    }
    return inFlight;
  }

  void _onDown(PointerDownEvent e) {
    if (e.kind == PointerDeviceKind.mouse && e.buttons != kPrimaryButton) return;
    _downs[e.pointer] = _Down(e.localPosition, _stopwatch.elapsed, PixelMotion.isControlAt(e.position, e.viewId));
  }

  void _onUp(PointerUpEvent e) {
    final d = _downs.remove(e.pointer);
    if (d == null || !d.control) return;
    // A tap, not a drag or a long hold.
    if ((e.localPosition - d.position).distance > kTouchSlop) return;
    if (_stopwatch.elapsed - d.at > const Duration(milliseconds: 600)) return;
    if (widget.haptics) unawaited(HapticFeedback.selectionClick().onError((_, _) {}));
    burstAt(d.position);
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerUp: _onUp,
      onPointerCancel: (e) => _downs.remove(e.pointer),
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          // Reduced motion: no layer at all.
          if (!PixelMotion.still(context))
            Positioned.fill(
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: RepaintBoundary(child: CustomPaint(painter: _BurstPainter(this, dpr))),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _BurstPainter extends CustomPainter {
  _BurstPainter(this.state, this.dpr) : super(repaint: state.frame);
  final TapBurstState state;
  final double dpr;
  final _paint = Paint()..isAntiAlias = false;

  static const _colors = [Palette.amber500, Palette.amber600, Palette.paper];

  @override
  void paint(Canvas canvas, Size size) {
    if (!state.inFlight) return;
    for (final b in state._bits) {
      final k = 1 - b.age / b.life;
      final s = math.max(1.0, (b.size * (0.5 + 0.5 * k)).roundToDouble());
      _paint.color = _colors[b.color].withValues(alpha: k);
      canvas.drawRect(
        Rect.fromLTWH(PixelMotion.snap(b.x - s / 2, dpr), PixelMotion.snap(b.y - s / 2, dpr), s, s),
        _paint,
      );
    }
    for (final r in state._rings) {
      final p = r.age / TapBurstState.ringLife;
      final eased = 1 - math.pow(1 - p, 3);
      final rad = TapBurstState.ringFrom + (TapBurstState.ringTo - TapBurstState.ringFrom) * eased;
      // A ring of 16 square cells, stepped like the meter.
      _paint.color = Palette.amber500.withValues(alpha: 0.7 * (1 - p));
      for (var k = 0; k < 16; k++) {
        final a = k / 16 * math.pi * 2;
        canvas.drawRect(
          Rect.fromLTWH(
            PixelMotion.snap(r.x + math.cos(a) * rad - 1.5, dpr),
            PixelMotion.snap(r.y + math.sin(a) * rad - 1.5, dpr),
            3,
            3,
          ),
          _paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_BurstPainter old) => old.state != state || old.dpr != dpr;
}
