// The body-free SMS path: the background handler classifies and drops the
// body; the shield decides on flags and the receipt time only.
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

const bankOtp = 'Your HDFC Bank OTP is 482913 for txn of Rs 5000. Do not share.';
const deliveryOtp = 'Your Swiggy order delivery OTP is 4821';

void main() {
  test('classify keeps flags only, never the body or the code', () {
    final s = SmsSignal.classify(bankOtp, eventId: 'e1', receivedAtMs: 1000);
    expect([s.isOtp, s.isFinancial, s.isDelivery], [true, true, false]);
    final json = jsonEncode(s.toJson());
    expect(json, isNot(contains('482913')));
    expect(json, isNot(contains('HDFC')));
    final back = SmsSignal.fromJson((jsonDecode(json) as Map).cast());
    expect([back.eventId, back.receivedAtMs, back.isOtp, back.isFinancial, back.isDelivery], ['e1', 1000, true, true, false]);
    expect(SmsSignal.classify(deliveryOtp, eventId: 'e2', receivedAtMs: 1).isDelivery, isTrue);
  });

  group('decideSignal', () {
    OtpShieldDecision at(int rx, {String body = bankOtp, int? ended = 0, TrustLevel level = TrustLevel.looksReal}) =>
        OtpShield.decideSignal(
          sms: SmsSignal.classify(body, eventId: 'x', receivedAtMs: rx),
          callStartedAtMs: -60000,
          callEndedAtMs: ended,
          level: level,
          party: PartyKind.unsavedPerson,
        );

    test('the after-call window is 0 <= elapsed < 120000 ms', () {
      expect(at(0).fire, isTrue);
      expect(at(119999).fire, isTrue);
      expect(at(120000).fire, isFalse);
      expect(at(120000).reason, OtpShieldReason.callEndedTooLongAgo);
    });

    test('during the call; never before it started', () {
      expect(at(-1000, ended: null).fire, isTrue);
      expect(at(-60001, ended: null).fire, isFalse);
    });

    test('delivery codes never fire; a Saved contact needs a risky level', () {
      expect(at(10, body: deliveryOtp, level: TrustLevel.likelyScam).fire, isFalse);
      OtpShieldDecision saved(TrustLevel l) => OtpShield.decideSignal(
            sms: SmsSignal.classify(bankOtp, eventId: 'y', receivedAtMs: 10),
            callStartedAtMs: 0,
            callEndedAtMs: null,
            level: l,
            party: PartyKind.savedContact,
          );
      expect(saved(TrustLevel.looksReal).fire, isFalse);
      expect(saved(TrustLevel.beCareful).fire, isTrue);
    });
  });
}
