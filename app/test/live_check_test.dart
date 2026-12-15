import 'package:callsathi/data/providers.dart' show ProfileKeys;
import 'package:callsathi/guard/guard_brain_binding.dart' show guardSettings;
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Key;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// Live check wording and steps (FINAL_PLAN 6.4) and the 20 s tier-2
/// setting (FINAL_PLAN 6.2).
void main() {
  final now = DateTime(2026, 12, 15, 14, 30, 40);
  LivenessView view(LivenessStatus status, {bool manual = false, String? detail}) => LivenessView(
    digits: const [4, 7, 2, 9],
    colourWord: 'neela',
    expiresAtMs: DateTime(2026, 12, 15, 14, 31).millisecondsSinceEpoch,
    status: status,
    manual: manual,
    detail: detail,
  );

  testWidgets('while it runs: "Ask them to repeat this", read it out first, then they say it back', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(themed(LivenessPanel(liveness: view(LivenessStatus.pending), now: () => now)));
    expect(find.text('Ask them to repeat this'), findsOneWidget);
    expect(find.text('Read it out once. Then they say it back.'), findsOneWidget);
    expect(find.text('They repeated it'), findsNothing, reason: 'a streamed call judges by itself');
    expectNoFakeWord(tester);
  });

  testWidgets('Saved contact: "They repeated it" and "They didn\'t"', (tester) async {
    await usePhone(tester);
    final taps = <bool>[];
    await tester.pumpWidget(
      themed(LivenessPanel(liveness: view(LivenessStatus.pending, manual: true), onManual: taps.add, now: () => now)),
    );
    expect(find.text('Read it out once. Then listen as they say it back.'), findsOneWidget);
    await tester.tap(find.text('They repeated it'));
    await tester.tap(find.text("They didn't"));
    expect(taps, [true, false]);
    expect(find.text('They said it right'), findsNothing);
  });

  testWidgets('Inconclusive offers "Try again" and the call-back step', (tester) async {
    await usePhone(tester);
    var retried = 0;
    await tester.pumpWidget(
      themed(LivenessPanel(liveness: view(LivenessStatus.inconclusive), onRetry: () => retried++, now: () => now)),
    );
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Call back on the official number'), findsOneWidget);
    expect(find.text('This does not count against them.'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    expect(retried, 1);
    expectNoFakeWord(tester);
  });

  testWidgets('the call-back step is only for Inconclusive, and not twice', (tester) async {
    await usePhone(tester);
    for (final status in [LivenessStatus.pending, LivenessStatus.passed, LivenessStatus.failed]) {
      await tester.pumpWidget(themed(LivenessPanel(liveness: view(status), now: () => now)));
      expect(find.byKey(const Key('livenessCallBack')), findsNothing, reason: status.name);
    }
    await tester.pumpWidget(
      themed(LivenessPanel(liveness: view(LivenessStatus.inconclusive), callBackShown: true, now: () => now)),
    );
    expect(find.byKey(const Key('livenessCallBack')), findsNothing);
  });

  testWidgets('a pass shows the response delay', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      themed(
        LivenessPanel(
          liveness: view(LivenessStatus.passed, detail: 'Repeated it after 2.4 s'),
          now: () => now,
        ),
      ),
    );
    expect(find.text('Passed'), findsOneWidget);
    expect(find.text('Repeated it after 2.4 s'), findsOneWidget);
  });

  testWidgets('on the overlay card: Inconclusive on a calm call shows the step; a risky call shows its banner once', (
    tester,
  ) async {
    await usePhone(tester);
    Future<void> card(TrustLevel level) => tester.pumpWidget(
      themed(
        OverlayCard(
          view: LiveCallView(
            trust: TrustState(level: level),
            liveness: view(LivenessStatus.inconclusive),
            speakerOn: true,
            streaming: true,
          ),
          onLiveCheck: () {},
          now: () => now,
          haptics: false,
        ),
      ),
    );
    await card(TrustLevel.looksReal);
    expect(find.text('Call back on the official number'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    await card(TrustLevel.beCareful);
    expect(find.text('Call back on the official number'), findsNothing);
    expect(find.text(TrustBanner.callBack.text), findsOneWidget);
  });

  testWidgets('before it starts, the hint says who reads and who repeats', (tester) async {
    await usePhone(tester);
    await tester.pumpWidget(
      themed(
        OverlayCard(
          view: const LiveCallView(trust: TrustState(level: TrustLevel.checking), speakerOn: true, streaming: true),
          onLiveCheck: () {},
          haptics: false,
        ),
      ),
    );
    expect(find.text('You read out 4 digits and a colour. They say it back within 30 seconds.'), findsOneWidget);
  });

  test('Guard settings turn on tier 2 every 20 s (TrustSession limits it to Unsaved calls)', () async {
    SharedPreferences.setMockInitialValues({});
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    final settings = guardSettings(await SharedPreferences.getInstance(), db);
    expect(settings.brain.periodicConfirm, isTrue);
    expect(settings.brain.copyWith(pitchMode: true).periodicConfirm, isTrue, reason: 'Settings changes keep it');
  });

  test('Guard settings: Sarvam gets mr-IN, the Live check colour words stay Marathi', () async {
    SharedPreferences.setMockInitialValues({ProfileKeys.language: 'Marathi'});
    final db = MemoryDatabase.inMemory();
    addTearDown(db.close);
    final settings = guardSettings(await SharedPreferences.getInstance(), db);
    expect(settings.brain.languageCode, 'mr-IN');
    expect(settings.brain.livenessLanguage, 'mr');
  });
}
