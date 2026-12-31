/// The in-call overlay's visuals. Pure widgets: everything they show arrives
/// in a [LiveCallView]; every tap goes out through a callback. The platform
/// layer hosts them in the overlay engine (flutter_overlay_window) and moves
/// the window on drag.
///
/// A Flutter overlay cannot blur another app, so the surface is ink-2 at 98%
/// with the 10% edge and the 9% top highlight. The plan says 92%; the User
/// chose 98% because dialer text showed through the card at 92%.
library;

import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback, KeyUpEvent, LogicalKeyboardKey;

import 'package:callsathi_core/brain.dart'
    show AssistAnswer, AssistSource, LiveAssist, LiveAssistKind, ResearchField, ResearchSuggestion;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart' show ScamTaxonomy;
import 'package:material_ui/material_ui.dart';

import '../../overlay/overlay_protocol.dart' show QuickAnswerState, QuickAnswerView;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../common.dart';
import '../format.dart' show audioSentWords, chipLabel, quotePrice, quoteShort, quoteWords, voiceCheckWords;
import '../pixel_voice_bars.dart';
import '../trust.dart';

/// ink-2 at 98%, 10% edge, 9% top highlight, and a shadow short enough to
/// fit inside the overlay window.
/// [tint] lays a level colour over the fill and [edge] replaces the glass edge,
/// so the pill itself reads calm or loud.
class OverlaySurface extends StatelessWidget {
  const OverlaySurface({
    super.key,
    required this.child,
    this.radius = Shape.radiusOverlay,
    this.padding = const EdgeInsets.all(Space.lg),
    this.tint,
    this.edge,
    this.edgeWidth = 1,
  });
  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final Color? tint;
  final Color? edge;
  final double edgeWidth;

  static const fill = Color(0xFA1A1A1A); // 98% opaque

  /// Room the overlay window leaves around the pill. The window cuts off
  /// anything drawn past its edge, so the shadow below is sized to fade out
  /// inside this room; a longer shadow showed as a hard dark rectangle.
  static const pillMargin = EdgeInsets.fromLTRB(12, 6, 12, 0);

  /// Room below the expanded card for the same shadow.
  static const shadowRoom = 18.0;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tint == null ? fill : Color.alphaBlend(tint!, fill),
        borderRadius: r,
        border: Border.all(color: edge ?? Palette.glassEdge, width: edgeWidth),
        // Fades out within pillMargin / shadowRoom (under 1% at the window
        // edge), so the window never clips it into a visible band.
        boxShadow: const [
          BoxShadow(color: Color(0x99000000), offset: Offset(0, 6), blurRadius: 10, spreadRadius: -2),
          BoxShadow(color: Color(0x80000000), offset: Offset(0, 2), blurRadius: 6),
        ],
      ),
      child: ClipRRect(
        borderRadius: r,
        child: Stack(
          children: [
            Padding(padding: padding, child: child),
            // 9% top highlight.
            Positioned(
              left: radius,
              right: radius,
              top: 0,
              child: Container(height: 1, color: Palette.glassHighlight),
            ),
          ],
        ),
      ),
    );
  }
}

Color _meterColor(BuildContext context, TrustLevel level) =>
    level == TrustLevel.checking ? Palette.amber500 : TrustColors.of(context).forLevel(level);

bool _soundsSynthetic(TrustState s) => s.reasons.any((r) => r.code == 'ai_voice');

/// One haptic when the level rises to a strong Be careful during a call
/// (also from the soft voice level). Never on first build, so collapsing or
/// expanding the overlay does not buzz again. Likely scam gets none here:
/// the Guard's sink vibrates the phone once for it (and for the OTP shield),
/// so the User feels one vibration, not two. The soft voice level gets none
/// here either: the Guard gives it one light tap (`BuzzPatterns.softVoice`).
void _hapticOnRise(TrustState from, TrustState to) {
  if (to.level != TrustLevel.beCareful || isSoftVoice(to)) return;
  final wasStrong = from.level.rank >= TrustLevel.beCareful.rank && !isSoftVoice(from);
  if (!wasStrong) HapticFeedback.mediumImpact();
}

/// [n] equal steps from 0 to 1: the BRAND's stepped, LED-like motion.
class _Steps extends Curve {
  const _Steps(this.n);
  final int n;

  @override
  double transformInternal(double t) => (t * n).floor() / n;
}

/// The verdict lands once, like a stamp: it starts a little large and
/// settles in 4 steps. Plays when [play] is true as it is built, or when
/// [play] turns true. Static under reduced motion.
class _VerdictStamp extends StatefulWidget {
  const _VerdictStamp({required this.play, required this.child});
  final bool play;
  final Widget child;

  static const duration = Duration(milliseconds: 240);
  static const from = 1.06;

  @override
  State<_VerdictStamp> createState() => _VerdictStampState();
}

class _VerdictStampState extends State<_VerdictStamp> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: _VerdictStamp.duration, value: 1);

  @override
  void initState() {
    super.initState();
    if (widget.play) _c.forward(from: 0);
  }

  @override
  void didUpdateWidget(_VerdictStamp old) {
    super.didUpdateWidget(old);
    if (widget.play && !old.play) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) return widget.child;
    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, child) {
        final t = const _Steps(4).transform(_c.value);
        return Transform.scale(
          key: const Key('verdictStamp'),
          scale: _VerdictStamp.from - (_VerdictStamp.from - 1) * t,
          alignment: Alignment.topLeft,
          child: child,
        );
      },
    );
  }
}

/// The past price to show, never beside a warning (the Guard holds it back
/// too).
LastQuote? _quoteOf(LiveCallView v) => isRisky(v.trust.level) ? null : v.lastQuote;

/// Collapsed: level icon, level word, pixel voice bars. Drag moves the window.
/// At least 48 dp tall, tinted by the level, words in 15 sp semibold so it
/// reads at a glance in sunlight. A new past price takes the place of the
/// level word and the bars for [quoteFor]; the icon keeps the level.
class OverlayPill extends StatefulWidget {
  const OverlayPill({
    super.key,
    required this.view,
    this.onTap,
    this.onDragUpdate,
    this.onDragEnd,
    this.haptics = true,
  });
  final LiveCallView view;
  final VoidCallback? onTap;
  final GestureDragUpdateCallback? onDragUpdate;
  final GestureDragEndCallback? onDragEnd;

  /// Buzz once when the level rises to Be careful.
  final bool haptics;

  static const quoteFor = Duration(seconds: 10);

  @override
  State<OverlayPill> createState() => _OverlayPillState();
}

class _OverlayPillState extends State<OverlayPill> {
  /// Runs while a new past price is on the pill.
  Timer? _quoteTimer;

  @override
  void dispose() {
    _quoteTimer?.cancel();
    super.dispose();
  }

  @override
  void didUpdateWidget(OverlayPill old) {
    super.didUpdateWidget(old);
    if (widget.haptics) _hapticOnRise(old.view.trust, widget.view.trust);
    final quote = _quoteOf(widget.view);
    if (quote == _quoteOf(old.view)) return;
    _quoteTimer?.cancel();
    _quoteTimer = quote == null
        ? null
        : Timer(OverlayPill.quoteFor, () {
            if (mounted) setState(() => _quoteTimer = null);
          });
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final quote = _quoteOf(view);
    final showQuote = quote != null && _quoteTimer != null;
    final level = view.trust.level;
    final c = TrustColors.of(context).forLevel(level);
    final verdict = isVerdict(level);
    final words = showQuote ? quoteShort(quote) : pillWords(view.trust);
    final text = Text(
      words,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      // Neutral states use paper, not grey: legible outdoors.
      style: Theme.of(context).textTheme.labelLarge
          ?.copyWith(color: verdict ? c : Palette.paper, fontSize: 15, fontWeight: FontWeight.w600),
    );
    // The pill's window is a fixed 260 x 72 dp: past 1.3x text, "Likely
    // scam" would end in "...". The card it opens keeps the full text size.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Semantics(
        button: true,
        liveRegion: true,
        // The quote stays in the label while it stands, so going back to the
        // level word is not announced again.
        label: 'Trust check: ${trustWords(view.trust)}. ${quote == null ? '' : '${quoteWords(quote)}. '}Tap to open.',
        excludeSemantics: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onPanUpdate: widget.onDragUpdate,
          onPanEnd: widget.onDragEnd,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: Shape.minTouch),
            child: OverlaySurface(
              radius: 999,
              padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
              tint: verdict ? c.withValues(alpha: trustStateFillAlpha(view.trust) + 0.04) : null,
              edge: verdict ? c.withValues(alpha: trustStateEdgeAlpha(view.trust)) : null,
              edgeWidth: level == TrustLevel.likelyScam ? 1.5 : 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(trustStateIcon(view.trust), size: 20, color: c),
                  const SizedBox(width: Space.sm),
                  Flexible(
                    child: AnimatedSwitcher(
                      // A short fade, no movement; instant under reduced motion.
                      duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ? Duration.zero : Motion.quick,
                      layoutBuilder: (current, previous) =>
                          Stack(alignment: Alignment.centerLeft, children: [...previous, ?current]),
                      child: KeyedSubtree(
                        key: ValueKey(showQuote),
                        // A long price shrinks rather than lose its date.
                        child: showQuote ? FittedBox(fit: BoxFit.scaleDown, child: text) : text,
                      ),
                    ),
                  ),
                  // The window is too narrow for a price, its day and the bars.
                  if (!showQuote) ...[
                    const SizedBox(width: 10),
                    PixelVoiceBars(
                      levels: view.trust.meter,
                      bars: 8,
                      rows: 4,
                      cell: 3,
                      gap: 1.5,
                      color: _meterColor(context, level),
                      rigid: _soundsSynthetic(view.trust),
                      live: level != TrustLevel.notChecked,
                    ),
                  ],
                  if (view.replay) ...[const SizedBox(width: Space.sm), const Tag.replay()],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Collapsed, with a tip or an answer: its words in place of the pill, so
/// the User can read what the earbuds say (or miss it and still have it).
/// The icon keeps the level. A tap opens the card; the cross brings the
/// pill back. Never built under a warning (`OverlayFrame.caption`).
class OverlayCaption extends StatelessWidget {
  const OverlayCaption({super.key, required this.view, required this.assist, this.onTap, this.onDismiss});
  final LiveCallView view;
  final LiveAssist assist;
  final VoidCallback? onTap;
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final answer = assist.answer!;
    final source = '${assist.replay ? 'Replay · ' : ''}${answer.label}';
    final t = Theme.of(context).textTheme;
    final c = TrustColors.of(context).forLevel(view.trust.level);
    // The window has a fixed height, as the pill's has.
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: OverlaySurface(
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, 0, Space.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Semantics(
                button: true,
                liveRegion: true,
                label:
                    '${answer.text}. ${answer.detail == null ? '' : '${answer.detail}. '}'
                    '${[for (final l in answer.lines) '$l. '].join()}$source. '
                    'Trust check: ${trustWords(view.trust)}. Tap to open.',
                excludeSemantics: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(trustStateIcon(view.trust), size: 20, color: c),
                      const SizedBox(width: Space.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    answer.text,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: t.titleMedium?.copyWith(color: Palette.paper, fontSize: 16),
                                  ),
                                ),
                                // The other items say it on their source line.
                                if (assist.replay && answer.lines.isNotEmpty) ...[
                                  const SizedBox(width: Space.sm),
                                  const Tag.replay(),
                                ],
                              ],
                            ),
                            if (answer.detail != null)
                              Text(
                                answer.detail!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: t.bodyMedium?.copyWith(color: Palette.paper),
                              ),
                            if (answer.lines.isNotEmpty)
                              ClosingLines(
                                answer.lines,
                                style: t.bodyMedium?.copyWith(color: Palette.paper),
                                maxLines: 2,
                              )
                            else ...[
                              const SizedBox(height: Space.xxs),
                              Text(
                                source,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('captionDismiss'),
              tooltip: 'Hide',
              icon: const Icon(Icons.close, size: 18),
              onPressed: onDismiss,
            ),
          ],
        ),
      ),
    );
  }
}

/// What was said on this call, what changed and what to ask about: one short
/// paragraph each, its first words quieter than the facts.
class ClosingLines extends StatelessWidget {
  const ClosingLines(this.lines, {super.key, this.style, this.maxLines});
  final List<String> lines;
  final TextStyle? style;

  /// For each paragraph. Null: as many as it needs.
  final int? maxLines;

  /// "9 Jan" and "₹65" stay on one line with what they belong to.
  static String together(String s) =>
      s.replaceAllMapped(RegExp(r'(\d) (?=[A-Za-z])|(?<=was) (?=[₹\d])'), (m) => '${m[1] ?? ''}\u00a0');

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final line in lines)
        Padding(
          padding: const EdgeInsets.only(top: Space.xs),
          child: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: line.substring(0, line.indexOf(':') + 1),
                  style: const TextStyle(color: Palette.grey500),
                ),
                TextSpan(text: together(line.substring(line.indexOf(':') + 1))),
              ],
            ),
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: style,
          ),
        ),
    ],
  );
}

/// Expanded: the Caller brief or the level, then the safe next step, the
/// reasons, the Live check, the meter and chips. Read top to bottom in the
/// order a User on a call needs them.
class OverlayCard extends StatefulWidget {
  const OverlayCard({
    super.key,
    required this.view,
    this.onCollapse,
    this.onLiveCheck,
    this.onManualLiveness,
    this.onChip,
    this.onAskAbout,
    this.onCheckWhatTheySay,
    this.helpOffer = false,
    this.onHelpEveryCall,
    this.onSeeCall,
    this.now,
    this.haptics = true,
    this.quickAnswer,
    this.onQuickAnswer,
    this.stampVerdict = false,
    this.onCallBackTrusted,
    this.assist,
    this.changedQuote,
    this.onAssistSource,
    this.onResearch,
    this.onAssistDismiss,
  });
  final LiveCallView view;

  /// The automatic Quick answer slot (in-call assist): a local answer or
  /// "Look this up?". A tapped Quick answer wins over it.
  final LiveAssist? assist;

  /// The prior quote when the price just said is a verified change.
  final LastQuote? changedQuote;
  final ValueChanged<AssistAnswer>? onAssistSource;
  final ValueChanged<ResearchSuggestion>? onResearch;
  final VoidCallback? onAssistDismiss;
  final VoidCallback? onCollapse;

  /// "Call back on the saved number" ([showsCallBackTrusted]): the Guard
  /// opens the dialer or the contact picker once the User hangs up.
  final VoidCallback? onCallBackTrusted;

  /// The call just turned Likely scam: the verdict stamps in once.
  final bool stampVerdict;
  final VoidCallback? onLiveCheck;

  /// Pitch mode "Quick answer" (null when pitch mode is off).
  final VoidCallback? onQuickAnswer;
  final QuickAnswerView? quickAnswer;

  /// Caller brief "Ask about this Person" (opens the app's Ask bound to them).
  final ValueChanged<int>? onAskAbout;

  /// Saved contacts: the User judges by ear (true = they repeated it).
  final ValueChanged<bool>? onManualLiveness;
  final ValueChanged<DetailChip>? onChip;

  /// Saved contact: stream this call, only on the User's tap (null on a
  /// Private person's voice-only call). For the full Trust check when the
  /// voice raised doubt (SPEC story 30, ADR-0007), or to compare prices with
  /// past calls.
  final VoidCallback? onCheckWhatTheySay;

  /// After that tap: "Do this on every call with Ramesh". The Guard withdraws
  /// the offer once the yes is stored.
  final bool helpOffer;
  final VoidCallback? onHelpEveryCall;

  /// "See that call" under a past price: opens the app at that Call without
  /// playing it.
  final ValueChanged<LastQuote>? onSeeCall;

  /// Clock for the 30 s countdown (tests).
  final DateTime Function()? now;

  /// Buzz once when the level rises to Be careful.
  final bool haptics;

  @override
  State<OverlayCard> createState() => _OverlayCardState();
}

/// The call-back button shows on a warning whose safe step is to call back
/// on a number the User already trusts: a payment-detail change, a new
/// number, a voice that may not be the Saved contact's, or the soft voice
/// level ("Check who this is"). Never in a replay.
bool showsCallBackTrusted(LiveCallView view) =>
    !view.replay &&
    isRisky(view.trust.level) &&
    (isSoftVoice(view.trust) || view.trust.reasons.any((r) => ScamTaxonomy.callBackCodes.contains(r.code)));

/// A Saved contact (the view carries their saved name) is called back on
/// the saved number; anyone else from a number the User picks.
String callBackTrustedLabel(LiveCallView view) {
  final name = _savedName(view);
  return name == null ? 'Call back on a number you already trust' : 'Call $name on the saved number';
}

String callBackTrustedHint(LiveCallView view) => _savedName(view) == null
    ? 'After you hang up, your contacts open. Pick them there.'
    : 'After you hang up, your dialer opens with their saved number.';

String? _savedName(LiveCallView view) {
  final name = view.otherPartyName?.trim();
  return name == null || name.isEmpty ? null : name;
}

/// Reasons that doubt the voice itself, where checking the words helps.
const _voiceDoubt = {'saved_contact_voice', 'ai_voice', 'voice_unsure'};

class _OverlayCardState extends State<OverlayCard> {
  /// Chips saved on this call: shown as saved, and not sent twice.
  final _savedChips = <String>{};

  /// "Do this on every call" was tapped on this call. The card says it is on
  /// only once the Guard has stored it and withdrawn the offer.
  bool _helpTapped = false;

  @override
  void didUpdateWidget(OverlayCard old) {
    super.didUpdateWidget(old);
    // A new call starts with no chips, so nothing stays marked saved.
    _savedChips.retainWhere((raw) => widget.view.trust.chips.any((c) => c.rawText == raw));
    if (!widget.view.streaming || widget.view.otherPartyName != old.view.otherPartyName) _helpTapped = false;
    if (widget.haptics) _hapticOnRise(old.view.trust, widget.view.trust);
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final s = view.trust;
    // The Live check needs to hear them: the brain ignores it with the speaker
    // off, and there is nothing to hear without call audio.
    final noAudio = !view.replay && hasNoAudio(s);
    final canHear = (view.speakerOn || view.replay) && !noAudio;
    final label = CsType.of(context).label;
    final t = Theme.of(context).textTheme;
    final showBrief = view.brief != null && s.level == TrustLevel.checking && s.reasons.isEmpty;
    final verdict = isVerdict(s.level);
    final c = TrustColors.of(context).forLevel(s.level);
    final quote = _quoteOf(view);
    final check = voiceCheckWords(view.stats), sent = audioSentWords(view.stats);
    final canStreamSaved =
        widget.onCheckWhatTheySay != null && view.otherPartyName != null && !view.streaming && !view.replay;
    final voiceDoubt = s.reasons.any((r) => _voiceDoubt.contains(r.code));
    // Where "Compare with past prices" was, once it runs. Never beside a warning.
    final helpPerson = view.streaming && !view.replay && s.level.rank < TrustLevel.beCareful.rank
        ? view.otherPartyName
        : null;
    final callBack = widget.onCallBackTrusted != null && showsCallBackTrusted(view);
    // One automatic slot: never on a risky call, and a tapped answer wins.
    final assist = widget.quickAnswer == null && s.level.rank < TrustLevel.beCareful.rank ? widget.assist : null;
    return OverlaySurface(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.lg),
      // The card edge carries the level only when it is loud.
      edge: s.level == TrustLevel.likelyScam ? c.withValues(alpha: 0.7) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: Shape.minTouch,
            child: Row(
              children: [
                Text('TRUST CHECK', style: label),
                if (view.replay) ...[const SizedBox(width: Space.sm), const Tag.replay()],
                const Spacer(),
                if (view.streaming)
                  Semantics(
                    label: 'Live: this call is being checked',
                    excludeSemantics: true,
                    child: Row(
                      children: [
                        Container(width: 6, height: 6, color: Palette.amber500),
                        const SizedBox(width: 6),
                        Text('LIVE', style: label.copyWith(color: Palette.amber500)),
                      ],
                    ),
                  ),
                if (widget.onCollapse != null)
                  Transform.translate(
                    offset: const Offset(Space.md, 0),
                    child: IconButton(
                      tooltip: 'Make smaller',
                      icon: const Icon(Icons.close_fullscreen, size: 20),
                      onPressed: widget.onCollapse,
                    ),
                  ),
              ],
            ),
          ),
          if (view.otherPartyName != null && !showBrief) ...[
            Text(view.otherPartyName!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleMedium),
            const SizedBox(height: Space.sm),
          ],
          if (showBrief) ...[
            _Brief(brief: view.brief!, onAskAbout: widget.onAskAbout),
            const SizedBox(height: Space.md),
          ],
          // Before the answer the Caller brief leads; after it, the level does.
          // A warning with the speaker off carries the speaker_off reason.
          _VerdictStamp(
            play: widget.stampVerdict,
            child: TrustPanel(
              s,
              maxReasons: 3,
              prominent: !showBrief,
              speakerOff: !view.replay && s.reasons.any((r) => r.code == 'speaker_off'),
            ),
          ),
          const SizedBox(height: Space.md),
          // A payment-detail change, or a voice that may not be theirs: the
          // safe step is a call back on a number the User already trusts.
          if (callBack) ...[
            PrimaryAction(
              key: const Key('callBackTrusted'),
              label: callBackTrustedLabel(view),
              icon: Icons.phone_callback,
              onPressed: widget.onCallBackTrusted,
            ),
            const SizedBox(height: Space.xs),
            Text(callBackTrustedHint(view), style: t.bodySmall, textAlign: TextAlign.center),
            const SizedBox(height: Space.md),
          ],
          if (quote != null) ...[
            // A replay's past calls are not in the app's Memory.
            _LastTime(
              quote: quote,
              changed: quote == widget.changedQuote,
              onSeeCall: view.replay ? null : widget.onSeeCall,
            ),
            const SizedBox(height: Space.md),
          ],
          // Pitch mode: the section of the User's pitch Notes that fits what
          // the caller just said. Swaps with a short cross-fade.
          if (assist != null) ...[
            AssistInset(
              assist: assist,
              onOpenSource: view.replay ? null : widget.onAssistSource,
              onResearch: widget.onResearch,
              onDismiss: widget.onAssistDismiss,
            ),
            const SizedBox(height: Space.md),
          ],
          if (view.pitchSectionId != null && assist == null) ...[
            AnimatedSwitcher(
              // A short fade, no movement; instant under reduced motion.
              duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ? Duration.zero : Motion.quick,
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              // Pin both sections to the top so a taller one doesn't shift the old one mid-fade.
              layoutBuilder: (current, previous) =>
                  Stack(alignment: Alignment.topCenter, children: [...previous, ?current]),
              child: PitchSectionInset(
                key: ValueKey(view.pitchSectionId),
                heading: view.pitchHeading,
                body: view.pitchBody,
              ),
            ),
            const SizedBox(height: Space.md),
          ],
          // Not on a risky call: there the call-back step comes first.
          if (widget.onQuickAnswer != null &&
              view.streaming &&
              !view.replay &&
              s.level.rank < TrustLevel.beCareful.rank) ...[
            _QuickAnswer(answer: widget.quickAnswer, onAsk: widget.onQuickAnswer!),
            const SizedBox(height: Space.md),
          ],
          // Mid call, only what can be used now. Without call audio a Live
          // check can never run on this call: no button. With the speaker
          // off it waits: one line says what to do, and the button comes
          // once it can hear them (or the panel's own "Turn on the speaker"
          // line already says it).
          if (view.liveness == null && widget.onLiveCheck != null && !noAudio) ...[
            if (canHear) ...[
              // On Likely scam the call-back step is the action; a Live check cannot
              // clear scam talk, so it steps down to outlined. On Looks real it
              // must not outshout the verdict either.
              if (s.level == TrustLevel.likelyScam || s.level == TrustLevel.looksReal || callBack)
                OutlinedButton.icon(
                  onPressed: widget.onLiveCheck,
                  icon: const Icon(Icons.sensors, size: 18),
                  label: const Text('Live check'),
                )
              else
                PrimaryAction(label: 'Live check', icon: Icons.sensors, onPressed: widget.onLiveCheck),
              const SizedBox(height: Space.xs),
              Text(
                'You read out 4 digits and a colour. They say it back within 30 seconds.',
                style: t.bodySmall,
                textAlign: TextAlign.center,
              ),
            ] else if (!bannersFor(
              s,
              speakerOff: !view.replay && s.reasons.any((r) => r.code == 'speaker_off'),
            ).any((b) => b.kind == TrustBannerKind.turnOnSpeaker))
              Row(
                key: const Key('liveCheckWaits'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Padding(
                    padding: EdgeInsets.only(top: 2),
                    child: Icon(Icons.volume_up_outlined, size: 18, color: Palette.grey500),
                  ),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text(
                      'Turn on the speaker to use a Live check.',
                      style: t.bodyMedium?.copyWith(color: Palette.paper),
                    ),
                  ),
                ],
              ),
          ] else if (view.liveness != null)
            _Inset(
              child: LivenessPanel(
                liveness: view.liveness!,
                onManual: widget.onManualLiveness,
                onRetry: canHear ? widget.onLiveCheck : null,
                callBackShown: bannersFor(s).any((b) => b.kind == TrustBannerKind.callBack),
                now: widget.now,
              ),
            ),
          if (canStreamSaved && voiceDoubt) ...[
            const SizedBox(height: Space.sm),
            OutlinedButton.icon(
              onPressed: widget.onCheckWhatTheySay,
              icon: const Icon(Icons.manage_search, size: 18),
              label: const Text("Check what they're saying"),
            ),
            const SizedBox(height: Space.xs),
            Text('Also checks their words. Only when you tap.', style: t.bodySmall, textAlign: TextAlign.center),
          ] else if (canStreamSaved &&
              view.speakerOn &&
              !noAudio &&
              !isRisky(s.level) &&
              view.brief?.lastAmountLine != null) ...[
            const SizedBox(height: Space.sm),
            OutlinedButton.icon(
              key: const Key('comparePrices'),
              onPressed: widget.onCheckWhatTheySay,
              icon: const Icon(Icons.history, size: 18),
              label: const Text('Compare with past prices'),
            ),
            const SizedBox(height: Space.xs),
            Text(
              "Sends this call's audio to Sarvam to read the words. Only when you tap.",
              style: t.bodySmall,
              textAlign: TextAlign.center,
            ),
          ] else if (helpPerson != null && widget.helpOffer && widget.onHelpEveryCall != null) ...[
            const SizedBox(height: Space.sm),
            OutlinedButton.icon(
              key: const Key('helpEveryCall'),
              onPressed: () {
                _helpTapped = true;
                widget.onHelpEveryCall!();
              },
              icon: const Icon(Icons.event_repeat_outlined, size: 18),
              label: Text('Do this on every call with $helpPerson', textAlign: TextAlign.center),
            ),
            const SizedBox(height: Space.xs),
            Text(
              "Sends the audio of their calls to Sarvam to read the words. You can turn it off in Settings.",
              style: t.bodySmall,
              textAlign: TextAlign.center,
            ),
          ] else if (helpPerson != null && _helpTapped) ...[
            const SizedBox(height: Space.sm),
            Semantics(
              liveRegion: true,
              child: Text(
                'On for every call with $helpPerson. Change it in Settings.',
                key: const Key('helpEveryCallOn'),
                style: t.bodyMedium?.copyWith(color: Palette.paper),
                textAlign: TextAlign.center,
              ),
            ),
          ],
          // Without call audio there is nothing to measure.
          if (!noAudio) ...[
            const SizedBox(height: Space.md),
            _Inset(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(child: Text('VOICE METER', style: label)),
                      if (check != null) ...[
                        const SizedBox(width: Space.sm),
                        Flexible(
                          child: Semantics(
                            label: 'Last voice check on this phone: $check',
                            excludeSemantics: true,
                            child: Tag(
                              check,
                              key: const Key('voiceCheckBadge'),
                              color: Palette.paper,
                              icon: Icons.memory,
                              caps: false,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: Space.sm),
                  PixelVoiceBars(
                    levels: s.meter,
                    fill: true,
                    rows: 5,
                    cell: 5,
                    gap: 2,
                    color: _meterColor(context, s.level),
                    rigid: _soundsSynthetic(s),
                    live: s.level != TrustLevel.notChecked,
                    semanticLabel: verdict ? 'Voice meter, ${s.level.label}' : 'Voice meter',
                  ),
                  if (sent != null) ...[const SizedBox(height: Space.sm), Text(sent, style: t.bodySmall)],
                ],
              ),
            ),
          ],
          if (s.chips.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final chip in s.chips)
                  // A replay writes nothing to Notes, so there is nothing to tap.
                  if (view.replay)
                    Chip(label: Text(chipLabel(chip), style: CsType.of(context).mono.copyWith(fontSize: 13)))
                  else
                    ActionChip(
                      avatar: Icon(
                        _savedChips.contains(chip.rawText) ? Icons.bookmark_added : Icons.bookmark_add_outlined,
                        size: 16,
                        color: _savedChips.contains(chip.rawText) ? Palette.amber500 : null,
                      ),
                      label: Text(chipLabel(chip), style: CsType.of(context).mono.copyWith(fontSize: 13)),
                      tooltip: _savedChips.contains(chip.rawText) ? 'Saved to Notes' : 'Save ${chipLabel(chip)}',
                      // Stays enabled once saved (a greyed chip reads as broken);
                      // a second tap sends nothing.
                      onPressed: widget.onChip == null
                          ? null
                          : () {
                              if (!_savedChips.add(chip.rawText)) return;
                              setState(() {});
                              widget.onChip!(chip);
                            },
                    ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// What this Person last quoted for what was just priced. Words only: on
/// speaker, the Other party would hear a clip.
class _LastTime extends StatelessWidget {
  const _LastTime({required this.quote, this.onSeeCall, this.changed = false});
  final LastQuote quote;

  /// The new price differs for the same item, unit and grade.
  final bool changed;
  final ValueChanged<LastQuote>? onSeeCall;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final line = quote.line;
    return _Inset(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Text(
              quote.same
                  ? 'SAME AS LAST TIME'
                  : changed
                  ? 'RATE CHANGED'
                  : 'LAST TIME',
              style: CsType.of(context).label,
            ),
          ),
          const SizedBox(height: Space.xs),
          // Announce only the price over a live call; the line is read on focus.
          Semantics(
            container: true,
            liveRegion: true,
            label: quoteWords(quote),
            excludeSemantics: true,
            child: Text(quotePrice(quote), style: t.titleSmall?.copyWith(color: Palette.paper)),
          ),
          if (line != null) ...[
            const SizedBox(height: Space.xxs),
            Text(line, maxLines: 2, overflow: TextOverflow.ellipsis, style: _wellText(context)),
          ],
          if (onSeeCall != null)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('overlaySeeCall'),
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, Shape.minTouch)),
                onPressed: () => onSeeCall!(quote),
                icon: const Icon(Icons.notes, size: 18),
                label: const Text('See that call'),
              ),
            ),
        ],
      ),
    );
  }
}

/// Pitch mode "Quick answer": what the caller just asked, answered from
/// Memory in a few seconds. Outlined, so Live check stays the one filled action.
class _QuickAnswer extends StatelessWidget {
  const _QuickAnswer({required this.answer, required this.onAsk});
  final QuickAnswerView? answer;
  final VoidCallback onAsk;

  @override
  Widget build(BuildContext context) {
    final a = answer;
    if (a == null) {
      return OutlinedButton.icon(
        key: const Key('quickAnswer'),
        onPressed: onAsk,
        icon: const Icon(Icons.question_answer_outlined, size: 18),
        label: const Text('Quick answer'),
      );
    }
    final label = CsType.of(context).label;
    final body = _wellText(context);
    return _Inset(
      // The refresh button sits in the corner so the label lines up with the
      // pitch section above while the button keeps a full 48 dp target.
      action: a.state == QuickAnswerState.working
          ? null
          : IconButton(
              key: const Key('quickAnswerAgain'),
              tooltip: 'Ask again',
              icon: const Icon(Icons.refresh, size: 18),
              onPressed: onAsk,
            ),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Text('QUICK ANSWER', style: label)),
            const SizedBox(height: Space.xs),
            switch (a.state) {
              QuickAnswerState.working => Row(
                children: [
                  const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: Space.sm),
                  Flexible(child: Text('Looking in your Memory', style: body)),
                ],
              ),
              QuickAnswerState.answered => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Three lines is a glance; the full answer is in Ask after the call.
                  Text(a.text ?? '', maxLines: 3, overflow: TextOverflow.ellipsis, style: body),
                  if (a.source != null) ...[
                    const SizedBox(height: Space.xs),
                    Text(a.source!, maxLines: 1, overflow: TextOverflow.ellipsis, style: _wellSource(context)),
                  ],
                ],
              ),
              QuickAnswerState.notFound => Text('Nothing in your Memory answers that.', style: body),
              QuickAnswerState.unavailable => Text('No answer right now. Try again in a moment.', style: body),
            },
          ],
        ),
      ),
    );
  }
}

/// Text the User reads in a well mid call, in sunlight: larger than body
/// text elsewhere, in paper.
TextStyle? _wellText(BuildContext context) =>
    Theme.of(context).textTheme.bodyLarge?.copyWith(color: Palette.paper, fontSize: 16, height: 1.35);

/// Where a well's line came from: a call and its moment.
TextStyle _wellSource(BuildContext context) => CsType.of(context).mono.copyWith(fontSize: 13, color: Palette.grey500);

/// A recessed well inside the overlay card (ink-0 at 50%, hairline).
/// The part of the User's Pitch Notes the card shows during a call: the
/// section heading (or the Note title) and the first three lines of its text.
/// The Notes screen uses it too, so a preview looks exactly like the call.
class PitchSectionInset extends StatelessWidget {
  const PitchSectionInset({super.key, this.heading, this.body});
  final String? heading;
  final String? body;

  /// What the brain sends for a section: its first 240 characters.
  static String excerpt(String body) => String.fromCharCodes(body.trim().runes.take(240));

  /// Lines of [body] the card shows; the rest is cut with an ellipsis.
  static const maxLines = 3;

  @override
  Widget build(BuildContext context) {
    final label = CsType.of(context).label;
    final t = Theme.of(context).textTheme;
    final h = heading != null && heading!.isNotEmpty ? heading : null;
    return _Inset(
      child: Semantics(
        container: true,
        liveRegion: true,
        // Announce only the heading over a live call; the body stays readable on focus.
        label: ['From your pitch', ?h].join(': '),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Text('FROM YOUR PITCH', style: label)),
            if (h != null) ...[
              const SizedBox(height: Space.xs),
              ExcludeSemantics(
                child: Text(
                  h,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: t.titleSmall?.copyWith(color: Palette.paper),
                ),
              ),
            ],
            if (body != null) ...[
              const SizedBox(height: Space.xxs),
              // Three lines is a glance; the full Note is in Notes.
              Text(body!, maxLines: maxLines, overflow: TextOverflow.ellipsis, style: _wellText(context)),
            ],
          ],
        ),
      ),
    );
  }
}

class _Inset extends StatelessWidget {
  const _Inset({required this.child, this.action});
  final Widget child;

  /// An optional 48 dp button pinned to the top right corner.
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    // With a corner button, the text stops short of its 48 dp column, so no
    // line runs under it.
    final padded = Padding(
      padding: action == null
          ? const EdgeInsets.all(Space.md)
          : const EdgeInsets.fromLTRB(Space.md, Space.md, Shape.minTouch, Space.md),
      child: child,
    );
    return Container(
      width: action == null ? null : double.infinity,
      decoration: BoxDecoration(
        color: Palette.ink0.withValues(alpha: 0.5),
        borderRadius: BorderRadius.circular(Shape.radius),
        border: Border.all(color: Palette.hairline),
      ),
      child: action == null
          ? padded
          : Stack(
              clipBehavior: Clip.none,
              // 6 dp up centres the icon on the label line; the button keeps its 48 dp width.
              children: [
                padded,
                Positioned(top: -6, right: 0, child: action!),
              ],
            ),
    );
  }
}

class _Brief extends StatelessWidget {
  const _Brief({required this.brief, this.onAskAbout});
  final CallerBrief brief;
  final ValueChanged<int>? onAskAbout;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono;
    final isNew = brief.kind == BriefKind.newNumber;
    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(brief.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleLarge),
          if (brief.subtitle != null)
            Padding(
              padding: const EdgeInsets.only(top: Space.xxs),
              child: Text(brief.subtitle!, style: mono.copyWith(color: Palette.grey500, fontSize: 12)),
            )
          else if (isNew)
            Padding(
              padding: const EdgeInsets.only(top: Space.xxs),
              child: Text('No past calls in Memory', style: t.bodySmall),
            ),
          if (brief.lastCallLine != null)
            Padding(
              padding: const EdgeInsets.only(top: Space.sm),
              child: Text(brief.lastCallLine!, style: t.bodyMedium),
            ),
          if (brief.youOwe.isNotEmpty || brief.owedToYou.isNotEmpty) const SizedBox(height: Space.sm),
          for (final line in brief.youOwe) _BriefLine(icon: Icons.north_east, label: 'You owe', text: line),
          for (final line in brief.owedToYou) _BriefLine(icon: Icons.south_west, label: 'Owed to you', text: line),
          // Labelled like the Promise lines: a bare "₹5,000 on 15 Dec" says
          // nothing about what the amount was.
          if (brief.lastAmountLine != null)
            _BriefLine(icon: Icons.currency_rupee, label: 'Last amount', text: brief.lastAmountLine!),
          if (!isNew && brief.personId != null && onAskAbout != null)
            Padding(
              padding: const EdgeInsets.only(top: Space.xs),
              child: TextButton.icon(
                key: const Key('overlayAskAbout'),
                style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, Shape.minTouch)),
                onPressed: () => onAskAbout!(brief.personId!),
                icon: const Icon(Icons.forum_outlined, size: 18),
                label: const Text('Ask about this Person'),
              ),
            ),
        ],
      ),
    );
  }
}

/// "You owe: 20 boxes by Friday" with a direction arrow.
class _BriefLine extends StatelessWidget {
  const _BriefLine({required this.icon, required this.label, required this.text});
  final IconData icon;
  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xxs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 3),
            child: Icon(icon, size: 14, color: Palette.grey500),
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$label: ',
                    style: t.bodyMedium?.copyWith(color: Palette.grey500),
                  ),
                  TextSpan(text: text),
                ],
              ),
              style: t.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }
}

/// "4 7 2 9 neela" in Geist Pixel with a 30 s countdown, then the result.
class LivenessPanel extends StatefulWidget {
  const LivenessPanel({
    super.key,
    required this.liveness,
    this.onManual,
    this.onRetry,
    this.callBackShown = false,
    this.now,
  });
  final LivenessView liveness;
  final ValueChanged<bool>? onManual;

  /// A new challenge after an Inconclusive or Failed one.
  final VoidCallback? onRetry;

  /// The card already shows the call-back banner (a risky level), so an
  /// Inconclusive result does not repeat it.
  final bool callBackShown;
  final DateTime Function()? now;

  @override
  State<LivenessPanel> createState() => _LivenessPanelState();
}

class _LivenessPanelState extends State<LivenessPanel> {
  Timer? _timer;

  DateTime _now() => (widget.now ?? DateTime.now)();

  int get _secondsLeft => ((widget.liveness.expiresAtMs - _now().millisecondsSinceEpoch) / 1000).ceil().clamp(0, 30);

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(LivenessPanel old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final pending = widget.liveness.status == LivenessStatus.pending && _secondsLeft > 0;
    if (pending && _timer == null) {
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() {});
        if (_secondsLeft == 0) {
          _timer?.cancel();
          _timer = null;
        }
      });
    } else if (!pending) {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.liveness;
    final t = Theme.of(context).textTheme;
    final type = CsType.of(context);
    final trust = TrustColors.of(context);
    final pending = l.status == LivenessStatus.pending;
    final left = _secondsLeft;
    final (IconData icon, String word, Color color, String? note) = switch (l.status) {
      LivenessStatus.pending => (Icons.timer_outlined, '${left}s', Palette.paper, null),
      LivenessStatus.passed => (Icons.check_circle_outline, 'Passed', trust.looksReal, null),
      LivenessStatus.failed => (Icons.cancel_outlined, 'Failed', trust.beCareful, null),
      // A timeout or weak audio never counts against the Other party (story 32).
      LivenessStatus.inconclusive => (
        Icons.help_outline,
        'Inconclusive',
        Palette.paper,
        'This does not count against them.',
      ),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(pending ? 'Ask them to repeat this' : 'Live check', style: t.titleSmall),
        if (pending) ...[
          const SizedBox(height: Space.xxs),
          // The stream has no speaker labels: the first reading is the User's,
          // and only a second one counts as theirs (liveness.dart).
          Text(
            l.manual
                ? 'Read it out once. Then listen as they say it back.'
                : 'Read it out once. Then they say it back.',
            style: t.bodySmall,
          ),
        ],
        const SizedBox(height: Space.sm),
        Semantics(
          label: 'Digits ${l.digits.join(' ')}, colour ${l.colourWord}',
          excludeSemantics: true,
          child: Wrap(
            spacing: Space.md,
            runSpacing: Space.xs,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              Text(
                l.digits.join(' '),
                key: const Key('livenessDigits'),
                style: type.readout.copyWith(color: pending ? Palette.amber500 : Palette.paper),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(l.colourWord, style: type.readout.copyWith(fontSize: 24)),
              ),
            ],
          ),
        ),
        const SizedBox(height: Space.md),
        Semantics(
          liveRegion: !pending,
          child: Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 6),
              Text(
                word,
                style: (pending ? type.mono : t.labelLarge)?.copyWith(color: color, fontWeight: FontWeight.w600),
              ),
              if (l.detail != null || note != null) ...[
                const SizedBox(width: Space.sm),
                Expanded(child: Text(l.detail ?? note!, style: t.bodySmall)),
              ],
            ],
          ),
        ),
        if (pending) ...[
          const SizedBox(height: Space.sm),
          // Steps once a second, like an LED meter.
          LinearProgressIndicator(value: left / 30, minHeight: 3, borderRadius: BorderRadius.circular(1)),
        ],
        if (widget.onRetry != null &&
            (l.status == LivenessStatus.inconclusive || l.status == LivenessStatus.failed)) ...[
          const SizedBox(height: Space.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: widget.onRetry,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Try again'),
            ),
          ),
        ],
        // FINAL_PLAN 6.4 step 3: Inconclusive also offers the call-back step.
        if (l.status == LivenessStatus.inconclusive && !widget.callBackShown) ...[
          const SizedBox(height: Space.sm),
          const CallBackStep(key: Key('livenessCallBack'), text: 'Call back on the official number'),
        ],
        if (l.manual && pending && widget.onManual != null) ...[
          const SizedBox(height: Space.md),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(onPressed: () => widget.onManual!(true), child: const Text('They repeated it')),
              ),
              const SizedBox(width: Space.sm),
              Expanded(
                child: OutlinedButton(onPressed: () => widget.onManual!(false), child: const Text("They didn't")),
              ),
            ],
          ),
        ],
      ],
    );
  }
}

/// Full screen when an OTP SMS arrives during a risky call. The code itself
/// is never shown, stored or forwarded. One heavy haptic when it appears.
///
/// Dismiss (button, Back or a key) works only after [armAfter]: a caller who
/// says "quick, close that and read me the code" cannot rush the User past
/// it. A stepped fill across the button shows the wait. With TalkBack on it
/// is ready at once: reaching and double-tapping the button is already
/// deliberate, and the warning is read out first.
class OtpShield extends StatefulWidget {
  const OtpShield({super.key, required this.onDismiss, this.replay = false, this.haptics = true});
  final VoidCallback onDismiss;
  final bool replay;
  final bool haptics;

  static const armAfter = Duration(milliseconds: 1200);

  @override
  State<OtpShield> createState() => _OtpShieldState();
}

class _OtpShieldState extends State<OtpShield> with SingleTickerProviderStateMixin {
  /// Runs once from 0 to 1 over [OtpShield.armAfter]; Dismiss works at 1.
  late final AnimationController _arming = AnimationController(
    vsync: this,
    duration: OtpShield.armAfter,
    animationBehavior: AnimationBehavior.preserve,
  )
    ..addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) setState(() {});
    })
    ..forward();

  @override
  void initState() {
    super.initState();
    if (widget.haptics) HapticFeedback.heavyImpact();
  }

  @override
  void dispose() {
    _arming.dispose();
    super.dispose();
  }

  bool _closing = false;

  bool get _armed => _arming.isCompleted || (MediaQuery.maybeAccessibleNavigationOf(context) ?? false);

  /// One dismiss per shield, from the button, Back or a hardware key, and
  /// only once it is armed.
  void _dismiss() {
    if (_closing || !_armed) return;
    _closing = true;
    widget.onDismiss();
  }

  @override
  void didUpdateWidget(OtpShield old) {
    super.didUpdateWidget(old);
    if (old.onDismiss != widget.onDismiss) _closing = false;
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final size = MediaQuery.sizeOf(context);
    // Landscape or a small window: less padding, so the warning keeps room.
    final pad = size.height < 520 ? Space.lg : Space.xxl;
    // H8: the warning scrolls in the space left; Dismiss is pinned below it
    // and grows with the text, so it is reachable at 200% font and in
    // landscape. Back dismisses it too.
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _dismiss();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is KeyUpEvent &&
              (event.logicalKey == LogicalKeyboardKey.goBack || event.logicalKey == LogicalKeyboardKey.escape)) {
            _dismiss();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Material(
          color: Palette.ink0,
          child: SafeArea(
            child: Padding(
              padding: EdgeInsets.all(pad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Text('OTP SHIELD', style: CsType.of(context).label.copyWith(color: Palette.red500)),
                      const Spacer(),
                      if (widget.replay) const Tag.replay(),
                    ],
                  ),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, box) => SingleChildScrollView(
                        key: const Key('otpShieldScroll'),
                        child: ConstrainedBox(
                          constraints: BoxConstraints(minHeight: box.maxHeight),
                          // The warning sits in the upper third when there is
                          // room (heavy news first), and scrolls when not.
                          child: IntrinsicHeight(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                const Spacer(),
                                const SizedBox(height: Space.md),
                                Semantics(
                                  container: true,
                                  liveRegion: true,
                                  child: Container(
                                    padding: const EdgeInsets.all(Space.xl),
                                    decoration: BoxDecoration(
                                      color: Palette.red500.withValues(alpha: 0.10),
                                      borderRadius: BorderRadius.circular(Shape.radius),
                                      border: Border.all(color: Palette.red500, width: 1.5),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        const Icon(Icons.gpp_bad, color: Palette.red500, size: 48),
                                        const SizedBox(height: Space.lg),
                                        Semantics(
                                          header: true,
                                          child: Text(
                                            'Do not read this code out.',
                                            style: t.displaySmall?.copyWith(color: Palette.red500),
                                          ),
                                        ),
                                        const SizedBox(height: Space.md),
                                        Text('Banks never ask for it.', style: t.headlineSmall),
                                      ],
                                    ),
                                  ),
                                ),
                                const SizedBox(height: Space.xl),
                                Text(
                                  'If they say it is urgent, hang up and call back on the official number.',
                                  style: t.bodyLarge,
                                ),
                                const Spacer(flex: 2),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: Space.lg),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 64),
                    child: Stack(
                      fit: StackFit.passthrough,
                      children: [
                        // The wait, filling left to right in 6 steps. Gone once
                        // armed; under reduced motion the button simply turns on.
                        if (!_armed && !(MediaQuery.maybeDisableAnimationsOf(context) ?? false))
                          Positioned.fill(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(Shape.radius),
                              child: AnimatedBuilder(
                                animation: _arming,
                                builder: (context, _) => FractionallySizedBox(
                                  key: const Key('otpShieldArming'),
                                  alignment: Alignment.centerLeft,
                                  widthFactor: const _Steps(6).transform(_arming.value),
                                  child: const ColoredBox(color: Color(0x1FFF4D4D)), // red-500 at 12%
                                ),
                              ),
                            ),
                          ),
                        OutlinedButton(
                          key: const Key('otpShieldDismiss'),
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: Palette.glassEdge),
                            foregroundColor: Palette.paper,
                            disabledForegroundColor: Palette.grey500,
                            textStyle: t.titleMedium,
                            padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
                          ),
                          onPressed: _armed ? _dismiss : null,
                          child: const Text('Dismiss'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The automatic item in the Quick answer slot: a local answer from Memory
/// with its tappable, dated source, a tip nobody asked for ("GOOD TO KNOW",
/// the same two lines), or "Look this up?" for a rate someone said they
/// would check. The source opens a past call only when there is one. Two short lines; the full record is in the app.
class AssistInset extends StatelessWidget {
  const AssistInset({super.key, required this.assist, this.onOpenSource, this.onResearch, this.onDismiss});
  final LiveAssist assist;
  final ValueChanged<AssistAnswer>? onOpenSource;
  final ValueChanged<ResearchSuggestion>? onResearch;
  final VoidCallback? onDismiss;

  /// "Needs grade, unit and city", or null when nothing is missing.
  static String? needs(ResearchSuggestion r) {
    final words = [
      for (final f in [ResearchField.grade, ResearchField.unit, ResearchField.location])
        if (r.missing.contains(f)) f == ResearchField.location ? 'city' : f.name,
    ];
    if (words.isEmpty) return null;
    final list = words.length == 1
        ? words.single
        : '${words.sublist(0, words.length - 1).join(', ')} and ${words.last}';
    return 'Needs $list';
  }

  @override
  Widget build(BuildContext context) {
    final label = CsType.of(context).label;
    final body = _wellText(context);
    final tip = assist.kind == LiveAssistKind.tip;
    final answer = assist.kind == LiveAssistKind.answer || tip ? assist.answer : null;
    final research = assist.kind == LiveAssistKind.research ? assist.research : null;
    final heading = research != null
        ? 'LOOK THIS UP?'
        : answer?.source == AssistSource.changed
        ? 'CHANGED SINCE LAST TIME'
        : answer?.source == AssistSource.closing
        ? 'BEFORE YOU HANG UP'
        : tip
        ? 'GOOD TO KNOW'
        : assist.possible
        ? 'POSSIBLE QUESTION'
        : 'QUICK ANSWER';
    final source = answer == null ? null : '${assist.replay ? 'Replay · ' : ''}${answer.label}';
    final canOpen = answer?.callId != null && onOpenSource != null;
    return _Inset(
      action: onDismiss == null
          ? null
          : IconButton(
              key: const Key('assistDismiss'),
              tooltip: 'Hide',
              icon: const Icon(Icons.close, size: 18),
              onPressed: onDismiss,
            ),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ExcludeSemantics(child: Text(heading, style: label)),
            const SizedBox(height: Space.xs),
            if (answer != null && answer.lines.isNotEmpty) ClosingLines(answer.lines, style: body),
            if (answer != null && answer.lines.isEmpty) ...[
              Text(answer.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: body),
              if (answer.detail != null) ...[
                const SizedBox(height: Space.xxs),
                Text(answer.detail!, maxLines: 1, overflow: TextOverflow.ellipsis, style: body),
              ],
              if (canOpen)
                TextButton(
                  key: const Key('assistSource'),
                  style: TextButton.styleFrom(padding: EdgeInsets.zero, minimumSize: const Size(0, Shape.minTouch)),
                  onPressed: () => onOpenSource!(answer),
                  child: Text(source!, maxLines: 1, overflow: TextOverflow.ellipsis),
                )
              else ...[
                const SizedBox(height: Space.xs),
                Text(source!, maxLines: 1, overflow: TextOverflow.ellipsis, style: _wellSource(context)),
              ],
            ],
            if (research != null) ...[
              Text(
                ['${research.item} rate', ?research.grade, ?research.location].join(' · '),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: body,
              ),
              if (needs(research) case final n?) ...[
                const SizedBox(height: Space.xxs),
                Text(n, maxLines: 1, style: _wellSource(context)),
              ],
              if (onResearch != null) ...[
                const SizedBox(height: Space.sm),
                OutlinedButton.icon(
                  key: const Key('assistResearch'),
                  onPressed: () => onResearch!(research),
                  icon: const Icon(Icons.travel_explore, size: 18),
                  label: const Text('Look this up'),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
