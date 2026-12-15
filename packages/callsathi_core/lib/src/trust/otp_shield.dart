/// The OTP shield rule (FINAL_PLAN 2.2). It acts on its own, on the phone
/// only. The decision never contains, stores or logs the code.
library;

import 'package:meta/meta.dart';

import '../dto/enums.dart';

enum OtpShieldReason {
  /// Fires: the Trust level is Be careful or Likely scam.
  riskyCall('risky_call'),

  /// Fires: a call with an Unsaved person and a financial SMS.
  unsavedFinancial('unsaved_financial'),

  notOtp('not_otp'),
  deliveryCode('delivery_code'),
  noCall('no_call'),
  callEndedTooLongAgo('call_ended_too_long_ago'),
  lowRisk('low_risk');

  const OtpShieldReason(this.wire);
  final String wire;
}

@immutable
class OtpShieldDecision {
  const OtpShieldDecision({required this.fire, required this.reason, required this.isOtp, required this.atMs});

  final bool fire;
  final OtpShieldReason reason;
  final bool isOtp;
  final int atMs;

  /// Safe to persist: no code, no SMS text.
  Map<String, Object?> toJson() => {'fire': fire, 'reason': reason.wire, 'otp': isOtp};

  @override
  String toString() => 'OtpShieldDecision(${fire ? 'fire' : 'no'}, ${reason.wire})';
}

/// A body-free SMS (decision: SMS bodies never cross isolates or get
/// stored). The background SMS handler builds it with [SmsSignal.classify],
/// drops the body at once, and forwards only these flags to the Guard.
@immutable
class SmsSignal {
  const SmsSignal({
    required this.eventId,
    required this.receivedAtMs,
    required this.isOtp,
    required this.isFinancial,
    required this.isDelivery,
  });

  /// Classifies [body] with the shared rules. The body is not kept.
  factory SmsSignal.classify(String body, {required String eventId, required int receivedAtMs}) => SmsSignal(
    eventId: eventId,
    receivedAtMs: receivedAtMs,
    isOtp: OtpShield.isOtp(body),
    isFinancial: OtpShield.isFinancial(body),
    isDelivery: OtpShield.isDelivery(body),
  );

  /// Opaque platform id for de-duplication (never derived from the code).
  final String eventId;
  final int receivedAtMs;
  final bool isOtp;
  final bool isFinancial;
  final bool isDelivery;

  Map<String, Object?> toJson() => {
    'id': eventId,
    'rx': receivedAtMs,
    'otp': isOtp,
    'financial': isFinancial,
    'delivery': isDelivery,
  };

  factory SmsSignal.fromJson(Map<String, Object?> j) => SmsSignal(
    eventId: j['id']! as String,
    receivedAtMs: j['rx']! as int,
    isOtp: (j['otp'] as bool?) ?? false,
    isFinancial: (j['financial'] as bool?) ?? false,
    isDelivery: (j['delivery'] as bool?) ?? false,
  );
}

abstract final class OtpShield {
  /// Shield fires within this long after a call ends.
  static const afterCallMs = 120000;

  /// The keyword must be within this many characters of the code.
  static const maxGapChars = 40;

  // Whole words for the Latin terms: "footprint" is not an OTP and
  // "recorder" or "border" is not an order (L5).
  static final _keyword = RegExp(r'(\botp\b|\bone.time\b|\bverification code\b|ओटीपी)', caseSensitive: false);
  static final _code = RegExp(r'\b\d{4,8}\b');
  static final _financial = RegExp(r'(bank|upi|a/c|account|debit|credit|card|txn|net ?banking)', caseSensitive: false);
  static final _delivery = RegExp(r'\b(delivery|parcel|courier)\b', caseSensitive: false);
  static final _order = RegExp(r'\border\b', caseSensitive: false);

  /// An OTP: a keyword within 40 characters of a 4 to 8 digit code.
  static bool isOtp(String sms) {
    final codes = _code.allMatches(sms).toList();
    if (codes.isEmpty) return false;
    for (final k in _keyword.allMatches(sms)) {
      for (final c in codes) {
        final gap = c.start >= k.end ? c.start - k.end : (k.start >= c.end ? k.start - c.end : 0);
        if (gap <= maxGapChars) return true;
      }
    }
    return false;
  }

  static bool isFinancial(String sms) => _financial.hasMatch(sms);

  /// A delivery code (SPEC story 40). "delivery", "parcel" and "courier"
  /// always count. "order" alone counts only when the SMS is not from a bank
  /// or card: "OTP 482913 for your order of Rs 49,999 on HDFC Bank Card" is
  /// a card purchase, the classic scam. A bank OTP that says "in order to"
  /// is not a delivery code either (L5).
  static bool isDelivery(String sms) => _delivery.hasMatch(sms) || (_order.hasMatch(sms) && !isFinancial(sms));

  /// [callStartedAtMs] null means no call this session; [callEndedAtMs] null
  /// means the call is still active.
  static OtpShieldDecision decide({
    required String sms,
    required int nowMs,
    required int? callStartedAtMs,
    required int? callEndedAtMs,
    required TrustLevel level,
    required PartyKind party,
  }) {
    OtpShieldDecision d(bool fire, OtpShieldReason r, bool otp) =>
        OtpShieldDecision(fire: fire, reason: r, isOtp: otp, atMs: nowMs);

    if (!isOtp(sms)) return d(false, OtpShieldReason.notOtp, false);
    // Our users read delivery codes out all day.
    if (isDelivery(sms)) return d(false, OtpShieldReason.deliveryCode, true);
    if (callStartedAtMs == null) return d(false, OtpShieldReason.noCall, true);
    if (callEndedAtMs != null && nowMs - callEndedAtMs > afterCallMs) {
      return d(false, OtpShieldReason.callEndedTooLongAgo, true);
    }
    if (party == PartyKind.privatePerson) return d(false, OtpShieldReason.noCall, true);
    if (level == TrustLevel.beCareful || level == TrustLevel.likelyScam) {
      return d(true, OtpShieldReason.riskyCall, true);
    }
    if (party == PartyKind.unsavedPerson && isFinancial(sms)) {
      return d(true, OtpShieldReason.unsavedFinancial, true);
    }
    return d(false, OtpShieldReason.lowRisk, true);
  }

  /// [decide] for a body-free [SmsSignal], judged at its receipt time. After
  /// hang-up the window is `0 <= receivedAt - callEndedAt < 120000` ms.
  static OtpShieldDecision decideSignal({
    required SmsSignal sms,
    required int? callStartedAtMs,
    required int? callEndedAtMs,
    required TrustLevel level,
    required PartyKind party,
  }) {
    final at = sms.receivedAtMs;
    OtpShieldDecision d(bool fire, OtpShieldReason r) =>
        OtpShieldDecision(fire: fire, reason: r, isOtp: sms.isOtp, atMs: at);

    if (!sms.isOtp) return d(false, OtpShieldReason.notOtp);
    if (sms.isDelivery) return d(false, OtpShieldReason.deliveryCode);
    if (callStartedAtMs == null || at < callStartedAtMs) return d(false, OtpShieldReason.noCall);
    if (callEndedAtMs != null && at - callEndedAtMs >= afterCallMs) {
      return d(false, OtpShieldReason.callEndedTooLongAgo);
    }
    if (party == PartyKind.privatePerson) return d(false, OtpShieldReason.noCall);
    if (level == TrustLevel.beCareful || level == TrustLevel.likelyScam) return d(true, OtpShieldReason.riskyCall);
    if (party == PartyKind.unsavedPerson && sms.isFinancial) return d(true, OtpShieldReason.unsavedFinancial);
    return d(false, OtpShieldReason.lowRisk);
  }
}
