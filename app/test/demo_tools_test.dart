// Debug → Demo tools: set up a mentor demo on a test phone. Every tool is
// labelled on screen and touches no real call, contact or message.
import 'package:callsathi/features/debug/demo_tools.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi_core/trust.dart' show SoftVoice;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

Future<FakePlatformApi> pumpCard(WidgetTester tester, {FakePlatformApi? api}) async {
  await usePhone(tester);
  final platform = api ?? FakePlatformApi();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [platformApiProvider.overrideWithValue(platform)],
      child: MaterialApp(
        theme: buildCallSathiTheme(),
        home: const Scaffold(body: SingleChildScrollView(child: DemoToolsCard())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return platform;
}

void main() {
  group('Prepare supplier replay', () {
    testWidgets('asks the Guard, then says what is ready', (tester) async {
      final api = await pumpCard(tester);
      await tester.tap(find.byKey(const Key('demoPrepareSupplier')));
      await tester.pumpAndSettle();
      expect(api.demos, [GuardDemo.supplier]);
      expect(find.textContaining('₹59/sq ft'), findsOneWidget);
      expect(find.textContaining('₹60/kg'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('says to turn on call protection when it is off', (tester) async {
      final api = await pumpCard(tester, api: FakePlatformApi()..replayOutcome = ReplayOutcome.notRunning);
      await tester.tap(find.byKey(const Key('demoPrepareSupplier')));
      await tester.pumpAndSettle();
      expect(api.demos, [GuardDemo.supplier]);
      expect(find.text('Turn on call protection first, then try again.'), findsOneWidget);
    });
  });

  group('Preview warning', () {
    testWidgets('Unusual voice: the real soft pill and card, labelled simulated, tagged Replay', (tester) async {
      await pumpCard(tester);
      await tester.tap(find.byKey(const Key('demoPreview_unusualVoice')));
      await tester.pumpAndSettle();
      expect(find.text(warningPreviewLabel), findsOneWidget);
      expect(find.text(SoftVoice.short), findsOneWidget);
      expect(find.text('Be careful'), findsNothing);
      expect(find.text('REPLAY'), findsOneWidget);
      await tester.tap(find.text(SoftVoice.short));
      await tester.pumpAndSettle();
      expect(find.text(SoftVoice.title), findsOneWidget);
      expect(find.text(SoftVoice.advice), findsOneWidget);
      expect(find.text(warningPreviewLabel), findsOneWidget);
      for (final s in visibleStrings(tester)) {
        expect(RegExp(r'\bAI\b').hasMatch(s), isFalse, reason: 'the soft level never says AI: $s');
      }
      expectNoFakeWord(tester);
    });

    testWidgets('AI voice: Be careful with the AI-made reason, labelled simulated', (tester) async {
      await pumpCard(tester);
      await tester.tap(find.byKey(const Key('demoPreview_aiVoice')));
      await tester.pumpAndSettle();
      expect(find.text(warningPreviewLabel), findsOneWidget);
      expect(find.text('Be careful'), findsOneWidget);
      await tester.tap(find.text('Be careful'));
      await tester.pumpAndSettle();
      expect(find.textContaining('The voice sounds AI-made'), findsWidgets);
      expect(find.text(warningPreviewLabel), findsOneWidget);
      expectNoFakeWord(tester);
    });
  });
}
