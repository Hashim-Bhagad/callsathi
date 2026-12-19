/// Trust policy: VoiceGuard thresholds per model id (FINAL_PLAN 6.1, 6.5).
/// The brain stores it as JSON in meta key [TrustPolicy.metaKey]; the Debug
/// screen can override it on the phone.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:meta/meta.dart';

@immutable
class ModelThresholds {
  const ModelThresholds({this.tLo = 0.50, this.tHi = 0.80, this.offset = 0.0});

  /// Seeds until the Dec 17 re-fit.
  static const seed = ModelThresholds();

  final double tLo;
  final double tHi;

  /// `c` in p = sigmoid(logit - c).
  final double offset;

  double probability(double logit) => 1 / (1 + math.exp(-(logit - offset)));

  Map<String, Object?> toJson() => {'t_lo': tLo, 't_hi': tHi, 'c': offset};

  factory ModelThresholds.fromJson(Map<String, Object?> j) {
    final t = ModelThresholds(
      tLo: (j['t_lo'] as num?)?.toDouble() ?? seed.tLo,
      tHi: (j['t_hi'] as num?)?.toDouble() ?? seed.tHi,
      offset: (j['c'] as num?)?.toDouble() ?? seed.offset,
    );
    if (!(t.tLo > 0 && t.tLo <= t.tHi && t.tHi < 1) || !t.offset.isFinite) {
      throw FormatException('bad thresholds: ${jsonEncode(t.toJson())}');
    }
    return t;
  }

  @override
  bool operator ==(Object other) =>
      other is ModelThresholds && other.tLo == tLo && other.tHi == tHi && other.offset == offset;

  @override
  int get hashCode => Object.hash(tLo, tHi, offset);
}

/// VoiceGuard's NPU build: the fp32 XLS-R graph compiled to FP16 for the
/// Snapdragon SM8975's HTP (QAIRT 2.53). It reads about 0.9 logit higher than
/// fp32, so it has its own thresholds and is never fitted together with int8.
const npuXlsrModelId = 'xlsr-aasist-indic-v0.1-fp16-npu';

/// Spectra-AASIST and w2v-BERT in one int8 file; the logit is the average of
/// the two (a test build, not downloaded by the app).
const voicePairModelId = 'voiceguard-pair-v0.2-int8';

/// First levels for the pair, from held-out test clips scored with the fp32
/// models: an average of 2.5 is T_lo (about 3 to 5% of real voices reach it)
/// and 5 is T_hi (about 1%; 2% on quiet app calls). To be fitted again on
/// phone recordings.
const pairSeed = ModelThresholds(tLo: 0.5, tHi: 0.92, offset: 2.5);

/// The v0.4 retrain of the pair (loudspeaker calls), the app's default
/// model (app `ModelFiles.pairV04Id`). It reads the pair logit
/// (`spoof_logit`, the 0.5/0.5 average of the two halves).
const voicePairV04ModelId = 'voiceguard-pair-v0.4-int8';

/// The v0.4 pair's NPU build (Hexagon, FP16, QAIRT 2.53). Its own id like
/// [npuXlsrModelId], though on the export's tests it has no score offset
/// against int8, so it starts on the same levels.
const voicePairV04NpuModelId = 'voiceguard-pair-v0.4-fp16-npu';

/// v0.4 levels, with p = sigmoid(logit - 2.0):
/// - T_hi 0.92, the strong warning, is the +0.5 shift (raw logit 4.442).
/// - T_lo 0.72, the soft level ("Voice sounds unusual"), is the +2.0 shift
///   (raw logit 2.942).
///
/// Fitted for exactly this pairing: soft on the median of the last 5
/// windows at or above T_lo, strong on 2 of the last 3 at or above T_hi.
/// On RealComm speakerphone the soft level flags 5.0% of real people this
/// way (10.5% under 2 of 3). Picked on the dev split only; to be checked on
/// phone recordings.
const pairV04Seed = ModelThresholds(tLo: 0.72, tHi: 0.92, offset: 2.0);

/// Same as [pairV04Seed]: the NPU build has no offset against int8.
const pairV04NpuSeed = ModelThresholds(tLo: 0.72, tHi: 0.92, offset: 2.0);

@immutable
class TrustPolicy {
  const TrustPolicy({this.byModel = const {}, this.fallback = ModelThresholds.seed});

  static const metaKey = 'trust_policy';

  /// Seeds until the Dec 17 re-fit. The NPU model starts like int8 (T_lo 0.5,
  /// T_hi 0.8, c 0): on Qualcomm AI Hub's hosted SM8975 it scored 27 test
  /// windows with all 8 AI voices at p >= 0.8 and none of 17 real people at
  /// p >= 0.5 (highest 0.355), so the int8 seeds already separate them.
  static const seed = TrustPolicy(
    byModel: {
      npuXlsrModelId: ModelThresholds.seed,
      voicePairModelId: pairSeed,
      voicePairV04ModelId: pairV04Seed,
      voicePairV04NpuModelId: pairV04NpuSeed,
    },
  );

  final Map<String, ModelThresholds> byModel;

  /// Used for any model id without its own entry.
  final ModelThresholds fallback;

  ModelThresholds forModel(String modelId) => byModel[modelId] ?? fallback;

  double probability(String modelId, double logit) => forModel(modelId).probability(logit);

  /// A copy with [modelId] overridden (Debug screen).
  TrustPolicy withModel(String modelId, ModelThresholds t) =>
      TrustPolicy(byModel: {...byModel, modelId: t}, fallback: fallback);

  Map<String, Object?> toJson() => {
    'version': 1,
    'default': fallback.toJson(),
    'models': {for (final e in byModel.entries) e.key: e.value.toJson()},
  };

  String encode() => jsonEncode(toJson());

  factory TrustPolicy.fromJson(Map<String, Object?> j) => TrustPolicy(
    fallback: j['default'] == null ? ModelThresholds.seed : ModelThresholds.fromJson((j['default']! as Map).cast()),
    byModel: {
      for (final e in ((j['models'] as Map?) ?? const {}).entries)
        e.key as String: ModelThresholds.fromJson((e.value as Map).cast()),
    },
  );

  /// Parses the stored meta value. A missing value gives the seed; a broken
  /// one throws [FormatException] so a bad Debug override is never applied.
  static TrustPolicy decode(String? json) {
    if (json == null || json.trim().isEmpty) return seed;
    return TrustPolicy.fromJson((jsonDecode(json) as Map).cast());
  }
}
