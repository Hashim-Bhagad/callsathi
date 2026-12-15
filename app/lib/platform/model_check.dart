/// The model check (onboarding and Settings) and the On-phone AI facts,
/// without the platform, so tests can drive them.
library;

import 'dart:math';
import 'dart:typed_data';

import 'adapters/npu_voiceguard_engine.dart';
import 'adapters/voiceguard_engine.dart' show OnnxVoiceGuardEngine;
import 'model_download.dart';
import 'platform_api.dart';

/// Downloads the NPU model ([npu]) or XLS-R int8.
typedef ModelFetch = Future<void> Function({
  required bool npu,
  required bool allowMobileData,
  void Function(ModelDownloadProgress)? onProgress,
});

/// Fetches the voice model this phone uses, then times one window.
///
/// - The NPU model on a phone that can run it, else XLS-R int8, on Wi-Fi
///   unless the User allowed mobile data. A failed or waiting download leaves
///   the check on what is already on the phone.
/// - If the NPU then fails here (at load or in a window) and the failure is
///   remembered, XLS-R int8 is fetched for the CPU. The User agreed to mobile
///   data for the NPU model's size only, so this second download waits for
///   Wi-Fi and the result asks again with the int8 size.
Future<ModelCheckResult> runVoiceModelCheck({
  required Future<NpuPlan> Function() plan,
  required ModelFetch fetch,
  required VoiceGuardChooser Function() createEngine,
  required bool allowMobileData,
  void Function(ModelDownloadProgress)? onProgress,
  Future<void> Function(Map<String, Object?> facts)? saveFacts,
}) async {
  final p = await plan();
  String? downloadError;
  var needsWifi = false;
  var downloadNpu = p.wanted;

  Future<void> download({required bool npu, required bool mobileData}) async {
    try {
      await fetch(npu: npu, allowMobileData: mobileData, onProgress: onProgress);
      downloadError = null;
      needsWifi = false;
    } on ModelDownloadNeedsWifi {
      needsWifi = true;
    } on Object catch (e) {
      downloadError = e.toString();
    }
  }

  await download(npu: p.wanted, mobileData: allowMobileData);
  var engine = createEngine();
  try {
    await engine.load();
    var ms = await _timeOneWindow(engine);
    if (engine.npuWanted && !engine.onNpu && engine.npuFailureRemembered) {
      downloadNpu = false;
      await engine.unload();
      await download(npu: false, mobileData: false);
      engine = createEngine();
      await engine.load();
      ms = await _timeOneWindow(engine);
    }
    final result = ModelCheckResult(
      modelId: engine.modelId,
      executionProvider: engine.executionProvider,
      msPerWindow: ms,
      sha256: engine.modelSha256,
      downloadError: downloadError,
      downloadNeedsWifi: needsWifi,
      downloadMegabytes: ModelDownload.megabytesFor(npu: downloadNpu),
      xlsrTooSlowMs: engine.xlsrTooSlowMs,
    );
    await saveFacts?.call({
      'modelId': result.modelId,
      'provider': result.executionProvider,
      'ms': result.msPerWindow,
      'sha256': result.sha256,
      'xlsrTooSlowMs': result.xlsrTooSlowMs,
      'at': DateTime.now().millisecondsSinceEpoch,
    });
    return result;
  } on Object catch (e) {
    return ModelCheckResult(
      modelId: engine.modelId,
      executionProvider: engine.executionProvider,
      msPerWindow: 0,
      sha256: engine.modelSha256,
      error: e.toString(),
      downloadError: downloadError,
      downloadNeedsWifi: needsWifi,
      downloadMegabytes: ModelDownload.megabytesFor(npu: downloadNpu),
    );
  } finally {
    await engine.unload();
  }
}

/// Quiet noise (silence would be gated out on a real call; the model still
/// runs on it). The first run warms the session; the second is timed. If
/// the engine changes model on the way (XLS-R over 4 s, or the NPU fell to
/// the CPU), the new one is warmed and timed too, so the result names the
/// model that runs.
Future<int> _timeOneWindow(VoiceGuardChooser engine) async {
  final rnd = Random(7);
  final window = Float32List(OnnxVoiceGuardEngine.windowSamples);
  for (var i = 0; i < window.length; i++) {
    window[i] = (rnd.nextDouble() - 0.5) * 0.01;
  }
  var ms = 0;
  for (var attempt = 0; attempt < 2; attempt++) {
    final model = engine.modelId;
    await engine.infer(window);
    final sw = Stopwatch()..start();
    await engine.infer(window);
    sw.stop();
    ms = sw.elapsedMilliseconds;
    if (engine.modelId == model) break;
  }
  return ms;
}

/// The On-phone AI facts from the last model check ([last]) and a call's
/// last window ([window]). When the window is newer and from another model
/// (a call fell from the NPU to the CPU, or ran on the NPU after a check on
/// AASIST-L), the check's time, hash and "XLS-R too slow" note belong to the
/// other model, so they are not shown.
OnPhoneAiFacts mergeOnPhoneAiFacts({
  Map<String, Object?>? last,
  Map<String, Object?>? window,
  int windowsToday = 0,
  String? vectorIndex,
  String? cipherVersion,
}) {
  final useWindow = window != null && ((window['at'] as num?) ?? 0) >= ((last?['at'] as num?) ?? 0);
  final facts = useWindow ? window : last;
  final sameModel = !useWindow || window['modelId'] == last?['modelId'];
  return OnPhoneAiFacts(
    modelId: facts?['modelId'] as String? ?? 'not checked yet',
    executionProvider: facts?['provider'] as String? ?? 'not checked yet',
    sha256: sameModel ? (last?['sha256'] as String?) : null,
    msPerWindow: ((sameModel ? (last?['ms']) : window['ms']) as num?)?.toInt(),
    lastWindowMs: (window?['ms'] as num?)?.toInt(),
    xlsrTooSlowMs: sameModel ? ((last?['xlsrTooSlowMs'] as num?)?.toInt()) : null,
    windowsToday: windowsToday,
    vectorIndex: vectorIndex,
    cipherVersion: cipherVersion,
  );
}
