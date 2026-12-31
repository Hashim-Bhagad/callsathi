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

  test('a word after "₹500" that only starts like a multiplier is not one', () {
    (String, num?) amount(String text) {
      final c = chips(text).firstWhere((c) => c.kind == EntityKind.amount);
      return (c.rawText, c.valueNum);
    }

    for (final (text, raw, value) in [
      ('₹500 kal dena', '₹500', 500),
      ('₹62 kg', '₹62', 62),
      ('₹62kg', '₹62', 62),
      ('₹12,000 ka order', '₹12,000', 12000),
      ('₹5000 credit', '₹5000', 5000),
      ('Rs. 300 kilo', 'Rs. 300', 300),
      ('₹12k2', '₹12', 12),
      ('₹12k ka order', '₹12k', 12000),
      ('₹12 K', '₹12 K', 12000),
      ('₹2 cr.', '₹2 cr', 20000000),
      ('₹5 lakh', '₹5 lakh', 500000),
      ('₹5 lakhs', '₹5 lakhs', 500000),
      ('₹3 crores mein', '₹3 crores', 30000000),
      ('₹5 हजार का', '₹5 हजार', 5000),
      ('5 lakh rupaye', '5 lakh rupaye', 500000),
      ('1 lakh 20 hazaar rupaye', '1 lakh 20 hazaar rupaye', 120000),
      ('total 5 lakh 20 hazaar rupaye', '5 lakh 20 hazaar rupaye', 520000),
      ('1 लाख 20 हजार रुपये', '1 लाख 20 हजार रुपये', 120000),
      ('₹5 lakh 20 hazaar', '₹5 lakh 20 hazaar', 520000),
      ('₹5 lakh 50 hazaar', '₹5 lakh 50 hazaar', 550000),
      ('₹5 thousand', '₹5 thousand', 5000),
      ('₹2 करोड़ का', '₹2 करोड़', 20000000),
    ]) {
      expect(amount(text), (raw, value), reason: text);
    }
  });

  List<(String, num?)> spoken(String text) => [
    for (final c in chips(text))
      if (c.kind == EntityKind.amount) (c.rawText, c.valueNum),
  ];

  test('a spoken amount is read whole, or not at all', () {
    for (final (text, raw, value) in [
      ('rate saadhe teen hazaar hai', 'saadhe teen hazaar', 3500),
      ('sava sau', 'sava sau', 125),
      ('paune do lakh', 'paune do lakh', 175000),
      ('ek lakh saath hazaar ka order', 'ek lakh saath hazaar', 160000),
      ('ek lakh, saath hazaar', 'ek lakh, saath hazaar', 160000),
      ('ek lakh pachpan hazaar', 'ek lakh pachpan hazaar', 155000),
      ('ek lakh saadhe teen hazaar', 'ek lakh saadhe teen hazaar', 103500),
      ('ek lakh sixty thousand', 'ek lakh sixty thousand', 160000),
      ('one lakh pachas hazaar', 'one lakh pachas hazaar', 150000),
      ('paanch sau saath rupaye', 'paanch sau saath', 560),
      ('एक लाख साठ हजार', 'एक लाख साठ हजार', 160000),
      ('एक लाख सत्तर हजार', 'एक लाख सत्तर हजार', 170000),
      ('एक लाख पैंतीस हजार का order', 'एक लाख पैंतीस हजार', 135000),
      ('एक लाख पचपन हजार', 'एक लाख पचपन हजार', 155000),
      ('सत्तर हजार पांच सौ', 'सत्तर हजार पांच सौ', 70500),
      ('ग्यारह हजार पांच सौ', 'ग्यारह हजार पांच सौ', 11500),
      ('डेढ़ लाख', 'डेढ़ लाख', 150000),
      ('साढ़े पच्चीस हजार', 'साढ़े पच्चीस हजार', 25500),
    ]) {
      expect(spoken(text), [(raw, value)], reason: text);
    }
    for (final broken in [
      'das bees hazaar',
      'total saath hazaar paanch sau',
      'saath lakh pachas hazaar',
      'do lakh 50 hazaar',
      'ek lakh pannas hazaar',
      'kuch hazaar paanch sau',
      'paanch sau chhe sau',
      'aath sau ninyanaway rupaye',
      'एक हजार पाचशे रुपये',
      'पाच हजार पन्नास रुपये',
      'ek lakh pachas',
      'paanch hazaar 500 rupaye',
      'paanch lakh 50 hazaar rupaye',
      '₹5 lakh pachas hazaar',
      '5 lakh pachas hazaar',
      '₹2-3 lakh',
      '₹2 se 3 lakh',
      'bhada do teen hazaar lagega',
      'char paanch sau rupaye',
      'ek ek hazaar',
      'rate do teen sau rupaye kilo',
      '12 hazaar 500 rupaye',
      '₹12 hazaar 500',
      '₹12 hazaar 500 rupaye',
      'barah hazaar das bori ka',
      'paanch sau dollar',
    ]) {
      expect(spoken(broken), isEmpty, reason: broken);
    }
  });

  test('words around a spoken amount stay out of it', () {
    for (final (text, raw, value) in [
      ('uske saath paanch sau', 'paanch sau', 500),
      ('do hazaar saath mein bhejo', 'do hazaar', 2000),
      ('paanch sau tin bhejo', 'paanch sau', 500),
      ('do hazaar one time', 'do hazaar', 2000),
      ('paanch hazaar ten days mein', 'paanch hazaar', 5000),
      ('do hazaar two boxes', 'do hazaar', 2000),
      ('mujhe paanch hazaar do', 'paanch hazaar', 5000),
      ('पांच हजार दो', 'पांच हजार', 5000),
      ('ek sau do rupaye', 'ek sau do', 102),
      ('paanch hazaar das din mein', 'paanch hazaar', 5000),
      ('paanch hazaar ek baar mein de dena', 'paanch hazaar', 5000),
      ('barah hazaar do bori ka', 'barah hazaar', 12000),
      ('teen sau ek kilo', 'teen sau', 300),
      ('gyarah sau ek', 'gyarah sau ek', 1101),
      ('paanch sau ek mein de do', 'paanch sau ek', 501),
      ('paanch sau ek rupaye', 'paanch sau ek', 501),
      ('teen hazaar paanch sau bori ka', 'teen hazaar paanch sau', 3500),
      ('do sau pachas kilo', 'do sau pachas', 250),
      ('₹12 hazaar 500 bags ka', '₹12 hazaar', 12000),
      ('₹12 hazaar, 500 baad mein', '₹12 hazaar', 12000),
      ('do hazaar bais tarikh ko', 'do hazaar', 2000),
      ('पांच हजार तीन दिन में', 'पांच हजार', 5000),
      ('paanch hazaar advance bhejo', 'paanch hazaar', 5000),
      ('do hazaar pachas rupaye', 'do hazaar pachas', 2050),
      ('do hazaar saadhe gyarah baje', 'do hazaar', 2000),
      ('do hazaar. Bais tarikh ko', 'do hazaar', 2000),
      ('barah hazaar, paanch sau', 'barah hazaar, paanch sau', 12500),
      ('hazaar baar paanch sau', 'paanch sau', 500),
      ('sau pachas nahi, do sau', 'do sau', 200),
      ('che sau', 'che sau', 600),
      ('paanch sau che', 'paanch sau', 500),
      ('नौ सौ', 'नौ सौ', 900),
    ]) {
      expect(spoken(text).first, (raw, value), reason: text);
    }
    expect(spoken('do hazaar aur paanch sau'), [('do hazaar', 2000), ('paanch sau', 500)]);
    expect(spoken('do hazaar. Paanch sau'), [('do hazaar', 2000), ('Paanch sau', 500)]);
    for (final text in ['one hundred percent', 'two thousand pieces', 'saadhe paanch baje', 'Raju ke saath hazaar baar']) {
      expect(spoken(text), isEmpty, reason: text);
    }
  });

  test('units', () {
    final c = chips('20 boxes tiles aur 50 kg cement');
    expect([for (final x in c) '${x.valueNum} ${x.unit}'], containsAll(['20 boxes', '50 kg']));
    expect(c.every((x) => x.kind == EntityKind.quantity), isTrue);

    final withCommas = chips('1,200 boxes chahiye, 2,500 kg cement aur 5,000 kg steel');
    expect(
      [for (final x in withCommas) (x.rawText, x.valueNum, x.unit)],
      [('1,200 boxes', 1200, 'boxes'), ('2,500 kg', 2500, 'kg'), ('5,000 kg', 5000, 'kg')],
    );
    expect(chips('1,20,000 kg').single.valueNum, 120000);
    expect(chips('cement,20 bags').single.rawText, '20 bags');
    expect(chips('10,20 boxes'), isEmpty, reason: '10 or 20');
  });

  test('phone numbers', () {
    final c = chips('mera number 98123 45678 hai, ya +91-9876543210');
    expect(c.where((x) => x.kind == EntityKind.phone).map((x) => x.rawText), ['98123 45678', '+91-9876543210']);
  });

  test('relative dates resolve in IST when unambiguous', () {
    expect(chips('5 tarikh ko').single.valueDate, '2027-01-05');
    expect(chips('20 tarikh tak').single.valueDate, '2026-12-20');
  });

  test('"31 tarikh" is the next month that has a 31st', () {
    String? day(String s, DateTime now) =>
        ChipExtractor.extract(s, nowMs: now.millisecondsSinceEpoch).singleWhere((c) => c.kind == EntityKind.date).valueDate;
    final sep = DateTime.utc(2026, 9, 5, 6), feb = DateTime.utc(2027, 2, 10, 6);
    for (final (s, now, date) in [
      ('31 tarikh ko dunga', sep, '2026-10-31'),
      ('31 तारीख को दूंगा', sep, '2026-10-31'),
      ('30 tarikh ko dunga', feb, '2027-03-30'),
      ('29 tarikh ko dunga', feb, '2027-03-29'),
      ('30 tarikh ko dunga', sep, '2026-09-30'),
      ('28 tarikh ko dunga', feb, '2027-02-28'),
      ('5 tarikh ko dunga', sep, '2026-09-05'),
      ('4 tarikh ko dunga', sep, '2026-10-04'),
      ('4 तारीख को दूंगा', sep, '2026-10-04'),
      ('1 tarikh tak', feb, '2027-03-01'),
      ('10 tareekh ko', feb, '2027-02-10'),
      ('31 tarikh ko', DateTime.utc(2026, 12, 31, 6), '2026-12-31'),
      ('5 tarikh ko', DateTime.utc(2026, 12, 31, 6), '2027-01-05'),
      ('45 tarikh ko', sep, null),
      ('0 tarikh ko', sep, null),
    ]) {
      expect(day(s, now), date, reason: '$s on $now');
    }
    expect(chips('aaj shaam').single.valueDate, '2026-12-14');
    expect(chips('udya yeto').single.valueDate, '2026-12-15');
    final dayAfter = chips('I will deliver day after tomorrow').single;
    expect(dayAfter.kind, EntityKind.date);
    expect(dayAfter.rawText, 'day after tomorrow');
    expect(dayAfter.valueDate, '2026-12-16');
    expect(chips('நாளை மறுநாள்').single.valueDate, '2026-12-16');
    expect(chips('Monday after tomorrow').single.valueDate, '2026-12-15');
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
