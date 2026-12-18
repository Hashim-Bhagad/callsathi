/// Trust policy: VoiceGuard thresholds per model id (FINAL_PLAN 6.1, 6.5).
/// The brain stores it as JSON in meta key [TrustPolicy.metaKey]; the Debug
/// screen can override it on the phone.
library;

import 'dart:convert';
import 'dart:math' as math;

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';

/// Where a window's sound came from. The loudspeaker and the mic add their
/// own colour to a voice, so each source can have its own thresholds.
enum VoiceSource {
  /// Both sides of the call straight from the phone's call audio (the
  /// Shizuku or adb helper), with the speaker off.
  callAudio('call_audio'),

  /// The mic hearing the loudspeaker.
  mic('mic'),

  /// Unknown: a replay, a test, or a window that spans a change of source.
  other('other');

  const VoiceSource(this.wire);

  /// The name in JSON (pack calibration, trust-check rows).
  final String wire;

  static VoiceSource fromWire(Object? s) => values.firstWhere((v) => v.wire == s, orElse: () => other);
}

@immutable
class ModelThresholds {
  const ModelThresholds({
    this.tLo = 0.50,
    this.tHi = 0.80,
    this.offset = 0.0,
    this.spectraWeight = defaultSpectraWeight,
    this.bySource = const {},
  });

  /// Seeds until the Dec 17 re-fit.
  static const seed = ModelThresholds();

  /// The pair's halves count the same: today's plain average.
  static const defaultSpectraWeight = 0.5;

  final double tLo;
  final double tHi;

  /// `c` in p = sigmoid(logit - c).
  final double offset;

  /// `w` in logit = w * spectra + (1 - w) * w2v, for a pair whose pack gives
  /// both halves. Unused when the pack gives only the joined logit.
  final double spectraWeight;

  /// Thresholds for one [VoiceSource]. A source without an entry uses these.
  /// Entries are complete (a partial JSON entry takes the rest from here) and
  /// have no sources of their own.
  final Map<VoiceSource, ModelThresholds> bySource;

  /// The thresholds for windows from [source].
  ModelThresholds forSource(VoiceSource source) => bySource[source] ?? this;

  double probability(double logit) => 1 / (1 + math.exp(-(logit - offset)));

  /// The pair's logit from its halves, or [joined] when the pack gave only
  /// that (or this is not the pair).
  double logit({required double joined, double? spectra, double? w2v}) =>
      spectra == null || w2v == null ? joined : spectraWeight * spectra + (1 - spectraWeight) * w2v;

  /// These with T_lo and T_hi replaced here and in every source (the Debug
  /// override); `c` and `w` stay.
  ModelThresholds withLevels({required double tLo, required double tHi}) => ModelThresholds(
    tLo: tLo,
    tHi: tHi,
    offset: offset,
    spectraWeight: spectraWeight,
    bySource: {
      for (final e in bySource.entries)
        e.key: ModelThresholds(tLo: tLo, tHi: tHi, offset: e.value.offset, spectraWeight: e.value.spectraWeight),
    },
  );

  /// `w` and `sources` appear only when they differ from the defaults, so
  /// older readers and the fit's output stay as they were.
  Map<String, Object?> toJson() => {
    't_lo': tLo,
    't_hi': tHi,
    'c': offset,
    if (spectraWeight != defaultSpectraWeight) 'w': spectraWeight,
    if (bySource.isNotEmpty)
      'sources': {
        for (final s in VoiceSource.values)
          if (bySource[s] case final t?) s.wire: t._ownJson(this),
      },
  };

  /// A source entry: only what differs from [parent].
  Map<String, Object?> _ownJson(ModelThresholds parent) => {
    if (tLo != parent.tLo) 't_lo': tLo,
    if (tHi != parent.tHi) 't_hi': tHi,
    if (offset != parent.offset) 'c': offset,
    if (spectraWeight != parent.spectraWeight) 'w': spectraWeight,
  };

  /// Missing fields take today's values ([seed], `w` 0.5). Each entry under
  /// `sources` takes its missing fields from the model's own; an unknown
  /// source name is ignored. Throws [FormatException] on a value out of range.
  factory ModelThresholds.fromJson(Map<String, Object?> j) {
    final base = _parse(j, seed);
    final sources = j['sources'];
    if (sources != null && sources is! Map) throw const FormatException('bad thresholds: sources is not an object');
    return ModelThresholds(
      tLo: base.tLo,
      tHi: base.tHi,
      offset: base.offset,
      spectraWeight: base.spectraWeight,
      bySource: {
        for (final e in ((sources as Map?) ?? const {}).entries)
          if (VoiceSource.values.any((s) => s.wire == e.key))
            VoiceSource.fromWire(e.key): _parse(_map(e.value), base),
      },
    );
  }

  static Map<String, Object?> _map(Object? v) =>
      v is Map ? v.cast<String, Object?>() : throw FormatException('bad thresholds: a source entry is $v');

  static ModelThresholds _parse(Map<String, Object?> j, ModelThresholds base) {
    double? num_(String k) => switch (j[k]) {
      null => null,
      final num n => n.toDouble(),
      final v => throw FormatException('bad thresholds: $k is $v'),
    };
    final t = ModelThresholds(
      tLo: num_('t_lo') ?? base.tLo,
      tHi: num_('t_hi') ?? base.tHi,
      offset: num_('c') ?? base.offset,
      spectraWeight: num_('w') ?? base.spectraWeight,
    );
    if (!(t.tLo > 0 && t.tLo <= t.tHi && t.tHi < 1) ||
        !t.offset.isFinite ||
        !(t.spectraWeight >= 0 && t.spectraWeight <= 1)) {
      throw FormatException('bad thresholds: ${jsonEncode(t.toJson())}');
    }
    return t;
  }

  @override
  bool operator ==(Object other) =>
      other is ModelThresholds &&
      other.tLo == tLo &&
      other.tHi == tHi &&
      other.offset == offset &&
      other.spectraWeight == spectraWeight &&
      const MapEquality<VoiceSource, ModelThresholds>().equals(other.bySource, bySource);

  @override
  int get hashCode => Object.hash(
    tLo,
    tHi,
    offset,
    spectraWeight,
    Object.hashAllUnordered([for (final e in bySource.entries) Object.hash(e.key, e.value)]),
  );
}

/// VoiceGuard's NPU build: the fp32 XLS-R graph compiled to FP16 for the
/// Snapdragon SM8975's HTP (QAIRT 2.53). It reads about 0.9 logit higher than
/// fp32, so it has its own thresholds and is never fitted together with int8.
const npuXlsrModelId = 'xlsr-aasist-indic-v0.1-fp16-npu';

/// Spectra-AASIST and w2v-BERT in one int8 file (a test build, not
/// downloaded by the app). The v0.2 graph averages the two inside itself and
/// gives one logit. A pack that also gives each half (`spectra_logit`,
/// `w2v_logit`) is weighed in Dart with [ModelThresholds.spectraWeight].
const voicePairModelId = 'voiceguard-pair-v0.2-int8';

/// First levels for the pair, from held-out test clips scored with the fp32
/// models: an average of 2.5 is T_lo (about 3 to 5% of real voices reach it)
/// and 5 is T_hi (about 1%; 2% on quiet app calls). To be fitted again on
/// phone recordings.
const pairSeed = ModelThresholds(tLo: 0.5, tHi: 0.92, offset: 2.5);

@immutable
class TrustPolicy {
  const TrustPolicy({this.byModel = const {}, this.fallback = ModelThresholds.seed});

  static const metaKey = 'trust_policy';

  /// Seeds until the Dec 17 re-fit. The NPU model starts like int8 (T_lo 0.5,
  /// T_hi 0.8, c 0): on Qualcomm AI Hub's hosted SM8975 it scored 27 test
  /// windows with all 8 AI voices at p >= 0.8 and none of 17 real people at
  /// p >= 0.5 (highest 0.355), so the int8 seeds already separate them.
  static const seed = TrustPolicy(byModel: {npuXlsrModelId: ModelThresholds.seed, voicePairModelId: pairSeed});

  final Map<String, ModelThresholds> byModel;

  /// Used for any model id without its own entry.
  final ModelThresholds fallback;

  ModelThresholds forModel(String modelId) => byModel[modelId] ?? fallback;

  /// [modelId]'s thresholds for windows from [source].
  ModelThresholds forWindow(String modelId, VoiceSource source) => forModel(modelId).forSource(source);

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
