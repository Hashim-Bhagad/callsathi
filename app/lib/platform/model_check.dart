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
///   Wi-Fi and the result asks again with the int8 size. The failed NPU
///   model is deleted first ([deleteNpuModel]), so its 645 MB does not stop
///   the int8 download for lack of space.
Future<ModelCheckResult> runVoiceModelCheck({
  required Future<NpuPlan> Function() plan,
  required ModelFetch fetch,
  required VoiceGuardChooser Function() createEngine,
  required bool allowMobileData,
  void Function(ModelDownloadProgress)? onProgress,
  Future<void> Function(Map<String, Object?> facts)? saveFacts,
  Future<void> Function()? deleteNpuModel,
}) async {
  NpuPlan p;
  try {
    p = await plan();
  } on Object catch (e) {
    // Preferences or the host could not be read: check on the CPU model.
    p = NpuPlan(wanted: false, reason: 'could not check the NPU (${e.runtimeType})');
  }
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
      downloadError = null;
    } on ModelDownloadException catch (e) {
      downloadError = e.message;
      needsWifi = false;
    } on Object catch (e) {
      downloadError = 'The download stopped (${e.runtimeType})';
      needsWifi = false;
    }
  }

  await download(npu: p.wanted, mobileData: allowMobileData);
  var engine = createEngine();
  try {
    await engine.load();
    ModelCheckResult busyResult() => ModelCheckResult(
      modelId: engine.modelId,
      executionProvider: engine.executionProvider,
      msPerWindow: 0,
      error: 'The NPU is in use by a call. Try again after the call ends.',
      busy: true,
      downloadError: downloadError,
      downloadNeedsWifi: needsWifi,
      downloadMegabytes: ModelDownload.megabytesFor(npu: downloadNpu),
    );
    if (engine.npuBusy) return busyResult();
    // A failed NPU load is already known: skip timing a window for nothing.
    var ms = engine.npuWanted && engine.npuFailureRemembered ? 0 : await _timeOneWindow(engine);
    if (engine.npuBusy) return busyResult();
    if (engine.npuWanted && engine.npuFailureRemembered) {
      downloadNpu = false;
      await engine.unload();
      try {
        await deleteNpuModel?.call();
      } on Object {
        // Space is checked again before the int8 download.
      }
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

/// Downloads the model this phone uses (the NPU model when [plan] wants it,
/// else XLS-R int8) and says how it went, without loading or timing it.
/// [fetch] returns true when a file was downloaded, false when it was already
/// on the phone (or not configured).
Future<ModelFetchResult> fetchVoiceModel({
  required Future<NpuPlan> Function() plan,
  required Future<bool> Function({
    required bool npu,
    required bool allowMobileData,
    void Function(ModelDownloadProgress)? onProgress,
  }) fetch,
  required bool allowMobileData,
  void Function(ModelDownloadProgress)? onProgress,
}) async {
  var npu = false;
  try {
    npu = (await plan()).wanted;
  } on Object {
    // Preferences or the host could not be read: the CPU model.
  }
  final mb = ModelDownload.megabytesFor(npu: npu);
  try {
    final downloaded = await fetch(npu: npu, allowMobileData: allowMobileData, onProgress: onProgress);
    return ModelFetchResult(megabytes: mb, downloaded: downloaded);
  } on ModelDownloadNeedsWifi {
    return ModelFetchResult(megabytes: mb, needsWifi: true, downloaded: false);
  } on ModelDownloadException catch (e) {
    return ModelFetchResult(megabytes: mb, error: e.message, downloaded: false);
  } on Object catch (e) {
    return ModelFetchResult(megabytes: mb, error: 'The download stopped (${e.runtimeType})', downloaded: false);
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
    if (engine.modelId == model && !engine.switchPending) break;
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
    modelId: facts?['modelId'] as String? ?? OnPhoneAiFacts.notChecked,
    executionProvider: facts?['provider'] as String? ?? OnPhoneAiFacts.notChecked,
    sha256: sameModel ? (last?['sha256'] as String?) : null,
    msPerWindow: ((sameModel ? (last?['ms']) : window['ms']) as num?)?.toInt(),
    lastWindowMs: (window?['ms'] as num?)?.toInt(),
    xlsrTooSlowMs: sameModel ? ((last?['xlsrTooSlowMs'] as num?)?.toInt()) : null,
    windowsToday: windowsToday,
    vectorIndex: vectorIndex,
    cipherVersion: cipherVersion,
  );
}
