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
/// - NPU when the phone is supported (Snapdragon SM8975 with QNN in the
///   runtime), the User has not turned it off in Debug, the NPU model is on
///   the phone with both pinned hashes, and it loads;
/// - otherwise the CPU engine, exactly as before ([SlowModelSwitch]: int8
///   XLS-R, or AASIST-L).
/// A failed NPU load (or a failed NPU window) is remembered for that model
/// hash, so later calls go straight to the CPU and the model check fetches
/// the int8 model instead.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../model_files.dart';
import 'model_switch.dart';
import 'voiceguard_engine.dart';

/// What the Kotlin host says about this phone.
class NpuProbe {
  const NpuProbe({required this.supported, required this.reason, this.socModel, this.providers = const []});

  static const unavailable = NpuProbe(supported: false, reason: 'no NPU host on this build');

  final bool supported;

  /// Why not, or "ok".
  final String reason;
  final String? socModel;
  final List<String> providers;
}

class NpuLoadResult {
  const NpuLoadResult({required this.ok, this.error, this.loadMs});
  final bool ok;
  final String? error;
  final int? loadMs;
}

/// The `callsathi/voiceguard_npu` MethodChannel. Every call returns a
/// result; a missing host (emulator, tests, the app engine before attach)
/// reads as "unsupported", never as a crash.
class NpuChannel {
  const NpuChannel([this._channel = const MethodChannel(name)]);

  static const name = 'callsathi/voiceguard_npu';
  final MethodChannel _channel;

  /// [anySnapdragon]: Debug, try the NPU on another Qualcomm chip.
  Future<NpuProbe> probe({bool anySnapdragon = false}) async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('probe', {'anySnapdragon': anySnapdragon});
      if (m == null) return NpuProbe.unavailable;
      return NpuProbe(
        supported: m['supported'] == true,
        reason: m['reason'] as String? ?? 'unknown',
        socModel: m['socModel'] as String?,
        providers: [for (final p in (m['providers'] as List?) ?? const []) '$p'],
      );
    } on MissingPluginException {
      return NpuProbe.unavailable;
    } on PlatformException catch (e) {
      return NpuProbe(supported: false, reason: 'probe failed: ${e.code}');
    }
  }

  Future<NpuLoadResult> load(String path) async {
    try {
      final m = await _channel.invokeMapMethod<String, Object?>('load', {'path': path});
      if (m == null) return const NpuLoadResult(ok: false, error: 'no answer');
      return NpuLoadResult(ok: m['ok'] == true, error: m['error'] as String?, loadMs: (m['loadMs'] as num?)?.toInt());
    } on MissingPluginException {
      return const NpuLoadResult(ok: false, error: 'no NPU host on this build');
    } on PlatformException catch (e) {
      return NpuLoadResult(ok: false, error: '${e.code}: ${e.message}');
    }
  }

  /// The raw logit and the native time in ms. Throws on failure.
  Future<({double logit, int ms})> infer(Float32List window) async {
    final m = await _channel.invokeMapMethod<String, Object?>('infer', {'window': window});
    final logit = m?['logit'];
    if (logit is! num) throw StateError('NPU returned no logit');
    return (logit: logit.toDouble(), ms: (m?['ms'] as num?)?.toInt() ?? 0);
  }

  Future<void> unload() async {
    try {
      await _channel.invokeMethod<void>('unload');
    } on MissingPluginException {
      // Nothing was loaded.
    } on PlatformException {
      // The session is gone either way.
    }
  }
}

class NpuLoadException implements Exception {
  const NpuLoadException(this.message);
  final String message;
  @override
  String toString() => 'NPU load failed: $message';
}

/// [VoiceGuardEngine] over [NpuChannel], for the model at [modelPath]
/// (model.onnx, with model.bin beside it).
class NpuVoiceGuardEngine implements VoiceGuardEngine {
  NpuVoiceGuardEngine({
    required this.modelPath,
    required this.sha256,
    this.channel = const NpuChannel(),
    SharedPreferencesAsync? prefs,
    this.log = const NullLog(),
  }) : _counter = WindowCounter(prefs ?? SharedPreferencesAsync());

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

  @override
  String get modelId => ModelFiles.npuId;

  @override
  String? get modelSha256 => sha256;

  @override
  String get executionProvider => _loaded ? provider : 'none';

  @override
  bool get isLoaded => _loaded;

  @override
  bool get isWeakFallback => false;

  @override
  Future<void> load() async {
    if (_loaded) return;
    final r = await channel.load(modelPath);
    if (!r.ok) throw NpuLoadException(r.error ?? 'unknown error');
    _loaded = true;
    loadMs = r.loadMs;
    log.log(_tag, LogLevel.info, 'loaded $modelId on $provider in ${r.loadMs} ms');
  }

  @override
  Future<double> infer(Float32List window) async {
    if (!_loaded) throw StateError('VoiceGuard is not loaded');
    if (window.length != OnnxVoiceGuardEngine.windowSamples) {
      throw ArgumentError('window must be ${OnnxVoiceGuardEngine.windowSamples} samples');
    }
    final r = await channel.infer(window);
    lastMs = r.ms;
    await _counter.count(modelId: modelId, provider: provider, ms: r.ms);
    return r.logit;
  }

  @override
  Future<void> unload() async {
    final was = _loaded;
    _loaded = false;
    if (was) await channel.unload();
    await _counter.flush();
  }
}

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

  /// The error of the last NPU failure for the model with [sha256], or null.
  Future<String?> failureFor(String sha256) async {
    final raw = await _prefs.getString(failedKey);
    if (raw == null) return null;
    try {
      final j = (jsonDecode(raw) as Map).cast<String, Object?>();
      return j['sha256'] == sha256 ? (j['error'] as String? ?? 'unknown error') : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  Future<void> rememberFailure(String sha256, String error) => _prefs.setString(
    failedKey,
    jsonEncode({
      'sha256': sha256,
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

  /// The NPU is wanted when the phone is supported, the Debug switch is on,
  /// and the pinned model has not failed on this phone.
  static Future<NpuPlan> decide({NpuChannel channel = const NpuChannel(), NpuSettings? settings}) async {
    final s = settings ?? NpuSettings();
    if (!await s.useNpu()) return const NpuPlan(wanted: false, reason: 'turned off in Debug');
    final probe = await channel.probe(anySnapdragon: await s.anySnapdragon());
    if (!probe.supported) return NpuPlan(wanted: false, reason: probe.reason, probe: probe);
    final failed = await s.failureFor(ModelFiles.expectedNpuBinSha256);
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
       _findNpu = findNpu ?? ModelFiles.findNpu;

  /// The Guard and the model check.
  factory VoiceGuardChooser.device({Log log = const NullLog()}) => VoiceGuardChooser(
    createCpu: () => SlowModelSwitch.onnx(log: log),
    createNpu: (f, sha) => NpuVoiceGuardEngine(modelPath: f.path, sha256: sha, log: log),
    log: log,
  );

  static const _tag = 'VoiceGuard';

  final VoiceGuardEngine Function() createCpu;
  final NpuEngineFactory createNpu;
  final NpuChannel channel;
  final NpuSettings settings;
  final Future<File?> Function() _findNpu;
  final Log log;

  VoiceGuardEngine? _inner;

  /// Why the NPU is not in use, after [load] (null while it is).
  String? npuSkipReason;

  /// The NPU was wanted on this phone ([NpuPlan.wanted]) at the last load.
  bool npuWanted = false;

  /// The NPU failed during this engine's life (load or a window).
  String? npuError;

  bool get onNpu => _inner is NpuVoiceGuardEngine && _inner!.isLoaded;

  /// The XLS-R window (ms) that made the CPU engine use AASIST-L, if any.
  int? get xlsrTooSlowMs => switch (_inner) {
    final SlowModelSwitch s => s.xlsrTooSlowMs,
    _ => null,
  };

  /// The last window's native time on the NPU, or the CPU engine's.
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
    npuError = null;
    final plan = await NpuPlan.decide(channel: channel, settings: settings);
    npuWanted = plan.wanted;
    npuSkipReason = plan.wanted ? null : plan.reason;
    if (plan.wanted) {
      final file = await _findNpu();
      if (file == null) {
        npuSkipReason = 'the NPU model is not on the phone';
      } else {
        final engine = createNpu(file, ModelFiles.expectedNpuBinSha256);
        try {
          await engine.load();
          _inner = engine;
          return;
        } on Object catch (e) {
          await _npuFailed('$e');
        }
      }
    }
    _inner = createCpu();
    await _inner!.load();
  }

  /// A failed NPU window loses that window, then the CPU takes over for the
  /// rest of the session and the failure is remembered.
  @override
  Future<double> infer(Float32List window) async {
    final inner = _inner;
    if (inner == null) throw StateError('VoiceGuard is not loaded');
    try {
      return await inner.infer(window);
    } on Object catch (e) {
      if (inner is! NpuVoiceGuardEngine) rethrow;
      await _npuFailed('window: ${e.runtimeType}');
      try {
        await inner.unload();
      } on Object {
        // The host closes the session on its own failure paths.
      }
      final cpu = createCpu();
      await cpu.load();
      _inner = cpu;
      rethrow;
    }
  }

  Future<void> _npuFailed(String error) async {
    npuError = error;
    npuSkipReason = 'the NPU failed: $error';
    log.log(_tag, LogLevel.warn, 'NPU failed, using the CPU: $error');
    try {
      await settings.rememberFailure(ModelFiles.expectedNpuBinSha256, error);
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
