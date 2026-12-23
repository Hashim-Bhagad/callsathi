import 'package:callsathi/features/settings/on_phone_ai_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

Future<void> _openOnPhoneAi(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Settings').first);
  await tester.pumpAndSettle();
  final tile = find.widgetWithText(ListTile, 'On-phone AI');
  await tester.scrollUntilVisible(tile, 200, scrollable: find.byType(Scrollable).first);
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
  expect(find.byType(OnPhoneAiScreen), findsOneWidget);
}

/// The ids, checksum and cipher sit folded under "Technical details".
Future<void> _openTechnicalDetails(WidgetTester tester) async {
  final fold = find.byKey(const Key('technicalDetails'));
  await tester.scrollUntilVisible(fold, 200, scrollable: find.byType(Scrollable).last);
  await tester.tap(find.text('Technical details'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('On the NPU, the screen says so, with the model id and the last window', (tester) async {
    final api = FakePlatformApi()
      ..aiFacts = const OnPhoneAiFacts(
        modelId: 'xlsr-aasist-indic-v0.1-fp16-npu',
        executionProvider: 'QNN_HTP',
        msPerWindow: 63,
        lastWindowMs: 58,
      );
    await pumpApp(tester, platform: api);
    await _openOnPhoneAi(tester);
    expect(find.text('Runs on the NPU.'), findsOneWidget);
    expect(find.text('63'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('58 ms'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('58 ms'), findsOneWidget);
    await tester.scrollUntilVisible(find.byKey(const Key('npuNumbers')), 200, scrollable: find.byType(Scrollable).last);
    expect(find.byKey(const Key('npuNumbers')), findsOneWidget);
    // The raw id and provider stay one tap away, word for word.
    await _openTechnicalDetails(tester);
    expect(find.text('xlsr-aasist-indic-v0.1-fp16-npu'), findsOneWidget);
    expect(find.text('QNN_HTP'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('On the CPU, it says CPU and never claims the NPU', (tester) async {
    await pumpApp(tester);
    await _openOnPhoneAi(tester);
    expect(find.text('Runs on the CPU.'), findsOneWidget);
    expect(find.text('Runs on the NPU.'), findsNothing);
    expect(find.byKey(const Key('npuNumbers')), findsNothing);
    await tester.scrollUntilVisible(find.text('No call yet'), 200, scrollable: find.byType(Scrollable).last);
    expect(find.text('No call yet'), findsOneWidget);
  });
}
