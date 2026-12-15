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

@immutable
class TrustPolicy {
  const TrustPolicy({this.byModel = const {}, this.fallback = ModelThresholds.seed});

  static const metaKey = 'trust_policy';
  static const seed = TrustPolicy();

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
