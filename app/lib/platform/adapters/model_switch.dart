/// AASIST-L when XLS-R is too slow (FINAL_PLAN 8, "Models and where they
/// are used": AASIST-L is used "if XLS-R exceeds 4 s a window").
///
/// [SlowModelSwitch] wraps the engine the runner sees. After one measured
/// XLS-R window over 4 s it loads AASIST-L, keeps it for the rest of the
/// session, and remembers the fact for this XLS-R file, so later calls, the
/// model check and the On-phone AI screen all name the model that runs.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../model_files.dart';
import 'voiceguard_engine.dart';

/// Remembers that XLS-R was too slow on this phone.
abstract interface class SlowModelMemory {
  /// The slow window in ms, or null when XLS-R may run.
  Future<int?> xlsrTooSlowMs();
  Future<void> rememberXlsrTooSlow(int ms);
}

/// Kept in SharedPreferencesAsync (read by every engine), tied to the XLS-R
/// file's size and modification time: a new file gets a new chance.
class PrefsSlowModelMemory implements SlowModelMemory {
  PrefsSlowModelMemory({SharedPreferencesAsync? prefs}) : _prefs = prefs ?? SharedPreferencesAsync();

  static const key = 'voiceguard.xlsrTooSlow';
  final SharedPreferencesAsync _prefs;

  @override
  Future<int?> xlsrTooSlowMs() async {
    final raw = await _prefs.getString(key);
    if (raw == null) return null;
    final file = await ModelFiles.findBig();
    if (file == null) return null;
    try {
      final j = (jsonDecode(raw) as Map).cast<String, Object?>();
      if (j['stamp'] != ModelFiles.stampOf(file)) return null;
      return (j['ms'] as num?)?.toInt();
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  @override
  Future<void> rememberXlsrTooSlow(int ms) async {
    final file = await ModelFiles.findBig();
    if (file == null) return;
    await _prefs.setString(
      key,
      jsonEncode({'stamp': ModelFiles.stampOf(file), 'ms': ms, 'at': DateTime.now().millisecondsSinceEpoch}),
    );
  }
}

typedef EngineFactory = VoiceGuardEngine Function({required bool skipXlsr});

class SlowModelSwitch implements VoiceGuardEngine {
  SlowModelSwitch({
    required EngineFactory create,
    required this.memory,
    this.clock = const SystemClock(),
    this.log = const NullLog(),
    this.saveFacts,
  }) : _create = create,
       _inner = create(skipXlsr: false);

  /// The Guard and the model check: ONNX engines, facts saved for the screen.
  factory SlowModelSwitch.onnx({Log log = const NullLog(), bool recordLastWindow = true}) => SlowModelSwitch(
    create: ({required skipXlsr}) =>
        OnnxVoiceGuardEngine(log: log, skipXlsr: skipXlsr, recordLastWindow: recordLastWindow),
    memory: PrefsSlowModelMemory(),
    log: log,
    saveFacts: OnnxVoiceGuardEngine.saveLastCheck,
  );

  /// FINAL_PLAN 8: "if XLS-R exceeds 4 s a window".
  static const limitMs = 4000;

  /// The pair runs two models, so a slower phone gets more time for it. The
  /// window cadence already stretches to 1.25 x the measured time.
  static const pairLimitMs = 15000;
  static int limitFor(String modelId) =>
      modelId == ModelFiles.pairId || modelId == ModelFiles.pairV04Id ? pairLimitMs : limitMs;
  static const _tag = 'VoiceGuard';

  final EngineFactory _create;
  final SlowModelMemory memory;
  final Clock clock;
  final Log log;

  /// Called once after a switch, with AASIST-L's first measured window
  /// (On-phone AI screen).
  final Future<void> Function(Map<String, Object?> facts)? saveFacts;

  VoiceGuardEngine _inner;
  bool _skipXlsr = false;
  bool _warm = false;
  bool _factsDue = false;
  int? _slowMs;

  /// A slow window asked to switch to AASIST-L before the next [infer], so
  /// the slow window itself keeps the big model's id and thresholds.
  int? _switchDueMs;

  /// The XLS-R window (ms) that made this engine use AASIST-L, if any.
  int? get xlsrTooSlowMs => _slowMs;

  /// True after a slow window, until the next [infer] switches to AASIST-L.
  bool get switchPending => _switchDueMs != null;

  @override
  String get modelId => _inner.modelId;

  @override
  String? get modelSha256 => _inner.modelSha256;

  @override
  String get executionProvider => _inner.executionProvider;

  @override
  bool get isLoaded => _inner.isLoaded;

  @override
  bool get isWeakFallback => _inner.isWeakFallback;

  @override
  Future<void> load() async {
    if (_inner.isLoaded) return;
    if (!_skipXlsr) {
      int? ms;
      try {
        ms = await memory.xlsrTooSlowMs();
      } on Object catch (e) {
        // An unreadable fact must not cost the call its VoiceGuard: try XLS-R.
        log.log(_tag, LogLevel.warn, 'could not read the slow XLS-R fact: ${e.runtimeType}');
      }
      if (ms != null) {
        _skipXlsr = true;
        _slowMs = ms;
        _inner = _create(skipXlsr: true);
      }
    }
    await _inner.load();
    _warm = false;
  }

  /// The first window after a load warms the session and is not measured.
  @override
  Future<double> infer(Float32List window) async {
    if (_switchDueMs case final slowMs?) {
      _switchDueMs = null;
      await _switch(slowMs);
    }
    final start = clock.nowMs();
    final logit = await _inner.infer(window);
    final ms = clock.nowMs() - start;
    final measured = _warm;
    _warm = true;
    if (_factsDue && measured) {
      _factsDue = false;
      await _saveFacts(ms);
    }
    if (measured && !_inner.isWeakFallback && ms > limitFor(modelId)) _switchDueMs = ms;
    return logit;
  }

  Future<void> _switch(int ms) async {
    final next = _create(skipXlsr: true);
    try {
      await next.load();
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'XLS-R took $ms ms a window; AASIST-L did not load (${e.runtimeType})');
      return;
    }
    final old = _inner;
    _inner = next;
    _skipXlsr = true;
    _slowMs = ms;
    _warm = false;
    _factsDue = true;
    log.log(_tag, LogLevel.warn, 'XLS-R took $ms ms a window (limit ${limitFor(old.modelId)}); using AASIST-L');
    try {
      await old.unload();
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'XLS-R unload failed: ${e.runtimeType}');
    }
    try {
      await memory.rememberXlsrTooSlow(ms);
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'could not remember the slow XLS-R: ${e.runtimeType}');
    }
  }

  Future<void> _saveFacts(int ms) async {
    final save = saveFacts;
    if (save == null) return;
    try {
      await save({
        'modelId': _inner.modelId,
        'provider': _inner.executionProvider,
        'ms': ms,
        'sha256': _inner.modelSha256,
        'xlsrTooSlowMs': _slowMs,
        'at': DateTime.now().millisecondsSinceEpoch,
      });
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'could not save model facts: ${e.runtimeType}');
    }
  }

  @override
  Future<void> unload() {
    _switchDueMs = null;
    return _inner.unload();
  }
}
