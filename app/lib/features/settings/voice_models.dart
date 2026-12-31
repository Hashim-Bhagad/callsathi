/// The VoiceGuard models the app can run, with readable names, what each is
/// good at, and our internal test numbers (Voice models screen, On-phone AI,
/// Call detail).
///
/// Plain data, no widgets. A model id the catalog does not know falls back
/// to the raw id everywhere ([voiceModelName]).
library;

import '../../platform/adapters/model_switch.dart' show SlowModelSwitch;
import '../../platform/model_files.dart';

/// The pair's file id. The pair itself lives on a test branch; the catalog
/// knows it by this string only, so the card works with or without it.
const voicePairId = 'voiceguard-pair-v0.2-int8';

/// The pair runs two models, so it gets more time a window than XLS-R
/// (`SlowModelSwitch.pairLimitMs` on the pair's branch).
const pairLimitMs = 15000;

/// One condition of the internal test.
enum Bench {
  callsAll('All calls'),
  callsQuiet('Quiet calls'),
  callsNoisy('Noisy calls'),
  studio('Studio clean'),
  phoneLine('Over a phone line'),
  speaker('Played on a speaker'),
  hardClean('Clean'),
  hardPhone('Over a phone line'),
  hardSpeaker('Played on a speaker'),
  replay('Re-recorded AI voices (ReplayDF)'),
  newNoise('New background noise');

  const Bench(this.label);
  final String label;
}

/// The test conditions, in the order the screen shows them.
const benchGroups = <({String title, List<Bench> rows})>[
  (title: 'Real app calls', rows: [Bench.callsAll, Bench.callsQuiet, Bench.callsNoisy]),
  (title: 'Clean, phone line and speaker', rows: [Bench.studio, Bench.phoneLine, Bench.speaker]),
  (title: 'Hard set', rows: [Bench.hardClean, Bench.hardPhone, Bench.hardSpeaker]),
  (title: 'Harder cases', rows: [Bench.replay, Bench.newNoise]),
];

/// The metric, in one plain sentence.
const benchMetric =
    'Share of AI-made voice clips caught, with the warning level set so only 3 in 100 real voices get flagged.';

/// Every chart carries this line.
const benchCaveat = 'Our internal test, not final. Numbers can change.';

/// A percentage from the test. [partly]: scored on only some of the clips.
class Score {
  const Score(this.percent, {this.partly = false});
  final double percent;
  final bool partly;
}

/// A speed per check, and where it was measured.
class SpeedNote {
  const SpeedNote(this.where, this.ms, {this.short});
  final String where;
  final int ms;

  /// The few words under the speed on the card, when [where] is not a phone
  /// ("on AI Hub"). Null: the card names the phone itself.
  final String? short;
}

/// One of the two models inside the pair.
class ModelPart {
  const ModelPart({required this.name, required this.scores});
  final String name;
  final Map<Bench, Score> scores;
}

/// Another build of the same model (the NPU build of XLS-R).
class ModelVariant {
  const ModelVariant({
    required this.id,
    required this.label,
    required this.size,
    required this.runsOn,
    required this.speeds,
  });
  final String id;

  /// "NPU build".
  final String label;
  final String size;
  final String runsOn;
  final List<SpeedNote> speeds;
}

class VoiceModel {
  const VoiceModel({
    required this.key,
    required this.name,
    required this.description,
    required this.id,
    required this.size,
    required this.runsOn,
    required this.baseModels,
    required this.licence,
    required this.speeds,
    this.limitMs,
    this.bundled = false,
    this.inTest = true,
    this.scores = const {},
    this.noise = const {},
    this.parts = const [],
    this.variants = const [],
  });

  /// Stable key for widgets and tests: lite, xlsr, pair.
  final String key;
  final String name;
  final String description;

  /// The model id calls store in `call.model_id`.
  final String id;

  /// "356 MB". A download unless [bundled].
  final String size;

  /// Ships inside the app (no download).
  final bool bundled;
  final String runsOn;
  final String baseModels;
  final String licence;
  final List<SpeedNote> speeds;

  /// Over this many ms a window, the app switches to Lite. Null for Lite.
  final int? limitMs;

  /// False: the model was not in the internal test at all.
  final bool inTest;

  /// A condition missing from the map was not tested (never zero).
  final Map<Bench, Score> scores;

  /// Background noise breakdown (the pair only).
  final Map<String, double> noise;
  final List<ModelPart> parts;
  final List<ModelVariant> variants;

  List<String> get ids => [id, for (final v in variants) v.id];
}

const _ref768 = 'Snapdragon 768G test phone, CPU';
const _refIqoo = 'iQOO 16 on Qualcomm AI Hub';
const _refHubOnly = 'Measured on Qualcomm AI Hub (iQOO 16 chip), not yet on a phone';
const _hubShort = 'on AI Hub';

const voiceLite = VoiceModel(
  key: 'lite',
  name: 'VoiceGuard Lite',
  description: 'Small and fastest. Comes inside the app, so it works from the first call.',
  id: ModelFiles.aasistId,
  size: '0.8 MB',
  bundled: true,
  runsOn: 'Phone CPU',
  baseModels: 'AASIST-L by Clova AI, 85,306 weights, trained by our team.',
  licence: 'Weights are CC BY-NC 4.0: non-commercial use only.',
  speeds: [SpeedNote(_ref768, 800)],
  inTest: false,
);

const voiceXlsr = VoiceModel(
  key: 'xlsr',
  name: 'VoiceGuard XLS-R',
  description: 'Bigger and more careful than Lite. Trained on Hindi, English, Marathi, Tamil and Bengali.',
  id: ModelFiles.xlsrId,
  size: '356 MB',
  runsOn: 'Phone CPU, int8',
  baseModels: 'XLS-R by Meta with AASIST by Clova AI, fine-tuned by our team.',
  licence: 'Weights are CC BY-NC 4.0: non-commercial use only.',
  speeds: [SpeedNote(_ref768, 5700)],
  limitMs: SlowModelSwitch.limitMs,
  scores: {
    Bench.hardClean: Score(73.8),
    Bench.hardPhone: Score(64.7),
    Bench.hardSpeaker: Score(23.9),
    Bench.studio: Score(60.8, partly: true),
    Bench.phoneLine: Score(67.0, partly: true),
    Bench.speaker: Score(12.2, partly: true),
    Bench.replay: Score(6.5, partly: true),
  },
  variants: [
    ModelVariant(
      id: ModelFiles.npuId,
      label: 'NPU build',
      size: '645 MB',
      runsOn: 'Hexagon NPU on the Snapdragon SM8975 (iQOO 16), FP16',
      speeds: [SpeedNote('$_refIqoo, NPU', 69)],
    ),
  ],
);

const voicePair = VoiceModel(
  key: 'pair',
  name: 'VoiceGuard Pair',
  description: 'Two newer models score each window together. Our best results on real calls.',
  id: voicePairId,
  size: '635 MB',
  runsOn: 'Phone CPU, int8',
  baseModels: 'Spectra-AASIST with XLS-R inside, and a 6-layer w2v-BERT. 461M weights in all.',
  licence: 'Trained partly on CC BY-NC datasets: non-commercial use only.',
  speeds: [SpeedNote(_ref768, 3400), SpeedNote('$_refIqoo, CPU', 380)],
  limitMs: pairLimitMs,
  scores: {
    Bench.callsAll: Score(84.8),
    Bench.callsQuiet: Score(94.0),
    Bench.callsNoisy: Score(80.4),
    Bench.studio: Score(99.8),
    Bench.phoneLine: Score(99.9),
    Bench.speaker: Score(88.1),
    Bench.hardClean: Score(99.7),
    Bench.hardPhone: Score(98.9),
    Bench.hardSpeaker: Score(76.0),
    Bench.replay: Score(93.3),
    Bench.newNoise: Score(78.3),
  },
  noise: {'Coffee shop': 90.5, 'Echo': 60.5, 'Footsteps': 54.5, 'Keyboard': 81.7, 'Office': 88.2, 'Rain': 86.5},
  parts: [
    ModelPart(
      name: 'w2v-BERT part',
      scores: {
        Bench.callsAll: Score(71.9),
        Bench.callsQuiet: Score(86.9),
        Bench.callsNoisy: Score(65.1),
        Bench.studio: Score(98.8),
        Bench.phoneLine: Score(99.6),
        Bench.speaker: Score(87.5),
        Bench.hardClean: Score(95.8),
        Bench.hardPhone: Score(94.7),
        Bench.hardSpeaker: Score(68.4),
        Bench.replay: Score(87.6),
        Bench.newNoise: Score(73.7),
      },
    ),
    ModelPart(
      name: 'Spectra part',
      scores: {
        Bench.callsAll: Score(79.7),
        Bench.callsQuiet: Score(90.0),
        Bench.callsNoisy: Score(74.4),
        Bench.studio: Score(99.7),
        Bench.phoneLine: Score(99.3),
        Bench.speaker: Score(68.2),
        Bench.hardClean: Score(99.4),
        Bench.hardPhone: Score(97.5),
        Bench.hardSpeaker: Score(53.9),
        Bench.replay: Score(83.3),
        Bench.newNoise: Score(69.3),
      },
    ),
  ],
);

/// The v0.4 pair (loudspeaker retrain), the model new phones download.
/// No internal test numbers yet ([inTest] false); its speeds are from
/// Qualcomm AI Hub, not yet from a phone.
const voicePairV04 = VoiceModel(
  key: 'pair-v04',
  name: 'VoiceGuard Pair v0.4',
  description:
      'Our newest pair, trained again for calls on the loudspeaker. Once it is downloaded and checked, '
      'the older model files are removed to free space.',
  id: ModelFiles.pairV04Id,
  size: '635 MB',
  runsOn: 'Phone CPU, int8',
  baseModels: 'Spectra-AASIST with XLS-R inside, and a 6-layer w2v-BERT.',
  licence: 'Trained partly on CC BY-NC datasets: non-commercial use only.',
  speeds: [SpeedNote('$_refHubOnly, CPU', 376, short: _hubShort)],
  limitMs: pairLimitMs,
  inTest: false,
  variants: [
    ModelVariant(
      id: ModelFiles.pairV04NpuId,
      label: 'NPU build',
      size: '989 MB',
      runsOn: 'Hexagon NPU on the Snapdragon SM8975 (iQOO 16), FP16',
      speeds: [SpeedNote('$_refHubOnly, NPU', 73, short: _hubShort)],
    ),
  ],
);

/// Every entry, newest first.
const voiceModelCatalog = <VoiceModel>[voicePairV04, voicePair, voiceXlsr, voiceLite];

/// Newest first: the models this build can have.
List<VoiceModel> get voiceModels => voiceModelCatalog;

/// The model (and the variant, for the NPU build) behind [modelId], or null
/// for an id the catalog does not know.
({VoiceModel model, ModelVariant? variant})? lookupVoiceModel(String? modelId) {
  if (modelId == null) return null;
  for (final m in voiceModels) {
    if (m.id == modelId) return (model: m, variant: null);
    for (final v in m.variants) {
      if (v.id == modelId) return (model: m, variant: v);
    }
  }
  return null;
}

/// "VoiceGuard Lite", "VoiceGuard XLS-R on the NPU", or the raw id when the
/// catalog does not know it.
String voiceModelName(String modelId) => switch (lookupVoiceModel(modelId)) {
  (model: final m, variant: null) => m.name,
  (model: final m, variant: _?) => '${m.name} on the NPU',
  null => modelId,
};

/// "63 ms", "3.4 s", "15 s".
String formatCheckTime(int ms) {
  if (ms < 1000) return '$ms ms';
  final s = (ms / 1000).toStringAsFixed(1);
  return '${s.endsWith('.0') ? s.substring(0, s.length - 2) : s} s';
}

/// Plain note explaining why the phone switched from the bigger model to Lite.
/// Only XLS-R switches under 15 s; the pair (15 s limit) only above it.
String slowModelFallbackNote(int ms) {
  final limit = ms <= pairLimitMs ? ' the ${formatCheckTime(SlowModelSwitch.limitMs)}' : ' its';
  return 'The bigger model took ${formatCheckTime(ms)} a window on this phone, over$limit limit, '
      'so VoiceGuard Lite runs.';
}

/// Why the app runs [modelId] on this phone, from the On-phone AI facts.
/// [msPerWindow] is the measured speed; [xlsrTooSlowMs] the bigger model's
/// window that made the app switch to Lite.
String inUseReason({required String modelId, int? msPerWindow, int? xlsrTooSlowMs}) {
  final found = lookupVoiceModel(modelId);
  if (found == null) return 'This is the model the phone reports.';
  final speed = msPerWindow == null ? null : formatCheckTime(msPerWindow);
  final (model: m, :variant) = found;
  if (variant != null) {
    return speed == null
        ? 'Chosen because this phone has the NPU this build is made for.'
        : 'Chosen because this phone has the NPU this build is made for. It checks a window in $speed.';
  }
  if (m.limitMs case final limit?) {
    return speed == null
        ? 'Chosen because it is ready on this phone. Its speed is not measured yet.'
        : 'Chosen because it checks a window in $speed on this phone, '
              'under the ${formatCheckTime(limit)} limit.';
  }
  // Lite.
  if (xlsrTooSlowMs != null) {
    // Only XLS-R switches under 15 s; the pair (15 s limit) only above it.
    final limit = xlsrTooSlowMs <= pairLimitMs ? ' the ${formatCheckTime(SlowModelSwitch.limitMs)}' : ' its';
    return 'The bigger model took ${formatCheckTime(xlsrTooSlowMs)} a window here, over$limit limit, '
        'so the faster Lite runs.';
  }
  return 'Chosen because no bigger model is ready on this phone yet. Lite comes inside the app.';
}
