/// The five shared DTOs, frozen on day 1 (SPEC "Shared DTOs"):
/// CallEvent, TranscriptEvent, CallEnded, AgentStep and TrustState.
///
/// They cross isolate ports (Guard -> overlay, Guard <-> app) as plain JSON
/// maps, so every class has `toJson` / `fromJson` with primitive values only.
/// Add optional fields only; never rename or remove one.
library;

import 'enums.dart';

// ---------------------------------------------------------------------------
// CallEvent
// ---------------------------------------------------------------------------

enum CallEventKind {
  /// The number is known (screening service or phone-state RINGING / outgoing).
  detected,

  /// The call was answered (OFFHOOK).
  offHook,

  /// The speakerphone state changed (read, never set).
  speaker,

  /// The call ended.
  hungUp,
}

enum CallEventSource { screening, phoneState, replay }

class CallEvent {
  const CallEvent({
    required this.kind,
    required this.tsMs,
    this.e164,
    this.direction,
    this.speakerOn,
    this.source = CallEventSource.phoneState,
  });

  final CallEventKind kind;
  final int tsMs;

  /// E.164 number, when known. Only on `detected`.
  final String? e164;
  final CallDirection? direction;

  /// Only on `speaker`.
  final bool? speakerOn;
  final CallEventSource source;

  const CallEvent.detected({
    required String this.e164,
    required CallDirection this.direction,
    required this.tsMs,
    this.source = CallEventSource.screening,
  })  : kind = CallEventKind.detected,
        speakerOn = null;

  const CallEvent.offHook({required this.tsMs, this.source = CallEventSource.phoneState})
      : kind = CallEventKind.offHook,
        e164 = null,
        direction = null,
        speakerOn = null;

  const CallEvent.speaker({required bool on, required this.tsMs, this.source = CallEventSource.phoneState})
      : kind = CallEventKind.speaker,
        speakerOn = on,
        e164 = null,
        direction = null;

  const CallEvent.hungUp({required this.tsMs, this.source = CallEventSource.phoneState})
      : kind = CallEventKind.hungUp,
        e164 = null,
        direction = null,
        speakerOn = null;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'ts': tsMs,
        if (e164 != null) 'e164': e164,
        if (direction != null) 'direction': direction!.wire,
        if (speakerOn != null) 'speakerOn': speakerOn,
        'source': source.name,
      };

  factory CallEvent.fromJson(Map<String, Object?> j) => CallEvent(
        kind: CallEventKind.values.byName(j['kind']! as String),
        tsMs: j['ts']! as int,
        e164: j['e164'] as String?,
        direction: j['direction'] == null ? null : CallDirection.fromWire(j['direction']! as String),
        speakerOn: j['speakerOn'] as bool?,
        source: CallEventSource.values.byName((j['source'] as String?) ?? 'phoneState'),
      );

  @override
  String toString() => 'CallEvent(${toJson()})';
}

// ---------------------------------------------------------------------------
// TranscriptEvent (Sarvam realtime: partials are display-only, finals feed
// the 90 s buffer, lexicon, chips and confirmation). No speaker labels.
// ---------------------------------------------------------------------------

class TranscriptEvent {
  const TranscriptEvent({
    required this.text,
    required this.startS,
    required this.endS,
    required this.isFinal,
    required this.receivedAtMs,
  });

  final String text;

  /// Seconds from the start of the stream.
  final double startS;
  final double endS;
  final bool isFinal;
  final int receivedAtMs;

  Map<String, Object?> toJson() => {
        'text': text,
        'start_s': startS,
        'end_s': endS,
        'final': isFinal,
        'rx': receivedAtMs,
      };

  factory TranscriptEvent.fromJson(Map<String, Object?> j) => TranscriptEvent(
        text: j['text']! as String,
        startS: (j['start_s']! as num).toDouble(),
        endS: (j['end_s']! as num).toDouble(),
        isFinal: j['final']! as bool,
        receivedAtMs: j['rx']! as int,
      );
}

// ---------------------------------------------------------------------------
// TrustState { level, reasons[], meter[], chips[], banner }
// ---------------------------------------------------------------------------

/// One reason behind a Trust level, always with words and (when it came from
/// speech) the exact quote from the original text.
class TrustReason {
  const TrustReason({required this.code, required this.text, this.quote, this.strong = false});

  /// Stable code, e.g. `credential_request`, `digital_arrest`, `remote_access`,
  /// `fake_kyc`, `collect_request`, `urgency`, `secrecy`, `authority`,
  /// `account_block`, `money_request`, `ai_voice`, `voice_unsure`,
  /// `liveness_failed`, `liveness_passed`, `saved_contact_voice`, `speaker_off`,
  /// `model_unavailable`, `offline`, `voice_human`, `checking_what_was_said`.
  final String code;

  /// Plain words: "Asked for your OTP".
  final String text;

  /// Exact original-language quote, never the English rewrite.
  final String? quote;
  final bool strong;

  /// "Asked for your OTP: 'OTP bata dijiye'"
  String get display => quote == null ? text : "$text: '$quote'";

  Map<String, Object?> toJson() => {'code': code, 'text': text, if (quote != null) 'quote': quote, 'strong': strong};

  factory TrustReason.fromJson(Map<String, Object?> j) => TrustReason(
        code: j['code']! as String,
        text: j['text']! as String,
        quote: j['quote'] as String?,
        strong: (j['strong'] as bool?) ?? false,
      );

  @override
  bool operator ==(Object other) =>
      other is TrustReason && other.code == code && other.text == text && other.quote == quote && other.strong == strong;

  @override
  int get hashCode => Object.hash(code, text, quote, strong);

  @override
  String toString() => 'TrustReason($code, $display)';
}

/// A detail chip (amount, date, quantity, place, phone) heard during the call.
class DetailChip {
  const DetailChip({required this.kind, required this.rawText, this.valueNum, this.unit, this.valueDate, this.tsMs});

  final EntityKind kind;
  final String rawText;
  final num? valueNum;
  final String? unit;

  /// ISO date (yyyy-mm-dd) when resolved.
  final String? valueDate;
  final int? tsMs;

  Map<String, Object?> toJson() => {
        'kind': kind.wire,
        'raw': rawText,
        if (valueNum != null) 'num': valueNum,
        if (unit != null) 'unit': unit,
        if (valueDate != null) 'date': valueDate,
        if (tsMs != null) 'ts': tsMs,
      };

  factory DetailChip.fromJson(Map<String, Object?> j) => DetailChip(
        kind: EntityKind.fromWire(j['kind']! as String),
        rawText: j['raw']! as String,
        valueNum: j['num'] as num?,
        unit: j['unit'] as String?,
        valueDate: j['date'] as String?,
        tsMs: j['ts'] as int?,
      );
}

enum TrustBannerKind {
  /// "Turn on the speaker so CallSathi can check this call" (Unsaved person, speaker off).
  turnOnSpeaker,

  /// "Checking what was said" (a strong lexicon hit awaits tier-2 confirmation).
  checkingWhatWasSaid,

  /// "Voice check only (offline)".
  offline,

  /// "Hang up and call back on the official number" (yellow and red states).
  callBack,
}

class TrustBanner {
  const TrustBanner(this.kind, this.text);
  final TrustBannerKind kind;
  final String text;

  static const turnOnSpeaker =
      TrustBanner(TrustBannerKind.turnOnSpeaker, 'Turn on the speaker so CallSathi can check this call');
  static const checkingWhatWasSaid = TrustBanner(TrustBannerKind.checkingWhatWasSaid, 'Checking what was said');
  static const offline = TrustBanner(TrustBannerKind.offline, 'Voice check only (offline)');
  static const callBack = TrustBanner(TrustBannerKind.callBack, 'Hang up and call back on the official number');

  Map<String, Object?> toJson() => {'kind': kind.name, 'text': text};
  factory TrustBanner.fromJson(Map<String, Object?> j) =>
      TrustBanner(TrustBannerKind.values.byName(j['kind']! as String), j['text']! as String);
}

class TrustState {
  const TrustState({
    required this.level,
    this.reasons = const [],
    this.meter = const [],
    this.chips = const [],
    this.banner,
  });

  static const initial = TrustState(level: TrustLevel.checking);

  final TrustLevel level;
  final List<TrustReason> reasons;

  /// Smoothed display values in [0, 1] for the pixel voice bars (EMA, alpha 0.4).
  /// Display only: decisions never read the meter.
  final List<double> meter;
  final List<DetailChip> chips;
  final TrustBanner? banner;

  TrustState copyWith({
    TrustLevel? level,
    List<TrustReason>? reasons,
    List<double>? meter,
    List<DetailChip>? chips,
    TrustBanner? banner,
    bool clearBanner = false,
  }) =>
      TrustState(
        level: level ?? this.level,
        reasons: reasons ?? this.reasons,
        meter: meter ?? this.meter,
        chips: chips ?? this.chips,
        banner: clearBanner ? null : (banner ?? this.banner),
      );

  Map<String, Object?> toJson() => {
        'level': level.wire,
        'reasons': [for (final r in reasons) r.toJson()],
        'meter': meter,
        'chips': [for (final c in chips) c.toJson()],
        if (banner != null) 'banner': banner!.toJson(),
      };

  factory TrustState.fromJson(Map<String, Object?> j) => TrustState(
        level: TrustLevel.fromWire(j['level']! as String),
        reasons: [for (final r in (j['reasons'] as List? ?? const [])) TrustReason.fromJson((r as Map).cast())],
        meter: [for (final m in (j['meter'] as List? ?? const [])) (m as num).toDouble()],
        chips: [for (final c in (j['chips'] as List? ?? const [])) DetailChip.fromJson((c as Map).cast())],
        banner: j['banner'] == null ? null : TrustBanner.fromJson((j['banner']! as Map).cast()),
      );

  @override
  String toString() => 'TrustState(${level.label}, ${reasons.map((r) => r.code).join(",")}, banner: ${banner?.kind.name})';
}

// ---------------------------------------------------------------------------
// CallEnded: what the brain hands to the after-call lane.
// ---------------------------------------------------------------------------

class CallEnded {
  const CallEnded({
    required this.callId,
    required this.e164,
    required this.direction,
    required this.startedAtMs,
    required this.endedAtMs,
    required this.answered,
    required this.speakerOnSeconds,
    required this.liveStreamed,
    required this.finalTrust,
    this.tempWavPath,
    this.replay = false,
  });

  /// The `call.id` row the brain wrote at hang-up.
  final int callId;
  final String e164;
  final CallDirection direction;
  final int startedAtMs;
  final int endedAtMs;
  final bool answered;
  final int speakerOnSeconds;
  final bool liveStreamed;
  final TrustState finalTrust;

  /// The live capture WAV in app-private storage, if any.
  final String? tempWavPath;
  final bool replay;

  int get durationS => ((endedAtMs - startedAtMs) / 1000).round();

  Map<String, Object?> toJson() => {
        'callId': callId,
        'e164': e164,
        'direction': direction.wire,
        'startedAt': startedAtMs,
        'endedAt': endedAtMs,
        'answered': answered,
        'speakerOnS': speakerOnSeconds,
        'liveStreamed': liveStreamed,
        'finalTrust': finalTrust.toJson(),
        if (tempWavPath != null) 'tempWav': tempWavPath,
        'replay': replay,
      };

  factory CallEnded.fromJson(Map<String, Object?> j) => CallEnded(
        callId: j['callId']! as int,
        e164: j['e164']! as String,
        direction: CallDirection.fromWire(j['direction']! as String),
        startedAtMs: j['startedAt']! as int,
        endedAtMs: j['endedAt']! as int,
        answered: j['answered']! as bool,
        speakerOnSeconds: j['speakerOnS']! as int,
        liveStreamed: j['liveStreamed']! as bool,
        finalTrust: TrustState.fromJson((j['finalTrust']! as Map).cast()),
        tempWavPath: j['tempWav'] as String?,
        replay: (j['replay'] as bool?) ?? false,
      );
}

// ---------------------------------------------------------------------------
// AgentStep: one visible step of the Ask agent, also logged under one tag.
// ---------------------------------------------------------------------------

enum AgentStepKind { planning, toolCall, toolResult, answer, fallback, error }

class AgentStep {
  const AgentStep({
    required this.index,
    required this.kind,
    required this.label,
    required this.elapsedMs,
    this.tool,
    this.detail,
  });

  /// Log tag for HackTracker (FINAL_PLAN 5.1).
  static const logTag = 'CallSathiAgent';

  final int index;
  final AgentStepKind kind;

  /// "Searching calls: 'tile quote', 3 found"
  final String label;
  final int elapsedMs;
  final String? tool;
  final Map<String, Object?>? detail;

  Map<String, Object?> toJson() => {
        'i': index,
        'kind': kind.name,
        'label': label,
        'ms': elapsedMs,
        if (tool != null) 'tool': tool,
        if (detail != null) 'detail': detail,
      };

  factory AgentStep.fromJson(Map<String, Object?> j) => AgentStep(
        index: j['i']! as int,
        kind: AgentStepKind.values.byName(j['kind']! as String),
        label: j['label']! as String,
        elapsedMs: j['ms']! as int,
        tool: j['tool'] as String?,
        detail: (j['detail'] as Map?)?.cast(),
      );

  @override
  String toString() => '[$index ${kind.name} +${elapsedMs}ms] $label';
}
