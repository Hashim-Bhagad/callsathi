/// Trust check fusion: the product's truth table (SPEC "Fusion", FINAL_PLAN
/// 6.3) as plain Dart. This is the evidence-to-level step only; the
/// "level only rises" latch, the ways down and the banner live in
/// `TrustSession`.
library;

import 'package:meta/meta.dart';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import 'lexicon.dart';

/// Reason texts shown to the User. Never the word "fake", no em dashes.
abstract final class TrustReasons {
  static const aiVoiceNote = 'Many genuine businesses use AI voices';

  static TrustReason aiVoice({required bool withNote}) => TrustReason(
    code: 'ai_voice',
    text: withNote ? 'The voice sounds AI-made. $aiVoiceNote' : 'The voice sounds AI-made',
  );

  static const voiceUnsure = TrustReason(code: 'voice_unsure', text: 'The voice might be AI-made');
  static const voiceHuman = TrustReason(code: 'voice_human', text: 'The voice sounds like a real person');
  static const livenessFailed = TrustReason(code: 'liveness_failed', text: 'Did not pass the live check');
  static const livenessPassed = TrustReason(code: 'liveness_passed', text: 'Passed the live check');
  static const speakerOff = TrustReason(code: 'speaker_off', text: 'Speaker is off');

  /// No audio at all, so the speaker does not matter: the User turned call
  /// audio off, or the microphone could not start.
  static const audioOff = TrustReason(code: 'audio_off', text: 'Call audio is off');
  static const micUnavailable = TrustReason(code: 'mic_unavailable', text: 'The microphone could not start');
  static const modelUnavailable = TrustReason(code: 'model_unavailable', text: 'The voice check could not run');
  static const offline = TrustReason(code: 'offline', text: 'Voice check only (offline)');

  /// The call ended while the level still read Checking: the check ran but
  /// had not heard enough to say Looks real. Stored as Not checked, which
  /// always carries its reason (FINAL_PLAN 6.3).
  static const endedUndecided = TrustReason(
    code: 'ended_undecided',
    text: 'The call ended before the check could decide',
  );
  static const checkingWhatWasSaid = TrustReason(code: 'checking_what_was_said', text: 'Checking what was said');

  static TrustReason savedContact(String? name) => TrustReason(
    code: 'saved_contact_voice',
    text: name == null || name.trim().isEmpty
        ? 'This may not be their real voice. Hang up and call them back.'
        : "This may not be ${name.trim()}'s real voice. Hang up and call them back.",
  );

  static TrustReason fromHit(LexiconHit h) =>
      TrustReason(code: h.category.code, text: h.reasonText, quote: h.quote, strong: h.strong);

  static TrustReason ofCategory(ScamCategory c, {String? quote}) =>
      TrustReason(code: c.code, text: c.reasonText, quote: quote, strong: c.strong);
}

/// Everything fusion looks at. Voice flags are sticky for the call: once
/// seen they stay until a passed liveness challenge clears them.
@immutable
class FusionInput {
  const FusionInput({
    required this.party,
    this.savedName,
    this.speakerOn = true,
    this.noAudio,
    this.online = true,
    this.voiceGuardAvailable = true,
    this.voiceState = VoiceState.unknown,
    this.aiSeen = false,
    this.aiSeenStrong = false,
    this.unsureSeen = false,
    this.confirmedStrong = const [],
    this.unconfirmedStrong = const [],
    this.weak = const {},
    this.confirmedWeak = const {},
    this.confirmedMoney,
    this.confirmedCredential,
    this.livenessFailed = false,
    this.livenessPassed = false,
  });

  final PartyKind party;
  final String? savedName;
  final bool speakerOn;

  /// Why there is no call audio ([TrustReasons.audioOff] or
  /// [TrustReasons.micUnavailable]); null while audio can flow.
  final TrustReason? noAudio;
  final bool online;
  final bool voiceGuardAvailable;

  /// The current k-of-n state.
  final VoiceState voiceState;

  /// The state has read `ai` this call (any model).
  final bool aiSeen;

  /// ... on XLS-R windows. AASIST-L's `ai` never counts toward Likely scam.
  final bool aiSeenStrong;
  final bool unsureSeen;

  /// Strong signs confirmed as said by the Other party (tier 2, or two
  /// strong hits in separate segments on a tier-2 timeout).
  final List<TrustReason> confirmedStrong;

  /// Strong hits tier 2 could not confirm in time.
  final List<TrustReason> unconfirmedStrong;

  /// One reason per weak category, preferring an attributed quote.
  final Map<ScamCategory, TrustReason> weak;

  /// Only quotes tier 2 attributed to the Other party can combine for red.
  final Map<ScamCategory, TrustReason> confirmedWeak;

  /// Tier 2 says the Other party asked for money / credentials.
  final TrustReason? confirmedMoney;
  final TrustReason? confirmedCredential;
  final bool livenessFailed;
  final bool livenessPassed;

  /// Saved contacts and offline calls: only the voice rows apply.
  bool get talkCounts => party == PartyKind.unsavedPerson && online;
}

@immutable
class FusionResult {
  const FusionResult(this.level, this.reasons);
  final TrustLevel level;
  final List<TrustReason> reasons;

  TrustReason? get topReason => reasons.isEmpty ? null : reasons.first;

  @override
  String toString() => 'FusionResult(${level.label}, ${reasons.map((r) => r.code).join(',')})';
}

abstract final class TrustFusion {
  static FusionResult evaluate(FusionInput i) {
    final likely = <TrustReason>[];
    final careful = <TrustReason>[];
    final talk = i.talkCounts;

    if (talk) {
      // Likely scam needs scam talk from the Other party.
      likely.addAll(i.confirmedStrong);
      final ask = i.confirmedCredential ?? i.confirmedMoney;
      if (i.aiSeenStrong && ask != null) {
        likely
          ..add(TrustReasons.aiVoice(withNote: false))
          ..add(ask);
      }
      final urgency = i.confirmedWeak[ScamCategory.urgency];
      final secrecy = i.confirmedWeak[ScamCategory.secrecy];
      if (urgency != null && secrecy != null && i.confirmedMoney != null) {
        likely.addAll([urgency, secrecy, i.confirmedMoney!]);
      }

      careful.addAll(i.unconfirmedStrong);
      if (i.weak.length >= 2) careful.addAll(i.weak.values);
      final money = i.confirmedMoney ?? i.weak[ScamCategory.moneyRequest];
      if (i.unsureSeen && money != null) careful.addAll([TrustReasons.voiceUnsure, money]);
    }

    // Voice rows (every party).
    if (i.aiSeen) {
      careful.add(TrustReasons.aiVoice(withNote: likely.isEmpty && i.party != PartyKind.savedContact));
    }
    if (i.livenessFailed) careful.add(TrustReasons.livenessFailed);

    if (likely.isNotEmpty) return FusionResult(TrustLevel.likelyScam, _merge([...likely, ...careful]));
    if (careful.isNotEmpty) {
      final reasons = [if (i.party == PartyKind.savedContact) TrustReasons.savedContact(i.savedName), ...careful];
      return FusionResult(TrustLevel.beCareful, _merge(reasons));
    }

    if (i.noAudio != null) return FusionResult(TrustLevel.notChecked, [i.noAudio!]);
    // Looks real needs 3 or more `human` windows (VoiceState.human) and no
    // signals at all, weak or strong, confirmed or not (FINAL_PLAN 6.3). A
    // passed liveness challenge alone does not give it: before that the
    // level stays Checking.
    if (i.speakerOn && i.voiceGuardAvailable && i.voiceState == VoiceState.human && !_anySignal(i)) {
      return FusionResult(TrustLevel.looksReal, [
        TrustReasons.voiceHuman,
        if (i.livenessPassed) TrustReasons.livenessPassed,
      ]);
    }
    if (!i.speakerOn) return FusionResult(TrustLevel.notChecked, const [TrustReasons.speakerOff]);
    if (!i.voiceGuardAvailable) return FusionResult(TrustLevel.notChecked, const [TrustReasons.modelUnavailable]);
    return const FusionResult(TrustLevel.checking, []);
  }

  /// Any scam talk fusion can see. Saved contacts and offline calls use the
  /// voice rows only, so their talk is not counted here either.
  static bool _anySignal(FusionInput i) =>
      i.talkCounts &&
      (i.confirmedStrong.isNotEmpty ||
          i.unconfirmedStrong.isNotEmpty ||
          i.weak.isNotEmpty ||
          i.confirmedWeak.isNotEmpty ||
          i.confirmedMoney != null ||
          i.confirmedCredential != null);

  /// Strong reasons first; one reason per (code, quote).
  static List<TrustReason> _merge(List<TrustReason> rs) {
    final seen = <String>{};
    final out = <TrustReason>[];
    for (final r in [...rs.where((r) => r.strong), ...rs.where((r) => !r.strong)]) {
      if (seen.add('${r.code}|${r.quote}')) out.add(r);
    }
    return out;
  }
}
