// shared_preferences_platform_interface comes with shared_preferences.
// ignore_for_file: depend_on_referenced_packages

import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/features/settings/settings_screen.dart';
import 'package:callsathi/overlay/overlay_bus.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/platform/adapters/ear_voice.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

import 'helpers.dart';

/// A tip on the overlay ("GOOD TO KNOW") and the "Speak in my earbuds" switch.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const real = TrustState(level: TrustLevel.looksReal);
  const tip = LiveAssist(
    token: 't1',
    sequence: 2,
    kind: LiveAssistKind.tip,
    possible: false,
    answer: AssistAnswer(
      source: AssistSource.word,
      text: 'Late 4 of the last 5 times',
      detail: 'Usually by 3 days',
      spoken: 'Raju was late 4 of the last 5 times, usually by 3 days.',
    ),
  );

  group('bus', () {
    const overlayChannel = MethodChannel('x-slayer/overlay');
    setUp(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        overlayChannel,
        (_) async => true,
      );
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(overlayChannel, null);
    });

    test('a tip takes the answer slot for the call on screen', () async {
      final c = OverlayController.start();
      addTearDown(c.dispose);
      final SendPort port = IsolateNameServer.lookupPortByName(overlayPortName)!;
      Future<void> send(Map<String, Object?> m) async {
        port.send(m);
        await pumpEventQueue();
      }

      await send({OverlayMsg.type: OverlayMsg.view, 'view': const LiveCallView(trust: real).toJson(), 'token': 't1'});
      await send({OverlayMsg.type: OverlayMsg.assist, 'token': 't1', 'assist': tip.toJson()});
      expect(c.frame.value.assist?.kind, LiveAssistKind.tip);
      expect(c.frame.value.assist?.answer?.text, 'Late 4 of the last 5 times');
      await send({
        OverlayMsg.type: OverlayMsg.assist,
        'token': 't1',
        'assist': const LiveAssist(token: 't1', sequence: 3, kind: LiveAssistKind.clear).toJson(),
      });
      expect(c.frame.value.assist, isNull);
    });
  });

  group('card', () {
    Future<void> card(WidgetTester tester, LiveAssist assist, {TrustLevel level = TrustLevel.looksReal}) =>
        tester.pumpWidget(
          themed(
            OverlayCard(
              view: LiveCallView(trust: TrustState(level: level)),
              haptics: false,
              assist: assist,
              onAssistSource: (_) {},
            ),
          ),
        );

    testWidgets('a tip shows under GOOD TO KNOW; an answer keeps its heading', (tester) async {
      await usePhone(tester);
      await card(tester, tip);
      expect(find.text('GOOD TO KNOW'), findsOneWidget);
      expect(find.text('Late 4 of the last 5 times'), findsOneWidget);
      expect(find.text('Usually by 3 days'), findsOneWidget);
      expect(find.text('Dates they gave before'), findsOneWidget);
      expect(find.byKey(const Key('assistSource')), findsNothing, reason: 'no past call to open');
      expectNoFakeWord(tester);

      const withCall = LiveAssist(
        token: 't1',
        sequence: 3,
        kind: LiveAssistKind.tip,
        answer: AssistAnswer(source: AssistSource.topic, text: 'Another supplier said 58', callId: 9, atMs: 100),
      );
      await card(tester, withCall);
      expect(find.byKey(const Key('assistSource')), findsOneWidget, reason: 'it has a call');

      const answer = LiveAssist(
        token: 't1',
        sequence: 4,
        kind: LiveAssistKind.answer,
        answer: AssistAnswer(source: AssistSource.quote, text: '62 per sq ft'),
      );
      await card(tester, answer);
      expect(find.text('POSSIBLE QUESTION'), findsOneWidget);
      expect(find.text('GOOD TO KNOW'), findsNothing);
    });

    testWidgets('a tip is hidden under a warning, as an answer is', (tester) async {
      await usePhone(tester);
      for (final level in [TrustLevel.beCareful, TrustLevel.likelyScam]) {
        await card(tester, tip, level: level);
        expect(find.text('GOOD TO KNOW'), findsNothing, reason: level.name);
        expect(find.text('Late 4 of the last 5 times'), findsNothing, reason: level.name);
      }
    });
  });

  testWidgets('Settings: "Speak in my earbuds" is off by default and saves the change', (tester) async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    final sw = find.byKey(const Key('speakInEarbudsSwitch'));
    await tester.scrollUntilVisible(sw, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(find.text('Speak in my earbuds'), findsOneWidget);
    expect(
      find.text('Short tips in your ear during a call, in a voice that runs on the phone. Spoken only when earbuds or a headset are connected, never on loudspeaker.'),
      findsOneWidget,
    );
    expect(tester.widget<SwitchListTile>(sw).value, isFalse);
    expect(await EarVoiceSettings.read(), isFalse);
    await tester.tap(sw);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(sw).value, isTrue);
    expect(await EarVoiceSettings.read(), isTrue, reason: 'the Guard reads this before each sentence');
    expectNoFakeWord(tester);
  });
}
