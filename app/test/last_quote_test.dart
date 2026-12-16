import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/overlay/overlay_entry.dart' show OverlayController, OverlayFrame, defaultOverlayBuilder;
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/platform/deep_links.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/format.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi/ui/pixel_voice_bars.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// "Last time: ₹62 per sq ft" on the overlay: the pill swap, the card inset,
/// "See that call" and "Compare with past prices".
void main() {
  // A recent day, so the wording has no year.
  final day = DateTime.now().subtract(const Duration(days: 30));
  final date = formatDayMonth(day.millisecondsSinceEpoch);
  LastQuote quote({int paise = 6200, String? unit = 'sq ft', bool same = false}) => LastQuote(
    callId: 7,
    calledAtMs: day.millisecondsSinceEpoch,
    atMs: 12000,
    amountPaise: paise,
    unit: unit,
    line: 'Ramesh quotes ₹62 per sq ft.',
    same: same,
  );
  const real = TrustState(level: TrustLevel.looksReal);

  test('wording: unit only when certain, the year only for an old call', () {
    expect(quoteWords(quote()), 'Last time: ₹62 per sq ft, $date');
    expect(quoteWords(quote(same: true)), 'Same as last time: ₹62 per sq ft, $date');
    expect(quoteWords(quote(unit: null)), 'Last time: ₹62, $date');
    expect(quoteShort(quote(paise: 12000050)), 'Last: ₹1,20,000.50, $date');
    final nov = LastQuote(
      callId: 1,
      calledAtMs: DateTime(2025, 11, 14, 12).millisecondsSinceEpoch,
      atMs: 0,
      amountPaise: 6200,
    );
    expect(quoteShort(nov, now: DateTime(2025, 12, 16)), 'Last: ₹62, 14 Nov');
    expect(quoteShort(nov, now: DateTime(2026, 12, 16)), 'Last: ₹62, 14 Nov 2025');
  });

  group('pill', () {
    Future<void> pill(WidgetTester tester, LiveCallView view, {double textScale = 1, bool still = true}) => tester.pumpWidget(
      MaterialApp(
        theme: buildCallSathiTheme(),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale), disableAnimations: still),
          child: Center(
            // The real window: 260 x 72 dp.
            child: SizedBox(
              width: 260,
              height: 72,
              child: Align(
                child: Padding(
                  padding: OverlaySurface.pillMargin,
                  child: OverlayPill(view: view, haptics: false),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    testWidgets('a new quote replaces the level word for 10 s, then goes back', (tester) async {
      await usePhone(tester);
      final handle = tester.ensureSemantics();
      await pill(tester, const LiveCallView(trust: real));
      expect(find.text('Looks real'), findsOneWidget);
      await pill(tester, LiveCallView(trust: real, lastQuote: quote()));
      await tester.pump();
      expect(find.text('Last: ₹62, $date'), findsOneWidget);
      expect(find.text('Looks real'), findsNothing);
      expect(find.byIcon(Icons.verified_user_outlined), findsOneWidget, reason: 'the level icon stays');
      expect(
        find.bySemanticsLabel('Trust check: Looks real. Last time: ₹62 per sq ft, $date. Tap to open.'),
        findsOneWidget,
      );
      // The same quote in later frames does not start again.
      await tester.pump(const Duration(seconds: 6));
      await pill(tester, LiveCallView(trust: real, speakerOn: true, lastQuote: quote()));
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Last: ₹62, $date'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      expect(find.text('Looks real'), findsOneWidget);
      expect(find.byType(PixelVoiceBars), findsOneWidget);
      // A different one does.
      await pill(tester, LiveCallView(trust: real, lastQuote: quote(paise: 5800)));
      await tester.pump();
      expect(find.text('Last: ₹58, $date'), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
      handle.dispose();
    });

    testWidgets('with motion on it fades within the same window', (tester) async {
      await usePhone(tester);
      await pill(tester, const LiveCallView(trust: real), still: false);
      final size = tester.getSize(find.byType(OverlayPill)).height;
      await pill(tester, LiveCallView(trust: real, lastQuote: quote()), still: false);
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Last: ₹62, $date'), findsOneWidget);
      expect(find.text('Looks real'), findsNothing);
      expect(tester.getSize(find.byType(OverlayPill)).height, size);
      await tester.pump(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Looks real'), findsOneWidget);
    });

    testWidgets('a warning takes it off at once', (tester) async {
      await usePhone(tester);
      await pill(tester, const LiveCallView(trust: real));
      await pill(tester, LiveCallView(trust: real, lastQuote: quote()));
      for (final level in [TrustLevel.beCareful, TrustLevel.likelyScam]) {
        await pill(tester, LiveCallView(trust: TrustState(level: level), lastQuote: quote()));
        await tester.pump();
        expect(find.text(level.label), findsOneWidget);
        expect(find.textContaining('Last'), findsNothing);
      }
    });

    testWidgets('a long price in a replay fits the window at large text', (tester) async {
      await usePhone(tester);
      await pill(tester, const LiveCallView(trust: real, replay: true), textScale: 2);
      await pill(tester, LiveCallView(trust: real, replay: true, lastQuote: quote(paise: 12500000)), textScale: 2);
      await tester.pump();
      expect(tester.takeException(), isNull);
      final text = find.text('Last: ₹1,25,000, $date');
      expect(tester.getRect(text).width, lessThanOrEqualTo(tester.getRect(find.byType(OverlayPill)).width));
      expect(tester.getRect(text).right, lessThanOrEqualTo(tester.getRect(find.text('REPLAY')).left));
    });
  });

  group('card', () {
    Future<void> card(
      WidgetTester tester,
      LiveCallView view, {
      ValueChanged<LastQuote>? onSeeCall,
      VoidCallback? onCheck,
    }) async {
      await tester.pumpWidget(
        themed(OverlayCard(view: view, onSeeCall: onSeeCall, onCheckWhatTheySay: onCheck, haptics: false)),
      );
    }

    testWidgets('LAST TIME inset: the price, one line, and See that call', (tester) async {
      await usePhone(tester);
      final seen = <LastQuote>[];
      await card(tester, LiveCallView(trust: real, lastQuote: quote()), onSeeCall: seen.add);
      expect(find.text('LAST TIME'), findsOneWidget);
      expect(find.text('₹62 per sq ft, $date'), findsOneWidget);
      expect(find.bySemanticsLabel('Last time: ₹62 per sq ft, $date'), findsOneWidget);
      expect(find.text('Ramesh quotes ₹62 per sq ft.'), findsOneWidget);
      await tester.tap(find.byKey(const Key('overlaySeeCall')));
      expect(seen, [quote()]);
      expectNoFakeWord(tester);

      await card(tester, LiveCallView(trust: real, replay: true, lastQuote: quote()), onSeeCall: seen.add);
      expect(find.text('LAST TIME'), findsOneWidget);
      expect(find.byKey(const Key('overlaySeeCall')), findsNothing, reason: 'a replay has its own Memory');
      await card(tester, const LiveCallView(trust: real), onSeeCall: seen.add);
      expect(find.text('LAST TIME'), findsNothing);
    });

    testWidgets('never beside a warning', (tester) async {
      await usePhone(tester);
      for (final level in [TrustLevel.beCareful, TrustLevel.likelyScam]) {
        await card(tester, LiveCallView(trust: TrustState(level: level), lastQuote: quote()));
        expect(find.text('LAST TIME'), findsNothing);
      }
    });

    testWidgets('Compare with past prices: only for a Saved contact with a past amount, before streaming', (
      tester,
    ) async {
      await usePhone(tester);
      var taps = 0;
      const brief = CallerBrief(
        kind: BriefKind.known,
        title: 'Ramesh Tiles',
        isSavedContact: true,
        lastAmountLine: '₹62 on 14 Nov',
      );
      LiveCallView view({
        TrustState trust = real,
        CallerBrief? b = brief,
        String? name = 'Ramesh Tiles',
        bool speaker = true,
        bool streaming = false,
        bool replay = false,
      }) => LiveCallView(
        trust: trust,
        brief: b,
        otherPartyName: name,
        speakerOn: speaker,
        streaming: streaming,
        replay: replay,
      );
      final button = find.byKey(const Key('comparePrices'));

      await card(tester, view(), onCheck: () => taps++);
      expect(find.text('Compare with past prices'), findsOneWidget);
      expect(
        find.text("Sends this call's audio to Sarvam to read the words. Only when you tap."),
        findsOneWidget,
      );
      await tester.ensureVisible(button);
      await tester.tap(button);
      expect(taps, 1);
      expectNoFakeWord(tester);
      // While the level is still Checking, too.
      await card(tester, view(trust: TrustState.initial), onCheck: () {});
      expect(button, findsOneWidget);

      for (final (why, v) in [
        ('already streaming', view(streaming: true)),
        ('speaker off', view(speaker: false)),
        ('a replay', view(replay: true)),
        ('an Unsaved person', view(name: null)),
        ('no past amount', view(b: const CallerBrief(kind: BriefKind.known, title: 'Ramesh Tiles'))),
        ('no brief', view(b: null)),
        ('a warning', view(trust: const TrustState(level: TrustLevel.beCareful))),
        (
          'no call audio',
          view(
            trust: const TrustState(
              level: TrustLevel.notChecked,
              reasons: [TrustReason(code: 'audio_off', text: 'Call audio is off')],
            ),
          ),
        ),
      ]) {
        await card(tester, v, onCheck: () {});
        expect(button, findsNothing, reason: why);
      }
      await card(tester, view());
      expect(button, findsNothing, reason: 'the setting does not allow it');
      await card(
        tester,
        view(
          trust: const TrustState(
            level: TrustLevel.looksReal,
            reasons: [TrustReason(code: 'voice_unsure', text: 'Not sure about the voice')],
          ),
        ),
        onCheck: () {},
      );
      expect(find.text("Check what they're saying"), findsOneWidget);
      expect(button, findsNothing, reason: 'one button, not two');
    });
  });

  testWidgets('the overlay sends the same command, and See that call with its moment', (tester) async {
    await usePhone(tester);
    final sent = <Map<Object?, Object?>>[];
    final port = ReceivePort()..listen((m) => sent.add(m as Map));
    IsolateNameServer.removePortNameMapping(guardPortName);
    IsolateNameServer.registerPortWithName(port.sendPort, guardPortName);
    addTearDown(() {
      IsolateNameServer.removePortNameMapping(guardPortName);
      port.close();
    });
    final controller = OverlayController.start(accessibility: true);
    final frame = OverlayFrame(
      token: 'call',
      expanded: true,
      view: LiveCallView(
        trust: real,
        otherPartyName: 'Ramesh Tiles',
        speakerOn: true,
        brief: const CallerBrief(kind: BriefKind.known, title: 'Ramesh Tiles', lastAmountLine: '₹62 on 14 Nov'),
        lastQuote: quote(),
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildCallSathiTheme(),
        home: Scaffold(body: Builder(builder: (context) => defaultOverlayBuilder(context, frame, controller))),
      ),
    );
    for (final key in ['overlaySeeCall', 'comparePrices']) {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.tap(find.byKey(Key(key)));
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    final actions = {for (final m in sent) m['action']: m};
    expect(actions[OverlayActions.openCall]!['data'], {'callId': 7, 'atMs': 12000});
    expect(actions[OverlayActions.checkWhatTheyAreSaying]!['token'], 'call');
  });

  test('the deep link keeps the moment, and nothing else', () {
    expect(DeepLinks.route('/calls/7?at=12000'), '/calls/7?at=12000');
    expect(DeepLinks.route('/calls/7?at=x&t=5'), '/calls/7');
  });

  testWidgets('"at" opens the Call there without playing; "t" still plays', (tester) async {
    await pumpApp(tester);
    final router = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first)).read(routerProvider);
    CallDetailScreen screen() => tester.widget<CallDetailScreen>(find.byType(CallDetailScreen));
    router.go('/calls/7?at=12000');
    await tester.pumpAndSettle();
    expect((screen().seekToMs, screen().autoplay), (12000, false));
    router.go('/calls');
    await tester.pumpAndSettle();
    router.go('/calls/7?t=12000');
    await tester.pumpAndSettle();
    expect((screen().seekToMs, screen().autoplay), (12000, true));
  });
}
