/// Trust check fusion: the product's truth table (SPEC "Fusion", FINAL_PLAN
/// 6.3) as plain Dart. This is the evidence-to-level step only; the
/// "level only rises" latch, the ways down and the banner live in
/// `TrustSession`.
library;

import 'package:meta/meta.dart';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import 'lexicon.dart';
import 'scenario.dart';

/// Reason texts shown to the User. Never the word "fake", no em dashes.
abstract final class TrustReasons {
  static const aiVoiceNote = 'Many genuine businesses use AI voices';

  static TrustReason aiVoice({required bool withNote}) => TrustReason(
    code: 'ai_voice',
    text: withNote ? 'The voice sounds AI-made. $aiVoiceNote' : 'The voice sounds AI-made',
  );

  /// The soft level's reason: never says AI, never accuses (see [SoftVoice]).
  static const voiceUnsure = TrustReason(code: 'voice_unsure', text: SoftVoice.words);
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

/// The soft voice level's words, in one place for the core and the app.
/// Never "AI", never "fake", never an accusation: it only asks the User to
/// check who is calling.
abstract final class SoftVoice {
  /// The reason, the heads-up-free notice body and the long places.
  static const words = 'Voice sounds unusual. Check who this is.';

  /// The big header on the overlay card and Call detail.
  static const title = 'Voice sounds unusual';

  /// The overlay pill and compact badges: the pill window is 260 x 72 dp.
  static const short = 'Unusual voice';

  /// Today and "Needs you": a Person whose last call was the soft level.
  static const lastCall = 'Unusual voice on the last call. Check who this is.';

  /// The one line of advice under [title].
  static const advice = 'Check who this is. Call back on a number you already have before you pay or share anything.';
}

/// How loud a Trust state's warning is: none, the soft voice level, or a
/// strong warning (any other Be careful, and Likely scam).
enum WarningStrength {
  none,
  soft,
  strong;

  /// Reasons that only describe the check itself and never make a warning
  /// stronger.
  static const _context = {
    'speaker_off',
    'audio_off',
    'mic_unavailable',
    'offline',
    'checking_what_was_said',
    'liveness_passed',
  };

  /// Soft when the level is Be careful and its only real reason is the soft
  /// voice one ([TrustReasons.voiceUnsure]). Works on stored Calls too.
  static WarningStrength of(TrustState s) {
    if (s.level == TrustLevel.likelyScam) return strong;
    if (s.level != TrustLevel.beCareful) return none;
    final real = [for (final r in s.reasons) if (!_context.contains(r.code)) r.code];
    return real.isNotEmpty && real.every((c) => c == TrustReasons.voiceUnsure.code) ? soft : strong;
  }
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
    this.asks = const [],
    this.tactics = const {},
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

  /// What tier 2 says the Other party asked the User to do (never an ask
  /// only the User made), one report per ask.
  final List<AskEvidence> asks;

  /// Pressure tactics tier 2 attributed to the Other party, with quotes.
  final Map<ScamTactic, TrustReason> tactics;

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
      // Likely scam needs scam talk from the Other party. A payment-detail
      // change needs a second sign as well (below).
      likely.addAll(i.confirmedStrong.where((r) => !ScamTaxonomy.secondSignCodes.contains(r.code)));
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

      // Payment details changed (business email or phone compromise). Said
      // by the Other party it is Be careful; with a second sign they gave
      // (urgency, secrecy, a threat, a new number) it is Likely scam. The
      // boss "on a new number" asking for money counts as the change too.
      final change = [
        for (final r in i.confirmedStrong)
          if (ScamTaxonomy.secondSignCodes.contains(r.code)) r,
      ];
      final newNumber = i.confirmedWeak[ScamCategory.newNumber];
      final second = secondSigns(i, withNewNumber: change.isNotEmpty);
      if (change.isEmpty && newNumber != null && i.confirmedMoney != null) {
        change.addAll([newNumber, i.confirmedMoney!]);
      }
      if (change.isNotEmpty) (second.isEmpty ? careful : likely).addAll([...change, ...second]);

      // What the caller wants the User to do. A dangerous ask the Other
      // party made, with a quote and medium or high confidence, is Likely
      // scam; an uncertain one (low confidence, no quote, a story we do not
      // know) is Be careful, so an unknown scam still warns.
      final askSecond = secondSigns(i, withNewNumber: true).isNotEmpty;
      for (final e in i.asks) {
        if (likelyAsk(e, i.tactics.keys, secondSign: askSecond)) {
          likely.add(e.toReason(strong: true));
        } else {
          careful.add(e.toReason(strong: false));
        }
      }
      if (i.tactics.length >= 2 || (i.tactics.isNotEmpty && i.asks.isNotEmpty)) careful.addAll(i.tactics.values);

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
    // The soft level: the voice alone reached the low bar (the median of the
    // last 5 windows at or above T_lo) and nothing else is wrong. Stored as Be careful with
    // only this reason, so [WarningStrength.of] can tell it from the strong
    // warning. No saved-contact line: the soft level never accuses.
    if (i.unsureSeen) return const FusionResult(TrustLevel.beCareful, [TrustReasons.voiceUnsure]);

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

  /// A dangerous ask by the Other party gives Likely scam when it is
  /// attributed (said by the Other party, quote found), the model is at
  /// least medium sure, and either the ask is one legitimate callers do not
  /// make (codes, control of the phone, approving a collect request), the
  /// story is a known scam, or it is a payment demand with a threat or
  /// secrecy (coercive).
  ///
  /// A story genuine callers also tell ([ScamScenario.needsSecondSign], a
  /// payment-detail change) needs [secondSign] or a pressure tactic too.
  static bool likelyAsk(AskEvidence e, Iterable<ScamTactic> tactics, {bool secondSign = false}) {
    if (!e.attributed || !e.confidence.atLeastMedium) return false;
    if (e.ask.alwaysDangerous) return true;
    if (e.scenario.needsSecondSign) {
      return secondSign || tactics.any(ScamTaxonomy.secondSignTactics.contains);
    }
    if (e.scenario != ScamScenario.unknown) return true;
    final coercive = tactics.contains(ScamTactic.threat) || tactics.contains(ScamTactic.secrecyIsolation);
    return e.ask.isMoney && coercive;
  }

  /// The second signs for a payment-detail change, all attributed to the
  /// Other party: urgency or secrecy tier 2 confirmed, a pressure tactic,
  /// and ([withNewNumber]) a new number. Lexicon words alone never count:
  /// the User may say "aaj hi bhej dunga" themselves.
  static List<TrustReason> secondSigns(FusionInput i, {required bool withNewNumber}) => [
    for (final c in ScamTaxonomy.secondSigns)
      if (i.confirmedWeak[c] case final r? when withNewNumber || c != ScamCategory.newNumber) r,
    for (final t in ScamTaxonomy.secondSignTactics) ?i.tactics[t],
  ];

  /// Any scam talk fusion can see. Saved contacts and offline calls use the
  /// voice rows only, so their talk is not counted here either.
  static bool _anySignal(FusionInput i) =>
      i.talkCounts &&
      (i.confirmedStrong.isNotEmpty ||
          i.unconfirmedStrong.isNotEmpty ||
          i.weak.isNotEmpty ||
          i.confirmedWeak.isNotEmpty ||
          i.confirmedMoney != null ||
          i.confirmedCredential != null ||
          i.asks.isNotEmpty ||
          i.tactics.isNotEmpty);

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
