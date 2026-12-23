/// Scam-talk taxonomy for tier 2 (the live check) and the post-call digest:
/// the story the caller tells ([ScamScenario]), what the caller wants the
/// User to do ([ScamAsk]) and how they push ([ScamTactic]).
///
/// The ask is the core of the check: almost every phone scam ends in one of
/// a few dangerous actions, whatever the story. A story we do not know with
/// a dangerous ask still warns.
///
/// Every text here is User copy: plain short words, no em dashes, never the
/// word "fake".
library;

import 'package:meta/meta.dart';

import '../dto/dtos.dart';
import 'lexicon.dart';

/// Taxonomy groups (for the digest prompt and the docs).
enum ScamGroup { government, banking, deviceTakeover, earnings, billsAndWindfalls, emotionalPressure, business, unknown }

/// The story told on the call.
enum ScamScenario {
  digitalArrest('digital_arrest', ScamGroup.government, 'Said police or an officer will arrest you'),
  courierCustoms('courier_customs', ScamGroup.government, 'Said a parcel in your name was stopped'),
  kycBank('kyc_bank', ScamGroup.banking, 'Said your bank account or KYC will be blocked'),
  simSwap('sim_swap', ScamGroup.banking, 'Talked about changing or blocking your SIM'),
  upiCollect('upi_collect', ScamGroup.banking, 'Sent a UPI request or QR code to pay you'),
  remoteAccess('remote_access', ScamGroup.deviceTakeover, 'Wanted control of your phone'),
  maliciousApkLink('malicious_apk_link', ScamGroup.deviceTakeover, 'Sent a link or app file to install'),
  customerCare('customer_care', ScamGroup.deviceTakeover, 'Said they are customer care'),
  jobTask('job_task', ScamGroup.earnings, 'Offered a job or paid tasks'),
  investmentTrading('investment_trading', ScamGroup.earnings, 'Offered an investment or trading tip'),
  utilityBill('utility_bill', ScamGroup.billsAndWindfalls, 'Said your power, gas or phone will be cut'),
  loanRecovery('loan_recovery', ScamGroup.billsAndWindfalls, 'Asked you to pay back a loan'),
  lotteryPrizeRefund('lottery_prize_refund', ScamGroup.billsAndWindfalls, 'Said you won a prize or a refund'),
  insuranceTaxRefund('insurance_tax_refund', ScamGroup.billsAndWindfalls, 'Talked about an insurance or tax refund'),
  sextortion('sextortion', ScamGroup.emotionalPressure, 'Threatened to share private photos or videos'),
  familyEmergency('family_emergency', ScamGroup.emotionalPressure, 'Said someone close to you is in trouble'),

  /// A supplier, client or "the boss on a new number" says the bank account
  /// or UPI ID changed and asks to pay there, or says they paid extra by
  /// mistake. Genuine businesses do change banks, so this story alone is
  /// Be careful ([needsSecondSign]).
  paymentChange('payment_change', ScamGroup.business, 'Said their payment details changed'),
  unknown('unknown', ScamGroup.unknown, 'Something in this call is unusual');

  const ScamScenario(this.code, this.group, this.reasonText);
  final String code;
  final ScamGroup group;
  final String reasonText;

  /// A story genuine callers also tell: Likely scam needs a second sign
  /// (urgency, secrecy, a threat or a new number) as well as the ask.
  bool get needsSecondSign => this == paymentChange;

  /// Every known story (not [unknown]).
  static List<ScamScenario> get known => [for (final s in values) if (s != unknown) s];

  static ScamScenario? fromCode(Object? code) {
    for (final s in values) {
      if (s.code == code) return s;
    }
    return null;
  }
}

/// What the caller wants the User to do. [none] is the normal answer.
enum ScamAsk {
  installApp('install_app', 'Asked you to install an app or share your screen'),
  shareCredential('share_credential', 'Asked for your OTP, PIN or card details'),
  payFee('pay_fee', 'Asked you to pay a fee or deposit'),
  approveCollect('approve_collect', 'Asked you to approve a UPI request or scan a QR code'),
  transferMoney('transfer_money', 'Asked you to send money'),
  shareDocuments('share_documents', 'Asked for your Aadhaar, PAN or bank details'),
  stayOnCall('stay_on_call', 'Told you to stay on the call and tell no one'),
  approveSimChange('approve_sim_change', 'Asked you to approve a SIM change'),
  none('none', '');

  const ScamAsk(this.code, this.reasonText);
  final String code;
  final String reasonText;

  /// Moving money: counts as a money request for fusion.
  bool get isMoney => this == payFee || this == transferMoney || this == approveCollect;

  /// Handing over codes or control: counts as a credential request.
  bool get isCredential => this == shareCredential || this == installApp || this == approveSimChange;

  /// Asks that legitimate callers almost never make on a phone call. With a
  /// quote the Other party said and medium or high confidence they give
  /// Likely scam whatever the story. The rest (paying, sending documents,
  /// staying on the line) also happen on normal calls, so they need a known
  /// scam story or a threat or secrecy as well.
  bool get alwaysDangerous => isCredential || this == approveCollect;

  static ScamAsk? fromCode(Object? code) {
    for (final a in values) {
      if (a.code == code) return a;
    }
    return null;
  }
}

/// How the caller pushes.
enum ScamTactic {
  urgency('urgency', 'Rushed you'),
  authority('authority', 'Claimed to be an official'),
  secrecyIsolation('secrecy_isolation', 'Told you to keep it secret or stay on the line'),
  paymentPush('payment_push', 'Pushed you to pay'),
  credentialAsk('credential_ask', 'Asked for a code or password'),
  appInstall('app_install', 'Pushed you to install an app'),
  threat('threat', 'Threatened you'),
  tooGoodToBeTrue('too_good_to_be_true', 'Promised money that sounds too good to be true');

  const ScamTactic(this.code, this.reasonText);
  final String code;
  final String reasonText;

  /// The reason code, kept apart from the lexicon's `urgency` and
  /// `authority` so a tactic never stands in for a lexicon category.
  String get reasonCode => 'tactic_$code';

  static ScamTactic? fromCode(Object? code) {
    for (final t in values) {
      if (t.code == code) return t;
    }
    return null;
  }
}

enum ScamConfidence {
  low('low'),
  medium('medium'),
  high('high');

  const ScamConfidence(this.code);
  final String code;

  bool get atLeastMedium => this != low;

  static ScamConfidence? fromCode(Object? code) {
    for (final c in values) {
      if (c.code == code) return c;
    }
    return null;
  }
}

/// One ask as tier 2 reported it, after checking its quote.
@immutable
class AskEvidence {
  const AskEvidence({
    required this.ask,
    required this.quote,
    required this.saidByOtherParty,
    required this.quoteFound,
    this.scenario = ScamScenario.unknown,
    this.confidence = ScamConfidence.low,
    this.reason,
  });

  final ScamAsk ask;
  final String quote;
  final bool saidByOtherParty;
  final bool quoteFound;
  final ScamScenario scenario;
  final ScamConfidence confidence;

  /// The model's short plain line for the User, already checked; null to
  /// use [ScamAsk.reasonText].
  final String? reason;

  AskEvidence withScenario(ScamScenario s) => AskEvidence(
    ask: ask,
    quote: quote,
    saidByOtherParty: saidByOtherParty,
    quoteFound: quoteFound,
    scenario: s,
    confidence: confidence,
    reason: reason,
  );

  /// The Other party said it, in words found in the transcript.
  bool get attributed => saidByOtherParty && quoteFound && ask != ScamAsk.none;

  TrustReason toReason({required bool strong}) => TrustReason(
    code: 'ask_${ask.code}',
    text: reason ?? ask.reasonText,
    quote: quote.isEmpty ? null : quote,
    strong: strong,
  );

  /// A stronger report of the same ask replaces a weaker one.
  int get rank => (attributed ? 4 : 0) + confidence.index + (scenario == ScamScenario.unknown ? 0 : 1);

  Map<String, Object?> toJson() => {
    'ask': ask.code,
    'quote': quote,
    'said_by_other_party': saidByOtherParty,
    'quote_found': quoteFound,
    'scenario': scenario.code,
    'confidence': confidence.code,
    if (reason != null) 'reason': reason,
  };
}

/// Lexicon codes tier 2 can decide through the ask. Keyed by string so
/// codes added to [ScamCategory] on other branches (`app_install`,
/// `job_fee`, `guaranteed_returns`, `power_cut`) work without an edit here.
abstract final class ScamTaxonomy {
  static const lexiconAsks = <String, Set<ScamAsk>>{
    'credential_request': {ScamAsk.shareCredential},
    'remote_access': {ScamAsk.installApp},
    'app_install': {ScamAsk.installApp},
    'collect_request': {ScamAsk.approveCollect},
    'fake_kyc': {ScamAsk.shareCredential, ScamAsk.installApp, ScamAsk.shareDocuments},
    'job_fee': {ScamAsk.payFee, ScamAsk.transferMoney},
    'guaranteed_returns': {ScamAsk.payFee, ScamAsk.transferMoney},
    'power_cut': {ScamAsk.payFee, ScamAsk.transferMoney, ScamAsk.installApp},
    'payment_change': {ScamAsk.transferMoney, ScamAsk.payFee},
    'overpayment_refund': {ScamAsk.transferMoney},
  };

  /// Payment-detail changes: confirmed as said by the Other party they are
  /// still only Be careful. Likely scam needs a second sign the Other party
  /// gave too ([secondSigns]): urgency, secrecy, a threat or a new number.
  static const secondSignCodes = {'payment_change', 'overpayment_refund'};

  /// Weak lexicon categories that count as the second sign, once tier 2
  /// attributes them to the Other party.
  static const secondSigns = {ScamCategory.urgency, ScamCategory.secrecy, ScamCategory.newNumber};

  /// Tactics that count as the second sign.
  static const secondSignTactics = {ScamTactic.urgency, ScamTactic.secrecyIsolation, ScamTactic.threat};

  /// Reason codes whose safe step is to call back on a number the User
  /// already trusts (the overlay's main action on these warnings).
  static const callBackCodes = {'payment_change', 'overpayment_refund', 'new_number', 'saved_contact_voice'};

  /// Strong lexicon codes the tier-2 timeout fallback may promote (two hits
  /// in separate segments). Narrow phrases only: broad story words (a job
  /// fee, a power cut, returns) also come up on normal calls, so on a
  /// timeout they stay at Be careful.
  static const fallbackCodes = {'credential_request', 'digital_arrest', 'remote_access', 'fake_kyc', 'collect_request', 'app_install'};

  /// Codes the post-call digest may report as scam signs.
  static List<String> get digestCodes => ['credential_request', for (final s in ScamScenario.known) s.code];

  /// The words for a stored scam sign: a lexicon category, a story or an
  /// ask. Null for a code we do not know.
  static String? signText(String code) {
    final c = ScamCategory.fromCode(code);
    if (c != null) return c.reasonText;
    final s = ScamScenario.fromCode(code);
    if (s != null && s != ScamScenario.unknown) return s.reasonText;
    final a = ScamAsk.fromCode(code.startsWith('ask_') ? code.substring(4) : code);
    if (a != null && a != ScamAsk.none) return a.reasonText;
    return null;
  }

  /// A model-written reason fit to show the User, or null: one short line,
  /// no em or en dashes, never the word "fake", no long digit runs.
  static String? cleanReason(Object? raw) {
    if (raw is! String) return null;
    var s = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    s = s.replaceAll(RegExp(r'\s*[\u2014\u2013]\s*'), ', ');
    if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    if (s.isEmpty || s.length > 90) return null;
    if (RegExp('fake', caseSensitive: false).hasMatch(s)) return null;
    if (RegExp(r'\p{Nd}{4,}', unicode: true).hasMatch(s)) return null;
    return s;
  }
}

/// Masks OTP, account, card and phone-like digit runs (4 or more digits,
/// allowing single spaces or hyphens between them, in any script) before a
/// transcript leaves the phone for the live check. Amounts said in words
/// and short numbers stay.
abstract final class DigitMask {
  static final _run = RegExp(r'\p{Nd}(?:[ \-]?\p{Nd}){3,}', unicode: true);

  static String apply(String text) => text.replaceAllMapped(_run, (m) => _mask(m[0]!));

  static String _mask(String run) => run.replaceAll(RegExp(r'\p{Nd}', unicode: true), '#');

  /// Text that holds a masked run (never shown as a chip).
  static bool hasMask(String text) => text.contains('#');
}
