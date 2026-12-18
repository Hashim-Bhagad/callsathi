/// The VoiceGuard thresholds a call uses, for the Guard and the Debug screen.
///
/// Layers, later ones winning for a model id:
/// 1. the compiled seeds ([TrustPolicy.seed]) and any stored fit (meta
///    [TrustPolicy.metaKey]);
/// 2. the model pack's calibration: `<model id>.calibration.json` next to the
///    model file, in [modelsDir] or [externalModelsDir] (see
///    [PackCalibration]);
/// 3. the Debug override (T_lo and T_hi per model id), which keeps the
///    layer below's `c`, `w` and per-source offsets.
///
/// With no pack file and no override this is exactly the seed policy.
library;

import 'dart:convert';
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart' show MemoryDatabase;
import 'package:callsathi_core/trust.dart' show ModelThresholds, TrustPolicy, VoiceSource;

import '../data/memory_repo.dart' show MemoryRepo;
import '../platform/storage.dart';
import 'call_audio.dart' show CallAudioVia;

/// A model pack's calibration file: the [ModelThresholds] JSON, for example
///
/// ```json
/// {"t_lo": 0.5, "t_hi": 0.92, "c": 2.5, "w": 0.5,
///  "sources": {"call_audio": {"t_hi": 0.9}, "mic": {"t_lo": 0.6, "t_hi": 0.96, "c": 3.0}}}
/// ```
///
/// Every field is optional; a missing one keeps today's value, and a source
/// entry takes its missing fields from the model's own.
abstract final class PackCalibration {
  static const suffix = '.calibration.json';

  static String fileName(String modelId) => '$modelId$suffix';

  /// The folders the model files live in, app-private first.
  static Future<List<Directory>> dirs() async => [await modelsDir(), await externalModelsDir()].nonNulls.toList();

  /// Every model's calibration in [dirs]; for a model id in more than one,
  /// the first folder wins. A file that does not parse or is out of range
  /// is skipped (with [onWarning]), so the model keeps the layer below.
  static Map<String, ModelThresholds> read(List<Directory> dirs, {void Function(String)? onWarning}) {
    final out = <String, ModelThresholds>{};
    for (final dir in dirs) {
      final List<FileSystemEntity> files;
      try {
        if (!dir.existsSync()) continue;
        files = dir.listSync(followLinks: false);
      } on FileSystemException {
        continue;
      }
      for (final f in files) {
        final name = f.uri.pathSegments.last;
        if (f is! File || !name.endsWith(suffix)) continue;
        final modelId = name.substring(0, name.length - suffix.length);
        if (modelId.isEmpty || out.containsKey(modelId)) continue;
        try {
          out[modelId] = ModelThresholds.fromJson((jsonDecode(f.readAsStringSync()) as Map).cast());
        } on Object catch (e) {
          onWarning?.call('ignored the calibration for $modelId (${e.runtimeType})');
        }
      }
    }
    return out;
  }

  /// [read] over [dirs()]; empty when the folders cannot be found.
  static Future<Map<String, ModelThresholds>> load({void Function(String)? onWarning}) async {
    try {
      return read(await dirs(), onWarning: onWarning);
    } on Object catch (e) {
      onWarning?.call('could not look for calibration files (${e.runtimeType})');
      return const {};
    }
  }
}

/// The policy a call uses: see the library comment.
TrustPolicy effectiveTrustPolicy(MemoryDatabase db, {Map<String, ModelThresholds> packs = const {}}) {
  var policy = TrustPolicy.seed;
  try {
    policy = TrustPolicy.decode(db.getMeta(TrustPolicy.metaKey));
  } on FormatException {
    // A bad stored policy: the seeds, and the Debug overrides still apply.
  } on TypeError {
    // The same.
  }
  for (final e in packs.entries) {
    policy = policy.withModel(e.key, e.value);
  }
  final Map<String, Object?> overrides;
  try {
    overrides = MemoryRepo(db).policyOverrides();
  } on FormatException {
    return policy;
  } on TypeError {
    return policy;
  }
  // Ignore a malformed or out-of-range pair without dropping later models.
  for (final entry in overrides.entries) {
    if (entry.value case {'t_lo': num lo, 't_hi': num hi} when lo.isFinite && hi.isFinite) {
      try {
        // Checks the range (0 < T_lo <= T_hi < 1).
        final t = ModelThresholds.fromJson({'t_lo': lo, 't_hi': hi});
        policy = policy.withModel(entry.key, policy.forModel(entry.key).withLevels(tLo: t.tLo, tHi: t.tHi));
      } on FormatException {
        // An old override at 0 or 1: keep this model's fitted policy.
      }
    }
  }
  return policy;
}

/// The source of the running call from the Guard's capture label
/// (`GuardPcmSource.activeLabel`): null when nothing is capturing.
VoiceSource? voiceSourceOfLabel(String? activeLabel) => switch (activeLabel) {
  null => null,
  final l when CallAudioVia.values.any((v) => v.label == l) => VoiceSource.callAudio,
  _ => VoiceSource.mic,
};

/// The Debug screen's name for [s].
String voiceSourceName(VoiceSource s) => switch (s) {
  VoiceSource.callAudio => 'Call audio',
  VoiceSource.mic => 'Mic',
  VoiceSource.other => 'Other',
};
