import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../model_files.dart';

/// [VoiceGuardEngine] over flutter_onnxruntime (ONNX Runtime 1.28), with the
/// session created from a file path so the 356 MB model is not copied twice.
///
/// Providers come from `--dart-define=VOICEGUARD_PROVIDERS=QNN,CPU` (default
/// `CPU`). [executionProvider] reports the first requested provider that the
/// runtime lists as available, so the On-phone AI screen never claims the NPU
/// when the standard AAR (CPU only) is in the APK. The NPU itself runs
/// through `NpuVoiceGuardEngine` (`npu_voiceguard_engine.dart`), because the
/// plugin's QNN option cannot pick the HTP backend.
class OnnxVoiceGuardEngine implements VoiceGuardEngine {
  OnnxVoiceGuardEngine({
    OnnxRuntime? runtime,
    SharedPreferencesAsync? prefs,
    this.log = const NullLog(),
    this.skipXlsr = false,
    this.recordLastWindow = true,
  }) : _ort = runtime ?? OnnxRuntime(),
       _prefs = prefs ?? SharedPreferencesAsync();

  /// False for the model check: its noise windows are not a call's last window.
  final bool recordLastWindow;

  static const windowSamples = 64600;
  static const _providersDefine = String.fromEnvironment('VOICEGUARD_PROVIDERS', defaultValue: 'CPU');
  static const _tag = 'VoiceGuard';

  final OnnxRuntime _ort;
  final SharedPreferencesAsync _prefs;
  final Log log;

  /// Load AASIST-L even when XLS-R is on the phone (XLS-R was too slow).
  final bool skipXlsr;

  OrtSession? _session;
  ModelFile? _model;
  String? _sha256;
  String _provider = 'CPU';
  late final WindowCounter _counter = WindowCounter(_prefs, recordLast: recordLastWindow);
  int? lastMs;

  @override
  String get modelId => _model?.modelId ?? ModelFiles.aasistId;

  @override
  String? get modelSha256 => _sha256;

  @override
  String get executionProvider => _provider;

  @override
  bool get isLoaded => _session != null;

  @override
  bool get isWeakFallback => _model?.isWeakFallback ?? true;

  @override
  Future<void> load() async {
    if (_session != null) return;
    final model = await ModelFiles.resolve(onWarning: (m) => log.log(_tag, LogLevel.warn, m), skipXlsr: skipXlsr);
    final requested = _requestedProviders();
    final available = await _availableProviders();
    final usable = [
      for (final p in requested)
        if (available.contains(p)) p,
    ];
    if (usable.isEmpty) usable.add(OrtProvider.CPU);
    _session = await _ort.createSession(
      model.path,
      options: OrtSessionOptions(providers: usable, intraOpNumThreads: 4),
    );
    _model = model;
    _provider = _label(usable.first);
    _sha256 = await ModelFiles.sha256Of(model.path);
    log.log(_tag, LogLevel.info, 'loaded ${model.modelId} on $_provider');
  }

  /// The score output of the pair models (v0.4: the 0.5/0.5 average of
  /// `spectra_logit` and `w2v_logit`).
  static const scoreOutput = 'spoof_logit';

  @override
  Future<double> infer(Float32List window) async {
    final session = _session;
    if (session == null) throw StateError('VoiceGuard is not loaded');
    if (window.length != windowSamples) throw ArgumentError('window must be $windowSamples samples');
    final sw = Stopwatch()..start();
    final input = await OrtValue.fromList(window, [1, windowSamples]);
    Map<String, OrtValue> outputs = const {};
    try {
      outputs = await session.run({session.inputNames.first: input});
      // The pair files carry more outputs (the two halves too): read the
      // pair logit by name, else the first output (XLS-R, AASIST-L).
      final name = session.outputNames.contains(scoreOutput) ? scoreOutput : session.outputNames.first;
      final out = outputs[name] ?? outputs.values.first;
      final values = await out.asFlattenedList();
      final logit = (values.first as num).toDouble();
      sw.stop();
      lastMs = sw.elapsedMilliseconds;
      await _countWindow();
      return logit;
    } finally {
      await input.dispose();
      for (final v in outputs.values) {
        await v.dispose();
      }
    }
  }

  @override
  Future<void> unload() async {
    final s = _session;
    _session = null;
    if (s != null) await s.close();
    await _flushCount();
  }

  // --- Facts for the On-phone AI screen ---

  static const _lastCheckKey = 'voiceguard.lastCheck';

  Future<void> _countWindow() => _counter.count(modelId: modelId, provider: _provider, ms: lastMs);

  Future<void> _flushCount() => _counter.flush();

  static Future<int> windowsToday({SharedPreferencesAsync? prefs}) => WindowCounter.windowsToday(prefs: prefs);

  /// Persists the last model check so other engines can show it.
  static Future<void> saveLastCheck(Map<String, Object?> facts, {SharedPreferencesAsync? prefs}) =>
      (prefs ?? SharedPreferencesAsync()).setString(_lastCheckKey, jsonEncode(facts));

  static Future<Map<String, Object?>?> lastCheck({SharedPreferencesAsync? prefs}) async {
    final s = await (prefs ?? SharedPreferencesAsync()).getString(_lastCheckKey);
    if (s == null) return null;
    try {
      return (jsonDecode(s) as Map).cast<String, Object?>();
    } on FormatException {
      return null;
    }
  }

  // --- Providers ---

  static List<OrtProvider> _requestedProviders() {
    final out = <OrtProvider>[];
    for (final raw in _providersDefine.split(',')) {
      final name = raw.trim().toUpperCase();
      for (final p in OrtProvider.values) {
        if (p.name == name) out.add(p);
      }
    }
    return out.isEmpty ? [OrtProvider.CPU] : out;
  }

  Future<Set<OrtProvider>> _availableProviders() async {
    try {
      return (await _ort.getAvailableProviders()).toSet();
    } on Exception {
      return {OrtProvider.CPU};
    }
  }

  /// The runtime's own provider name. QNN is reported as `QNN`, not
  /// `QNN_HTP`, until a profile shows the nodes on the HTP backend.
  static String _label(OrtProvider p) => p.name;
}

/// Windows checked today, and the last window (model, provider, ms), for the
/// On-phone AI screen. Shared by the CPU and NPU engines. Written every 10
/// windows and at unload, so a call costs a handful of preference writes.
/// A storage error is swallowed: a count must never fail a scored window.
class WindowCounter {
  WindowCounter(this._prefs, {this.recordLast = true});

  final SharedPreferencesAsync _prefs;

  /// False for the model check: it counts its windows but is not a call.
  final bool recordLast;
  int _sinceFlush = 0;
  Map<String, Object?>? _last;

  static const _windowsKeyPrefix = 'voiceguard.windows.';
  static const lastWindowKey = 'voiceguard.lastWindow';

  static String todayKey() {
    final d = DateTime.now();
    return '$_windowsKeyPrefix${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  }

  Future<void> count({required String modelId, required String provider, int? ms}) async {
    _sinceFlush++;
    _last = {'modelId': modelId, 'provider': provider, 'ms': ms, 'at': DateTime.now().millisecondsSinceEpoch};
    if (_sinceFlush >= 10) await flush();
  }

  Future<void> flush() async {
    if (_sinceFlush == 0) return;
    final pending = _sinceFlush;
    _sinceFlush = 0;
    try {
      final key = todayKey();
      final n = (await _prefs.getInt(key)) ?? 0;
      await _prefs.setInt(key, n + pending);
      final last = _last;
      if (recordLast && last != null) await _prefs.setString(lastWindowKey, jsonEncode(last));
    } on Object {
      // The count is a screen fact; losing it is better than losing a window.
    }
  }

  static Future<int> windowsToday({SharedPreferencesAsync? prefs}) async =>
      (await (prefs ?? SharedPreferencesAsync()).getInt(todayKey())) ?? 0;

  /// The last window a call ran: modelId, provider, ms, at. Null before any.
  static Future<Map<String, Object?>?> lastWindow({SharedPreferencesAsync? prefs}) async {
    final s = await (prefs ?? SharedPreferencesAsync()).getString(lastWindowKey);
    if (s == null) return null;
    try {
      return (jsonDecode(s) as Map).cast<String, Object?>();
    } on FormatException {
      return null;
    }
  }
}
