import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/common.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi/ui/trust.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

const otp = TrustReason(code: 'credential_request', text: 'Asked for your OTP', quote: 'OTP bata dijiye', strong: true);
const ai = TrustReason(code: 'ai_voice', text: 'Voice sounds AI-generated. Many genuine businesses use AI voices.');
const callBack = 'Hang up and call back on the official number';

void main() {
  testWidgets('every Trust level shows its icon and its words, in its colour', (tester) async {
    await usePhone(tester);
    for (final level in TrustLevel.values) {
      await tester.pumpWidget(themed(TrustBadge(level)));
      expect(find.text(level.label), findsOneWidget, reason: level.name);
      final icon = tester.widget<Icon>(find.byIcon(trustIcon(level)));
      final text = tester.widget<Text>(find.text(level.label));
      expect(icon.color, TrustColors.signal.forLevel(level));
      expect(text.style?.color, icon.color, reason: 'words and icon share the level colour');
      expect(icon.color, isNot(const Color(0xFFFFB224)), reason: 'amber is never a warning');
      expectNoFakeWord(tester);
    }
  });

  testWidgets('yellow and red always offer the call-back banner; green does not', (tester) async {
    await usePhone(tester);
    final cases = {
      const TrustState(level: TrustLevel.beCareful, reasons: [ai]): true,
      const TrustState(level: TrustLevel.likelyScam, reasons: [otp]): true,
      // Brain sent a different banner: the call-back step is still there.
      const TrustState(level: TrustLevel.likelyScam, reasons: [otp], banner: TrustBanner.checkingWhatWasSaid): true,
      const TrustState(level: TrustLevel.looksReal): false,
      const TrustState(level: TrustLevel.checking): false,
    };
    for (final MapEntry(key: state, value: expected) in cases.entries) {
      await tester.pumpWidget(themed(TrustPanel(state)));
      expect(find.text(callBack), expected ? findsOneWidget : findsNothing, reason: '$state');
      expect(find.text(state.level.label), findsOneWidget);
      expectNoFakeWord(tester);
    }
  });

  testWidgets('reasons show their exact quote', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(themed(const TrustPanel(TrustState(level: TrustLevel.likelyScam, reasons: [otp]))));
    expect(find.text("Asked for your OTP: 'OTP bata dijiye'"), findsOneWidget);
    expect(find.text('1 reason'), findsOneWidget);
  });

  testWidgets('a reason a banner already says shows once, and is not counted', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      themed(
        const TrustPanel(
          TrustState(
            level: TrustLevel.checking,
            reasons: [TrustReason(code: 'offline', text: 'Voice check only (offline)')],
            banner: TrustBanner.offline,
          ),
        ),
      ),
    );
    expect(find.text('Voice check only (offline)'), findsOneWidget);
    expect(find.text('1 reason'), findsNothing);

    // The overlay's big header counts the same way.
    await tester.pumpWidget(
      themed(
        const TrustPanel(
          TrustState(
            level: TrustLevel.checking,
            reasons: [TrustReason(code: 'offline', text: 'Voice check only (offline)')],
            banner: TrustBanner.offline,
          ),
          prominent: true,
        ),
      ),
    );
    expect(find.text('Voice check only (offline)'), findsOneWidget);
    expect(find.text('1 reason'), findsNothing);
  });

  testWidgets('speaker off reads "Not checked: speaker is off"', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      themed(
        const TrustPanel(
          TrustState(
            level: TrustLevel.notChecked,
            reasons: [TrustReason(code: 'speaker_off', text: 'The speaker is off')],
            banner: TrustBanner.turnOnSpeaker,
          ),
        ),
      ),
    );
    expect(find.text('Not checked: speaker is off'), findsOneWidget);
    expect(find.text('Turn on the speaker so CallSathi can check this call'), findsOneWidget);
  });

  testWidgets('overlay pill and card: icon + words, REPLAY label, Live check digits', (tester) async {
    await usePhone(tester);
    const view = LiveCallView(
      trust: TrustState(level: TrustLevel.likelyScam, reasons: [otp, ai], meter: [0.2, 0.8, 0.9, 0.7]),
      replay: true,
      streaming: true,
    );
    await tester.pumpWidget(themed(const OverlayPill(view: view)));
    expect(find.byIcon(trustIcon(TrustLevel.likelyScam)), findsOneWidget);
    expect(find.text('Likely scam'), findsOneWidget);
    expect(find.text('REPLAY'), findsOneWidget);
    expectNoFakeWord(tester);

    final now = DateTime(2026, 12, 15, 12);
    final withLiveness = LiveCallView(
      trust: view.trust,
      replay: true,
      liveness: LivenessView(
        digits: const [4, 7, 2, 9],
        colourWord: 'neela',
        status: LivenessStatus.pending,
        expiresAtMs: now.add(const Duration(seconds: 30)).millisecondsSinceEpoch,
      ),
    );
    await tester.pumpWidget(themed(OverlayCard(view: withLiveness, now: () => now)));
    expect(find.text('4 7 2 9'), findsOneWidget);
    expect(find.text('neela'), findsOneWidget);
    expect(find.text('30s'), findsOneWidget);
    expect(find.text(callBack), findsOneWidget);
    expect(find.text('REPLAY'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.pumpWidget(
      themed(
        OverlayCard(
          view: const LiveCallView(trust: TrustState(level: TrustLevel.checking), speakerOn: true),
          onLiveCheck: () {},
        ),
      ),
    );
    expect(find.widgetWithText(PrimaryAction, 'Live check'), findsOneWidget);
    // With the speaker off it waits: no button that cannot be used yet,
    // one line that says what to do.
    await tester.pumpWidget(
      themed(
        OverlayCard(view: const LiveCallView(trust: TrustState(level: TrustLevel.checking)), onLiveCheck: () {}),
      ),
    );
    expect(find.widgetWithText(PrimaryAction, 'Live check'), findsNothing);
    expect(find.text('Turn on the speaker to use a Live check.'), findsOneWidget);
  });

  testWidgets('OTP shield', (tester) async {
    await usePhone(tester);
    var dismissed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCallSathiTheme(),
        home: OtpShield(onDismiss: () => dismissed = true),
      ),
    );
    expect(find.text('Do not read this code out.'), findsOneWidget);
    expect(find.text('Banks never ask for it.'), findsOneWidget);
    await tester.pumpAndSettle(); // past OtpShield.armAfter
    await tester.tap(find.text('Dismiss'));
    expect(dismissed, isTrue);
    expectNoFakeWord(tester);
  });

  testWidgets('the verdict never reassures past what is known', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(themed(const TrustPanel(TrustState(level: TrustLevel.looksReal), prominent: true)));
    expect(find.text('Looks real'), findsOneWidget);
    expect(find.text('So far. CallSathi keeps checking.'), findsOneWidget);

    await tester.pumpWidget(themed(const TrustPanel(TrustState(level: TrustLevel.checking), prominent: true)));
    expect(find.text('Checking'), findsOneWidget);
    expect(find.textContaining('enough to go on'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('risky: the call-back step comes before the reasons', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      themed(const TrustPanel(TrustState(level: TrustLevel.likelyScam, reasons: [otp]), prominent: true)),
    );
    final back = tester.getTopLeft(find.text(callBack)).dy;
    final reason = tester.getTopLeft(find.text("Asked for your OTP: 'OTP bata dijiye'")).dy;
    expect(back, lessThan(reason));
    expect(find.text('1 reason'), findsOneWidget);
  });

  testWidgets('Checking what was said shows a check in progress', (tester) async {
    await tester.pumpWidget(
      themed(const TrustPanel(TrustState(level: TrustLevel.checking, banner: TrustBanner.checkingWhatWasSaid))),
    );
    expect(find.text('Checking what was said'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('Live check: inconclusive never counts against the Other party', (tester) async {
    await usePhone(tester);
    final now = DateTime(2026, 12, 15, 12);
    await tester.pumpWidget(
      themed(
        LivenessPanel(
          now: () => now,
          liveness: LivenessView(
            digits: const [4, 7, 2, 9],
            colourWord: 'neela',
            status: LivenessStatus.inconclusive,
            expiresAtMs: now.millisecondsSinceEpoch,
          ),
        ),
      ),
    );
    expect(find.text('Inconclusive'), findsOneWidget);
    expect(find.text('This does not count against them.'), findsOneWidget);
  });

  testWidgets('the level badge gets the room the reason count leaves, not half of it', (tester) async {
    // Wide, because the test font draws every letter as a square.
    tester.view.physicalSize = const Size(900, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      themed(
        const TrustPanel(
          TrustState(
            level: TrustLevel.notChecked,
            reasons: [TrustReason(code: 'speaker_off', text: 'The speaker is off')],
          ),
        ),
      ),
    );
    expect(tester.renderObject<RenderParagraph>(find.text('Not checked: speaker is off')).didExceedMaxLines, isFalse);
    expect(find.text('1 reason'), findsOneWidget);
  });

  testWidgets('the pill says "Speaker is off"; its label keeps the full words', (tester) async {
    await usePhone(tester);
    const view = LiveCallView(
      trust: TrustState(
        level: TrustLevel.notChecked,
        reasons: [TrustReason(code: 'speaker_off', text: 'The speaker is off')],
        banner: TrustBanner.turnOnSpeaker,
      ),
    );
    await tester.pumpWidget(themed(const Center(child: OverlayPill(view: view, haptics: false))));
    expect(find.text('Speaker is off'), findsOneWidget);
    expect(find.bySemanticsLabel('Trust check: Not checked: speaker is off. Tap to open.'), findsOneWidget);
  });

  testWidgets('overlay pill is at least 48 dp tall', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      themed(
        const Center(
          child: OverlayPill(view: LiveCallView(trust: TrustState.initial)),
        ),
      ),
    );
    expect(tester.getSize(find.byType(OverlayPill)).height, greaterThanOrEqualTo(48));
  });

  group('Quick answer on the overlay card', () {
    const live = LiveCallView(trust: TrustState(level: TrustLevel.checking), streaming: true);

    testWidgets('offered on a live call in pitch mode; a tap asks', (tester) async {
      var asked = 0;
      await tester.pumpWidget(themed(OverlayCard(view: live, haptics: false, onQuickAnswer: () => asked++)));
      await tester.ensureVisible(find.byKey(const Key('quickAnswer')));
      await tester.tap(find.byKey(const Key('quickAnswer')));
      expect(asked, 1);
    });

    testWidgets('not offered without pitch mode, on a replay or on a risky call', (tester) async {
      await tester.pumpWidget(themed(const OverlayCard(view: live, haptics: false)));
      expect(find.text('Quick answer'), findsNothing);
      await tester.pumpWidget(
        themed(
          OverlayCard(
            view: const LiveCallView(trust: TrustState(level: TrustLevel.checking), streaming: true, replay: true),
            haptics: false,
            onQuickAnswer: () {},
          ),
        ),
      );
      expect(find.text('Quick answer'), findsNothing);
      await tester.pumpWidget(
        themed(
          OverlayCard(
            view: const LiveCallView(trust: TrustState(level: TrustLevel.likelyScam), streaming: true),
            haptics: false,
            onQuickAnswer: () {},
          ),
        ),
      );
      expect(find.text('Quick answer'), findsNothing);
    });

    testWidgets('working, answered with its source, and the misses', (tester) async {
      Future<void> show(QuickAnswerView a) =>
          tester.pumpWidget(themed(OverlayCard(view: live, haptics: false, quickAnswer: a, onQuickAnswer: () {})));
      await show(const QuickAnswerView(QuickAnswerState.working));
      expect(find.text('Looking in your Memory'), findsOneWidget);
      expect(find.byTooltip('Ask again'), findsNothing);

      await show(
        const QuickAnswerView(
          QuickAnswerState.answered,
          text: 'Kajaria GVT 2x2 is ₹48 per sq ft.',
          source: 'Note: Tile pitch',
        ),
      );
      expect(find.text('Kajaria GVT 2x2 is ₹48 per sq ft.'), findsOneWidget);
      expect(find.text('Note: Tile pitch'), findsOneWidget);
      expect(find.byTooltip('Ask again'), findsOneWidget);

      await show(const QuickAnswerView(QuickAnswerState.notFound));
      expect(find.text('Nothing in your Memory answers that.'), findsOneWidget);
      await show(const QuickAnswerView(QuickAnswerState.unavailable));
      expect(find.text('No answer right now. Try again in a moment.'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('UI M14: a long answer never runs under the Ask again button', (tester) async {
      const long = 'Kajaria GVT 2x2 is ₹48 per sq ft, and the 600 by 1200 slab is ₹62 per sq ft '
          'with free delivery inside the city limits for orders over 500 sq ft.';
      await tester.pumpWidget(
        themed(
          OverlayCard(
            view: live,
            haptics: false,
            quickAnswer: const QuickAnswerView(QuickAnswerState.answered, text: long),
            onQuickAnswer: () {},
          ),
        ),
      );
      final button = tester.getRect(find.byKey(const Key('quickAnswerAgain')));
      final text = tester.getRect(find.text(long));
      expect(text.right, lessThanOrEqualTo(button.left), reason: 'answer $text, button $button');
    });

    test('the Guard message round-trips', () {
      const a = QuickAnswerView(QuickAnswerState.answered, text: 'Yes', source: 'Ramesh · 3 Dec · 02:14');
      final b = QuickAnswerView.fromJson(a.toJson())!;
      expect((b.state, b.text, b.source), (a.state, a.text, a.source));
      expect(QuickAnswerView.fromJson({'state': 'bogus'}), isNull);
      expect(QuickAnswerView.fromJson('x'), isNull);
    });
  });
}
