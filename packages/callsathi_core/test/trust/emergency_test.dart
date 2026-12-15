import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Future<Harness> likelyScam({SmsSendResult result = SmsSendResult.sent, String? contact = '+919800000001'}) async {
  final h = Harness(smsResult: result, contact: contact);
  h.llm.enqueueJson(Harness.answer(signals: [Harness.signal('credential_request', 'OTP bata dijiye')]));
  h.windows(humanLogit, 3);
  h.say('OTP bata dijiye');
  await pumpEventQueue();
  expect(h.level, TrustLevel.likelyScam);
  return h;
}

void main() {
  test('one SMS after Likely scam has held for 5 s, with the top reason and the number', () async {
    final h = await likelyScam();
    h.advance(const Duration(milliseconds: 4900));
    await pumpEventQueue();
    expect(h.sms.sent, isEmpty);
    h.advance(const Duration(milliseconds: 100));
    await pumpEventQueue();
    expect(h.sms.sent, hasLength(1));
    expect(h.sms.sent.single.to, '+919800000001');
    expect(h.sms.sent.single.body,
        'CallSathi: Asha is on a call that looks like a scam (asked for your OTP) with +919812345678. Please call them now.');
  });

  test('once per call', () async {
    final h = await likelyScam();
    for (var i = 0; i < 10; i++) {
      h.advance(const Duration(seconds: 5));
    }
    await pumpEventQueue();
    expect(h.sms.sent, hasLength(1));
  });

  test('an unknown result is logged "Delivery unknown" and never resent', () async {
    final h = await likelyScam(result: SmsSendResult.unknown);
    final alerts = <EmergencyAlert>[];
    h.session.alerts.listen(alerts.add);
    h.advance(const Duration(seconds: 6));
    await pumpEventQueue();
    h.advance(const Duration(seconds: 30));
    await pumpEventQueue();
    expect(h.sms.sent, hasLength(1));
    expect(h.log.lines.where((l) => l.contains('Delivery unknown')), hasLength(1));
    expect(alerts.map((a) => a.result), [null, SmsSendResult.unknown]);
    final events = h.session.eventLog.where((e) => e.kind == TrustEventKind.alert).toList();
    expect(events.map((e) => e.value), ['requested', 'unknown']);
    expect(events.last.detail, {'note': 'Delivery unknown'});
    expect(h.log.lines.join(), isNot(contains('+91')), reason: 'no phone numbers in logs');
  });

  test('never on Be careful', () async {
    final h = Harness();
    h.windows(aiLogit, 3);
    expect(h.level, TrustLevel.beCareful);
    h.advance(const Duration(minutes: 2));
    await pumpEventQueue();
    expect(h.sms.sent, isEmpty);
  });

  test('not if the call ends before 5 s', () async {
    final h = await likelyScam();
    h.advance(const Duration(seconds: 3));
    h.session.endCall();
    h.advance(const Duration(seconds: 10));
    await pumpEventQueue();
    expect(h.sms.sent, isEmpty);
  });

  test('no Emergency contact, no SMS', () async {
    final h = await likelyScam(contact: null);
    h.advance(const Duration(seconds: 10));
    await pumpEventQueue();
    expect(h.sms.sent, isEmpty);
  });
}
