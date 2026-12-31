/// "Payment details changed": the business email or phone compromise. A
/// change alone is Be careful; with a second sign the Other party gave
/// (urgency, secrecy, a threat, a new number) it is Likely scam. Sharing
/// payment details for the first time never warns.
library;

import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show digestPromptVersion, scamCategories;
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Set<String> codes(String text) => {for (final h in ScamLexicon.scan(text)) h.category.code};

/// A tier-2 answer with the newer fields.
Map<String, dynamic> answer({
  List<Map<String, dynamic>> signals = const [],
  String scenario = 'payment_change',
  String ask = 'none',
  String askQuote = '',
  List<(String, String)> tactics = const [],
  String confidence = 'medium',
  bool money = false,
}) => {
  ...Harness.answer(signals: signals, money: money),
  'scenario': scenario,
  'ask': {'code': ask, 'quote': askQuote, 'said_by_other_party': true},
  'tactics': [
    for (final (t, q) in tactics) {'tactic': t, 'quote': q, 'said_by_other_party': true},
  ],
  'confidence': confidence,
  'reason': null,
};

const _change = TrustReason(code: 'payment_change', text: 'x', quote: 'account change ho gaya', strong: true);
const _urgency = TrustReason(code: 'urgency', text: 'Rushed you', quote: 'aaj hi bhejo');
const _secrecy = TrustReason(code: 'secrecy', text: 'Asked you to keep it secret', quote: 'kisi ko mat batana');
const _newNumber = TrustReason(code: 'new_number', text: 'x', quote: 'ye mera naya number hai');
const _money = TrustReason(code: 'money_request', text: 'Asked for money', quote: 'paise bhejo');

FusionResult fuse({
  List<TrustReason> confirmedStrong = const [],
  List<TrustReason> unconfirmedStrong = const [],
  Map<ScamCategory, TrustReason> weak = const {},
  Map<ScamCategory, TrustReason> confirmedWeak = const {},
  TrustReason? confirmedMoney,
  List<AskEvidence> asks = const [],
  Map<ScamTactic, TrustReason> tactics = const {},
  PartyKind party = PartyKind.unsavedPerson,
}) => TrustFusion.evaluate(
  FusionInput(
    party: party,
    voiceState: VoiceState.human,
    confirmedStrong: confirmedStrong,
    unconfirmedStrong: unconfirmedStrong,
    weak: {...weak, ...confirmedWeak},
    confirmedWeak: confirmedWeak,
    confirmedMoney: confirmedMoney,
    asks: asks,
    tactics: tactics,
  ),
);

void main() {
  group('lexicon: payment details changed', () {
    final hits = <String, String>{
      'Hinglish: account number change ho gaya': 'Sir, hamara account number change ho gaya hai',
      'Hinglish: naya UPI ID': 'naya UPI ID bhej raha hoon, usme bhejiye',
      'Hinglish: old account closed, into the new one': 'purana account band hai, naye account mein bhejo',
      'Hinglish: badal gaya': 'humara bank account badal gaya hai',
      'English: has changed': 'Our bank account has changed, please pay the new one',
      'English: new bank details': 'I am sending our new bank details, use those from now',
      'English: old account is closed': 'the old account is closed so pay to another account',
      'Hindi: खाता बदल गया': 'हमारा खाता बदल गया है',
      'Hindi: नए खाते में': 'अब नए खाते में पैसे भेजिए',
      'open a payment app first': 'Open PhonePe and send it to the new account number',
      'open PhonePe for a new UPI ID': 'Open PhonePe and send it to the new UPI ID',
      'open GPay for a new UPI ID': 'Open GPay and pay my new UPI ID',
      'Hinglish: PhonePe kholo, new UPI': 'PhonePe kholo, nayi UPI ID pe bhejo',
      'Hinglish: GPay open karo, new UPI': 'GPay open karo, naye UPI pe bhej dijiye',
      'Hindi: फोनपे खोलो, नई यूपीआई': 'फोनपे खोलो, नई यूपीआई पर भेजो',
      'Hinglish: PhonePe kholo, account changed': 'PhonePe kholo, hamara account number change ho gaya hai',
      'Hindi: फोनपे खोलिए, खाता बदल गया': 'फोनपे खोलिए, हमारा खाता बदल गया है',
      'English: open PhonePe, old account closed': 'Open PhonePe, the old account is closed',
      'Hinglish: PhonePe kholo': 'PhonePe kholo, naye account mein bhejo',
      'Hinglish: app opened after': 'naye account mein bhejo, PhonePe kholo',
      'Hinglish: GPay open karo': 'GPay open karo aur naye account mein bhej do',
      'Hinglish: Google Pay open karo': 'Google Pay open karo, new UPI ID bhej raha hoon',
      'English: open the payment app': 'Open the payment app and send it to the new account',
      'Hindi: फोनपे खोलो': 'फोनपे खोलो और नए खाते में पैसे भेजो',
      'Hinglish: account no change ho gaya': 'hamara account no change ho gaya hai',
      'English: account no. has changed': 'our bank account no. has changed',
      'Hinglish: account no badal gaya': 'mera account no badal gaya hai',
      'English: account no. changed': 'bank account no. changed from today',
      'Hinglish: change ho gaya na tag question': 'account change ho gaya na, isliye naye mein bhejo',
      'Hinglish: change ho gaya nahi to otherwise': 'account change ho gaya nahi to payment ruk jayega',
      'Hinglish: change ho gaya, purana nahi chalega': 'account change ho gaya, purana nahi chalega',
      'Hinglish: badal gaya purana nahi chalega': 'hamara account badal gaya purana nahi chalega',
      'Hinglish: naya account nahi mila kya': 'naya account nahi mila kya aapko, usme bhejo',
      'Hinglish: naya UPI nahi aaya': 'naya UPI nahi aaya WhatsApp pe, check karo',
      'Hinglish: purane mein mat, naye mein': 'purane account mein mat bhejo, naye account mein bhejo',
      'Hindi: पुराने खाते में मत भेजो': 'पुराने खाते में मत भेजो, नए खाते में भेजो',
      'Hindi: खाता बदल गया नहीं तो': 'हमारा खाता बदल गया नहीं तो पेमेंट रुक जाएगा',
      'Hindi: नया अकाउंट नहीं मिला': 'नया अकाउंट नहीं मिला क्या, उसमें पैसे भेजो',
      'English: changed, never pay old': 'our bank account has changed, never pay the old one',
      'English: old account not working': 'the old account is not working, send to the new account',
      'Hinglish: first denied, second hits': 'naya account nahi hai, dusre account mein bhejo',
      'Hindi: खाता बदल गया है ना': 'खाता बदल गया है ना, इसी में भेज दो',
    };
    hits.forEach((name, text) {
      test(name, () => expect(codes(text), contains('payment_change'), reason: text));
    });

    test('the supplier\'s old account closing is not a threat to the User\'s', () {
      expect(codes('purana account band hai, naye account mein bhejo'), isNot(contains('account_block')));
    });

    test('overpayment: "paid extra by mistake, send it back"', () {
      expect(codes('galti se zyada payment ho gaya, wapas bhej do'), contains('overpayment_refund'));
      expect(codes('I paid you extra by mistake, please send it back'), contains('overpayment_refund'));
      expect(codes('गलती से ज़्यादा पैसे चले गए, वापस कर दीजिए'), contains('overpayment_refund'));
    });

    test('a new number, the boss, pay today', () {
      expect(codes('ye mera naya number hai'), contains('new_number'));
      expect(codes('new number, boss here, urgent transfer'), containsAll(['new_number', 'authority', 'urgency']));
      expect(codes('aaj hi bhej do please'), contains('urgency'));
      expect(codes('मेरा नंबर बदल गया है'), contains('new_number'));
    });

    test('is a strong hit (tier 2 checks who said it) and stays out of the timeout fallback', () {
      expect(ScamCategory.paymentChange.strong, isTrue);
      expect(ScamCategory.overpaymentRefund.strong, isTrue);
      expect(ScamCategory.newNumber.strong, isFalse);
      expect(ScamTaxonomy.fallbackCodes, isNot(contains('payment_change')));
      expect(ScamTaxonomy.fallbackCodes, isNot(contains('overpayment_refund')));
    });
  });

  group('lexicon: normal invoice and payment talk never matches', () {
    final misses = <String, String>{
      'first-time account number': 'Mera account number note kar lijiye, IFSC bhi bhej raha hoon',
      'is account mein bhejo, nothing changed': 'invoice ka payment is account mein bhejo',
      'UPI for an invoice': 'Invoice bhej diya hai, payment UPI pe kar dena',
      'English invoice': 'Please pay the invoice to our account, the details are on the bill',
      'change as loose money': 'change nahi hai, UPI kar do',
      'paying from another account of one\'s own': 'main dusre account se bhej dunga',
      'a bank selling a new account': 'Aap naya account kholiye, zero balance hai',
      'a bank: open a new account': 'Open a new bank account with us today',
      'a bank: open kar lijiye': 'Sir naya account open kar lijiye, koi charge nahi',
      'a bank: the verb at the end': 'Aap naya account humare bank mein khol sakte hain',
      'a bank: खाता खोलिए': 'आप नया खाता खोलिए, ब्याज ज़्यादा मिलेगा',
      'a bank: opening charges changed': 'account opening charges changed from today',
      'a bank: zero balance in the new account': 'Account khol lijiye, naye account mein zero balance rahega',
      'a bank: bonus in the new account': 'Open an account today and get 500 rupees in the new account',
      'a bank: interest in the new account': 'Aaj hi open karwaiye, naye account mein 7 percent interest milega',
      'a bank: नया खाता खोलिए, नए खाते में': 'नया खाता खोलिए, नए खाते में 500 रुपये मिलेंगे',
      'a bank: open our app to open an account': 'Open our app to open a new bank account today',
      'a bank: open an account, GPay works': 'Account open karwaiye, GPay aur PhonePe chalega',
      'a bank: a Paytm account': 'Paytm account kholiye, naye account mein 500 cashback milega',
      'a bank: open a Paytm account': 'Open a Paytm account and get 500 in the new account',
      'a bank: फोनपे खाता': 'फोनपे खाता खोलिए, नए खाते में 500 रुपये मिलेंगे',
      'a bank: open on PhonePe': 'Open an account on PhonePe, get a bonus in the new account',
      'a bank: PhonePe se khol lijiye': 'PhonePe se khol lijiye, naye account mein 7 percent interest milega',
      'something else changed': 'Delivery date changed, account details same hain',
      'has not changed': 'no, our bank account has not changed',
      'Hinglish: change hua nahi hai': 'hamara account number change hua nahi hai',
      'Hinglish: change hua hi nahi': 'account number change hua hi nahi hai',
      'Hinglish: koi naya account nahi hai': 'hamara koi naya account nahi hai, purane mein hi bhejo',
      'Hindi: खाता बदल गया नहीं है': 'हमारा खाता बदल गया नहीं है',
      'Hindi: कोई नया खाता नहीं है': 'हमारा कोई नया खाता नहीं है, पुराने में ही भेजो',
      'Hindi: कोई नई यूपीआई आईडी नहीं है': 'कोई नई यूपीआई आईडी नहीं है',
      'Hinglish: purana account band nahi hua': 'purana account band nahi hua hai',
      'Hindi: पुराना खाता बंद नहीं हुआ': 'पुराना खाता बंद नहीं हुआ है',
      'English: account no. has not changed': 'our bank account no. has not changed',
      'Hinglish: account no change hua nahi': 'hamara account no change hua nahi hai',
      'Hinglish: account no nahi badla': 'hamara account no nahi badla hai',
      'English: no change in account no.': 'there is no change in our bank account no.',
      'Hinglish: account no first-time share': 'mera account no note kar lijiye',
      'English: invoice with account no': 'please send the payment to our account no 12345',
      'Hinglish: account no wahi hai': 'hamara account no wahi hai, kuch nahi badla',
      'Hinglish: account no same hai': 'account no same hai, purane pe hi bhejo',
      'Hindi: अकाउंट नंबर बदला नहीं है': 'हमारा अकाउंट नंबर बदला नहीं है, वही है',
      'Hindi: खाता नंबर लिख लीजिए': 'मेरा खाता नंबर लिख लीजिए, यूपीआई भी भेज रहा हूँ',
      'a new order': 'new order ka payment hamare account mein kar dena',
      'a refund for a return, no mistake': 'maal wapas bhej diya, refund kab aayega',
    };
    misses.forEach((name, text) {
      test(name, () {
        final c = codes(text);
        expect(c, isNot(contains('payment_change')), reason: text);
        expect(c, isNot(contains('overpayment_refund')), reason: text);
      });
    });
  });

  group('fusion levels', () {
    test('a change the Other party said, alone: Be careful', () {
      final r = fuse(confirmedStrong: [_change]);
      expect(r.level, TrustLevel.beCareful);
      expect(r.reasons.first.code, 'payment_change');
    });

    test('a change tier 2 could not confirm: Be careful', () {
      expect(fuse(unconfirmedStrong: [_change]).level, TrustLevel.beCareful);
    });

    test('change + urgency: Likely scam', () {
      final r = fuse(confirmedStrong: [_change], confirmedWeak: {ScamCategory.urgency: _urgency});
      expect(r.level, TrustLevel.likelyScam);
      expect(r.reasons.map((x) => x.code), containsAll(['payment_change', 'urgency']));
    });

    test('change + secrecy: Likely scam', () {
      expect(
        fuse(confirmedStrong: [_change], confirmedWeak: {ScamCategory.secrecy: _secrecy}).level,
        TrustLevel.likelyScam,
      );
    });

    test('change + a new number claiming a known identity: Likely scam', () {
      expect(
        fuse(confirmedStrong: [_change], confirmedWeak: {ScamCategory.newNumber: _newNumber}).level,
        TrustLevel.likelyScam,
      );
    });

    test('change + a pressure tactic (pay today, keep quiet, threat): Likely scam', () {
      for (final t in [ScamTactic.urgency, ScamTactic.secrecyIsolation, ScamTactic.threat]) {
        final reason = TrustReason(code: t.reasonCode, text: t.reasonText, quote: 'q');
        expect(fuse(confirmedStrong: [_change], tactics: {t: reason}).level, TrustLevel.likelyScam, reason: t.code);
      }
    });

    test('a "payment push" alone is not a second sign: every change asks to pay', () {
      const push = TrustReason(code: 'tactic_payment_push', text: 'Pushed you to pay', quote: 'is account mein bhejo');
      expect(fuse(confirmedStrong: [_change], tactics: {ScamTactic.paymentPush: push}).level, TrustLevel.beCareful);
    });

    test('urgency heard only by the lexicon (maybe the User\'s own words) is not enough', () {
      expect(fuse(confirmedStrong: [_change], weak: {ScamCategory.urgency: _urgency}).level, TrustLevel.beCareful);
    });

    test('the boss on a new number asking for money: Be careful, Likely scam with urgency', () {
      expect(
        fuse(confirmedWeak: {ScamCategory.newNumber: _newNumber}, confirmedMoney: _money).level,
        TrustLevel.beCareful,
      );
      expect(
        fuse(
          confirmedWeak: {ScamCategory.newNumber: _newNumber, ScamCategory.urgency: _urgency},
          confirmedMoney: _money,
        ).level,
        TrustLevel.likelyScam,
      );
    });

    test('overpayment refund follows the same rule', () {
      const refund = TrustReason(code: 'overpayment_refund', text: 'x', quote: 'wapas bhejo', strong: true);
      expect(fuse(confirmedStrong: [refund]).level, TrustLevel.beCareful);
      expect(
        fuse(confirmedStrong: [refund], confirmedWeak: {ScamCategory.urgency: _urgency}).level,
        TrustLevel.likelyScam,
      );
    });

    AskEvidence send({String scenario = 'payment_change'}) => AskEvidence(
      ask: ScamAsk.transferMoney,
      quote: 'naye account mein bhejo',
      saidByOtherParty: true,
      quoteFound: true,
      scenario: ScamScenario.fromCode(scenario)!,
      confidence: ScamConfidence.high,
    );

    test('a high-confidence "send it to the new account" ask alone stays Be careful', () {
      final r = fuse(asks: [send()]);
      expect(r.level, TrustLevel.beCareful);
      expect(r.reasons.map((x) => x.code), contains('ask_transfer_money'));
    });

    test('the same ask with a second sign is Likely scam', () {
      expect(fuse(asks: [send()], confirmedWeak: {ScamCategory.urgency: _urgency}).level, TrustLevel.likelyScam);
      expect(fuse(asks: [send()], confirmedWeak: {ScamCategory.newNumber: _newNumber}).level, TrustLevel.likelyScam);
      expect(
        fuse(
          asks: [send()],
          confirmedWeak: {ScamCategory.newNumber: _newNumber},
          confirmedMoney: _money,
        ).level,
        TrustLevel.likelyScam,
      );
      const threat = TrustReason(code: 'tactic_threat', text: 'Threatened you', quote: 'q');
      expect(fuse(asks: [send()], tactics: {ScamTactic.threat: threat}).level, TrustLevel.likelyScam);
    });

    test('new number counts as a second sign for a payment-change ask only when attributed and confirmed', () {
      expect(fuse(asks: [send()], weak: {ScamCategory.newNumber: _newNumber}).level, TrustLevel.beCareful);
      const lowAsk = AskEvidence(
        ask: ScamAsk.transferMoney,
        quote: 'naye account mein bhejo',
        saidByOtherParty: true,
        quoteFound: true,
        scenario: ScamScenario.paymentChange,
        confidence: ScamConfidence.low,
      );
      expect(
        fuse(asks: [lowAsk], confirmedWeak: {ScamCategory.newNumber: _newNumber}, confirmedMoney: _money).level,
        TrustLevel.beCareful,
      );
    });

    test('other known stories are unchanged: a known story with a money ask is Likely scam', () {
      expect(fuse(asks: [send(scenario: 'digital_arrest')]).level, TrustLevel.likelyScam);
    });
  });

  group('live session', () {
    Future<Harness> run(List<String> lines, List<Map<String, dynamic>> answers) async {
      final h = Harness();
      for (final a in answers) {
        h.llm.enqueueJson(a);
      }
      h.windows(humanLogit, 3);
      for (final l in lines) {
        h.say(l);
        await pumpEventQueue();
      }
      h.advance(const Duration(seconds: 1));
      return h;
    }

    test('a known supplier says the account changed: Be careful, with the quote', () async {
      const line = 'Ramesh bol raha hoon, hamara account number change ho gaya hai';
      final h = await run(
        [line],
        [
          answer(
            signals: [Harness.signal('payment_change', line)],
            ask: 'transfer_money',
            askQuote: line,
            money: true,
          ),
        ],
      );
      expect(h.level, TrustLevel.beCareful);
      expect(h.codes, contains('payment_change'));
      expect(h.state.reasons.firstWhere((r) => r.code == 'payment_change').quote, isNotNull);
      expect(h.sms.sent, isEmpty);
    });

    test('change + "aaj hi bhejo" the Other party said: Likely scam', () async {
      const a = 'hamara account number change ho gaya hai';
      const b = 'aaj hi bhej do, urgent hai';
      final h = await run(
        [b, a],
        [
          answer(
            signals: [Harness.signal('payment_change', a), Harness.signal('urgency', b)],
            ask: 'transfer_money',
            askQuote: b,
            money: true,
            tactics: [('urgency', b)],
          ),
        ],
      );
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes, containsAll(['payment_change', 'urgency']));
    });

    test('urgency heard after the change asks tier 2 again, and then rises', () async {
      const a = 'naya UPI ID bhej raha hoon, usme bhejiye';
      const b = 'aaj hi bhej do please';
      final h = await run(
        [a, 'theek hai', b],
        [
          answer(signals: [Harness.signal('payment_change', a)]),
          answer(signals: [Harness.signal('payment_change', a), Harness.signal('urgency', b)]),
        ],
      );
      expect(h.llm.requests, hasLength(2), reason: 'the urgency line was checked');
      expect(h.level, TrustLevel.likelyScam);
    });

    test('the User\'s own "aaj hi bhej dunga" does not raise it', () async {
      const a = 'hamara account number change ho gaya hai';
      const b = 'theek hai, aaj hi bhejna hai na, bhej dunga';
      final h = await run(
        [a, b],
        [
          answer(signals: [Harness.signal('payment_change', a)]),
          answer(
            signals: [Harness.signal('payment_change', a), Harness.signal('urgency', b, byOther: false)],
          ),
        ],
      );
      expect(h.level, TrustLevel.beCareful);
    });

    test('no answer from tier 2: two change lines stay Be careful', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('hamara account number change ho gaya hai');
      h.say('naye account mein bhejo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.beCareful);
    });

    test('a normal invoice call is never warned', () async {
      final h = Harness();
      h.windows(humanLogit, 3);
      h.say('invoice bhej diya hai, payment UPI pe kar dena');
      h.say('mera account number note kar lijiye');
      await pumpEventQueue();
      h.advance(const Duration(seconds: 1));
      expect(h.llm.requests, isEmpty);
      expect(h.level, TrustLevel.looksReal);
    });
  });

  group('tier 2 and the digest', () {
    test('the confirmer parses the story, the new signals and the ask', () {
      const t = 'ye mera naya number hai. account change ho gaya hai, naye account mein bhejo';
      final c = ScamConfirmer.parse(
        answer(
          signals: [
            Harness.signal('new_number', 'ye mera naya number hai'),
            Harness.signal('payment_change', 'account change ho gaya hai'),
            Harness.signal('overpayment_refund', 'nope not in text'),
          ],
          ask: 'transfer_money',
          askQuote: 'naye account mein bhejo',
        ),
        transcript: t,
      );
      expect(c.scenario, ScamScenario.paymentChange);
      expect(c.byOtherParty.map((s) => s.categoryCode), ['new_number', 'payment_change']);
      expect(c.ask!.ask, ScamAsk.transferMoney);
      expect(c.ask!.attributed, isTrue);
      final hit = ScamLexicon.scan('account change ho gaya hai').single;
      expect(c.confirms(hit), isTrue);
    });

    test('the schema and prompt carry the new codes and the first-time sharing guard', () {
      expect(ScamConfirmer.categories, containsAll(['payment_change', 'overpayment_refund', 'new_number']));
      expect(ScamConfirmer.scenarioCodes, contains('payment_change'));
      final p = ScamConfirmer.systemPrompt('Asha');
      expect(p, contains('payment_change'));
      expect(p, contains('no word that it changed'));
    });

    test('the digest reports the same story code; old Calls are not run again', () {
      expect(scamCategories, contains('payment_change'));
      expect(scamCategories, ScamTaxonomy.digestCodes);
      expect(digestPromptVersion, 2);
    });

    test('User copy: plain, no em dashes, never "fake"', () {
      for (final text in [
        ScamCategory.paymentChange.reasonText,
        ScamCategory.overpaymentRefund.reasonText,
        ScamCategory.newNumber.reasonText,
        ScamScenario.paymentChange.reasonText,
      ]) {
        expect(text.contains('\u2014'), isFalse, reason: text);
        expect(text.toLowerCase().contains('fake'), isFalse, reason: text);
      }
    });

    test('the call-back action covers these reasons', () {
      expect(ScamTaxonomy.callBackCodes, containsAll(['payment_change', 'overpayment_refund', 'new_number']));
    });
  });
}
