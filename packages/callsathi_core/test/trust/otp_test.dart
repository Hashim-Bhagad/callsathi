import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const bankOtp = 'Your OTP for txn of Rs 5000 at SHOP on HDFC Bank card is 482913. Do not share it.';
const plainOtp = '482913 is your verification code for LoginApp.';
const deliveryOtp = 'Your Amazon order OTP is 4829. Share it with the delivery agent.';
const hindiOtp = 'आपका ओटीपी 4829 है';

void main() {
  group('what an OTP is', () {
    test('keyword within 40 characters of a 4 to 8 digit code', () {
      expect(OtpShield.isOtp(bankOtp), isTrue);
      expect(OtpShield.isOtp(plainOtp), isTrue);
      expect(OtpShield.isOtp(hindiOtp), isTrue);
      expect(OtpShield.isOtp('One-time password: 12345678'), isTrue);
      expect(OtpShield.isOtp('otp 123'), isFalse, reason: '3 digits');
      expect(OtpShield.isOtp('otp 123456789'), isFalse, reason: '9 digits');
      expect(OtpShield.isOtp('Rs 5000 debited from your account'), isFalse);
      expect(OtpShield.isOtp('OTP ${'x' * 39} 4829'), isFalse, reason: '41 characters apart');
      expect(OtpShield.isOtp('OTP ${'x' * 38} 4829'), isTrue, reason: '40 characters apart');
    });
  });

  group('the shield rule', () {
    OtpShieldDecision decide(String sms,
            {TrustLevel level = TrustLevel.looksReal,
            PartyKind party = PartyKind.unsavedPerson,
            int now = 100000,
            int? started = 0,
            int? ended}) =>
        OtpShield.decide(sms: sms, nowMs: now, callStartedAtMs: started, callEndedAtMs: ended, level: level, party: party);

    test('fires on Be careful or Likely scam', () {
      expect(decide(plainOtp, level: TrustLevel.beCareful).fire, isTrue);
      expect(decide(plainOtp, level: TrustLevel.likelyScam, party: PartyKind.savedContact).fire, isTrue);
    });

    test('fires on a call with an Unsaved person when the SMS is financial', () {
      final d = decide(bankOtp);
      expect(d.fire, isTrue);
      expect(d.reason, OtpShieldReason.unsavedFinancial);
      expect(decide(plainOtp).fire, isFalse, reason: 'not financial');
      expect(decide(bankOtp, party: PartyKind.savedContact).fire, isFalse, reason: 'saved and low risk');
    });

    test('delivery, order, parcel and courier codes never fire', () {
      expect(decide(deliveryOtp, level: TrustLevel.likelyScam).fire, isFalse);
      expect(decide('Courier OTP 5521 for your bank card parcel', level: TrustLevel.likelyScam).reason,
          OtpShieldReason.deliveryCode);
    });

    test('only during a call or within 120 s after it', () {
      expect(decide(bankOtp, started: null).fire, isFalse);
      expect(decide(bankOtp, ended: 100000 - 120000).fire, isTrue);
      expect(decide(bankOtp, ended: 100000 - 120001).fire, isFalse);
    });

    test('the decision never holds the code', () {
      for (final d in [decide(bankOtp), decide(deliveryOtp), decide(plainOtp, level: TrustLevel.beCareful)]) {
        expect(d.toString(), isNot(contains('482913')));
        expect(d.toJson().toString(), isNot(contains('4829')));
      }
    });
  });

  group('through a session', () {
    test('fires during a risky call and for 120 s after it, and nothing stores the code', () {
      final h = Harness();
      expect(h.session.onSms(plainOtp).fire, isFalse);
      h.windows(aiLogit, 3);
      expect(h.session.onSms(plainOtp).fire, isTrue);
      h.session.endCall();
      h.clock.advance(const Duration(seconds: 119));
      expect(h.session.onSms(plainOtp).fire, isTrue);
      h.clock.advance(const Duration(seconds: 2));
      expect(h.session.onSms(plainOtp).fire, isFalse);
      final all = h.session.eventLog.map((e) => e.toJson().toString()).join();
      expect(all, isNot(contains('482913')));
      expect(h.log.lines.join(), isNot(contains('482913')));
      expect(h.session.eventLog.where((e) => e.kind == TrustEventKind.otp), hasLength(4));
    });
  });
}
