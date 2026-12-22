import 'package:callsathi/app.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/memory/person_screen.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// Android's tap-target size, labelled tap targets and text contrast on every
/// main screen. Many Users are older or read in sunlight; TalkBack must be
/// able to name every button.
const _guidelines = <String, AccessibilityGuideline>{
  'tap target 48 dp': androidTapTargetGuideline,
  'labelled tap targets': labeledTapTargetGuideline,
  'text contrast': textContrastGuideline,
};

Future<List<String>> _check(WidgetTester tester, String screen) async {
  final failures = <String>[];
  for (final MapEntry(key: name, value: guideline) in _guidelines.entries) {
    final result = await guideline.evaluate(tester);
    if (!result.passed) failures.add('$screen / $name:\n${result.reason}');
  }
  return failures;
}

Future<void> _go(WidgetTester tester, String route) async {
  final container = ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));
  container.read(routerProvider).go(route);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('main screens meet Android accessibility guidelines', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpApp(tester);
    final failures = <String>[];
    for (final route in [
      Routes.home,
      Routes.toDo,
      Routes.calls,
      Routes.call(1),
      Routes.memory,
      // Bound to a Person: the labelled row adds "New question".
      '${Routes.memory}?person=1',
      Routes.people,
      Routes.person(1),
      Routes.notes,
      // A cited section opens the list over Ask.
      Routes.noteSection(1),
      Routes.promises,
      Routes.settings,
      Routes.onPhoneAi,
    ]) {
      await _go(tester, route);
      failures.addAll(await _check(tester, route));
    }
    // How a Pitch Note shows on a call.
    await _go(tester, Routes.notes);
    await tester.tap(find.text('See it on a call').first);
    await tester.pumpAndSettle();
    failures.addAll(await _check(tester, 'Pitch Note preview'));
    // The detail routes really opened (sample ids 1).
    await _go(tester, Routes.call(1));
    expect(find.byType(CallDetailScreen), findsOneWidget);
    await _go(tester, Routes.person(1));
    expect(find.byType(PersonScreen), findsOneWidget);
    handle.dispose();
    expect(failures, isEmpty, reason: failures.join('\n\n'));
  });

  testWidgets('onboarding meets Android accessibility guidelines', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpApp(tester, onboarded: false);
    final failures = await _check(tester, Routes.onboarding);
    handle.dispose();
    expect(failures, isEmpty, reason: failures.join('\n\n'));
  });

  group('live call overlay', () {
    const scam = TrustState(
      level: TrustLevel.likelyScam,
      reasons: [
        TrustReason(code: 'credential_request', text: 'Asked for your OTP', quote: 'OTP bata dijiye', strong: true),
      ],
      meter: [0.2, 0.8, 0.9, 0.7],
    );
    Widget stage(Widget child) => MaterialApp(
      theme: buildCallSathiTheme(),
      home: Scaffold(body: SafeArea(child: Align(alignment: Alignment.topCenter, child: child))),
    );

    // The soft voice level ("Voice sounds unusual. Check who this is.").
    const soft = TrustState(
      level: TrustLevel.beCareful,
      reasons: [TrustReason(code: 'voice_unsure', text: 'Voice sounds unusual. Check who this is.')],
      meter: [0.3, 0.6, 0.6],
    );
    for (final (name, widget) in [
      ('pill', OverlayPill(view: const LiveCallView(trust: scam, streaming: true, speakerOn: true), haptics: false)),
      ('soft pill', OverlayPill(view: const LiveCallView(trust: soft, speakerOn: true), haptics: false)),
      (
        'soft card',
        OverlayCard(
          view: const LiveCallView(trust: soft, speakerOn: true),
          now: () => DateTime(2026, 12, 15, 12),
          haptics: false,
          onCallBackTrusted: () {},
        ),
      ),
      (
        'card',
        OverlayCard(
          view: const LiveCallView(trust: scam, streaming: true, speakerOn: true),
          now: () => DateTime(2026, 12, 15, 12),
          haptics: false,
        ),
      ),
      (
        'card with pitch and Quick answer',
        OverlayCard(
          view: const LiveCallView(
            trust: TrustState(level: TrustLevel.looksReal),
            streaming: true,
            speakerOn: true,
            pitchSectionId: 1,
            pitchHeading: 'Rates',
            pitchBody: 'Kajaria GVT 2x2: ₹48 per sq ft.',
          ),
          now: () => DateTime(2026, 12, 15, 12),
          haptics: false,
          quickAnswer: const QuickAnswerView(
            QuickAnswerState.answered,
            text: 'You told Ramesh ₹12,000 for 20 boxes.',
            source: 'Ramesh · 13 Dec · 00:09',
          ),
          onQuickAnswer: () {},
        ),
      ),
    ]) {
      testWidgets('$name meets Android accessibility guidelines', (tester) async {
        await usePhone(tester);
        final handle = tester.ensureSemantics();
        await tester.pumpWidget(stage(widget));
        await tester.pumpAndSettle();
        final failures = await _check(tester, 'overlay $name');
        handle.dispose();
        expect(failures, isEmpty, reason: failures.join('\n\n'));
      });
    }
  });

  group('200% text (Android largest font size)', () {
    /// Every layout error (overflow, unbounded size) while [body] runs.
    Future<List<String>> collect(WidgetTester tester, Future<void> Function(void Function(String)) body) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final errors = <String>[];
      var where = 'start';
      final previous = FlutterError.onError;
      FlutterError.onError = (d) {
        errors.add('$where: ${d.exceptionAsString().split('\n').first}');
        FlutterError.dumpErrorToConsole(d, forceReport: true);
      };
      try {
        await body((w) => where = w);
      } finally {
        FlutterError.onError = previous;
      }
      return errors;
    }

    Future<void> scrollThrough(WidgetTester tester) async {
      final list = find.byType(Scrollable);
      if (list.evaluate().isEmpty) return;
      for (var i = 0; i < 8; i++) {
        await tester.drag(list.first, const Offset(0, -500), warnIfMissed: false);
        await tester.pumpAndSettle();
      }
    }

    testWidgets('every main screen lays out without overflow', (tester) async {
      final errors = await collect(tester, (at) async {
        await pumpApp(tester);
        for (final route in [
          Routes.home,
          Routes.toDo,
          Routes.calls,
          Routes.call(1),
          Routes.call(2),
          Routes.memory,
          '${Routes.memory}?person=1',
          Routes.people,
          Routes.person(1),
          Routes.notes,
          Routes.noteSection(1),
          Routes.promises,
          Routes.settings,
          Routes.onPhoneAi,
          Routes.voiceModels,
          Routes.voiceModel('xlsr-aasist-indic-v0.1-int8'),
          Routes.voiceModel('voiceguard-pair-v0.2-int8'),
          Routes.voiceModel('voiceguard-pair-v0.4-int8'),
        ]) {
          at(route);
          await _go(tester, route);
          await scrollThrough(tester);
        }
        at('Pitch Note preview');
        await _go(tester, Routes.notes);
        // Further down at this size.
        await tester.scrollUntilVisible(find.text('See it on a call'), 300, scrollable: find.byType(Scrollable).first);
        await tester.ensureVisible(find.text('See it on a call'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('See it on a call'));
        await tester.pumpAndSettle();
        expect(find.text('On a call'), findsOneWidget);
        await scrollThrough(tester);
      });
      expect(errors, isEmpty, reason: errors.join('\n'));
    });

    testWidgets('onboarding lays out without overflow', (tester) async {
      final errors = await collect(tester, (at) async {
        at(Routes.onboarding);
        await pumpApp(tester, onboarded: false);
        await scrollThrough(tester);
      });
      expect(errors, isEmpty, reason: errors.join('\n'));
    });

    testWidgets('the pill fits its 260 x 72 dp window and the card fits the phone', (tester) async {
      final errors = await collect(tester, (at) async {
        await usePhone(tester);
        const scam = TrustState(
          level: TrustLevel.likelyScam,
          reasons: [
            TrustReason(code: 'credential_request', text: 'Asked for your OTP', quote: 'OTP bata dijiye', strong: true),
            TrustReason(code: 'urgency', text: 'Rushed you to act now', quote: 'abhi turant karo', strong: false),
          ],
          meter: [0.2, 0.8, 0.9, 0.7],
        );
        at('overlay pill');
        await tester.pumpWidget(MaterialApp(
          theme: buildCallSathiTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 260,
                height: 72,
                child: OverlayPill(view: const LiveCallView(trust: scam, streaming: true, speakerOn: true), haptics: false),
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        at('overlay pill, soft voice level');
        await tester.pumpWidget(MaterialApp(
          theme: buildCallSathiTheme(),
          home: const Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 260,
                height: 72,
                child: OverlayPill(
                  view: LiveCallView(
                    trust: TrustState(
                      level: TrustLevel.beCareful,
                      reasons: [TrustReason(code: 'voice_unsure', text: 'Voice sounds unusual. Check who this is.')],
                    ),
                    speakerOn: true,
                  ),
                  haptics: false,
                ),
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        at('overlay card, soft voice level');
        await tester.pumpWidget(MaterialApp(
          theme: buildCallSathiTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: OverlayCard(
                view: const LiveCallView(
                  trust: TrustState(
                    level: TrustLevel.beCareful,
                    reasons: [TrustReason(code: 'voice_unsure', text: 'Voice sounds unusual. Check who this is.')],
                  ),
                  speakerOn: true,
                  otherPartyName: 'Ravi',
                ),
                now: () => DateTime(2026, 12, 15, 12),
                haptics: false,
                onCallBackTrusted: () {},
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        at('overlay card');
        await tester.pumpWidget(MaterialApp(
          theme: buildCallSathiTheme(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: OverlayCard(
                view: const LiveCallView(
                  trust: scam,
                  streaming: true,
                  speakerOn: true,
                  pitchSectionId: 1,
                  pitchHeading: 'Rates',
                  pitchBody: 'Kajaria GVT 2x2: ₹48 per sq ft. Somany Duragres: ₹42 per sq ft, 10 year warranty.',
                ),
                now: () => DateTime(2026, 12, 15, 12),
                haptics: false,
                quickAnswer: const QuickAnswerView(
                  QuickAnswerState.answered,
                  text: 'You told Ramesh ₹12,000 for 20 boxes, delivery by Friday.',
                  source: 'Ramesh · 13 Dec · 00:09',
                ),
                onQuickAnswer: () {},
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
      });
      expect(errors, isEmpty, reason: errors.join('\n'));
    });
  });
}
