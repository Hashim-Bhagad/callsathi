// Voice models: readable names for every model id, a card per model, the
// In use badge with its reason, and "Not tested" never drawn as zero.
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/features/settings/on_phone_ai_screen.dart';
import 'package:callsathi/features/settings/voice_models.dart';
import 'package:callsathi/features/settings/voice_models_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

Future<void> _push(WidgetTester tester, String location) async {
  _container(tester).read(routerProvider).push(location);
  await tester.pumpAndSettle();
}

Finder _card(String key) => find.byKey(Key('voiceModel.$key'));

Finder _inCard(String key, Finder f) => find.descendant(of: _card(key), matching: f);

Future<void> _openCard(WidgetTester tester, String key) async {
  final toggle = _inCard(key, find.text('Show details'));
  await dragUntilFound(tester, toggle, find.byType(Scrollable).first);
  await tester.ensureVisible(toggle);
  await tester.pumpAndSettle();
  await tester.tap(toggle);
  await tester.pumpAndSettle();
}

/// Every percentage the screen shows, as a number.
List<double> _percents(WidgetTester tester) => [
  for (final s in visibleStrings(tester))
    if (RegExp(r'^(\d+(\.\d+)?)%\*?$').firstMatch(s) case final m?) double.parse(m.group(1)!),
];

void main() {
  group('catalog', () {
    test('every known id has a readable name; an unknown id stays raw', () {
      expect(voiceModelName('aasist-l-indic-v0.1'), 'VoiceGuard Lite');
      expect(voiceModelName('xlsr-aasist-indic-v0.1-int8'), 'VoiceGuard XLS-R');
      expect(voiceModelName('xlsr-aasist-indic-v0.1-fp16-npu'), 'VoiceGuard XLS-R on the NPU');
      expect(voiceModelName('voiceguard-pair-v0.2-int8'), 'VoiceGuard Pair');
      expect(voiceModelName('voiceguard-pair-v0.4-int8'), 'VoiceGuard Pair v0.4');
      expect(voiceModelName('voiceguard-pair-v0.4-fp16-npu'), 'VoiceGuard Pair v0.4 on the NPU');
      expect(voiceModelName('some-new-model-v9'), 'some-new-model-v9');
    });

    test('the NPU build is a variant of XLS-R, not a model of its own', () {
      final found = lookupVoiceModel('xlsr-aasist-indic-v0.1-fp16-npu')!;
      expect(found.model, voiceXlsr);
      expect(found.variant!.label, 'NPU build');
      expect(voiceModels, hasLength(4));
      expect(lookupVoiceModel('voiceguard-pair-v0.4-fp16-npu')!.model, voicePairV04);
    });

    test('the reason names the measured speed and the right limit', () {
      expect(
        inUseReason(modelId: voicePairId, msPerWindow: 3400),
        'Chosen because it checks a window in 3.4 s on this phone, under the 15 s limit.',
      );
      expect(
        inUseReason(modelId: 'xlsr-aasist-indic-v0.1-int8', msPerWindow: 610),
        'Chosen because it checks a window in 610 ms on this phone, under the 4 s limit.',
      );
      expect(
        inUseReason(modelId: 'aasist-l-indic-v0.1', msPerWindow: 42, xlsrTooSlowMs: 5700),
        'The bigger model took 5.7 s a window here, over the 4 s limit, so the faster Lite runs.',
      );
      expect(inUseReason(modelId: 'aasist-l-indic-v0.1', msPerWindow: 42), contains('Lite comes inside the app'));
      expect(
        inUseReason(modelId: 'xlsr-aasist-indic-v0.1-fp16-npu', msPerWindow: 63),
        contains('It checks a window in 63 ms.'),
      );
    });

    test('the XLS-R real-call and new-noise rows are missing, not zero', () {
      for (final b in [Bench.callsAll, Bench.callsQuiet, Bench.callsNoisy, Bench.newNoise]) {
        expect(voiceXlsr.scores[b], isNull, reason: '$b');
      }
      expect(voiceLite.inTest, isFalse);
      expect(voiceLite.scores, isEmpty);
    });
  });

  testWidgets('a card per model; the pair in use with its reason; XLS-R shows Not tested, never 0', (tester) async {
    final api = FakePlatformApi()
      ..aiFacts = const OnPhoneAiFacts(modelId: voicePairId, executionProvider: 'CPU', msPerWindow: 3400);
    await pumpApp(tester, platform: api);
    await _push(tester, Routes.voiceModels);
    expect(find.byType(VoiceModelsScreen), findsOneWidget);

    for (final key in ['pair-v04', 'pair', 'xlsr', 'lite']) {
      await dragUntilFound(tester, _card(key), find.byType(Scrollable).first);
      expect(_card(key), findsOneWidget, reason: key);
    }
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
    await tester.pumpAndSettle();

    // Only the pair is in use, and it says why.
    expect(find.byKey(const Key('inUseBadge')), findsOneWidget);
    expect(_inCard('pair', find.byKey(const Key('inUseBadge'))), findsOneWidget);
    expect(
      _inCard('pair', find.text('Chosen because it checks a window in 3.4 s on this phone, under the 15 s limit.')),
      findsOneWidget,
    );
    expect(_inCard('pair', find.text('3.4 s')), findsOneWidget);
    expect(_inCard('pair', find.text('on this phone')), findsOneWidget);

    // Open the pair: bars against XLS-R, the noise breakdown, its parts and the licence line.
    await _openCard(tester, 'pair');
    expect(find.byKey(const Key('voiceModelDetails.pair')), findsOneWidget);
    expect(find.text(benchMetric), findsOneWidget);
    expect(find.text(benchCaveat), findsWidgets);
    expect(find.text('94.0%'), findsOneWidget);
    expect(find.text('60.8%*'), findsOneWidget, reason: 'XLS-R studio clean, partly tested');
    expect(find.text('* Partly tested: only some of the clips were scored.'), findsOneWidget);
    expect(find.text('Trained partly on CC BY-NC datasets: non-commercial use only.'), findsOneWidget);
    expect(find.text('Echo'), findsOneWidget);
    // XLS-R was not run on real app calls or new noise: four rows say so.
    expect(_inCard('pair', find.text('VoiceGuard XLS-R: not tested')), findsNWidgets(4));

    // The XLS-R card on its own.
    await _openCard(tester, 'xlsr');
    expect(_inCard('xlsr', find.text('Not tested')), findsNWidgets(4));
    expect(_inCard('xlsr', find.text('73.8%')), findsWidgets);

    // Lite was not in the test: words, not numbers.
    await dragUntilFound(tester, _inCard('lite', find.byKey(const Key('notInTest'))), find.byType(Scrollable).first);
    expect(_inCard('lite', find.byKey(const Key('notInTest'))), findsOneWidget);

    expect(_percents(tester), isNotEmpty);
    expect(_percents(tester).where((p) => p == 0), isEmpty, reason: 'a missing score is never drawn as 0%');
    expectNoFakeWord(tester);
  });

  testWidgets('with the built-in model, Lite is first and in use, and says why', (tester) async {
    await pumpApp(tester);
    await _push(tester, Routes.voiceModels);
    final lite = tester.getTopLeft(_card('lite')).dy;
    expect(lite, lessThan(tester.getTopLeft(_card('pair-v04')).dy));
    expect(_inCard('lite', find.byKey(const Key('inUseBadge'))), findsOneWidget);
    expect(_inCard('lite', find.byKey(const Key('inUseReason'))), findsOneWidget);
    expect(find.textContaining('no bigger model is ready on this phone yet'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('the NPU build shows as XLS-R in use on the NPU', (tester) async {
    final api = FakePlatformApi()
      ..aiFacts = const OnPhoneAiFacts(
        modelId: 'xlsr-aasist-indic-v0.1-fp16-npu',
        executionProvider: 'QNN_HTP',
        msPerWindow: 63,
      );
    await pumpApp(tester, platform: api);
    await _push(tester, Routes.voiceModels);
    expect(_inCard('xlsr', find.text('IN USE, NPU')), findsOneWidget);
    expect(_inCard('xlsr', find.text('645 MB')), findsOneWidget);
    expect(_inCard('xlsr', find.text('63 ms')), findsOneWidget);
  });

  testWidgets('the v0.4 NPU build shows as Pair v0.4 in use on the NPU', (tester) async {
    final api = FakePlatformApi()
      ..aiFacts = const OnPhoneAiFacts(
        modelId: 'voiceguard-pair-v0.4-fp16-npu',
        executionProvider: 'QNN_HTP',
        msPerWindow: 80,
      );
    await pumpApp(tester, platform: api);
    await _push(tester, Routes.voiceModels);
    expect(_inCard('pair-v04', find.text('IN USE, NPU')), findsOneWidget);
    expect(_inCard('pair-v04', find.text('989 MB')), findsOneWidget);
    expect(_inCard('pair-v04', find.text('80 ms')), findsOneWidget);
  });

  testWidgets('v0.4 not yet on the phone: its AI Hub speed, said to be from AI Hub', (tester) async {
    await pumpApp(tester);
    await _push(tester, Routes.voiceModels);
    await dragUntilFound(tester, _card('pair-v04'), find.byType(Scrollable).first);
    expect(_inCard('pair-v04', find.text('376 ms')), findsOneWidget);
    expect(_inCard('pair-v04', find.text('on AI Hub')), findsOneWidget);
    expect(_inCard('pair-v04', find.byKey(const Key('inUseBadge'))), findsNothing);
  });

  testWidgets('On-phone AI names the model and opens Voice models; the raw id stays in the facts', (tester) async {
    await pumpApp(tester);
    await _push(tester, Routes.onPhoneAi);
    expect(find.byType(OnPhoneAiScreen), findsOneWidget);
    expect(find.text('VoiceGuard Lite is checking voices'), findsOneWidget);
    // The raw id sits under "Technical details", folded until opened.
    await dragUntilFound(tester, find.byKey(const Key('technicalDetails')), find.byType(Scrollable).first);
    await tester.tap(find.text('Technical details'));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.text('aasist-l-indic-v0.1'), find.byType(Scrollable).first);
    expect(find.text('aasist-l-indic-v0.1'), findsOneWidget);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, 3000));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('activeVoiceModel')));
    await tester.pumpAndSettle();
    expect(find.byType(VoiceModelsScreen), findsOneWidget);
  });

  testWidgets('with no saved check yet, On-phone AI and Voice models say nothing has been checked', (tester) async {
    final api = FakePlatformApi()
      ..aiFacts = const OnPhoneAiFacts(
        modelId: OnPhoneAiFacts.notChecked,
        executionProvider: OnPhoneAiFacts.notChecked,
      );
    await pumpApp(tester, platform: api);
    await _push(tester, Routes.onPhoneAi);
    expect(find.text('No voice model has been checked on this phone yet'), findsOneWidget);
    expect(find.textContaining('Not checked yet is checking voices'), findsNothing);
    expect(find.byKey(const Key('runsOn')), findsNothing);

    await tester.tap(find.byKey(const Key('activeVoiceModel')));
    await tester.pumpAndSettle();
    expect(find.text('No voice model has been checked on this phone yet.'), findsOneWidget);
    expect(find.textContaining('a model not listed here'), findsNothing);
  });

  testWidgets('Settings has a Voice models row', (tester) async {
    await pumpApp(tester);
    await _push(tester, Routes.settings);
    final tile = find.widgetWithText(ListTile, 'Voice models');
    await dragUntilFound(tester, tile, find.byType(Scrollable).first);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(find.byType(VoiceModelsScreen), findsOneWidget);
  });

  testWidgets('a call says which model checked it, by name, and opens that model', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final id = db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.ramesh]).single['id'] as int;
    await _push(tester, Routes.call(id));
    final line = find.byKey(const Key('checkedBy'));
    // A safe call keeps the full trust check folded; open it first.
    final fold = find.byKey(const Key('trustFold'));
    await dragUntilFound(tester, fold, find.byType(Scrollable).first);
    await tester.ensureVisible(find.textContaining('Trust check'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Trust check'));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, line, find.byType(Scrollable).first);
    expect(find.textContaining('Checked by VoiceGuard Lite'), findsOneWidget);
    expect(find.textContaining('aasist-l-indic-v0.1'), findsNothing);
    await tester.ensureVisible(line);
    await tester.pumpAndSettle();
    await tester.tap(line);
    await tester.pumpAndSettle();
    expect(find.byType(VoiceModelsScreen), findsOneWidget);
    expect(find.byKey(const Key('voiceModelDetails.lite')), findsOneWidget, reason: 'opens on the call\'s model');
  });

  testWidgets('an unknown model id on a call falls back to the raw id', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final db = c.read(memoryRepoProvider).memory.db;
    final id = db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.ramesh]).single['id'] as int;
    db.execute("UPDATE call SET model_id = 'voiceguard-next-v1' WHERE id = ?", [id]);
    c.read(memoryActionsProvider).refresh();
    await _push(tester, Routes.call(id));
    final line = find.byKey(const Key('checkedBy'));
    // A safe call keeps the full trust check folded; open it first.
    final fold = find.byKey(const Key('trustFold'));
    await dragUntilFound(tester, fold, find.byType(Scrollable).first);
    await tester.ensureVisible(find.textContaining('Trust check'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Trust check'));
    await tester.pumpAndSettle();
    await dragUntilFound(tester, line, find.byType(Scrollable).first);
    expect(find.textContaining('Checked by voiceguard-next-v1'), findsOneWidget);
  });
}
