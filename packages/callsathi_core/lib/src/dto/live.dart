/// What the brain pushes to the overlay engine (at 5 Hz or less), and the
/// precomputed Caller brief. The overlay is a stateless renderer: everything it
/// shows arrives in a [LiveCallView].
library;

import 'dtos.dart';

enum BriefKind {
  /// A Person with a name (saved, inferred with evidence, or User-edited).
  known,

  /// An Unsaved person seen before: "Probably: Raju, courier (2 calls, last on Dec 3)".
  probably,

  /// Never seen: "New number".
  newNumber,
}

/// The precomputed Caller brief (`person.brief_json`). Built in Dart after
/// every ingest; read with one indexed lookup at ring time, no model call.
class CallerBrief {
  const CallerBrief({
    required this.kind,
    required this.title,
    this.personId,
    this.subtitle,
    this.lastCallLine,
    this.youOwe = const [],
    this.owedToYou = const [],
    this.lastAmountLine,
    this.callCount = 0,
    this.lastCallAtMs,
    this.isSavedContact = false,
  });

  static const newNumber = CallerBrief(kind: BriefKind.newNumber, title: 'New number');

  final BriefKind kind;
  final int? personId;

  /// "Raju, courier" or "Probably: Raju, courier" or "New number".
  final String title;

  /// "2 calls, last on Dec 3"
  final String? subtitle;

  /// Last call in one line: "Dec 3: 20 boxes of tiles quoted at ₹12,000".
  final String? lastCallLine;

  /// Open Promises the User owes this Person (short lines).
  final List<String> youOwe;

  /// Open Promises this Person owes the User.
  final List<String> owedToYou;

  /// "₹12,000 on Dec 3"
  final String? lastAmountLine;
  final int callCount;
  final int? lastCallAtMs;
  final bool isSavedContact;

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        if (personId != null) 'personId': personId,
        'title': title,
        if (subtitle != null) 'subtitle': subtitle,
        if (lastCallLine != null) 'lastCall': lastCallLine,
        'youOwe': youOwe,
        'owedToYou': owedToYou,
        if (lastAmountLine != null) 'lastAmount': lastAmountLine,
        'callCount': callCount,
        if (lastCallAtMs != null) 'lastCallAt': lastCallAtMs,
        'saved': isSavedContact,
      };

  factory CallerBrief.fromJson(Map<String, Object?> j) => CallerBrief(
        kind: BriefKind.values.byName(j['kind']! as String),
        personId: j['personId'] as int?,
        title: j['title']! as String,
        subtitle: j['subtitle'] as String?,
        lastCallLine: j['lastCall'] as String?,
        youOwe: [for (final s in (j['youOwe'] as List? ?? const [])) s as String],
        owedToYou: [for (final s in (j['owedToYou'] as List? ?? const [])) s as String],
        lastAmountLine: j['lastAmount'] as String?,
        callCount: (j['callCount'] as int?) ?? 0,
        lastCallAtMs: j['lastCallAt'] as int?,
        isSavedContact: (j['saved'] as bool?) ?? false,
      );
}

enum LivenessStatus { pending, passed, failed, inconclusive }

/// The liveness challenge as the overlay shows it: "4-7-2-9 neela".
class LivenessView {
  const LivenessView({
    required this.digits,
    required this.colourWord,
    required this.status,
    required this.expiresAtMs,
    this.manual = false,
    this.detail,
  });

  final List<int> digits;
  final String colourWord;
  final LivenessStatus status;
  final int expiresAtMs;

  /// Saved contacts have no stream: the User judges by ear and taps a result.
  final bool manual;
  final String? detail;

  String get display => '${digits.join('-')} $colourWord';

  Map<String, Object?> toJson() => {
        'digits': digits,
        'colour': colourWord,
        'status': status.name,
        'expiresAt': expiresAtMs,
        'manual': manual,
        if (detail != null) 'detail': detail,
      };

  factory LivenessView.fromJson(Map<String, Object?> j) => LivenessView(
        digits: [for (final d in j['digits']! as List) d as int],
        colourWord: j['colour']! as String,
        status: LivenessStatus.values.byName(j['status']! as String),
        expiresAtMs: j['expiresAt']! as int,
        manual: (j['manual'] as bool?) ?? false,
        detail: j['detail'] as String?,
      );
}

/// What this Person last quoted for the thing a live segment just priced
/// ("Last time: ₹62 per sq ft"). Words only, never audio: on speaker, the
/// Other party would hear a clip.
class LastQuote {
  const LastQuote({
    required this.callId,
    required this.calledAtMs,
    required this.atMs,
    required this.amountPaise,
    this.unit,
    this.line,
    this.same = false,
  });

  final int callId;

  /// When that call started (Unix ms).
  final int calledAtMs;

  /// Where in that call it was said (ms from its start).
  final int atMs;
  final int amountPaise;

  /// "sq ft" for a price per sq ft. Null when it is not certain.
  final String? unit;

  /// The sentence of that call's English rewrite with the price.
  final String? line;

  /// The price just said equals this one.
  final bool same;

  Map<String, Object?> toJson() => {
        'callId': callId,
        'calledAt': calledAtMs,
        'at': atMs,
        'amount': amountPaise,
        if (unit != null) 'unit': unit,
        if (line != null) 'line': line,
        'same': same,
      };

  factory LastQuote.fromJson(Map<String, Object?> j) => LastQuote(
        callId: j['callId']! as int,
        calledAtMs: j['calledAt']! as int,
        atMs: j['at']! as int,
        amountPaise: j['amount']! as int,
        unit: j['unit'] as String?,
        line: j['line'] as String?,
        same: (j['same'] as bool?) ?? false,
      );

  /// Every frame carries the quote again, so the overlay compares by value to
  /// tell a new one.
  @override
  bool operator ==(Object other) =>
      other is LastQuote &&
      other.callId == callId &&
      other.calledAtMs == calledAtMs &&
      other.atMs == atMs &&
      other.amountPaise == amountPaise &&
      other.unit == unit &&
      other.line == line &&
      other.same == same;

  @override
  int get hashCode => Object.hash(callId, calledAtMs, atMs, amountPaise, unit, line, same);
}

/// Measured facts about this call so far, for the overlay's small badge.
class LiveStats {
  const LiveStats({this.provider, this.windowMs, this.audioSentMs});

  /// What runs the voice check, as the runtime assigned it (`QNN_HTP`,
  /// `CPU`). Null before the first result.
  final String? provider;

  /// How long the last voice check took, from window to score.
  final int? windowMs;

  /// How much of this call's audio was sent out for live speech to text.
  /// 0 is none. Null in a replay, which sends nothing.
  final int? audioSentMs;

  Map<String, Object?> toJson() => {
        if (provider != null) 'provider': provider,
        if (windowMs != null) 'windowMs': windowMs,
        if (audioSentMs != null) 'audioSentMs': audioSentMs,
      };

  factory LiveStats.fromJson(Map<String, Object?> j) => LiveStats(
        provider: j['provider'] as String?,
        windowMs: j['windowMs'] as int?,
        audioSentMs: j['audioSentMs'] as int?,
      );
}

/// One frame for the overlay.
class LiveCallView {
  const LiveCallView({
    required this.trust,
    this.brief,
    this.liveness,
    this.replay = false,
    this.speakerOn = false,
    this.streaming = false,
    this.otherPartyName,
    this.pitchSectionId,
    this.pitchHeading,
    this.pitchBody,
    this.pitchVia,
    this.lastQuote,
    this.stats,
  });

  final TrustState trust;
  final CallerBrief? brief;
  final LivenessView? liveness;

  /// Every replayed call carries a visible "REPLAY" label.
  final bool replay;
  final bool speakerOn;

  /// Whether the call is being streamed to Sarvam (Unsaved person, pitch mode,
  /// or the User's "Check what they're saying" tap).
  final bool streaming;
  final String? otherPartyName;

  /// The highlighted pitch Note section, with a short excerpt for the overlay.
  final int? pitchSectionId;
  final String? pitchHeading;
  final String? pitchBody;

  /// "keywords" or "meaning".
  final String? pitchVia;

  /// Null when nothing matches, and while the level is Be careful or worse.
  final LastQuote? lastQuote;

  final LiveStats? stats;

  Map<String, Object?> toJson() => {
        'trust': trust.toJson(),
        if (brief != null) 'brief': brief!.toJson(),
        if (liveness != null) 'liveness': liveness!.toJson(),
        'replay': replay,
        'speakerOn': speakerOn,
        'streaming': streaming,
        if (otherPartyName != null) 'name': otherPartyName,
        if (pitchSectionId != null) 'pitchSectionId': pitchSectionId,
        if (pitchHeading != null) 'pitchHeading': pitchHeading,
        if (pitchBody != null) 'pitchBody': pitchBody,
        if (pitchVia != null) 'pitchVia': pitchVia,
        if (lastQuote != null) 'lastQuote': lastQuote!.toJson(),
        if (stats != null) 'stats': stats!.toJson(),
      };

  factory LiveCallView.fromJson(Map<String, Object?> j) => LiveCallView(
        trust: TrustState.fromJson((j['trust']! as Map).cast()),
        brief: j['brief'] == null ? null : CallerBrief.fromJson((j['brief']! as Map).cast()),
        liveness: j['liveness'] == null ? null : LivenessView.fromJson((j['liveness']! as Map).cast()),
        replay: (j['replay'] as bool?) ?? false,
        speakerOn: (j['speakerOn'] as bool?) ?? false,
        streaming: (j['streaming'] as bool?) ?? false,
        otherPartyName: j['name'] as String?,
        pitchSectionId: j['pitchSectionId'] as int?,
        pitchHeading: j['pitchHeading'] as String?,
        pitchBody: j['pitchBody'] as String?,
        pitchVia: j['pitchVia'] as String?,
        lastQuote: j['lastQuote'] == null ? null : LastQuote.fromJson((j['lastQuote']! as Map).cast()),
        stats: j['stats'] == null ? null : LiveStats.fromJson((j['stats']! as Map).cast()),
      );
}
