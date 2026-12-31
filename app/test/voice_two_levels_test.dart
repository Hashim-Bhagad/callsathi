import 'package:callsathi/platform/adapters/buzzer.dart';
import 'package:callsathi/platform/adapters/warning_alerts.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi/ui/trust.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart' show SoftVoice, TrustReasons;
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart' show FontLoader, SystemChannels, rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The soft voice level on screen and at the ear: "Voice sounds unusual.
/// Check who this is." It never says AI, never accuses, and is quieter than
/// the strong warning.
const soft = TrustState(level: TrustLevel.beCareful, reasons: [TrustReasons.voiceUnsure], meter: [0.3, 0.6, 0.6]);
const strong = TrustState(
  level: TrustLevel.beCareful,
  reasons: [TrustReason(code: 'ai_voice', text: 'The voice sounds AI-made')],
);
const callBack = 'Hang up and call back on the official number';

/// Nothing the soft level shows says AI, the meter's name included.
void expectNoAiWord(WidgetTester tester) {
  for (final s in visibleStrings(tester)) {
    expect(RegExp(r'\bAI\b').hasMatch(s), isFalse, reason: 'soft copy says AI: $s');
  }
  expectNoFakeWord(tester);
}

class _Buzzer implements Buzzer {
  final patterns = <List<int>>[];

  @override
  Future<void> buzz({List<int> pattern = BuzzPatterns.otpShield}) async => patterns.add(pattern);
}

class _Notices implements WarningNotices {
  final shown = <String>[];
  int cancels = 0;

  @override
  Future<void> show({required String title, required String body}) async => shown.add(title);

  @override
  Future<void> cancel() async => cancels++;
}

void main() {
  // The app's text font, so the pill fit is measured as on the phone.
  setUpAll(() async {
    await (FontLoader('Geist')..addFont(rootBundle.load('assets/fonts/Geist-Variable.ttf'))).load();
  });

  group('overlay pill', () {
    Widget pillWindow(LiveCallView view) => MaterialApp(
      theme: buildCallSathiTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          // The pill's real window: 260 x 72 dp with the pill margin inside.
          child: SizedBox(
            width: 260,
            height: 72,
            child: Padding(
              padding: OverlaySurface.pillMargin,
              child: Align(
                alignment: Alignment.topLeft,
                child: OverlayPill(view: view, haptics: false),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('shows the soft words with a voice icon, and the full words to TalkBack', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(pillWindow(const LiveCallView(trust: soft, speakerOn: true)));
      expect(find.text(SoftVoice.short), findsOneWidget);
      expect(find.text('Be careful'), findsNothing);
      expect(find.byIcon(Icons.record_voice_over_outlined), findsOneWidget);
      expect(find.byIcon(trustIcon(TrustLevel.beCareful)), findsNothing);
      expect(find.bySemanticsLabel('Trust check: ${SoftVoice.title}. Tap to open.'), findsOneWidget);
      expectNoAiWord(tester);
    });

    // With the app's real text font (Geist), as on the phone: the test font
    // draws every letter 1 em wide. The pill clamps text at 1.3x.
    for (final scale in [1.0, 1.3, 2.0]) {
      testWidgets('the soft words are never cut in the 260 x 72 dp window at ${scale}x text', (tester) async {
        await usePhone(tester);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpWidget(pillWindow(const LiveCallView(trust: soft, speakerOn: true)));
        expect(tester.takeException(), isNull);
        expect(tester.renderObject<RenderParagraph>(find.text(SoftVoice.short)).didExceedMaxLines, isFalse);
      });
    }

    testWidgets('no overlay haptic for the soft level; a rise from it to strong buzzes once', (tester) async {
      await usePhone(tester);
      final haptics = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics.add(call.arguments);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      await tester.pumpWidget(themed(const OverlayPill(view: LiveCallView(trust: TrustState.initial))));
      await tester.pumpWidget(themed(const OverlayPill(view: LiveCallView(trust: soft))));
      expect(haptics, isEmpty, reason: "the Guard's one light tap is the soft level's only haptic");
      await tester.pumpWidget(themed(const OverlayPill(view: LiveCallView(trust: strong))));
      expect(haptics, ['HapticFeedbackType.mediumImpact']);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('the strong warning keeps "Be careful" and its icon', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(pillWindow(const LiveCallView(trust: strong, speakerOn: true)));
      expect(find.text('Be careful'), findsOneWidget);
      expect(find.byIcon(trustIcon(TrustLevel.beCareful)), findsOneWidget);
    });
  });

  group('overlay card', () {
    testWidgets('the soft header, its one line of advice, and no "Hang up" banner', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(themed(const OverlayCard(view: LiveCallView(trust: soft, speakerOn: true), haptics: false)));
      expect(find.text(SoftVoice.title), findsOneWidget);
      expect(find.text(SoftVoice.advice), findsOneWidget);
      expect(find.text(callBack), findsNothing);
      // The header already says it: the reason is not listed again.
      expect(find.text(SoftVoice.words), findsNothing);
      expect(find.text('Be careful'), findsNothing);
      expectNoAiWord(tester);
    });

    testWidgets('offers the call back on a number the User already has', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(
        themed(OverlayCard(view: const LiveCallView(trust: soft, speakerOn: true), haptics: false, onCallBackTrusted: () {})),
      );
      expect(find.byKey(const Key('callBackTrusted')), findsOneWidget);
      expect(find.text('Call back on a number you already trust'), findsOneWidget);
      await tester.pumpWidget(
        themed(
          OverlayCard(
            view: const LiveCallView(trust: soft, speakerOn: true, otherPartyName: 'Ravi'),
            haptics: false,
            onCallBackTrusted: () {},
          ),
        ),
      );
      expect(find.text('Call Ravi on the saved number'), findsOneWidget);
    });

    testWidgets('the strong warning keeps its words and the call-back banner', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(themed(const OverlayCard(view: LiveCallView(trust: strong, speakerOn: true), haptics: false)));
      expect(find.text('Be careful'), findsOneWidget);
      expect(find.text(callBack), findsOneWidget);
      expect(find.text(SoftVoice.advice), findsNothing);
    });
  });

  group('Call detail and the Calls feed', () {
    testWidgets('the panel shows the soft badge and the advice, not the call-back banner', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(themed(const TrustPanel(soft, afterCall: true)));
      expect(find.text(SoftVoice.short), findsOneWidget);
      expect(find.byKey(const Key('softVoiceAdvice')), findsOneWidget);
      expect(find.text(SoftVoice.advice), findsOneWidget);
      expect(find.text(TrustPanel.afterCallBack.text), findsNothing);
      expect(find.text('Be careful'), findsNothing);
      expect(find.bySemanticsLabel('Trust level: ${SoftVoice.words}'), findsOneWidget);
      expectNoAiWord(tester);
    });

    testWidgets('marked as a mistake: no advice either (non-prominent and prominent)', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(themed(const TrustPanel(soft, afterCall: true, hideCallBack: true)));
      expect(find.text(SoftVoice.advice), findsNothing);
      await tester.pumpWidget(themed(const TrustPanel(soft, afterCall: true, prominent: true, hideCallBack: true)));
      expect(find.text(SoftVoice.advice), findsNothing);
      // Prominent without mistake still shows the advice.
      await tester.pumpWidget(themed(const TrustPanel(soft, afterCall: true, prominent: true, hideCallBack: false)));
      expect(find.text(SoftVoice.advice), findsOneWidget);
    });

    testWidgets('the compact feed badge reads "Unusual voice"; a strong one "Be careful"', (tester) async {
      await usePhone(tester);
      await tester.pumpWidget(themed(TrustBadge.of(soft, compact: true)));
      expect(find.text(SoftVoice.short), findsOneWidget);
      await tester.pumpWidget(themed(TrustBadge.of(strong, compact: true)));
      expect(find.text('Be careful'), findsOneWidget);
    });

    test('words for each place', () {
      expect(pillWords(soft), 'Unusual voice');
      expect(trustWords(soft), 'Voice sounds unusual');
      expect(TrustVerdict.defaultCaption(soft), SoftVoice.advice);
      expect(soft.reasons.single.text, 'Voice sounds unusual. Check who this is.');
      expect(bannersFor(soft), isEmpty);
      expect(bannersFor(strong).single.kind, TrustBannerKind.callBack);
      expect(isSoftVoice(soft), isTrue);
      expect(isSoftVoice(strong), isFalse);
    });
  });

  group('at the ear (WarningAlerter)', () {
    LiveCallView at(TrustState s) => LiveCallView(trust: s);

    test('the soft level: one light tap, no heads-up notice', () async {
      final buzzer = _Buzzer();
      final notices = _Notices();
      final a = WarningAlerter(buzzer: buzzer, notices: notices, vibrateOnWarnings: () async => true);
      expect(a.onFrame('call-1', at(const TrustState(level: TrustLevel.checking))), isNull);
      expect(a.onFrame('call-1', at(soft)), WarningAlert.softVoice);
      expect(a.onFrame('call-1', at(soft)), isNull, reason: 'a hold');
      await Future<void>.delayed(Duration.zero);
      expect(buzzer.patterns, [BuzzPatterns.softVoice]);
      expect(notices.shown, isEmpty);
      expect(BuzzPatterns.softVoice, isNot(BuzzPatterns.beCareful));
      expect(BuzzPatterns.softVoice.length, 2, reason: 'one pulse');
    });

    test('soft then strong: the strong warning still buzzes and notifies', () async {
      final buzzer = _Buzzer();
      final notices = _Notices();
      final a = WarningAlerter(buzzer: buzzer, notices: notices, vibrateOnWarnings: () async => true);
      a.onFrame('call-1', at(soft));
      expect(a.onFrame('call-1', at(strong)), WarningAlert.beCareful);
      expect(a.onFrame('call-1', at(soft)), isNull, reason: 'a fall');
      await Future<void>.delayed(Duration.zero);
      expect(buzzer.patterns, [BuzzPatterns.softVoice, BuzzPatterns.beCareful]);
      expect(notices.shown, ['Be careful on this call']);
    });

    test('"Vibrate on warnings" off: the soft level does nothing at all', () async {
      final buzzer = _Buzzer();
      final notices = _Notices();
      final a = WarningAlerter(buzzer: buzzer, notices: notices, vibrateOnWarnings: () async => false);
      a.onFrame('call-1', at(soft));
      await Future<void>.delayed(Duration.zero);
      expect(buzzer.patterns, isEmpty);
      expect(notices.shown, isEmpty);
    });

    test('a strong Be careful with the soft reason and a money ask is not soft', () {
      final r = WarningRise();
      const both = TrustState(
        level: TrustLevel.beCareful,
        reasons: [TrustReasons.voiceUnsure, TrustReason(code: 'money_request', text: 'Asked for money')],
      );
      expect(r.nextState('a', both), WarningAlert.beCareful);
    });

    test('the notice words for the soft reason never say AI', () {
      final text = WarningNotice.fixedText('voice_unsure')!;
      expect(text, SoftVoice.words);
      expect(RegExp(r'\bAI\b').hasMatch(text), isFalse);
    });
  });
}
