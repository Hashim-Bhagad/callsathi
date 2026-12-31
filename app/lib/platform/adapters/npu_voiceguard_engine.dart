/// VoiceGuard on the NPU (Qualcomm Hexagon HTP through ONNX Runtime's QNN
/// execution provider), hosted in Kotlin (`voiceguard/VoiceGuardNpu.kt`).
///
/// FINAL_PLAN 8, "NPU plan", path B: the Flutter plugin's QNN option calls
/// `addQnn` with no options, so it cannot pick the HTP backend. The Kotlin
/// host uses the ORT Java API directly with `backend_path=libQnnHtp.so`, and
/// sets `session.disable_cpu_ep_fallback=1` so a graph the NPU does not take
/// fails to load instead of quietly running on the CPU. The screen can then
/// say "Runs on the NPU" only when it really does.
///
/// [VoiceGuardChooser] is the engine the Guard and the model check use:
/// - NPU when the phone is supported ([NpuProbe.fromFacts]: a Snapdragon
///   SM8975 with QNN in the runtime), the User has not turned it off in
///   Debug, an NPU model is on the phone with both pinned hashes
///   ([ModelFiles.findPreferredNpu]: the v0.4 pair's build first), and it
///   loads;
/// - otherwise the CPU engine ([SlowModelSwitch]: the v0.4 pair, the v0.2
///   pair, int8 XLS-R, or AASIST-L).
///
/// When the NPU fails mid-call, the window that failed is scored on the CPU
/// and the CPU keeps the rest of the call, so VoiceGuard never stops.
/// Only real ONNX Runtime or QNN failures (a load error, a failed or hung
/// window, a non-finite score, a window over 4 s) are remembered, keyed by
/// both model hashes, the app build and the Android build, so an update
/// gets a new try. A busy NPU, a missing file or a missing host is not.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../model_files.dart';
import 'model_switch.dart';
import 'voiceguard_engine.dart';

/// What the Kotlin host says about this phone, and whether it is supported.
class NpuProbe {
  const NpuProbe({
    required this.supported,
    required this.reason,
    this.socManufacturer,
    this.socModel,
    this.providers = const [],
    this.buildKey,
  });

  static const unavailable = NpuProbe(supported: false, reason: 'no NPU host on this build');

  /// The chip the NPU model was compiled for (the iQOO 16).
  static const targetSoc = 'SM8975';

  /// What `Build.SOC_MANUFACTURER` says on Snapdragon phones.
  static const qualcommMakers = {'QTI', 'QUALCOMM'};

  final bool supported;

  /// Why not, or "ok".
  final String reason;
  final String? socManufacturer;
  final String? socModel;
  final List<String> providers;

  /// `Build.FINGERPRINT|versionCode`: part of the failure key.
  final String? buildKey;

  /// The support rule, from the host's facts. The manufacturer is matched
  /// without case, and the chip by prefix, so `SM8975P` or `SM8975-AB`
  /// count. [anySnapdragon] (Debug) drops the chip check only.
  factory NpuProbe.fromFacts(Map<String, Object?> m, {bool anySnapdragon = false}) {
    final sdk = (m['sdkInt'] as num?)?.toInt() ?? 0;
    final maker = (m['socManufacturer'] as String?)?.trim();
    final soc = (m['socModel'] as String?)?.trim();
    final providers = [for (final p in (m['providers'] as List?) ?? const []) '$p'];
    final reason = switch (()) {
      _ when sdk < 31 => 'Android is older than 12',
      _ when !qualcommMakers.contains(maker?.toUpperCase()) => 'the chip is not a Snapdragon ($maker)',
      _ when !anySnapdragon && !(soc?.toUpperCase().startsWith(targetSoc) ?? false) =>
        'the NPU model is built for $targetSoc, this chip is $soc',
      _ when !providers.contains('QNN') => 'this build has no QNN runtime',
      _ => null,
    };
    return NpuProbe(
      supported: reason == null,
      reason: reason ?? 'ok',
      socManufacturer: maker,
      socModel: soc,
      providers: providers,
      buildKey: m['buildKey'] as String?,
    );
  }
}

/// An NPU failure. [remember]: a real ONNX Runtime or QNN failure, kept so
/// later calls skip the NPU. [hung]: the host did not answer in time, so
/// its worker may still be blocked and must not be waited on.
class NpuFailure implements Exception {
  const NpuFailure(this.message, {required this.remember, this.hung = false, this.busy = false});
  final String message;
  final bool remember;
  final bool hung;
  final bool busy;
  @override
  String toString() => 'NPU failed: $message';
}

class NpuLoadResult {
  const NpuLoadResult({
    required this.ok,
    this.error,
    this.loadMs,
    this.remember = false,
    this.hung = false,
    this.busy = false,
  });
  final bool ok;
  final String? error;
  final int? loadMs;
  final bool remember;
  final bool hung;
  final bool busy;
}

/// The `callsathi/voiceguard_npu` MethodChannel. Every call returns a
/// result; a missing host (tests, an older APK) reads as "unsupported",
/// never as a crash. Every call has a time limit.
class NpuChannel {
  const NpuChannel([
    this._channel = const MethodChannel(name),
    this.probeTimeout = const Duration(seconds: 5),
    this.loadTimeout = const Duration(seconds: 60),
    this.inferTimeout = const Duration(seconds: 8),
  ]);

  static const name = 'callsathi/voiceguard_npu';
  final MethodChannel _channel;
  final Duration probeTimeout;

  /// The first load reads 645 MB; AI Hub measured 288 ms on the chip.
  final Duration loadTimeout;

  /// Twice the 4 s window limit.
  final Duration inferTimeout;

  /// After a time limit: tells the host to close the session of the call
  /// that timed out when it does end, so the 645 MB never stays loaded with
  /// nobody to use it. Never waited on. While that call runs, the host
  /// answers every load and window "busy" at once, so nothing queues behind
  /// it, and a later load (say after "Try the NPU again") works as soon as
  /// it ends, with no restart.
  void _abandon() {
    unawaited(_channel.invokeMethod<void>('abandon').timeout(probeTimeout).then<void>((_) {}, onError: (Object _) {}));
  }

  Future<NpuProbe> probe({bool anySnapdragon = false}) async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('probe').timeout(probeTimeout);
      if (m == null) return NpuProbe.unavailable;
      // The host's own failure, not facts about the phone.
      if (m['ok'] == false) return NpuProbe(supported: false, reason: 'probe failed: ${m['error'] ?? 'unknown'}');
      return NpuProbe.fromFacts(m, anySnapdragon: anySnapdragon);
    } on MissingPluginException {
      return NpuProbe.unavailable;
    } on PlatformException catch (e) {
      return NpuProbe(supported: false, reason: 'probe failed: ${e.code}');
    } on TimeoutException {
      return const NpuProbe(supported: false, reason: 'the NPU host did not answer');
    }
  }

  /// Free bytes at [path], or null when the host cannot tell.
  Future<int?> freeBytes(String path) async {
    try {
      final v = await _channel.invokeMethod<Object?>('freeBytes', {'path': path}).timeout(probeTimeout);
      return v is num ? v.toInt() : null;
    } on Object {
      return null;
    }
  }

  Future<NpuLoadResult> load(String path) async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('load', {'path': path}).timeout(loadTimeout);
      if (m == null) return const NpuLoadResult(ok: false, error: 'no answer');
      return NpuLoadResult(
        ok: m['ok'] == true,
        error: m['error'] as String?,
        loadMs: (m['loadMs'] as num?)?.toInt(),
        // "ort": ONNX Runtime or QNN refused the model. "busy", "missing"
        // and "host" are not about the model on this phone.
        remember: m['ok'] != true && m['code'] == 'ort',
        busy: m['ok'] != true && m['code'] == 'busy',
      );
    } on MissingPluginException {
      return const NpuLoadResult(ok: false, error: 'no NPU host on this build');
    } on PlatformException catch (e) {
      return NpuLoadResult(ok: false, error: '${e.code}: ${e.message}');
    } on TimeoutException {
      _abandon();
      return NpuLoadResult(
        ok: false,
        error: 'the NPU load took over ${loadTimeout.inSeconds} s',
        remember: true,
        hung: true,
      );
    }
  }

  /// The raw logit and the native time in ms. Throws [NpuFailure].
  Future<({double logit, int ms})> infer(Float32List window) async {
    final Map<String, Object?>? m;
    try {
      m = await _channel.invokeMapMethod<String, Object?>('infer', {'window': window}).timeout(inferTimeout);
    } on TimeoutException {
      _abandon();
      throw NpuFailure('a window took over ${inferTimeout.inSeconds} s', remember: true, hung: true);
    } on MissingPluginException {
      throw const NpuFailure('no NPU host on this build', remember: false);
    } on PlatformException catch (e) {
      throw NpuFailure('${e.code}: ${e.message}', remember: e.code == 'npu_failed', busy: e.code == 'busy');
    }
    final logit = m?['logit'];
    if (logit is! num) throw const NpuFailure('no score came back', remember: true);
    if (!logit.isFinite) throw NpuFailure('the score is not a finite number ($logit)', remember: true);
    return (logit: logit.toDouble(), ms: (m?['ms'] as num?)?.toInt() ?? 0);
  }

  /// The host answers at once, even while a call of this engine still runs
  /// (it then closes the session when that call ends).
  Future<void> unload() async {
    try {
      await _channel.invokeMethod<void>('unload').timeout(probeTimeout);
    } on MissingPluginException {
      // Nothing was loaded.
    } on PlatformException {
      // The session is gone either way.
    } on TimeoutException {
      _abandon();
    }
  }
}

/// [VoiceGuardEngine] over [NpuChannel], for the model at [modelPath]
/// (model.onnx, with model.bin beside it).
class NpuVoiceGuardEngine implements VoiceGuardEngine {
  NpuVoiceGuardEngine({
    required this.modelPath,
    required this.sha256,
    this.modelId = ModelFiles.npuId,
    this.channel = const NpuChannel(),
    SharedPreferencesAsync? prefs,
    this.log = const NullLog(),
    bool recordLastWindow = true,
  }) : _counter = WindowCounter(prefs ?? SharedPreferencesAsync(), recordLast: recordLastWindow);

  static const provider = 'QNN_HTP';
  static const _tag = 'VoiceGuard';

  final String modelPath;

  /// The pinned SHA-256 of model.bin, checked before this engine is made.
  final String sha256;
  final NpuChannel channel;
  final Log log;
  final WindowCounter _counter;

  bool _loaded = false;
  int? lastMs;
  int? loadMs;

  /// Windows since the last load (the first one warms the session).
  int windowsSinceLoad = 0;

  /// Which NPU model [modelPath] is ([ModelFiles.npuModelOf]); its
  /// thresholds are looked up by this id.
  @override
  final String modelId;

  @override
  String? get modelSha256 => sha256;

  @override
  String get executionProvider => _loaded ? provider : 'none';

  @override
  bool get isLoaded => _loaded;

  @override
  bool get isWeakFallback => false;

  /// Throws [NpuFailure].
  @override
  Future<void> load() async {
    if (_loaded) return;
    final r = await channel.load(modelPath);
    if (!r.ok) throw NpuFailure(r.error ?? 'unknown error', remember: r.remember, hung: r.hung, busy: r.busy);
    _loaded = true;
    loadMs = r.loadMs;
    windowsSinceLoad = 0;
    log.log(_tag, LogLevel.info, 'loaded $modelId on $provider in ${r.loadMs} ms');
  }

  /// Throws [NpuFailure], or [ArgumentError] for a wrong window.
  @override
  Future<double> infer(Float32List window) async {
    if (!_loaded) throw StateError('VoiceGuard is not loaded');
    if (window.length != OnnxVoiceGuardEngine.windowSamples) {
      throw ArgumentError('window must be ${OnnxVoiceGuardEngine.windowSamples} samples');
    }
    try {
      final r = await channel.infer(window);
      lastMs = r.ms;
      windowsSinceLoad++;
      await _counter.count(modelId: modelId, provider: provider, ms: r.ms);
      return r.logit;
    } on NpuFailure catch (e) {
      if (e.hung) _loaded = false;
      rethrow;
    }
  }

  @override
  Future<void> unload() async {
    final was = _loaded;
    _loaded = false;
    if (was) await channel.unload();
    await _counter.flush();
  }
}

/// A remembered NPU failure (Debug shows it).
typedef NpuFailureRecord = ({String key, String error, int at});

/// The NPU choices kept in SharedPreferencesAsync, which every Flutter
/// engine (the app and the Guard) reads fresh.
class NpuSettings {
  NpuSettings({SharedPreferencesAsync? prefs}) : _prefs = prefs ?? SharedPreferencesAsync();

  static const useNpuKey = 'voiceguard.useNpu';
  static const anySnapdragonKey = 'voiceguard.npuAnySnapdragon';
  static const failedKey = 'voiceguard.npuFailed';

  final SharedPreferencesAsync _prefs;

  /// Debug "Use the NPU model". On unless the User turned it off.
  Future<bool> useNpu() async => (await _prefs.getBool(useNpuKey)) ?? true;
  Future<void> setUseNpu(bool v) => _prefs.setBool(useNpuKey, v);

  /// Debug: try the NPU on any Snapdragon with QNN, not only SM8975.
  Future<bool> anySnapdragon() async => (await _prefs.getBool(anySnapdragonKey)) ?? false;
  Future<void> setAnySnapdragon(bool v) => _prefs.setBool(anySnapdragonKey, v);

  /// The failure key: the pinned hashes of both NPU models (v0.4 and
  /// XLS-R) and the app and Android builds, so a new model, app build or
  /// system update gets a new try. One failure turns off the NPU for both
  /// models: the cause is nearly always the phone's QNN, not the model.
  static String keyFor(String? buildKey) =>
      '${ModelFiles.expectedPairV04NpuBinSha256}|${ModelFiles.expectedNpuBinSha256}|'
      '${ModelFiles.expectedNpuOnnxSha256}|${buildKey ?? 'unknown build'}';

  /// The stored failure, whatever its key, or null.
  Future<NpuFailureRecord?> stored() async {
    final raw = await _prefs.getString(failedKey);
    if (raw == null) return null;
    try {
      final j = (jsonDecode(raw) as Map).cast<String, Object?>();
      final key = j['key'];
      if (key is! String) return null; // An older record (keyed by model.bin only): try again.
      return (key: key, error: j['error'] as String? ?? 'unknown error', at: (j['at'] as num?)?.toInt() ?? 0);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// The error of the remembered failure for [key], or null.
  Future<String?> failureFor(String key) async {
    final r = await stored();
    return r != null && r.key == key ? r.error : null;
  }

  Future<void> rememberFailure(String key, String error) => _prefs.setString(
    failedKey,
    jsonEncode({
      'key': key,
      // Errors come from ORT and QNN (paths and codes, no call content).
      'error': error.length > 300 ? error.substring(0, 300) : error,
      'at': DateTime.now().millisecondsSinceEpoch,
    }),
  );

  Future<void> clearFailure() => _prefs.remove(failedKey);
}

/// Whether this phone should use the NPU model, before any file is read.
class NpuPlan {
  const NpuPlan({required this.wanted, required this.reason, this.probe});
  final bool wanted;
  final String reason;
  final NpuProbe? probe;

  /// The key a failure on this phone is remembered under.
  String get failureKey => NpuSettings.keyFor(probe?.buildKey);

  /// The NPU is wanted when the phone is supported, the Debug switch is on,
  /// and the pinned model has not failed on this phone and build.
  static Future<NpuPlan> decide({NpuChannel channel = const NpuChannel(), NpuSettings? settings}) async {
    final s = settings ?? NpuSettings();
    if (!await s.useNpu()) return const NpuPlan(wanted: false, reason: 'turned off in Debug');
    final probe = await channel.probe(anySnapdragon: await s.anySnapdragon());
    if (!probe.supported) return NpuPlan(wanted: false, reason: probe.reason, probe: probe);
    final failed = await s.failureFor(NpuSettings.keyFor(probe.buildKey));
    if (failed != null) return NpuPlan(wanted: false, reason: 'failed before: $failed', probe: probe);
    return NpuPlan(wanted: true, reason: 'ok', probe: probe);
  }
}

typedef NpuEngineFactory = VoiceGuardEngine Function(File modelOnnx, String sha256);

/// NPU first, CPU otherwise. See the library comment.
class VoiceGuardChooser implements VoiceGuardEngine {
  VoiceGuardChooser({
    required this.createCpu,
    required this.createNpu,
    this.channel = const NpuChannel(),
    NpuSettings? settings,
    Future<File?> Function()? findNpu,
    this.log = const NullLog(),
  }) : settings = settings ?? NpuSettings(),
       _findNpu = findNpu ?? ModelFiles.findPreferredNpu;

  /// The Guard and the model check. [recordLastWindow]: false for the model
  /// check, whose noise windows are not a call's "Last window".
  factory VoiceGuardChooser.device({Log log = const NullLog(), bool recordLastWindow = true}) => VoiceGuardChooser(
    createCpu: () => SlowModelSwitch.onnx(log: log, recordLastWindow: recordLastWindow),
    createNpu: (f, sha) => NpuVoiceGuardEngine(
      modelPath: f.path,
      sha256: sha,
      modelId: ModelFiles.npuModelOf(f).modelId,
      log: log,
      recordLastWindow: recordLastWindow,
    ),
    log: log,
  );

  /// The CPU engine's limit (FINAL_PLAN 8: "if XLS-R exceeds 4 s a window").
  static const slowWindowMs = SlowModelSwitch.limitMs;
  static const _tag = 'VoiceGuard';

  final VoiceGuardEngine Function() createCpu;
  final NpuEngineFactory createNpu;
  final NpuChannel channel;
  final NpuSettings settings;
  final Future<File?> Function() _findNpu;
  final Log log;

  VoiceGuardEngine? _inner;
  String _failureKey = NpuSettings.keyFor(null);

  /// A slow NPU window asked for the CPU. The switch happens before the next
  /// window, so the slow window's score still carries the NPU model id (the
  /// runner reads [modelId] after [infer]) and its own thresholds.
  bool _cpuSwitchDue = false;

  /// Why the NPU is not in use, after [load] (null while it is).
  String? npuSkipReason;

  /// The NPU was wanted on this phone ([NpuPlan.wanted]) at the last load.
  bool npuWanted = false;

  /// The NPU failed during this engine's life (load or a window).
  String? npuError;

  /// That failure was a real ORT or QNN one, now remembered.
  bool npuFailureRemembered = false;

  /// The NPU load was refused because the other engine (a call) holds it.
  bool npuBusy = false;

  bool get onNpu => _inner is NpuVoiceGuardEngine && _inner!.isLoaded;

  /// A slow window asked to switch to a smaller model before the next [infer].
  bool get switchPending =>
      _cpuSwitchDue ||
      switch (_inner) {
        final SlowModelSwitch s => s.switchPending,
        _ => false,
      };

  /// The XLS-R window (ms) that made the CPU engine use AASIST-L, if any.
  int? get xlsrTooSlowMs => switch (_inner) {
    final SlowModelSwitch s => s.xlsrTooSlowMs,
    _ => null,
  };

  /// The last window's native time on the NPU.
  int? get lastMs => switch (_inner) {
    final NpuVoiceGuardEngine n => n.lastMs,
    _ => null,
  };

  @override
  String get modelId => _inner?.modelId ?? ModelFiles.aasistId;

  @override
  String? get modelSha256 => _inner?.modelSha256;

  @override
  String get executionProvider => _inner?.executionProvider ?? 'CPU';

  @override
  bool get isLoaded => _inner?.isLoaded ?? false;

  @override
  bool get isWeakFallback => _inner?.isWeakFallback ?? true;

  @override
  Future<void> load() async {
    if (_inner?.isLoaded ?? false) return;
    _cpuSwitchDue = false;
    npuError = null;
    npuFailureRemembered = false;
    npuBusy = false;
    npuWanted = false;
    File? file;
    try {
      final plan = await NpuPlan.decide(channel: channel, settings: settings);
      _failureKey = plan.failureKey;
      npuWanted = plan.wanted;
      npuSkipReason = plan.wanted ? null : plan.reason;
      if (plan.wanted) {
        file = await _findNpu();
        if (file == null) npuSkipReason = 'the NPU model is not on the phone';
      }
    } on Object catch (e) {
      // Preferences or the model folder could not be read: not the NPU's fault.
      npuSkipReason = 'could not check the NPU model (${e.runtimeType})';
      log.log(_tag, LogLevel.warn, 'NPU check failed, using the CPU: ${e.runtimeType}');
      file = null;
    }
    if (file != null) {
      final engine = createNpu(file, ModelFiles.npuModelOf(file).binSha256);
      try {
        await engine.load();
        _inner = engine;
        return;
      } on NpuFailure catch (e) {
        npuBusy = e.busy;
        await _npuFailed(e.message, remember: e.remember);
      } on Object catch (e) {
        await _npuFailed('${e.runtimeType}', remember: false);
      }
    }
    final cpu = createCpu();
    _inner = cpu;
    await cpu.load();
  }

  /// A failed NPU window is scored again on the CPU, which keeps the rest of
  /// the session, so the runner never sees a failure and VoiceGuard keeps
  /// running. A window over [slowWindowMs] (after the warm-up) keeps its NPU
  /// score, and the CPU takes over from the next window.
  @override
  Future<double> infer(Float32List window) async {
    var inner = _inner;
    if (inner == null) throw StateError('VoiceGuard is not loaded');
    if (_cpuSwitchDue && inner is NpuVoiceGuardEngine) {
      _cpuSwitchDue = false;
      await _slowToCpu(inner);
      inner = _inner!;
    }
    if (inner is! NpuVoiceGuardEngine) return inner.infer(window);
    final double logit;
    try {
      logit = await inner.infer(window);
    } on ArgumentError {
      rethrow;
    } on NpuFailure catch (e) {
      if (e.busy) npuBusy = true;
      await _npuFailed('window: ${e.message}', remember: e.remember);
      return _toCpu(inner, window, hung: e.hung);
    } on Object catch (e) {
      await _npuFailed('window: ${e.runtimeType}', remember: false);
      return _toCpu(inner, window, hung: false);
    }
    final ms = inner.lastMs;
    if (inner.windowsSinceLoad > 1 && ms != null && ms > slowWindowMs) {
      await _npuFailed('a window took $ms ms, over the $slowWindowMs ms limit', remember: true);
      _cpuSwitchDue = true;
    }
    return logit;
  }

  /// The NPU still works, only slowly: unload it first (645 MB and the CPU
  /// model never sit in memory together), load the CPU model, and if that
  /// fails, go back to the NPU rather than lose VoiceGuard for the call.
  Future<void> _slowToCpu(NpuVoiceGuardEngine npu) async {
    try {
      await npu.unload();
    } on Object {
      // Closed or not, the CPU model loads next.
    }
    final cpu = createCpu();
    try {
      await cpu.load();
      _inner = cpu;
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'the CPU model did not load (${e.runtimeType}); staying on the NPU');
      await npu.load();
      _inner = npu;
    }
  }

  /// The NPU failed: swaps in the CPU engine and scores [window] on it. If
  /// the CPU model does not load either, the error goes to the caller, and
  /// the CPU engine stays current so the next [load] tries it again.
  Future<double> _toCpu(NpuVoiceGuardEngine npu, Float32List window, {required bool hung}) async {
    if (hung) {
      // The host's worker may still be inside the hung call: never wait on it.
      unawaited(npu.unload().catchError((Object _) {}));
    } else {
      try {
        await npu.unload();
      } on Object {
        // The host closes the session on its own failure paths.
      }
    }
    final cpu = createCpu();
    _inner = cpu;
    await cpu.load();
    return cpu.infer(window);
  }

  Future<void> _npuFailed(String error, {required bool remember}) async {
    npuError = error;
    npuSkipReason = 'the NPU failed: $error';
    log.log(_tag, LogLevel.warn, 'NPU failed, using the CPU: $error');
    if (!remember) return;
    try {
      await settings.rememberFailure(_failureKey, error);
      npuFailureRemembered = true;
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'could not remember the NPU failure: ${e.runtimeType}');
    }
  }

  @override
  Future<void> unload() async {
    final inner = _inner;
    if (inner != null) await inner.unload();
  }
}
