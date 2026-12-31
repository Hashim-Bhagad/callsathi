/// Trust level rendering. A level always shows an icon and its words, never
/// colour alone, and never says "fake".
///
/// Loudness follows risk: Looks real is a quiet tint, Be careful is stronger,
/// Likely scam is the loudest (filled icon, solid edge). Checking and Not
/// checked stay neutral so they never read as a result.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart' show SoftVoice, WarningStrength;
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';

IconData trustIcon(TrustLevel level) => switch (level) {
  TrustLevel.checking => Icons.graphic_eq,
  TrustLevel.notChecked => Icons.remove_circle_outline,
  TrustLevel.looksReal => Icons.verified_user_outlined,
  TrustLevel.beCareful => Icons.warning_amber_rounded,
  // Filled: the loudest state gets the heaviest glyph.
  TrustLevel.likelyScam => Icons.gpp_bad,
};

IconData reasonIcon(String code) => switch (code) {
  'credential_request' => Icons.password,
  'digital_arrest' || 'authority' => Icons.local_police_outlined,
  'remote_access' => Icons.screen_share_outlined,
  'fake_kyc' || 'account_block' => Icons.badge_outlined,
  'collect_request' || 'money_request' => Icons.currency_rupee,
  'urgency' => Icons.timer_outlined,
  'secrecy' => Icons.visibility_off_outlined,
  'app_install' => Icons.install_mobile_outlined,
  'job_fee' || 'job_offer' => Icons.work_outline,
  'guaranteed_returns' || 'investment_tip' => Icons.trending_up,
  'power_cut' || 'power_bill' => Icons.bolt_outlined,
  'payment_change' || 'overpayment_refund' => Icons.account_balance_outlined,
  'new_number' => Icons.contact_phone_outlined,
  'ai_voice' || 'voice_unsure' || 'saved_contact_voice' => Icons.record_voice_over_outlined,
  'liveness_failed' || 'liveness_passed' => Icons.pin_outlined,
  'speaker_off' => Icons.volume_off_outlined,
  'audio_off' => Icons.hearing_disabled_outlined,
  'mic_unavailable' => Icons.mic_off_outlined,
  'offline' => Icons.cloud_off_outlined,
  'model_unavailable' => Icons.memory_outlined,
  'ended_undecided' => Icons.call_end_outlined,
  'alert' => Icons.sms_outlined,
  'otp' => Icons.shield_outlined,
  _ => Icons.info_outline,
};

bool isRisky(TrustLevel level) => level == TrustLevel.beCareful || level == TrustLevel.likelyScam;

/// The soft voice level: "Voice sounds unusual. Check who this is." Stored
/// as Be careful with only the soft voice reason ([WarningStrength.soft]).
/// It never says AI and never accuses: it is drawn quieter than a strong Be
/// careful, with a voice icon, and its advice replaces the call-back banner.
bool isSoftVoice(TrustState s) => WarningStrength.of(s) == WarningStrength.soft;

/// Today and "Needs you": why a Person's last call is flagged. A soft voice
/// level call reads "Unusual voice on the last call. Check who this is.",
/// never "Be careful".
String lastCallWords(TrustLevel level, {bool soft = false}) => soft ? SoftVoice.lastCall : '${level.label} on the last call';

/// The icon beside [lastCallWords].
IconData lastCallIcon(TrustLevel level, {bool soft = false}) => soft ? Icons.record_voice_over_outlined : trustIcon(level);

/// The level icon, or the voice icon for the soft level.
IconData trustStateIcon(TrustState s) => isSoftVoice(s) ? Icons.record_voice_over_outlined : trustIcon(s.level);

/// Soft is tinted like Looks real (quiet), in the Be careful colour.
double _fillAlpha(TrustLevel level, bool soft) => soft ? 0.08 : trustFillAlpha(level);
double _edgeAlpha(TrustLevel level, bool soft) => soft ? 0.35 : trustEdgeAlpha(level);

/// [trustFillAlpha] and [trustEdgeAlpha] for a whole state.
double trustStateFillAlpha(TrustState s) => _fillAlpha(s.level, isSoftVoice(s));
double trustStateEdgeAlpha(TrustState s) => _edgeAlpha(s.level, isSoftVoice(s));

/// Whether the level is a result (not Checking or Not checked).
bool isVerdict(TrustLevel level) => level == TrustLevel.looksReal || isRisky(level);

/// How strongly a level tints its surface: calm when safe, loud when not.
double trustFillAlpha(TrustLevel level) => switch (level) {
  TrustLevel.looksReal => 0.08,
  TrustLevel.beCareful => 0.12,
  TrustLevel.likelyScam => 0.18,
  TrustLevel.checking || TrustLevel.notChecked => 0.0,
};

double trustEdgeAlpha(TrustLevel level) => switch (level) {
  TrustLevel.looksReal => 0.35,
  TrustLevel.beCareful => 0.55,
  TrustLevel.likelyScam => 1.0,
  TrustLevel.checking || TrustLevel.notChecked => 0.0,
};

/// Why a Not checked call is not being checked, in a few words: no call
/// audio (off in Settings, or the mic did not start) before the speaker.
String? notCheckedWhy(TrustState s) {
  if (s.level != TrustLevel.notChecked) return null;
  final codes = {for (final r in s.reasons) r.code};
  if (codes.contains('audio_off')) return 'call audio is off';
  if (codes.contains('mic_unavailable')) return 'mic did not start';
  if (codes.contains('speaker_off')) return 'speaker is off';
  return null;
}

/// No call audio at all, so turning on the speaker would not help.
bool hasNoAudio(TrustState s) => s.reasons.any((r) => r.code == 'audio_off' || r.code == 'mic_unavailable');

/// The words a level shows, including "Not checked: speaker is off", and
/// "Voice sounds unusual" for the soft level.
String trustWords(TrustState s) {
  if (isSoftVoice(s)) return SoftVoice.title;
  final why = notCheckedWhy(s);
  return why == null ? s.level.label : '${s.level.label}: $why';
}

/// The overlay pill's words. Its icon already says "not checked", and the
/// long form was cut to "Not checked: speak..." in the pill.
String pillWords(TrustState s) {
  if (isSoftVoice(s)) return SoftVoice.short;
  final why = notCheckedWhy(s);
  return why == null ? s.level.label : '${why[0].toUpperCase()}${why.substring(1)}';
}

/// What to do when there is no call audio, or null.
String? noAudioHint(TrustState s) {
  final codes = {for (final r in s.reasons) r.code};
  if (codes.contains('audio_off')) return 'To check voices, turn on "Use call audio" in CallSathi Settings.';
  if (codes.contains('mic_unavailable')) {
    return 'Another app may be using the microphone. CallSathi tries again on the next call.';
  }
  return null;
}

/// Icon + words in the level's colour, on a tinted pill.
class TrustBadge extends StatelessWidget {
  const TrustBadge(this.level, {super.key, this.compact = false, this.suffix, this.soft = false});

  /// The badge for a whole state: the soft voice level reads "Unusual voice".
  TrustBadge.of(TrustState s, {Key? key, bool compact = false, String? suffix})
    : this(s.level, key: key, compact: compact, suffix: suffix, soft: isSoftVoice(s));
  final TrustLevel level;
  final bool compact;

  /// The soft voice level ([isSoftVoice]): "Unusual voice", quieter.
  final bool soft;

  /// e.g. ": speaker is off"
  final String? suffix;

  @override
  Widget build(BuildContext context) {
    final c = TrustColors.of(context).forLevel(level);
    final t = Theme.of(context).textTheme;
    final label = soft ? SoftVoice.short : level.label;
    final words = suffix == null ? label : '$label$suffix';
    final neutral = !isVerdict(level);
    return Semantics(
      label: soft ? 'Trust level: ${SoftVoice.words}' : 'Trust level: $words',
      excludeSemantics: true,
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: compact ? 7 : 10, vertical: compact ? 3 : 5),
        decoration: BoxDecoration(
          color: neutral ? Palette.ink3 : c.withValues(alpha: _fillAlpha(level, soft) + 0.02),
          borderRadius: BorderRadius.circular(compact ? Shape.radiusSmall : 8),
          border: Border.all(
            color: neutral ? Palette.hairline : c.withValues(alpha: _edgeAlpha(level, soft).clamp(0.4, 1.0)),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(soft ? Icons.record_voice_over_outlined : trustIcon(level), size: compact ? 14 : 16, color: c),
            SizedBox(width: compact ? 4 : 6),
            Flexible(
              child: Text(
                words,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: (compact ? t.labelMedium : t.labelLarge)?.copyWith(color: c, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The big level header: read at a glance, in under a second, in sunlight.
/// A tinted block with a 28 dp icon, the level words in 22 sp semibold, and
/// one honest caption. Announced to TalkBack when it changes.
class TrustVerdict extends StatelessWidget {
  const TrustVerdict(this.state, {super.key, this.caption, this.reasonCount, this.hideAdvice = false});
  final TrustState state;

  /// How many reasons are listed under the header; [TrustPanel] leaves out
  /// those a banner already says. Defaults to all of them.
  final int? reasonCount;

  /// Overrides the default caption.
  final String? caption;

  /// Omits the soft voice advice caption (the User marked the result a mistake).
  final bool hideAdvice;

  static String? defaultCaption(TrustState s) => switch (s.level) {
    TrustLevel.checking => 'Listening. A level shows once there is enough to go on.',
    TrustLevel.notChecked => notCheckedWhy(s) != null ? null : 'This call is not being checked.',
    // Never reassure past what is known.
    TrustLevel.looksReal => 'So far. CallSathi keeps checking.',
    // The soft level's one line of advice (it has no call-back banner).
    TrustLevel.beCareful when isSoftVoice(s) => SoftVoice.advice,
    TrustLevel.beCareful || TrustLevel.likelyScam => null,
  };

  @override
  Widget build(BuildContext context) {
    final level = state.level;
    final c = TrustColors.of(context).forLevel(level);
    final t = Theme.of(context).textTheme;
    final neutral = !isVerdict(level);
    final words = trustWords(state);
    final note = caption ?? (hideAdvice && isSoftVoice(state) ? null : defaultCaption(state));
    final reasons = reasonCount ?? state.reasons.length;
    return Semantics(
      container: true,
      liveRegion: true,
      label: 'Trust level: $words${note == null ? '' : '. $note'}',
      excludeSemantics: true,
      child: Container(
        padding: const EdgeInsets.fromLTRB(Space.md, Space.md, Space.md, Space.md),
        decoration: BoxDecoration(
          color: neutral ? Palette.ink3 : c.withValues(alpha: trustStateFillAlpha(state)),
          borderRadius: BorderRadius.circular(Shape.radius),
          border: Border.all(
            color: neutral ? Palette.hairline : c.withValues(alpha: trustStateEdgeAlpha(state)),
            width: level == TrustLevel.likelyScam ? 1.5 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(trustStateIcon(state), size: 28, color: c),
            const SizedBox(width: Space.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  // The count moves under the words before the words are cut.
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: Space.sm,
                      runSpacing: Space.xxs,
                      children: [
                        Text(
                          words,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: t.headlineSmall?.copyWith(color: neutral ? Palette.paper : c, fontSize: 22, height: 1.15),
                        ),
                        if (reasons > 0)
                          Text(
                            '$reasons ${reasons == 1 ? 'reason' : 'reasons'}',
                            style: CsType.of(context).label.copyWith(letterSpacing: 0.2),
                          ),
                      ],
                    ),
                  ),
                  if (note != null) ...[const SizedBox(height: Space.xxs), Text(note, style: t.bodySmall)],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class TrustReasonTile extends StatelessWidget {
  const TrustReasonTile(this.reason, {super.key, this.time});
  final TrustReason reason;
  final String? time;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(reasonIcon(reason.code), size: 16, color: reason.strong ? Palette.paper : Palette.grey500),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              reason.display,
              style: reason.strong ? t.bodyMedium?.copyWith(fontWeight: FontWeight.w500) : t.bodyMedium,
            ),
          ),
          if (time != null) ...[const SizedBox(width: 8), Text(time!, style: CsType.of(context).label)],
        ],
      ),
    );
  }
}

/// A one-line banner with an icon. Risk banners use the level colour; the
/// neutral ones use ink.
class InfoBanner extends StatelessWidget {
  const InfoBanner({
    super.key,
    required this.icon,
    required this.text,
    this.color = Palette.paper,
    this.action,
    this.iconColor,
    this.borderColor,
    this.busy = false,
    this.emphasis = false,
  });
  final IconData icon;
  final String text;
  final Color color;
  final Widget? action;

  /// Defaults to [color].
  final Color? iconColor;

  /// Defaults to a hairline (neutral) or [color] at 40%.
  final Color? borderColor;

  /// Shows a small spinner in place of the icon (a static icon with reduced motion).
  final bool busy;

  /// Semibold text, for the one banner that is the next step.
  final bool emphasis;

  @override
  Widget build(BuildContext context) {
    final neutral = color == Palette.paper;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final ic = iconColor ?? color;
    final style = Theme.of(context).textTheme.bodyMedium
        ?.copyWith(color: color, fontWeight: emphasis ? FontWeight.w600 : null);
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: Shape.minTouch),
      padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 10),
      decoration: BoxDecoration(
        color: neutral ? Palette.ink3 : color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(Shape.radius),
        border: Border.all(color: borderColor ?? (neutral ? Palette.hairline : color.withValues(alpha: 0.40))),
      ),
      child: LayoutBuilder(
        builder: (context, box) {
          final stack = action != null && _stack(context, box, style);
          final line = Row(
            children: [
              SizedBox(
                width: 18,
                height: 18,
                child: busy && !reduce
                    ? Padding(
                        padding: const EdgeInsets.all(1.5),
                        child: CircularProgressIndicator(strokeWidth: 2, color: ic),
                      )
                    : Icon(icon, size: 18, color: ic),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(text, style: style)),
              if (action != null && !stack) action!,
            ],
          );
          if (!stack) return line;
          // Not enough room beside the text: the action goes under it, at the end.
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              line,
              Align(alignment: AlignmentDirectional.centerEnd, child: action),
            ],
          );
        },
      ),
    );
  }

  /// True when the text would need more than about half the row beside the
  /// action (long copy, a narrow screen or large font).
  bool _stack(BuildContext context, BoxConstraints box, TextStyle? style) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final width = painter.width;
    painter.dispose();
    // Icon + gap (28) and roughly 140 dp for a text button.
    return width > box.maxWidth - 28 - 140;
  }
}

IconData bannerIcon(TrustBannerKind kind) => switch (kind) {
  TrustBannerKind.turnOnSpeaker => Icons.volume_up_outlined,
  TrustBannerKind.checkingWhatWasSaid => Icons.manage_search,
  TrustBannerKind.offline => Icons.cloud_off_outlined,
  TrustBannerKind.callBack => Icons.phone_callback_outlined,
};

/// The banners a [TrustState] needs. Yellow and red always offer the call-back
/// step (user story 35), even when the brain sent a different banner. The
/// soft voice level does not: its own advice says what to do.
///
/// [speakerOff] (live calls only): "Turn on the speaker" stays while it is
/// off, even after the brain's one banner became the call-back step. Live
/// check and the voice check both need to hear the Other party.
List<TrustBanner> bannersFor(TrustState s, {bool speakerOff = false}) {
  final out = <TrustBanner>[];
  if (s.banner != null) out.add(s.banner!);
  if (isRisky(s.level) && !isSoftVoice(s) && s.banner?.kind != TrustBannerKind.callBack) out.add(TrustBanner.callBack);
  if (speakerOff && !out.any((b) => b.kind == TrustBannerKind.turnOnSpeaker)) out.add(TrustBanner.turnOnSpeaker);
  return out;
}

/// One Trust banner, styled by what it asks of the User:
/// - turn on the speaker: amber edge and icon ("act here", never a warning);
/// - checking what was said: neutral, with a spinner (a check is running);
/// - offline: neutral;
/// - call back: the level colour, semibold (the safe next step).
class TrustBannerView extends StatelessWidget {
  const TrustBannerView(this.banner, {super.key, required this.level});
  final TrustBanner banner;
  final TrustLevel level;

  @override
  Widget build(BuildContext context) {
    final icon = bannerIcon(banner.kind);
    return switch (banner.kind) {
      TrustBannerKind.turnOnSpeaker => InfoBanner(
        icon: icon,
        text: banner.text,
        iconColor: Palette.amber500,
        borderColor: Palette.amber500.withValues(alpha: 0.5),
      ),
      TrustBannerKind.checkingWhatWasSaid => Semantics(
        liveRegion: true,
        child: InfoBanner(icon: icon, text: banner.text, iconColor: Palette.grey500, busy: true),
      ),
      TrustBannerKind.offline => InfoBanner(icon: icon, text: banner.text, iconColor: Palette.grey500),
      TrustBannerKind.callBack => CallBackStep(
        text: banner.text,
        color: isRisky(level) ? TrustColors.of(context).forLevel(level) : Palette.paper,
      ),
    };
  }
}

/// The safe next step ("Hang up and call back on the official number"). It
/// is advice, not something to tap, so it is drawn as words with a leading
/// icon and no box: a boxed line read as a button that did nothing.
class CallBackStep extends StatelessWidget {
  const CallBackStep({super.key, required this.text, this.color = Palette.paper});
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium?.copyWith(color: color, fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            // Centres the icon on the first line of text.
            padding: const EdgeInsets.only(top: 1),
            child: ExcludeSemantics(child: Icon(bannerIcon(TrustBannerKind.callBack), size: 18, color: color)),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: style)),
        ],
      ),
    );
  }
}

/// Level, reasons and banners for one [TrustState]. Used by Call detail and
/// by the overlay's expanded card.
class TrustPanel extends StatelessWidget {
  const TrustPanel(
    this.state, {
    super.key,
    this.maxReasons,
    this.prominent = false,
    this.speakerOff = false,
    this.afterCall = false,
    this.hideCallBack = false,
  });
  final TrustState state;
  final int? maxReasons;

  /// On a call that has ended (Call detail): there is nothing to hang up, so
  /// the call-back step reads [afterCallBack] instead.
  final bool afterCall;

  /// No call-back step at all: the User marked this result a mistake.
  final bool hideCallBack;

  /// The call-back step on an ended call.
  static const afterCallBack = TrustBanner(
    TrustBannerKind.callBack,
    'If you need to check, call back on the official number, not this one.',
  );

  /// During a live call with the speaker off (see [bannersFor]).
  final bool speakerOff;

  /// The big [TrustVerdict] header instead of the badge row (the live overlay).
  final bool prominent;

  @override
  Widget build(BuildContext context) {
    final banners = [
      for (final b in bannersFor(state, speakerOff: speakerOff))
        if (b.kind != TrustBannerKind.callBack)
          b
        else if (!hideCallBack)
          afterCall ? afterCallBack : b,
    ];
    // A reason that a banner already says in the same words is shown once.
    // On the soft level the header already says the voice sounds unusual.
    final soft = isSoftVoice(state);
    final all = [
      for (final r in state.reasons)
        if (!banners.any((b) => b.text == r.text) && !(soft && r.code == 'voice_unsure')) r,
    ];
    final reasons = maxReasons == null ? all : all.take(maxReasons!).toList();
    final hidden = all.length - reasons.length;
    final hint = noAudioHint(state);
    final why = notCheckedWhy(state);
    // The call-back step goes right under the level when the call is risky,
    // so the safe next step is the second thing the User reads.
    final callBack = banners.where((b) => b.kind == TrustBannerKind.callBack).toList();
    final others = banners.where((b) => b.kind != TrustBannerKind.callBack).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (prominent)
          TrustVerdict(state, reasonCount: all.length, hideAdvice: hideCallBack)
        else
          // No Spacer: beside a Flexible it took half the room and cut the
          // badge to "Not checked:...".
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(child: TrustBadge.of(state, suffix: why == null ? null : ': $why')),
              if (all.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(
                    '${all.length} ${all.length == 1 ? 'reason' : 'reasons'}',
                    style: CsType.of(context).label.copyWith(letterSpacing: 0.2),
                  ),
                ),
            ],
          ),
        for (final b in callBack) ...[const SizedBox(height: 8), TrustBannerView(b, level: state.level)],
        // The soft level's advice: the big header carries it as its caption.
        if (soft && !prominent && !hideCallBack) ...[
          const SizedBox(height: 8),
          CallBackStep(
            key: const Key('softVoiceAdvice'),
            text: SoftVoice.advice,
            color: TrustColors.of(context).forLevel(state.level),
          ),
        ],
        for (final b in others) ...[const SizedBox(height: 8), TrustBannerView(b, level: state.level)],
        if (hint != null) ...[
          const SizedBox(height: 8),
          InfoBanner(icon: Icons.settings_outlined, text: hint, iconColor: Palette.amber500),
        ],
        if (reasons.isNotEmpty) const SizedBox(height: 6),
        for (final r in reasons) TrustReasonTile(r),
        if (hidden > 0)
          Padding(
            padding: const EdgeInsets.only(top: 2, left: 26),
            child: Text(
              '$hidden more ${hidden == 1 ? 'reason' : 'reasons'}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }
}
