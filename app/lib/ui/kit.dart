/// The parts every screen is built from: the title with its one Sample tag,
/// section headings, the Person avatar, the row of equal actions and the
/// key and value line. Use these before making a new layout on a screen.
library;

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'common.dart';

/// Marks everything under it as already labelled Sample by the screen's
/// title, so [Tag.sample] is not repeated on every row. Use it only when
/// every item on the screen is a Sample; a mixed list keeps its row tags.
class SampleScope extends InheritedWidget {
  const SampleScope({super.key, required this.labelled, required super.child});
  final bool labelled;

  static bool labelledIn(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SampleScope>()?.labelled ?? false;

  @override
  bool updateShouldNotify(SampleScope oldWidget) => oldWidget.labelled != labelled;
}

/// The User set clearly bigger text: rows that sit side by side stack, so
/// names and numbers stay whole.
bool largeText(BuildContext context) => MediaQuery.textScalerOf(context).scale(14) > 14 * 1.35;

/// An app bar title, with the pinned "Sample" tag while the screen shows the
/// Sample. The tag stays in view however far the list is scrolled.
class ScreenTitle extends StatelessWidget {
  const ScreenTitle(this.text, {super.key, this.sample = false});
  final String text;
  final bool sample;

  @override
  Widget build(BuildContext context) {
    final title = Text(text, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (!sample) return title;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: title),
        const SizedBox(width: Space.sm + Space.xxs),
        const Tag('Sample', key: Key('sampleTitleTag')),
        // Clear of the screen edge when a long title fills the bar.
        const SizedBox(width: Space.lg),
      ],
    );
  }
}

/// A section heading in sentence case, with an optional quiet count and one
/// action. More room above than below, so it belongs to what follows.
class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.count, this.action, this.top = Space.xxl, this.bottom = Space.sm});
  final String text;
  final int? count;
  final Widget? action;
  final double top;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final heading = Semantics(
      header: true,
      child: Text.rich(
        TextSpan(
          text: text,
          children: [
            if (count != null)
              TextSpan(
                text: '\u2002$count',
                style: CsType.of(context).mono.copyWith(fontSize: 14, color: Palette.grey500),
              ),
          ],
        ),
        style: t.titleMedium?.copyWith(fontWeight: FontWeight.w600, fontVariations: const [FontVariation.weight(600)]),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: top, bottom: bottom),
      child: action == null
          ? heading
          : Row(
              children: [
                Expanded(child: heading),
                action!,
              ],
            ),
    );
  }
}

/// Who a row is about, at a glance. A named Person shows their first letter
/// in the pixel face; a number with no name shows a small pattern made from
/// the number, always the same for that number. [badge] (a trust or reason
/// icon) sits on the corner. Decoration: the row's words say the name.
class PersonAvatar extends StatelessWidget {
  const PersonAvatar({super.key, required this.person, this.size = 40, this.badge, this.badgeColor});

  final PersonRow person;
  final double size;
  final IconData? badge;
  final Color? badgeColor;

  /// The letter to show, or null for a Person known only by number.
  static String? letterOf(PersonRow p) {
    final first = p.name.characters.firstOrNull;
    return first == null || RegExp(r'[+\d]').hasMatch(first) || p.displayName == null ? null : first.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final letter = letterOf(person);
    final seed = person.numbers.firstOrNull ?? '${person.id}';
    final face = DecoratedBox(
      decoration: BoxDecoration(
        // Saved contacts are filled; an Unsaved person is an outline.
        color: person.isSaved ? Palette.ink3 : Palette.ink0,
        borderRadius: BorderRadius.circular(Shape.radius),
        border: Border.all(color: person.isSaved ? Palette.hairline : Palette.ink4),
      ),
      child: SizedBox.square(
        dimension: size,
        child: letter == null
            ? CustomPaint(painter: _PatternPainter(seed))
            : Center(
                child: Text(
                  letter,
                  // Part of a picture with a fixed size: it does not grow
                  // with the text setting. The name beside it does.
                  textScaler: TextScaler.noScaling,
                  style: CsType.of(context).readout.copyWith(fontSize: size * 0.5),
                ),
              ),
      ),
    );
    return ExcludeSemantics(
      child: badge == null
          ? face
          : Stack(
              clipBehavior: Clip.none,
              children: [
                face,
                Positioned(
                  right: -4,
                  bottom: -4,
                  child: DecoratedBox(
                    // The ring in the card's colour cuts it out of the picture.
                    decoration: BoxDecoration(
                      color: Palette.ink4,
                      shape: BoxShape.circle,
                      border: Border.all(color: Palette.ink1, width: 2),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(5),
                      child: Icon(badge, size: size * 0.28, color: badgeColor ?? Palette.paper),
                    ),
                  ),
                ),
              ],
            ),
    );
  }
}

/// A 5 by 5 pattern, mirrored left to right, from the letters of [seed].
class _PatternPainter extends CustomPainter {
  const _PatternPainter(this.seed);
  final String seed;

  @override
  void paint(Canvas canvas, Size size) {
    // FNV-1a: String.hashCode may differ between runs of the app.
    var h = 0x811c9dc5;
    for (final c in seed.codeUnits) {
      h = ((h ^ c) * 0x01000193) & 0xffffffff;
    }
    final inset = size.width * 0.2;
    final step = (size.width - inset * 2) / 5;
    final on = Paint()..color = Palette.grey500;
    for (var y = 0; y < 5; y++) {
      for (var x = 0; x < 3; x++) {
        if ((h >> (y * 3 + x)) & 1 == 0) continue;
        for (final col in {x, 4 - x}) {
          canvas.drawRect(Rect.fromLTWH(inset + col * step, inset + y * step, step - 1, step - 1), on);
        }
      }
    }
  }

  @override
  bool shouldRepaint(_PatternPainter old) => old.seed != seed;
}

/// One choice in an [ActionRow].
class ActionItem {
  const ActionItem({
    this.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.tooltip,
    this.primary = false,
  });
  final Key? key;
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  /// The full words when [label] is a short form ("Ask" for "Ask about Ramesh").
  final String? tooltip;

  /// The one amber icon of the row.
  final bool primary;
}

/// Two to four equal buttons, icon over a short word: what you can do with a
/// Person or a Call, always in the same place under the name. With large
/// text the buttons stack, so no word is cut.
class ActionRow extends StatelessWidget {
  const ActionRow({super.key, required this.items});
  final List<ActionItem> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final large = largeText(context);
    final t = Theme.of(context).textTheme;
    Widget button(ActionItem a) {
      final color = a.onTap == null
          ? Palette.grey500
          : a.primary
          ? Palette.amber500
          : Palette.paper;
      final content = [
        Icon(a.icon, size: 20, color: color),
        SizedBox(width: large ? Space.md : 0, height: large ? 0 : 6),
        Flexible(
          child: Text(
            a.label,
            maxLines: large ? 2 : 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: t.labelMedium?.copyWith(color: a.onTap == null ? Palette.grey500 : Palette.paper),
          ),
        ),
      ];
      return Semantics(
        button: true,
        enabled: a.onTap != null,
        label: a.tooltip ?? a.label,
        excludeSemantics: true,
        onTap: a.onTap,
        child: PressScale(
          enabled: a.onTap != null,
          child: Material(
            color: Palette.ink2,
            borderRadius: BorderRadius.circular(Shape.radius),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: a.key,
              onTap: a.onTap,
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: large ? Shape.minTouch : 64),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: Space.sm, vertical: Space.sm),
                  child: large
                      ? Row(mainAxisAlignment: MainAxisAlignment.center, children: content)
                      : Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: content,
                        ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (large) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, a) in items.indexed) ...[if (i > 0) const SizedBox(height: Space.sm), button(a)],
        ],
      );
    }
    return Row(
      children: [
        for (final (i, a) in items.indexed) ...[if (i > 0) const SizedBox(width: Space.sm), Expanded(child: button(a))],
      ],
    );
  }
}

/// A name on the left and its value on the right, on one line while both
/// fit. For facts the User reads down a list (sizes, times, versions).
class ValueRow extends StatelessWidget {
  const ValueRow({super.key, required this.label, required this.value, this.mono = true});
  final String label;
  final String value;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
        // The value sits at the right edge, or under its label when the two
        // do not fit on one line.
        child: SizedBox(
          width: double.infinity,
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.lg,
            runSpacing: Space.xxs,
            children: [
              Text(label, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
              Text(value, style: mono ? CsType.of(context).mono : t.bodyMedium),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row about a Person or a Call: the avatar, the name with a quiet time
/// at the end of its line, then up to two short lines. The same shape on
/// Home, Calls and People, so the eye learns it once.
class EntryRow extends StatelessWidget {
  const EntryRow({
    super.key,
    required this.leading,
    required this.title,
    this.time,
    this.titleMark,
    this.line,
    this.lineMaxLines = 1,
    this.meta,
    this.action,
    this.onTap,
    this.spoken,
    this.padding = const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.md),
  });

  /// Usually a [PersonAvatar].
  final Widget leading;
  final String title;

  /// "13:40" or "15 Dec", at the end of the name's line.
  final String? time;

  /// A tag or small icon right after the name.
  final Widget? titleMark;

  /// Why it matters, or what was said.
  final InlineSpan? line;
  final int lineMaxLines;

  /// The quiet facts line (direction, length, trust words).
  final Widget? meta;

  /// One button at the end (Call).
  final Widget? action;
  final VoidCallback? onTap;

  /// The row in one spoken sentence, read instead of the words on it. The
  /// button at the end is always read by itself.
  final String? spoken;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final large = largeText(context);
    final when = time == null
        ? null
        : Text(time!, style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500));
    return InkWell(
      onTap: onTap,
      child: Padding(
        // The button brings its own space on the right.
        padding: action == null ? padding : padding.copyWith(right: Space.xs),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                label: spoken,
                button: spoken == null ? null : true,
                excludeSemantics: spoken != null,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(padding: const EdgeInsets.only(top: 2), child: leading),
                    const SizedBox(width: Space.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.baseline,
                            textBaseline: TextBaseline.alphabetic,
                            children: [
                              Expanded(
                                child: Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        title,
                                        maxLines: large ? 3 : 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: t.titleMedium?.copyWith(fontSize: 15),
                                      ),
                                    ),
                                    if (titleMark != null) ...[const SizedBox(width: Space.sm), titleMark!],
                                  ],
                                ),
                              ),
                              if (when != null && !large) ...[const SizedBox(width: Space.sm), when],
                            ],
                          ),
                          if (when != null && large) when,
                          if (line != null) ...[
                            const SizedBox(height: Space.xxs),
                            Text.rich(
                              line!,
                              maxLines: large ? lineMaxLines + 2 : lineMaxLines,
                              overflow: TextOverflow.ellipsis,
                              style: t.bodyMedium?.copyWith(fontSize: 13.5, height: 1.4, color: Palette.grey500),
                            ),
                          ],
                          if (meta != null) ...[const SizedBox(height: Space.xs), meta!],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            ?action,
          ],
        ),
      ),
    );
  }
}
