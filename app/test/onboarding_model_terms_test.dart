import 'dart:async';

import 'package:callsathi/features/settings/on_phone_ai_screen.dart';
import 'package:callsathi/platform/model_download.dart' show ModelDownloadNoSpace;
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/ui/model_check_card.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

Future<void> _tapAction(WidgetTester tester, String label) async {
  final f = find.widgetWithText(FilledButton, label);
  await tester.ensureVisible(f);
  await tester.tap(f);
  await tester.pumpAndSettle();
}

/// Walks onboarding to step 7 (Model check), skipping the optional steps.
Future<void> _toModelStep(WidgetTester tester) async {
  await _tapAction(tester, 'I agree, continue');
  await _tapAction(tester, 'Continue');
  await _tapAction(tester, 'Continue');
  await _tapAction(tester, 'Continue');
  await _tapAction(tester, 'Continue');
  await tester.tap(find.text('Skip for now'));
  await tester.pumpAndSettle();
  expect(find.text('Model check'), findsOneWidget);
}

/// A platform whose model check downloads XLS-R first and waits on [finish].
class _DownloadingApi extends FakePlatformApi {
  _DownloadingApi(this.result);
  final ModelCheckResult result;
  final finish = Completer<void>();
  void Function(ModelDownloadProgress)? progress;

  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) async {
    progress = onDownloadProgress;
    await finish.future;
    return result;
  }
}

/// A phone on mobile data: the download waits for Wi-Fi until the User
/// allows mobile data. Records each run's [allowMobileData].
class _MobileDataApi extends FakePlatformApi {
  final runs = <bool>[];

  @override
  Future<ModelCheckResult> runModelCheck({
    void Function(ModelDownloadProgress progress)? onDownloadProgress,
    bool allowMobileData = false,
  }) async {
    runs.add(allowMobileData);
    if (!allowMobileData) {
      return const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 42,
        downloadNeedsWifi: true,
      );
    }
    return const ModelCheckResult(modelId: 'xlsr-aasist-indic-v0.1-int8', executionProvider: 'CPU', msPerWindow: 610);
  }
}

class _SlowXlsrFactsApi extends FakePlatformApi {
  @override
  Future<OnPhoneAiFacts> onPhoneAiFacts() async => const OnPhoneAiFacts(
    modelId: 'aasist-l-indic-v0.1',
    executionProvider: 'CPU',
    msPerWindow: 42,
    xlsrTooSlowMs: 5210,
  );
}

void main() {
  testWidgets('Business terms field keeps focus after Enter, so two terms in a row give two chips', (tester) async {
    await pumpApp(tester, onboarded: false);
    await _tapAction(tester, 'I agree, continue');
    expect(find.text('About you'), findsOneWidget);

    final field = find.byKey(const Key('termField'));
    bool focused() =>
        tester.widget<EditableText>(find.descendant(of: field, matching: find.byType(EditableText))).focusNode.hasFocus;

    await tester.enterText(field, 'vitrified');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'vitrified'), findsOneWidget);
    expect(focused(), isTrue, reason: 'the field must stay focused for the next term');

    // Typed straight on, through the open keyboard connection, with no tap on the field.
    tester.testTextInput.enterText('GVT');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'vitrified'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'GVT'), findsOneWidget);
    expect(find.text('2 of 20'), findsOneWidget);
    expect(focused(), isTrue);
  });

  testWidgets('Model check shows download progress in MB, then says when the download failed', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 42,
        downloadError: 'Connection closed',
      ),
    );
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);

    await tester.tap(find.text('Run model check'));
    await tester.pump();
    expect(find.byKey(const Key('modelDownloadBar')), findsNothing, reason: 'no bar before any bytes arrive');

    api.progress!(const ModelDownloadProgress(receivedBytes: 120000000, totalBytes: 356000000));
    await tester.pump();
    final bar = tester.widget<LinearProgressIndicator>(find.byKey(const Key('modelDownloadBar')));
    expect(bar.value, closeTo(120 / 356, 1e-9));
    expect(find.text('Downloading the voice model: 120 of 356 MB'), findsOneWidget);

    api.finish.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('modelDownloadBar')), findsNothing);
    expect(
      find.text(
        "The full voice model didn't download, so this check used the smaller built-in model (AASIST-L). "
        'Check your internet connection, then tap Run again.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Connection closed'), findsNothing, reason: 'never the raw download error');
    expect(find.text('Run again'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('Off Wi-Fi the 356 MB model waits, and mobile data is used only after a tap', (tester) async {
    final api = _MobileDataApi();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();

    expect(api.runs, [false], reason: 'the first check never uses mobile data');
    expect(
      find.text(
        'The full voice model is 356 MB, so it downloads on Wi-Fi. '
        'Until then, this check used the smaller built-in model (AASIST-L). '
        'Connect to Wi-Fi and tap Run again, or use mobile data now.',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('modelDownloadFailed')), findsNothing, reason: 'waiting is not a failure');

    final mobile = find.byKey(const Key('modelUseMobileData'));
    expect(find.descendant(of: mobile, matching: find.text('Use mobile data (356 MB)')), findsOneWidget);
    await tester.ensureVisible(mobile);
    await tester.tap(mobile);
    await tester.pumpAndSettle();

    expect(api.runs, [false, true]);
    expect(find.byKey(const Key('modelNeedsWifi')), findsNothing);
    expect(find.byKey(const Key('modelUseMobileData')), findsNothing);
    expect(find.text('610'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('On a phone that gets the NPU model, the Wi-Fi copy shows its 645 MB', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 42,
        downloadNeedsWifi: true,
        downloadMegabytes: 645,
      ),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(find.textContaining('The full voice model is 645 MB, so it downloads on Wi-Fi.'), findsOneWidget);
    final mobile = find.byKey(const Key('modelUseMobileData'));
    expect(find.descendant(of: mobile, matching: find.text('Use mobile data (645 MB)')), findsOneWidget);
  });

  testWidgets('When the NPU model waits but int8 is on the phone, the copy names that model, not AASIST-L', (
    tester,
  ) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'xlsr-aasist-indic-v0.1-int8',
        executionProvider: 'CPU',
        msPerWindow: 280,
        downloadNeedsWifi: true,
        downloadMegabytes: 645,
      ),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(find.textContaining('this check used the model already on the phone'), findsOneWidget);
    expect(find.textContaining('AASIST-L'), findsNothing);
  });

  // Recheck M5.
  testWidgets('a failed download shows its reason, such as too little space', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 42,
        downloadError: 'The voice model needs 795 MB free, and the phone has 400 MB',
      ),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        "The full voice model didn't download, so this check used the smaller built-in model (AASIST-L). "
        'It needs 795 MB free, and the phone has 400 MB. Free up space, then tap Run again.',
      ),
      findsOneWidget,
    );
    expectNoFakeWord(tester);
  });

  // UI L5 (c).
  testWidgets('a failed check with a failed download names no model it used, and shows no raw error', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 0,
        error: 'OrtException: could not load',
        downloadError: 'Download failed: HTTP 403',
      ),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(find.text('MODEL CHECK FAILED'), findsOneWidget);
    expect(find.text("The voice model didn't run on this phone."), findsOneWidget);
    expect(
      find.text('The voice model download also failed. Check your internet connection, then tap Run again.'),
      findsOneWidget,
    );
    expect(find.textContaining('this check used'), findsNothing);
    expect(find.textContaining('AASIST-L'), findsNothing);
    expect(find.textContaining('HTTP'), findsNothing);
    expect(find.textContaining('403'), findsNothing);
    expect(find.textContaining('OrtException'), findsNothing);
    expectNoFakeWord(tester);
  });

  // UI L5 (c).
  test('download problems are one plain line, with sizes in MB', () {
    String line(String raw) => modelDownloadProblem(raw, again: 'Run again');
    // Each message ModelDownload can throw.
    expect(line('Download failed: HTTP 403'), 'Check your internet connection, then tap Run again.');
    expect(line('Download failed: Connection reset by peer'), 'Check your internet connection, then tap Run again.');
    expect(line('Download stalled'), 'Check your internet connection, then tap Run again.');
    expect(line('The download stopped (TlsException)'), 'Check your internet connection, then tap Run again.');
    expect(
      line('Download stopped at 123456789 of 356000000 bytes'),
      'It stopped at 123 of 356 MB. Check your internet connection, then tap Run again.',
    );
    expect(
      line(ModelDownloadNoSpace(neededBytes: 794100000, freeBytes: 400900000).message),
      'It needs 795 MB free, and the phone has 400 MB. Free up space, then tap Run again.',
    );
    expect(
      line('The phone ran out of space while saving the voice model'),
      'The phone ran out of space. Free up space, then tap Run again.',
    );
    expect(line('Could not save the voice model: Read-only file system'), "The phone couldn't save it. Tap Run again to try once more.");
    expect(
      line('The downloaded model failed its SHA-256 check'),
      'The file arrived damaged, so it was deleted. Tap Run again to download it again.',
    );
    expect(line('Download needs a SHA-256 to check'), "This version of CallSathi can't download it.");
    expect(modelDownloadProblem('Download stalled', again: 'Check again'), 'Check your internet connection, then tap Check again.');
  });

  testWidgets('a failed check waiting for Wi-Fi does not say which model it used', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 0,
        error: 'x',
        downloadNeedsWifi: true,
      ),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'The full voice model is 356 MB, so it downloads on Wi-Fi. '
        'Connect to Wi-Fi and tap Run again, or use mobile data now.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('this check used'), findsNothing);
  });

  testWidgets('Model check on the NPU says so', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(modelId: 'xlsr-aasist-indic-v0.1-fp16-npu', executionProvider: 'QNN_HTP', msPerWindow: 64),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(find.text('Runs on the NPU.'), findsOneWidget);
    expect(find.text('64'), findsOneWidget);
  });

  testWidgets('Model check says when XLS-R is over the 4 s limit', (tester) async {
    final api = _DownloadingApi(
      const ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'CPU',
        msPerWindow: 42,
        xlsrTooSlowMs: 5210,
      ),
    )..finish.complete();
    await pumpApp(tester, onboarded: false, platform: api);
    await _toModelStep(tester);
    await tester.tap(find.text('Run model check'));
    await tester.pumpAndSettle();
    expect(
      find.text('XLS-R took 5210 ms a window on this phone, over the 4 s limit, so CallSathi uses AASIST-L.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('modelDownloadFailed')), findsNothing);
    expectNoFakeWord(tester);
  });

  testWidgets('On-phone AI says when XLS-R is over the 4 s limit', (tester) async {
    await pumpApp(tester, platform: _SlowXlsrFactsApi());
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    final onPhoneAi = find.widgetWithText(ListTile, 'On-phone AI');
    await tester.scrollUntilVisible(onPhoneAi, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(onPhoneAi);
    await tester.pumpAndSettle();
    await tester.tap(onPhoneAi);
    await tester.pumpAndSettle();
    expect(find.byType(OnPhoneAiScreen), findsOneWidget);
    expect(
      find.text('XLS-R took 5210 ms a window on this phone, over the 4 s limit, so the faster AASIST-L model runs.'),
      findsOneWidget,
    );
    expectNoFakeWord(tester);
  });

  testWidgets('On-phone AI shows no XLS-R line by default', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    final onPhoneAi = find.widgetWithText(ListTile, 'On-phone AI');
    await tester.scrollUntilVisible(onPhoneAi, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(onPhoneAi);
    await tester.pumpAndSettle();
    await tester.tap(onPhoneAi);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('xlsrTooSlow')), findsNothing);
  });
}
