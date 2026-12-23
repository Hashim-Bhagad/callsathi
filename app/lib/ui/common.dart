/// Small shared building blocks: eyebrow labels, pressed scale, tags, the
/// logo, film grain and section cards.
library;

import 'dart:math' as math;

import 'package:flutter_svg/flutter_svg.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'kit.dart' show SampleScope;
import 'pixel/pixel_field.dart';
import 'pixel/pixel_motion.dart' show CommitBurst;

export 'kit.dart';
// Screens mark their own commitment buttons (Save, Confirm) with it.
export 'pixel/pixel_motion.dart' show CommitBurst;

/// The label style: Geist Mono 11, tracked, uppercase, grey-500.
class Eyebrow extends StatelessWidget {
  const Eyebrow(this.text, {super.key, this.color, this.trailing});
  final String text;
  final Color? color;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final label = Text(text.toUpperCase(), style: CsType.of(context).label.copyWith(color: color));
    if (trailing == null) return label;
    return Row(children: [Expanded(child: label), trailing!]);
  }
}

/// Shrinks its child to 0.97 while pressed (BRAND "Touch"). Wraps stock
/// buttons and tappable cards; it does not handle the tap itself.
class PressScale extends StatefulWidget {
  const PressScale({super.key, required this.child, this.enabled = true});
  final Widget child;
  final bool enabled;

  @override
  State<PressScale> createState() => _PressScaleState();
}

class _PressScaleState extends State<PressScale> {
  bool _down = false;

  void _set(bool v) {
    if (widget.enabled && _down != v) setState(() => _down = v);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? Shape.pressedScale : 1,
        duration: reduce ? Duration.zero : Motion.press,
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// The one filled amber action of a screen, with the pressed scale and the
/// pixel burst of a commitment action ([CommitBurst]).
/// [busy] shows a small spinner and blocks taps while work runs.
class PrimaryAction extends StatelessWidget {
  const PrimaryAction({super.key, required this.label, required this.onPressed, this.icon, this.expand = true, this.busy = false});
  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool expand;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final tap = busy ? null : onPressed;
    final Widget button;
    if (busy) {
      button = FilledButton.icon(
        onPressed: null,
        icon: const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Palette.grey500)),
        label: Text(label),
      );
    } else if (icon == null) {
      button = FilledButton(onPressed: tap, child: Text(label));
    } else {
      button = FilledButton.icon(onPressed: tap, icon: Icon(icon, size: 18), label: Text(label));
    }
    return PressScale(
      enabled: tap != null,
      child: CommitBurst(child: expand ? SizedBox(width: double.infinity, child: button) : button),
    );
  }
}

/// A small outlined tag in mono caps: "SAMPLE", "REPLAY", "UNVERIFIED".
class Tag extends StatelessWidget {
  const Tag(this.text, {super.key, this.color = Palette.grey500, this.icon, this.caps = true}) : _sample = false;
  const Tag._sample({super.key}) : text = 'Sample', color = Palette.grey500, icon = null, caps = true, _sample = true;
  final String text;
  final Color color;
  final IconData? icon;

  /// Off for text with a unit in it ("69 ms").
  final bool caps;

  final bool _sample;

  /// Every seeded item says so (user story 98). Where the screen's title
  /// already carries the tag ([SampleScope]), the row does not repeat it.
  const Tag.sample({Key? key}) : this._sample(key: key);

  /// Every replayed call says so.
  const Tag.replay({Key? key}) : this('REPLAY', key: key, color: Palette.paper, icon: Icons.replay);

  @override
  Widget build(BuildContext context) {
    if (_sample && SampleScope.labelledIn(context)) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      // One line: with very large text it ends in "...", never spills over
      // its neighbours (test/accessibility_test.dart, 200% text).
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        if (icon != null) ...[Icon(icon, size: 11, color: color), const SizedBox(width: 3)],
        Flexible(
          child: Text(
            caps ? text.toUpperCase() : text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: CsType.of(context).label.copyWith(color: color, fontSize: 10, letterSpacing: 0.8),
          ),
        ),
      ]),
    );
  }
}

/// A raised ink-1 card with a hairline and 16 px padding.
class SectionCard extends StatelessWidget {
  const SectionCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap, this.color});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final card = Card(
      color: color,
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
    return onTap == null ? card : PressScale(child: card);
  }
}

/// A small "working" mark: a spinner, or with animations off (reduced
/// motion) a still hourglass, the way [InfoBanner] shows a busy line.
class BusyMark extends StatelessWidget {
  const BusyMark({super.key, this.size = 18, this.color, this.semanticsLabel});
  final double size;
  final Color? color;
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return SizedBox.square(
      dimension: size,
      child: still
          ? Icon(Icons.hourglass_top, size: size, color: color, semanticLabel: semanticsLabel)
          : Padding(
              padding: EdgeInsets.all(size / 12),
              child: CircularProgressIndicator(strokeWidth: 2, color: color, semanticsLabel: semanticsLabel),
            ),
    );
  }
}

/// The pixel-bar mark, optionally with the word mark.
class CallSathiLogo extends StatelessWidget {
  const CallSathiLogo({super.key, this.size = 28, this.withWordmark = false});
  final double size;
  final bool withWordmark;

  @override
  Widget build(BuildContext context) {
    // Beside the word mark the picture is decoration: TalkBack reads
    // "CallSathi" once, from the text.
    final mark = SvgPicture.asset(
      'assets/logo/callsathi-mark.svg',
      width: size,
      height: size,
      semanticsLabel: withWordmark ? null : 'CallSathi',
      excludeFromSemantics: withWordmark,
    );
    if (!withWordmark) return mark;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      mark,
      const SizedBox(width: 8),
      // At the largest font sizes the app bar actions leave little room:
      // the word mark fades out rather than overflowing.
      Flexible(
        child: Text('CallSathi',
            maxLines: 1, softWrap: false, overflow: TextOverflow.fade, style: Theme.of(context).textTheme.titleLarge),
      ),
    ]);
  }
}

/// Subtle static noise at about 12% opacity, for large hero surfaces only.
class FilmGrain extends StatelessWidget {
  const FilmGrain({super.key, this.opacity = 0.12});
  final double opacity;

  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _GrainPainter(opacity), size: Size.infinite)));
}

class _GrainPainter extends CustomPainter {
  _GrainPainter(this.opacity);
  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final rnd = math.Random(7);
    final light = Paint()..color = Colors.white.withValues(alpha: opacity * 0.6);
    final dark = Paint()..color = Colors.black.withValues(alpha: opacity);
    final count = (size.width * size.height / 90).clamp(0, 9000).toInt();
    for (var i = 0; i < count; i++) {
      final o = Offset(rnd.nextDouble() * size.width, rnd.nextDouble() * size.height);
      canvas.drawRect(Rect.fromCenter(center: o, width: 1, height: 1), i.isEven ? light : dark);
    }
  }

  @override
  bool shouldRepaint(_GrainPainter old) => old.opacity != opacity;
}

/// Empty and error states: one line of what happened and what to do.
/// [sonar] puts the pixel field behind a screen that is empty because
/// nothing has happened yet (no calls, no Promises, no Notes), never behind
/// an error.
class EmptyState extends StatelessWidget {
  const EmptyState({
    super.key,
    required this.title,
    this.body,
    this.icon = Icons.inbox_outlined,
    this.action,
    this.sonar = false,
  });
  final String title;
  final String? body;
  final IconData icon;
  final Widget? action;
  final bool sonar;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final state = Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 32, color: Palette.grey500),
          const SizedBox(height: 12),
          Text(title, style: t.titleMedium, textAlign: TextAlign.center),
          if (body != null) ...[
            const SizedBox(height: 6),
            Text(body!, style: t.bodyMedium?.copyWith(color: Palette.grey500), textAlign: TextAlign.center),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ]),
      ),
    );
    return sonar ? PixelField(child: state) : state;
  }
}

/// Owns a dialog's text controllers and disposes them with the dialog.
/// Disposing them when `showDialog` returns is too early: the dialog still
/// rebuilds its fields while it animates closed.
class DisposeWith extends StatefulWidget {
  const DisposeWith({super.key, required this.controllers, required this.child});
  final List<ChangeNotifier> controllers;
  final Widget child;

  @override
  State<DisposeWith> createState() => _DisposeWithState();
}

class _DisposeWithState extends State<DisposeWith> {
  @override
  void dispose() {
    for (final c in widget.controllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
