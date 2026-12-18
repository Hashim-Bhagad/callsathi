/// Shared pieces of the pixel interaction language (BRAND "Motion"): when to
/// hold still, which press counts as a control, and the heat ramp the pixel
/// field cools along.
///
/// Every effect in this folder is one CustomPainter driven by one Ticker that
/// runs only while something is lit, so nothing animates while the app is
/// idle and `pumpAndSettle` always settles. A ticker gets no frames while the
/// app is in the background (the scheduler stops them) or its route is
/// covered (TickerMode), so a hidden effect costs nothing.
library;

import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';
import '../motion_gate.dart';

abstract final class PixelMotion {
  /// The motion gate ([reducedEffects]: reduced motion, a screen reader,
  /// battery saver, a call under way): draw still frames only, and skip
  /// anything that is pure motion.
  static bool still(BuildContext context) => reducedEffects(context);

  /// True when [position] (global) lands on an enabled control: a button,
  /// list row, chip, switch or tab. Every enabled Material control offers a
  /// tap to TalkBack (InkWell through its Semantics, toggles through their
  /// gesture detector); a disabled one drops it. Hit testing is read-only.
  static bool isControlAt(Offset position, int viewId) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, viewId);
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderSemanticsAnnotations && target.properties.onTap != null) return true;
      if (target is RenderSemanticsGestureHandler && target.onTap != null) return true;
    }
    return false;
  }

  /// True when [position] (global) lands on an enabled control inside a
  /// [CommitBurst]: a commitment action (Save, Confirm, Ask), not a row,
  /// chip, tab or switch. The hit path runs from the leaf up, so the control
  /// must sit under the marker.
  static bool isCommitAt(Offset position, int viewId) {
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, viewId);
    var control = false;
    for (final entry in result.path) {
      final target = entry.target;
      if (target is RenderSemanticsAnnotations && target.properties.onTap != null) control = true;
      if (target is RenderSemanticsGestureHandler && target.onTap != null) control = true;
      if (target is RenderMetaData && identical(target.metaData, CommitBurst.tag)) return control;
    }
    return false;
  }

  /// The heat ramp, cold to hot: a deep orange ember, the hot amber, amber,
  /// then pale gold where the thumb is. Red means danger everywhere else in
  /// the app, so the ramp stops at orange.
  static final List<Color> heatRamp = _ramp();

  static List<Color> _ramp() {
    const amber = Palette.amber500;
    const hot = Palette.amber600;
    final gold = Color.lerp(amber, Palette.paper, 0.45)!;
    final ember = Color.from(alpha: 1, red: hot.r * 0.78, green: hot.g * 0.78, blue: hot.b * 0.78);
    final stops = <(double, Color)>[(0, ember), (0.3, hot), (0.62, amber), (1, gold)];
    return List.generate(32, (k) {
      final v = k / 31;
      var j = 0;
      while (j < stops.length - 2 && v > stops[j + 1].$1) {
        j++;
      }
      final (a, ca) = stops[j];
      final (b, cb) = stops[j + 1];
      return Color.lerp(ca, cb, ((v - a) / (b - a)).clamp(0.0, 1.0))!;
    }, growable: false);
  }

  /// A colour from the ramp for heat [v] in [0, 1].
  static Color heat(double v) => heatRamp[(v.clamp(0.0, 1.0) * 31).round()];

  /// Snaps [v] (logical pixels) to the physical pixel grid so squares stay crisp.
  static double snap(double v, double dpr) => (v * dpr).roundToDouble() / dpr;

  /// Frame-rate independent exponential approach of [from] to [to].
  static double approach(double from, double to, double rate, double dt) =>
      from + (to - from) * (1 - math.exp(-dt * rate));
}

/// One Ticker per effect, started by [wake] and stopped as soon as [advance]
/// reports that nothing is lit. Paint through [frame] (a painter's
/// `repaint`), so only the effect's own layer repaints.
mixin PixelTicker<T extends StatefulWidget> on SingleTickerProviderStateMixin<T> {
  late final Ticker _pixelTicker = createTicker(_tick);
  Duration _prev = Duration.zero;

  /// Bumped once per frame while running.
  final ValueNotifier<int> frame = ValueNotifier<int>(0);

  /// Moves the effect on by [dt] seconds. False when it has finished.
  bool advance(double dt);

  bool get running => _pixelTicker.isActive;

  void wake() {
    if (_pixelTicker.isActive) return;
    _prev = Duration.zero;
    _pixelTicker.start();
  }

  void sleep() {
    if (_pixelTicker.isActive) _pixelTicker.stop();
  }

  /// Real seconds since the last frame (at most 1 s). Timelines that must
  /// end on time (the launch, a stamp) run on this, so a slow phone drops
  /// frames, never the ending.
  double wallDt = 0;

  void _tick(Duration elapsed) {
    final step = (elapsed - _prev).inMicroseconds / 1e6;
    _prev = elapsed;
    wallDt = step <= 0 ? 1 / 60 : math.min(step, 1.0);
    // Easing and physics move on by at most 50 ms a frame, so a dropped
    // frame (or the app coming back) never makes them jump.
    final alive = advance(step <= 0 ? 1 / 60 : math.min(step, 0.05));
    frame.value++;
    if (!alive) _pixelTicker.stop();
  }

  @override
  void dispose() {
    _pixelTicker.dispose();
    frame.dispose();
    super.dispose();
  }
}

/// Marks [child] (a button) as a commitment action: a tap on it throws the
/// pixel burst. Everything else taps plainly (BRAND "Motion": delight only
/// on the rare action that commits something).
class CommitBurst extends StatelessWidget {
  const CommitBurst({super.key, required this.child});
  final Widget child;

  /// What [PixelMotion.isCommitAt] looks for in the hit path.
  static final Object tag = Object();

  @override
  Widget build(BuildContext context) => MetaData(metaData: tag, behavior: HitTestBehavior.deferToChild, child: child);
}
