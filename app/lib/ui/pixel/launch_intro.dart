/// The launch moment after the native splash, on a cold start only.
///
/// - [LaunchIntroMode.full], the very first launch (into onboarding): the
///   pixel grid listens (a live meter), checks (a shield) and lands on the
///   CallSathi mark, then the black breaks into cells that clear outward
///   from the centre. About 2.4 s; any tap skips it.
/// - [LaunchIntroMode.short], every later cold start: the mark, then the
///   same dissolve, faster. Under 700 ms; a tap skips it too.
/// - Never on a warm resume (the app is already built), a notification or
///   widget tap, an overlay link, with battery saver on, or during a call
///   (see [LaunchIntro.coldStartMode] and the motion gate).
///
/// Only `main()` sets the mode (see `launchIntroProvider`), so widget tests
/// never meet it. The app builds and loads underneath the whole time.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../data/providers.dart' show ProfileKeys;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'pixel_morph.dart';
import 'pixel_motion.dart';

enum LaunchIntroMode { none, short, full }

/// Set only on the real start path (`main()`), so tests never see the intro.
final launchIntroProvider = Provider<LaunchIntroMode>((_) => LaunchIntroMode.none);

class LaunchIntro extends StatefulWidget {
  const LaunchIntro({super.key, required this.mode, required this.child, this.onFullShown});
  final LaunchIntroMode mode;
  final Widget child;

  /// The full intro started: the caller stores [seenKey], so it is never
  /// played at full length again.
  final VoidCallback? onFullShown;

  /// Played in this process already: a rebuilt app never shows it twice.
  static bool played = false;

  /// Settings key: the full intro has been shown once on this phone.
  static const seenKey = 'launch_intro_seen';

  /// The short intro, from first frame to the app, at most this long.
  static const shortBudget = Duration(milliseconds: 700);

  /// Which intro a cold start gets. [linked]: opened by a notification,
  /// widget or overlay link. [powerSave] reads battery saver (false when it
  /// cannot). A call under way, reduced motion and a screen reader are
  /// checked again on the first frame (the motion gate).
  static Future<LaunchIntroMode> coldStartMode(
    SharedPreferences prefs, {
    required bool linked,
    required Future<bool> Function() powerSave,
  }) async {
    if (linked) return LaunchIntroMode.none;
    bool saver;
    try {
      saver = await powerSave();
    } on Exception {
      saver = false;
    }
    if (saver) return LaunchIntroMode.none;
    final seen = prefs.getBool(seenKey) ?? false;
    final onboarded = prefs.getBool(ProfileKeys.onboarded) ?? false;
    return !seen && !onboarded ? LaunchIntroMode.full : LaunchIntroMode.short;
  }

  @override
  State<LaunchIntro> createState() => _LaunchIntroState();
}

enum _Stage { card, dissolving, gone }

class _LaunchIntroState extends State<LaunchIntro> {
  _Stage _stage = _Stage.gone;
  MorphPhase _phase = MorphPhase.wave;
  Timer? _safety;
  bool _decided = false;
  bool _full = false;

  /// The short intro holds the mark this long before it dissolves.
  static const _shortHold = Duration(milliseconds: 100);

  /// The short dissolve runs this much faster than the full one (0.6 s).
  static const _shortSpeed = 1.3;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) {
      // The gate closed while the card was up (a call came in, battery
      // saver came on): the app, at once.
      if (_stage == _Stage.card && PixelMotion.still(context)) {
        _safety?.cancel();
        _stage = _Stage.gone;
      }
      return;
    }
    _decided = true;
    if (widget.mode == LaunchIntroMode.none || LaunchIntro.played || PixelMotion.still(context)) return;
    LaunchIntro.played = true;
    _full = widget.mode == LaunchIntroMode.full;
    _stage = _Stage.card;
    if (_full) {
      _phase = MorphPhase.wave;
      widget.onFullShown?.call();
      // If frames never come (the app went to the background at once), the
      // card still goes.
      _safety = Timer(const Duration(milliseconds: 3200), _finish);
    } else {
      _phase = MorphPhase.mark;
      _safety = Timer(_shortHold, _finish);
    }
  }

  void _finish() {
    _safety?.cancel();
    if (!mounted || _stage != _Stage.card) return;
    setState(() => _stage = PixelMotion.still(context) ? _Stage.gone : _Stage.dissolving);
  }

  @override
  void dispose() {
    _safety?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The app keeps its place in the tree in every stage, so nothing under it
    // is rebuilt from scratch when the card goes.
    if (_stage == _Stage.gone) return Stack(fit: StackFit.expand, children: [widget.child]);
    final t = Theme.of(context).textTheme;
    final label = switch (_phase) {
      MorphPhase.wave => Text('LISTENING', style: CsType.of(context).label.copyWith(letterSpacing: 1.2)),
      MorphPhase.shield => Text('CHECKING THE VOICE', style: CsType.of(context).label.copyWith(letterSpacing: 1.2)),
      MorphPhase.mark => Text('CallSathi', style: t.titleLarge),
    };
    final card = _stage == _Stage.card;
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (!card)
          Positioned.fill(
            child: _Dissolve(
              speed: _full ? 1 : _shortSpeed,
              onEnd: () => setState(() => _stage = _Stage.gone),
            ),
          ),
        IgnorePointer(
          ignoring: !card,
          child: AnimatedOpacity(
            opacity: card ? 1 : 0,
            duration: Motion.quick,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (_) => _finish(),
              child: ExcludeSemantics(
                // Above the Navigator there is no Material: this one gives the
                // label its text style.
                child: Material(
                  color: Palette.ink0,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _full
                            ? PixelMorph(size: 132, onPhase: (p) => setState(() => _phase = p), onDone: _finish)
                            : const PixelMorph(size: 132, still: true),
                        const SizedBox(height: Space.xxxl),
                        SizedBox(
                          height: 28,
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 180),
                            transitionBuilder: (child, a) => FadeTransition(
                              opacity: a,
                              child: SlideTransition(
                                position: Tween(begin: const Offset(0, 0.2), end: Offset.zero).animate(a),
                                child: child,
                              ),
                            ),
                            child: KeyedSubtree(
                              key: ValueKey(_phase),
                              child: Center(child: label),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The black breaking into 44 dp cells that clear outward from the centre;
/// the front of the wave lights a thin amber cell before it clears.
class _Dissolve extends StatefulWidget {
  const _Dissolve({required this.onEnd, this.speed = 1});
  final VoidCallback onEnd;

  /// Faster than 1 for the short intro.
  final double speed;

  @override
  State<_Dissolve> createState() => _DissolveState();
}

class _DissolveState extends State<_Dissolve> with SingleTickerProviderStateMixin, PixelTicker {
  static const cell = 44.0;
  double _t = 0;
  List<double> _at = const [];
  int _cols = 0;
  Size _size = Size.zero;
  bool _ended = false;

  @override
  void initState() {
    super.initState();
    wake();
  }

  void _layout(Size size) {
    if (size == _size) return;
    _size = size;
    _cols = (size.width / cell).ceil();
    final rows = (size.height / cell).ceil();
    final cx = _cols / 2, cy = rows / 2;
    final far = math.sqrt(cx * cx + cy * cy);
    final rnd = math.Random(3);
    _at = [
      for (var r = 0; r < rows; r++)
        for (var c = 0; c < _cols; c++)
          0.04 +
              math.sqrt(math.pow(c + 0.5 - cx, 2) + math.pow(r + 0.5 - cy, 2)) / far * 0.42 +
              rnd.nextDouble() * 0.12,
    ];
  }

  @override
  bool advance(double dt) {
    _t += wallDt * widget.speed;
    // The last cell clears at most 0.58 s in (at speed 1).
    if (_t > 0.6 && !_ended) {
      _ended = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onEnd();
      });
    }
    return !_ended;
  }

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: ExcludeSemantics(
      child: LayoutBuilder(
        builder: (context, box) {
          _layout(box.biggest);
          return CustomPaint(size: box.biggest, painter: _DissolvePainter(this));
        },
      ),
    ),
  );
}

class _DissolvePainter extends CustomPainter {
  _DissolvePainter(this.state) : super(repaint: state.frame);
  final _DissolveState state;
  final _bg = Paint()..color = Palette.ink0;
  final _front = Paint();

  @override
  void paint(Canvas canvas, Size size) {
    const cell = _DissolveState.cell;
    final s = state;
    for (var i = 0; i < s._at.length; i++) {
      final d = s._at[i] - s._t;
      if (d < 0) continue;
      final x = (i % s._cols) * cell, y = (i ~/ s._cols) * cell;
      canvas.drawRect(Rect.fromLTWH(x, y, cell + 0.5, cell + 0.5), _bg);
      if (d < 0.07) {
        _front.color = Palette.amber500.withValues(alpha: 0.22 * (1 - d / 0.07));
        canvas.drawRect(Rect.fromLTWH(x + 6, y + 6, cell - 12, cell - 12), _front);
      }
    }
  }

  @override
  bool shouldRepaint(_DissolvePainter old) => old.state != state;
}
