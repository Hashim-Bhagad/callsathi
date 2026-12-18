/// The launch moment, once per cold start, after the native splash: the
/// pixel grid listens (a live meter), checks (a shield) and lands on the
/// CallSathi mark. Then the black breaks into cells that clear outward from
/// the centre, so the app underneath arrives through the same pixels. About
/// 2.4 s; any tap skips it. Reduced motion and screen readers never see it.
///
/// Shown only when [enabled], which only `main()` sets (see
/// `launchIntroProvider`), so widget tests never meet it. The app builds and
/// loads underneath the whole time.
library;

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'pixel_morph.dart';
import 'pixel_motion.dart';

/// True only on the real start path (`main()`), so tests never see the intro.
final launchIntroProvider = Provider<bool>((_) => false);

class LaunchIntro extends StatefulWidget {
  const LaunchIntro({super.key, required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  /// Played in this process already: a rebuilt app never shows it twice.
  static bool played = false;

  @override
  State<LaunchIntro> createState() => _LaunchIntroState();
}

enum _Stage { card, dissolving, gone }

class _LaunchIntroState extends State<LaunchIntro> {
  _Stage _stage = _Stage.gone;
  MorphPhase _phase = MorphPhase.wave;
  Timer? _safety;
  bool _decided = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_decided) return;
    _decided = true;
    if (!widget.enabled || LaunchIntro.played || PixelMotion.still(context)) return;
    LaunchIntro.played = true;
    _stage = _Stage.card;
    // If frames never come (the app went to the background at once), the
    // card still goes.
    _safety = Timer(const Duration(milliseconds: 3200), _finish);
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
        if (!card) Positioned.fill(child: _Dissolve(onEnd: () => setState(() => _stage = _Stage.gone))),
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
                        PixelMorph(size: 132, onPhase: (p) => setState(() => _phase = p), onDone: _finish),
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
  const _Dissolve({required this.onEnd});
  final VoidCallback onEnd;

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
    _t += wallDt;
    // The last cell clears at most 0.58 s in.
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
