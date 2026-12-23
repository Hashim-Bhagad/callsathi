import 'package:callsathi/ui/format.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The overlay card's small facts: "NPU, 69 ms" and how much audio was sent.
void main() {
  const real = TrustState(level: TrustLevel.looksReal, meter: [0.1, 0.2, 0.1]);
  const npu = LiveStats(provider: 'QNN_HTP', windowMs: 69, audioSentMs: 0);

  test('wording says NPU only for the NPU, and "none" only for nothing sent', () {
    expect(voiceCheckWords(npu), 'NPU, 69 ms');
    for (final cpu in ['CPU', 'XNNPACK']) {
      expect(voiceCheckWords(LiveStats(provider: cpu, windowMs: 274)), 'CPU, 274 ms');
    }
    expect(voiceCheckWords(const LiveStats(provider: 'QNN_HTP')), isNull, reason: 'nothing measured yet');
    expect(voiceCheckWords(null), isNull);

    expect(audioSentWords(npu), 'Audio sent so far: none');
    expect(audioSentWords(const LiveStats(audioSentMs: 100)), 'Audio sent to Sarvam so far: 0:01');
    expect(audioSentWords(const LiveStats(audioSentMs: 72000)), 'Audio sent to Sarvam so far: 1:12');
    expect(audioSentWords(const LiveStats()), isNull, reason: 'a replay sends nothing and says nothing');
  });

  Future<void> card(WidgetTester tester, LiveCallView view) =>
      tester.pumpWidget(themed(OverlayCard(view: view, haptics: false)));

  testWidgets('the card shows both beside the voice meter, at large text too', (tester) async {
    await usePhone(tester);
    final semantics = tester.ensureSemantics();
    await card(tester, const LiveCallView(trust: real, stats: npu));
    expect(find.text('NPU, 69 ms'), findsOneWidget);
    expect(find.text('Audio sent so far: none'), findsOneWidget);
    expect(find.bySemanticsLabel('Last voice check on this phone: NPU, 69 ms'), findsOneWidget);
    expectNoFakeWord(tester);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await card(
      tester,
      const LiveCallView(
        trust: real,
        stats: LiveStats(provider: 'CPU', windowMs: 3980, audioSentMs: 3600000),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Audio sent to Sarvam so far: 60:00'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('no badge before a result, and none without call audio', (tester) async {
    await usePhone(tester);
    await card(tester, const LiveCallView(trust: real, stats: LiveStats(audioSentMs: 0)));
    expect(find.byKey(const Key('voiceCheckBadge')), findsNothing);
    await card(tester, const LiveCallView(trust: real));
    expect(find.textContaining('Audio sent'), findsNothing);
  });
}
