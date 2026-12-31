// shared_preferences_platform_interface comes with shared_preferences.
// ignore_for_file: depend_on_referenced_packages

import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/features/settings/settings_screen.dart';
import 'package:callsathi/overlay/overlay_entry.dart';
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

  // One controller for the file: the plugin's stream takes one listener.
  late final OverlayController c;
  setUpAll(() => c = OverlayController.start());
  tearDownAll(() => c.dispose());
  setUp(() => c.frame.value = const OverlayFrame());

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

  group('caption', () {
    const overlayChannel = MethodChannel('x-slayer/overlay');
    final sizes = <(int, int)>[];
    setUp(() {
      sizes.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(overlayChannel, (
        call,
      ) async {
        if (call.method == 'resizeOverlay') {
          final m = call.arguments as Map<Object?, Object?>;
          sizes.add((m['width']! as int, m['height']! as int));
        }
        return true;
      });
    });
    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(overlayChannel, null);
    });

    Future<void> send(WidgetTester tester, Map<String, Object?> m) async {
      await tester.runAsync(() async {
        IsolateNameServer.lookupPortByName(overlayPortName)!.send(m);
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pumpAndSettle();
    }

    Map<String, Object?> viewMsg(TrustState t) => {
      OverlayMsg.type: OverlayMsg.view,
      'view': LiveCallView(trust: t).toJson(),
      'token': 't1',
    };
    Map<String, Object?> assistMsg(LiveAssist a) => {
      OverlayMsg.type: OverlayMsg.assist,
      'token': 't1',
      'assist': a.toJson(),
    };

    Future<void> open(WidgetTester tester, {double scale = 1}) async {
      await usePhone(tester);
      await tester.pumpWidget(
        themed(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale), disableAnimations: true),
            child: ValueListenableBuilder(
              valueListenable: c.frame,
              builder: (context, f, _) => defaultOverlayBuilder(context, f, c),
            ),
          ),
        ),
      );
      await send(tester, viewMsg(real));
    }

    testWidgets('a tip is readable without opening the card, then the pill comes back', (tester) async {
      await open(tester);
      expect(find.byType(OverlayPill), findsOneWidget);
      await send(tester, assistMsg(tip));
      expect(find.byType(OverlayPill), findsNothing);
      expect(find.text('Late 4 of the last 5 times'), findsOneWidget);
      expect(find.text('Usually by 3 days'), findsOneWidget);
      expect(find.text('Dates they gave before'), findsOneWidget);
      expect(sizes.last, (-1, 168), reason: 'the window grows with it');
      expectNoFakeWord(tester);
      await send(tester, assistMsg(const LiveAssist(token: 't1', sequence: 3, kind: LiveAssistKind.clear)));
      expect(find.byType(OverlayPill), findsOneWidget);
      expect(sizes.last, (260, 72));
    });

    testWidgets('the cross brings the pill back; a tap opens the card with the tip', (tester) async {
      await open(tester);
      await send(tester, assistMsg(tip));
      await tester.tap(find.byKey(const Key('captionDismiss')));
      await tester.pumpAndSettle();
      expect(find.byType(OverlayPill), findsOneWidget);
      expect(sizes.last, (260, 72));
      await send(
        tester,
        assistMsg(
          const LiveAssist(
            token: 't1',
            sequence: 5,
            kind: LiveAssistKind.answer,
            answer: AssistAnswer(source: AssistSource.quote, text: '62 per sq ft'),
          ),
        ),
      );
      await tester.tap(find.text('62 per sq ft'));
      await tester.pumpAndSettle();
      expect(c.frame.value.expanded, isTrue);
      expect(find.byType(OverlayCard), findsOneWidget);
      expect(find.text('62 per sq ft'), findsOneWidget);
    });

    testWidgets('a warning replaces the caption at once', (tester) async {
      await open(tester);
      await send(tester, assistMsg(tip));
      await send(tester, viewMsg(const TrustState(level: TrustLevel.beCareful)));
      expect(find.byType(OverlayCaption), findsNothing);
      expect(find.byType(OverlayPill), findsOneWidget);
      expect(sizes.last, (260, 72));
    });

    testWidgets('the longest caption fits its window at large text', (tester) async {
      await open(tester, scale: 2);
      await send(
        tester,
        assistMsg(
          const LiveAssist(
            token: 't1',
            sequence: 2,
            kind: LiveAssistKind.tip,
            answer: AssistAnswer(
              source: AssistSource.topic,
              text: 'Mahesh Traders gave a lower price for the same vitrified tiles on another call last week',
              detail: 'Four rupees per kg less. Check GST and freight before you agree.',
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.byType(OverlayCaption)).bottom, lessThanOrEqualTo(168));
    });
  });

  group('before you hang up', () {
    const closing = LiveAssist(
      token: 't1',
      sequence: 9,
      kind: LiveAssistKind.tip,
      answer: AssistAnswer(
        source: AssistSource.closing,
        text: 'Before you hang up',
        lines: [
          'Said: Cement ₹380 per bag (you) · 200 bags · Wednesday 14 Jan · GST included · freight extra · 30% advance · +2 more items',
          'Changed: rate was ₹360, date was Friday 9 Jan, GST was extra, freight was included',
          'Ask about: GST, freight, delivery time, payment terms',
        ],
      ),
    );

    for (final scale in [1.0, 2.0]) {
      testWidgets('the longest card fits, small and open, at text size $scale', (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        Future<void> show(Widget w) async {
          await tester.pumpWidget(
            themed(
              MediaQuery(
                data: MediaQueryData(size: const Size(360, 800), textScaler: TextScaler.linear(scale)),
                child: w,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }

        await show(
          Align(
            alignment: Alignment.topCenter,
            child: OverlayCaption(
              view: LiveCallView(trust: const TrustState(level: TrustLevel.looksReal)),
              assist: closing,
            ),
          ),
        );
        expect(tester.getSize(find.byType(OverlayCaption)).height, lessThanOrEqualTo(268));
        expect(find.textContaining('Ask about:', findRichText: true), findsOneWidget);
        expect(find.text('REPLAY'), findsNothing);
        await show(
          Align(
            alignment: Alignment.topCenter,
            child: OverlayCaption(
              view: LiveCallView(trust: const TrustState(level: TrustLevel.looksReal), replay: true),
              assist: LiveAssist(
                token: closing.token,
                sequence: closing.sequence,
                kind: closing.kind,
                answer: closing.answer,
                replay: true,
              ),
            ),
          ),
        );
        expect(find.text('REPLAY'), findsOneWidget);
        expect(tester.getSize(find.byType(OverlayCaption)).height, lessThanOrEqualTo(268));
        await show(
          OverlayCard(
            view: LiveCallView(trust: const TrustState(level: TrustLevel.looksReal)),
            haptics: false,
            assist: closing,
          ),
        );
        expect(find.text('BEFORE YOU HANG UP'), findsOneWidget);
        for (final l in closing.answer!.lines) {
          expect(find.text(ClosingLines.together(l), findRichText: true), findsOneWidget);
        }
      });
    }

    testWidgets('never under a warning', (tester) async {
      await tester.pumpWidget(
        themed(
          OverlayCard(
            view: LiveCallView(trust: const TrustState(level: TrustLevel.likelyScam)),
            haptics: false,
            assist: closing,
          ),
        ),
      );
      expect(find.text('BEFORE YOU HANG UP'), findsNothing);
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
      find.text(
        'Short tips in your ear during a call, in a voice that runs on the phone. The same words show on screen. Spoken only when earbuds or a headset are connected, never on loudspeaker.',
      ),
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
