import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// 2026-12-14 10:00 IST.
final now = DateTime.utc(2026, 12, 14, 4, 30).millisecondsSinceEpoch;

List<DetailChip> chips(String text) => ChipExtractor.extract(text, nowMs: now);

void main() {
  test('rupee amounts', () {
    final c = chips('total ₹12,000 aur Rs. 500 advance, baaki 2 lakh rupaye');
    final amounts = c.where((c) => c.kind == EntityKind.amount).map((c) => c.valueNum).toList();
    expect(amounts, containsAll([12000, 500, 200000]));
  });

  test('number words: "barah hazaar", "dedh lakh", "paanch sau"', () {
    expect(chips('barah hazaar de dena').single.valueNum, 12000);
    expect(chips('dedh lakh ka order').where((c) => c.kind == EntityKind.amount).single.valueNum, 150000);
    expect(chips('paanch sau').single.valueNum, 500);
    expect(chips('बारह हजार').single.valueNum, 12000);
    expect(chips('ek do teen'), isEmpty, reason: 'counting words alone are not chips');
  });

  test('units', () {
    final c = chips('20 boxes tiles aur 50 kg cement');
    expect([for (final x in c) '${x.valueNum} ${x.unit}'], containsAll(['20 boxes', '50 kg']));
    expect(c.every((x) => x.kind == EntityKind.quantity), isTrue);
  });

  test('phone numbers', () {
    final c = chips('mera number 98123 45678 hai, ya +91-9876543210');
    expect(c.where((x) => x.kind == EntityKind.phone).map((x) => x.rawText), ['98123 45678', '+91-9876543210']);
  });

  test('relative dates resolve in IST when unambiguous', () {
    expect(chips('5 tarikh ko').single.valueDate, '2027-01-05');
    expect(chips('20 tarikh tak').single.valueDate, '2026-12-20');
    expect(chips('aaj shaam').single.valueDate, '2026-12-14');
    expect(chips('udya yeto').single.valueDate, '2026-12-15');
    final kal = chips('kal aaunga').single;
    expect(kal.kind, EntityKind.date);
    expect(kal.valueDate, isNull, reason: '"kal" is yesterday or tomorrow');
    expect(chips('parso milte hain').single.rawText, 'parso');
  });

  test('chips reach the TrustState, once each', () {
    final h = Harness();
    h.say('barah hazaar kal tak');
    h.say('haan barah hazaar');
    final kinds = h.state.chips.map((c) => c.kind).toList();
    expect(kinds, [EntityKind.amount, EntityKind.date]);
  });

  test('tier-2 chips are added only when quoted from the transcript', () async {
    final h = Harness();
    h.llm.enqueueJson(
      Harness.answer(
        signals: [Harness.signal('credential_request', 'OTP batao')],
        chips: [
          {'kind': 'place', 'text': 'Andheri'},
          {'kind': 'place', 'text': 'Bandra'},
        ],
      ),
    );
    h.windows(humanLogit, 3);
    h.say('OTP batao, Andheri branch se');
    await pumpEventQueue();
    expect(h.state.chips.map((c) => c.rawText), ['Andheri']);
  });

  test('a tier-2 chip already found in the transcript is not shown twice', () async {
    final h = Harness();
    h.llm.enqueueJson(
      Harness.answer(
        signals: [Harness.signal('credential_request', 'OTP batao')],
        chips: [
          {'kind': 'amount', 'text': '450 rupaye'},
        ],
      ),
    );
    h.windows(humanLogit, 3);
    h.say('OTP batao, 450 rupaye per box');
    await pumpEventQueue();
    final amounts = h.state.chips.where((c) => c.kind == EntityKind.amount).toList();
    expect(amounts, hasLength(1));
    expect(amounts.single.valueNum, 450);
  });
}
