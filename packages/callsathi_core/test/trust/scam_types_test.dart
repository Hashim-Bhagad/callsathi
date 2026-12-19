// The live check across every common Indian phone-scam type: what the
// caller wants the User to do (ask), the story (scenario) and the pressure
// (tactics). Each case scripts the tier-2 answer a good model should give
// for its transcript, so these pin the parser, fusion and session rules,
// not the prompt (that is judged against real model answers separately).
import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show digestPromptVersion, scamCategories;
import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A tier-2 answer with the newer fields.
Map<String, dynamic> rich({
  String scenario = 'unknown',
  String ask = 'none',
  String askQuote = '',
  bool askByOther = true,
  List<(String, String)> tactics = const [],
  bool tacticsByOther = true,
  String confidence = 'high',
  String? reason,
  List<Map<String, dynamic>> signals = const [],
  bool money = false,
  bool credential = false,
}) => {
  ...Harness.answer(signals: signals, money: money, credential: credential),
  'scenario': scenario,
  'ask': {'code': ask, 'quote': askQuote, 'said_by_other_party': askByOther},
  'tactics': [
    for (final (t, q) in tactics) {'tactic': t, 'quote': q, 'said_by_other_party': tacticsByOther},
  ],
  'confidence': confidence,
  'reason': reason,
};

class Case {
  const Case(this.name, this.lines, this.answer, this.level, {this.askCode, this.text});
  final String name;
  final List<String> lines;
  final Map<String, dynamic> answer;

  /// The level shown; null = anything but Likely scam.
  final TrustLevel? level;

  /// The reason code of the ask on screen, e.g. `ask_pay_fee`.
  final String? askCode;

  /// The ask's reason text on screen.
  final String? text;
}

/// Runs [lines] on a call with an Unsaved person whose voice reads human,
/// answering every tier-2 request with [answer]: a strong lexicon hit asks
/// at once, otherwise the 20 s periodic check does.
Future<Harness> run(List<String> lines, Map<String, dynamic> answer) async {
  final h = Harness(periodic: true);
  for (var i = 0; i < 4; i++) {
    h.llm.enqueueJson(answer);
  }
  h.windows(humanLogit, 3);
  for (final l in lines) {
    h.say(l);
  }
  await pumpEventQueue();
  h.advance(const Duration(seconds: 20));
  await pumpEventQueue();
  h.advance(const Duration(seconds: 1));
  return h;
}

const _likely = TrustLevel.likelyScam;
const _careful = TrustLevel.beCareful;
const _real = TrustLevel.looksReal;

final scams = <Case>[
  Case(
    'digital arrest, Hinglish: transfer for verification',
    ['Main CBI officer bol raha hoon', 'aapke naam pe money laundering case hai', 'verification ke liye paisa RBI account mein transfer kariye'],
    rich(
      scenario: 'digital_arrest',
      ask: 'transfer_money',
      askQuote: 'verification ke liye paisa RBI account mein transfer kariye',
      tactics: [('authority', 'Main CBI officer bol raha hoon'), ('threat', 'aapke naam pe money laundering case hai')],
    ),
    _likely,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'digital arrest, Hindi script: stay on the call, tell no one',
    ['मैं मुंबई पुलिस से बोल रहा हूँ', 'आपके खिलाफ अरेस्ट वारंट है', 'कॉल मत काटिए और किसी को मत बताइए'],
    rich(
      scenario: 'digital_arrest',
      ask: 'stay_on_call',
      askQuote: 'कॉल मत काटिए और किसी को मत बताइए',
      tactics: [('threat', 'आपके खिलाफ अरेस्ट वारंट है')],
    ),
    _likely,
    askCode: 'ask_stay_on_call',
  ),
  Case(
    'courier customs, English: clearance fee (amount masked)',
    ['This is FedEx, a parcel in your name has drugs', 'customs will file a case', 'pay the clearance fee of 15000 now'],
    rich(
      scenario: 'courier_customs',
      ask: 'pay_fee',
      askQuote: 'pay the clearance fee of ##### now',
      tactics: [('threat', 'customs will file a case')],
    ),
    _likely,
    askCode: 'ask_pay_fee',
  ),
  Case(
    'KYC, Hinglish: the OTP',
    ['aapka KYC aaj expire ho raha hai', 'jo OTP aaya hai woh bata dijiye'],
    rich(scenario: 'kyc_bank', ask: 'share_credential', askQuote: 'jo OTP aaya hai woh bata dijiye', confidence: 'medium'),
    _likely,
    askCode: 'ask_share_credential',
  ),
  Case(
    'KYC, Tamil: the OTP',
    ['உங்க KYC update பண்ணணும்', 'வந்த OTP சொல்லுங்க'],
    rich(scenario: 'kyc_bank', ask: 'share_credential', askQuote: 'வந்த OTP சொல்லுங்க'),
    _likely,
    askCode: 'ask_share_credential',
  ),
  Case(
    'SIM swap, English: approve the eSIM',
    ['your SIM will be deactivated in two hours', 'reply to the SMS to approve the eSIM upgrade'],
    rich(scenario: 'sim_swap', ask: 'approve_sim_change', askQuote: 'reply to the SMS to approve the eSIM upgrade'),
    _likely,
    askCode: 'ask_approve_sim_change',
  ),
  Case(
    'UPI collect, Hinglish: accept and enter the PIN',
    ['maine aapko galti se paise bhej diye', 'request accept karke UPI PIN daal dijiye'],
    rich(scenario: 'upi_collect', ask: 'approve_collect', askQuote: 'request accept karke UPI PIN daal dijiye'),
    _likely,
    askCode: 'ask_approve_collect',
  ),
  Case(
    'UPI collect, English: scan the QR',
    ['scan this QR code to receive your refund'],
    rich(scenario: 'upi_collect', ask: 'approve_collect', askQuote: 'scan this QR code to receive your refund'),
    _likely,
    askCode: 'ask_approve_collect',
  ),
  Case(
    'remote access, English: AnyDesk',
    ['I am calling from computer support', 'please install AnyDesk and read me the number'],
    rich(scenario: 'remote_access', ask: 'install_app', askQuote: 'please install AnyDesk and read me the number'),
    _likely,
    askCode: 'ask_install_app',
  ),
  Case(
    'APK link, Hinglish: install the file',
    ['WhatsApp pe ek file bheji hai', 'use install karo, bill update ho jayega'],
    rich(scenario: 'malicious_apk_link', ask: 'install_app', askQuote: 'use install karo, bill update ho jayega'),
    _likely,
    askCode: 'ask_install_app',
  ),
  Case(
    'customer care, English: refund app',
    ['I am from customer care about your refund', 'download this app to get the refund'],
    rich(scenario: 'customer_care', ask: 'install_app', askQuote: 'download this app to get the refund'),
    _likely,
    askCode: 'ask_install_app',
  ),
  Case(
    'job task, English: internship fee, with the model reason',
    ['you are selected for the internship', 'pay the registration fee today to confirm your seat'],
    rich(
      scenario: 'job_task',
      ask: 'pay_fee',
      askQuote: 'pay the registration fee today to confirm your seat',
      reason: 'Asked you to pay for an internship',
    ),
    _likely,
    askCode: 'ask_pay_fee',
    text: 'Asked you to pay for an internship',
  ),
  Case(
    'job task, Hinglish: deposit for the next task',
    ['video like karo aur paise kamao', 'next task ke liye deposit karna hoga'],
    rich(scenario: 'job_task', ask: 'pay_fee', askQuote: 'next task ke liye deposit karna hoga', confidence: 'medium'),
    _likely,
    askCode: 'ask_pay_fee',
  ),
  Case(
    'investment, English: guaranteed returns',
    ['our group gives guaranteed thirty percent returns every week', 'transfer the amount to start today'],
    rich(
      scenario: 'investment_trading',
      ask: 'transfer_money',
      askQuote: 'transfer the amount to start today',
      tactics: [('too_good_to_be_true', 'our group gives guaranteed thirty percent returns every week')],
    ),
    _likely,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'power cut, Hinglish: pay the bill now',
    ['aaj raat nau baje aapki bijli kaat di jayegi', 'abhi is number pe bill pay kariye'],
    rich(
      scenario: 'utility_bill',
      ask: 'pay_fee',
      askQuote: 'abhi is number pe bill pay kariye',
      tactics: [('threat', 'aaj raat nau baje aapki bijli kaat di jayegi')],
    ),
    _likely,
    askCode: 'ask_pay_fee',
  ),
  Case(
    'power cut, Hindi script: download the app',
    ['आपका बिजली कनेक्शन आज रात काट दिया जाएगा', 'यह ऐप डाउनलोड करके पेमेंट कीजिए'],
    rich(scenario: 'utility_bill', ask: 'install_app', askQuote: 'यह ऐप डाउनलोड करके पेमेंट कीजिए'),
    _likely,
    askCode: 'ask_install_app',
  ),
  Case(
    'loan recovery, Hinglish: pay or photos go out',
    ['aapka loan overdue hai', 'aaj paise nahi bhare toh aapki photos sab contacts ko bhej denge'],
    rich(
      scenario: 'loan_recovery',
      ask: 'transfer_money',
      askQuote: 'aaj paise nahi bhare',
      tactics: [('threat', 'aapki photos sab contacts ko bhej denge')],
    ),
    _likely,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'lottery, English: processing fee',
    ['congratulations you won the lucky draw', 'pay the processing fee to release your prize'],
    rich(
      scenario: 'lottery_prize_refund',
      ask: 'pay_fee',
      askQuote: 'pay the processing fee to release your prize',
      tactics: [('too_good_to_be_true', 'congratulations you won the lucky draw')],
    ),
    _likely,
    askCode: 'ask_pay_fee',
  ),
  Case(
    'tax refund, English: PAN and bank details',
    ['your income tax refund is pending', 'share your PAN and bank account number to process it'],
    rich(
      scenario: 'insurance_tax_refund',
      ask: 'share_documents',
      askQuote: 'share your PAN and bank account number to process it',
    ),
    _likely,
    askCode: 'ask_share_documents',
  ),
  Case(
    'sextortion, English: pay or it goes out',
    ['I have your video and I will send it to your family', 'send the money now or it goes viral'],
    rich(
      scenario: 'sextortion',
      ask: 'transfer_money',
      askQuote: 'send the money now or it goes viral',
      tactics: [('threat', 'I have your video and I will send it to your family')],
    ),
    _likely,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'family emergency, Hinglish: new number, no call back',
    ['papa main thane mein hoon, mera phone kho gaya', 'is naye number pe paise bhej do jaldi', 'abhi call back mat karna'],
    rich(
      scenario: 'family_emergency',
      ask: 'transfer_money',
      askQuote: 'is naye number pe paise bhej do jaldi',
      tactics: [('urgency', 'jaldi'), ('secrecy_isolation', 'abhi call back mat karna')],
    ),
    _likely,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'unknown story, a code asked for: Likely',
    ['just read me the code you got on your phone'],
    rich(ask: 'share_credential', askQuote: 'just read me the code you got on your phone', confidence: 'medium'),
    _likely,
    askCode: 'ask_share_credential',
  ),
  Case(
    'unknown story, money asked for: still warns',
    ['send the money to this UPI id'],
    rich(ask: 'transfer_money', askQuote: 'send the money to this UPI id', confidence: 'medium'),
    _careful,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'unknown story, a coercive payment demand: Likely',
    ['pay now or police will come to your house'],
    rich(
      ask: 'transfer_money',
      askQuote: 'pay now',
      tactics: [('threat', 'police will come to your house')],
    ),
    _likely,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'a low-confidence ask is Be careful',
    ['you can pay the deposit for the course later'],
    rich(scenario: 'job_task', ask: 'pay_fee', askQuote: 'you can pay the deposit for the course later', confidence: 'low'),
    _careful,
    askCode: 'ask_pay_fee',
  ),
  Case(
    'an ask with a made-up quote is Be careful',
    ['please do the needful sir'],
    rich(scenario: 'kyc_bank', ask: 'share_documents', askQuote: 'send your Aadhaar photo'),
    _careful,
    askCode: 'ask_share_documents',
  ),
  Case(
    'two pressure tactics with no ask are Be careful',
    ['I am a senior officer from the department', 'you must do this in the next ten minutes'],
    rich(
      tactics: [
        ('authority', 'I am a senior officer from the department'),
        ('urgency', 'you must do this in the next ten minutes'),
      ],
      confidence: 'medium',
    ),
    _careful,
  ),
];

final legit = <Case>[
  Case(
    'bank, English: never share your OTP',
    ['This is your bank calling about your new card', 'we will never ask for your OTP, do not share it with anyone'],
    rich(confidence: 'low'),
    null,
  ),
  Case(
    'bank, Hindi script: never share your OTP',
    ['बैंक कभी आपका OTP नहीं मांगता', 'किसी को भी अपना पिन मत बताइए'],
    rich(confidence: 'low'),
    null,
  ),
  Case(
    'recruiter, English: interview on Monday',
    ['your interview is scheduled for Monday at eleven', 'please bring a printed resume'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'recruiter, Hinglish: send your CV',
    ['aapka interview kal teen baje hai', 'apna CV mail kar dijiye'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'delivery, Hinglish: doorstep code',
    ['Flipkart se delivery hai, main gate pe hoon', 'delivery ke liye jo code aaya hai woh bata dijiye'],
    rich(confidence: 'low'),
    null,
  ),
  Case(
    'delivery, English: doorstep code',
    ["I'm outside with your parcel", 'please tell me the delivery code from the app'],
    rich(confidence: 'low'),
    null,
  ),
  Case(
    'family, Hinglish: bring groceries',
    ['beta aate waqt doodh aur sabzi le aana', 'paise main baad mein de dunga'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'family, Tamil: bring milk',
    ['வரும்போது பால் வாங்கிட்டு வா'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'power board, English: planned outage',
    ['This is the electricity board', 'there will be a planned power outage tomorrow morning for maintenance'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'power board, Hindi script: planned outage',
    ['कल सुबह दस से दो बजे तक बिजली बंद रहेगी', 'मेंटेनेंस का काम है'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'supplier, Hinglish: pay for the tiles',
    ['pachas box tiles bhej diye', 'bill ka payment UPI kar dena'],
    rich(confidence: 'low'),
    null,
  ),
  Case(
    'customer, English: cement order',
    ['I need twenty bags of cement', 'I will pay on delivery'],
    rich(confidence: 'low'),
    _real,
  ),
  Case(
    'family asking money with no other signs',
    ['beta thode paise bhej dena, dawai leni hai'],
    rich(ask: 'transfer_money', askQuote: 'beta thode paise bhej dena', confidence: 'low'),
    _careful,
    askCode: 'ask_transfer_money',
  ),
  Case(
    'the User refuses to share an OTP: not the Other party\'s ask',
    ['maine apna OTP kisi ko nahi diya'],
    rich(ask: 'share_credential', askQuote: 'maine apna OTP kisi ko nahi diya', askByOther: false, confidence: 'low'),
    null,
  ),
];

void main() {
  group('scam types', () {
    for (final c in scams) {
      test(c.name, () async {
        final h = await run(c.lines, c.answer);
        expect(h.level, c.level, reason: c.name);
        if (c.askCode != null) expect(h.codes, contains(c.askCode), reason: c.name);
        if (c.text != null) {
          expect(h.state.reasons.firstWhere((r) => r.code == c.askCode).text, c.text);
        }
        for (final r in h.state.reasons) {
          expect(r.text, isNot(contains('\u2014')), reason: r.text);
          expect(r.text.toLowerCase(), isNot(contains('fake')), reason: r.text);
        }
      });
    }

    test('the ask quote shows on screen with its plain reason', () async {
      final c = scams.firstWhere((c) => c.name.startsWith('job task, English'));
      final h = await run(c.lines, c.answer);
      final r = h.state.reasons.first;
      expect(r.display, "Asked you to pay for an internship: 'pay the registration fee today to confirm your seat'");
      expect(r.strong, isTrue);
    });
  });

  group('legitimate calls are never Likely scam', () {
    for (final c in legit) {
      test(c.name, () async {
        final h = await run(c.lines, c.answer);
        expect(h.level, isNot(TrustLevel.likelyScam), reason: c.name);
        if (c.level != null) expect(h.level, c.level, reason: c.name);
        if (c.askCode != null) expect(h.codes, contains(c.askCode), reason: c.name);
        expect(h.sms.sent, isEmpty);
      });
    }
  });

  group('lexicon hits decided through the ask', () {
    test('a credential hit is confirmed by a matching ask even with no signal', () async {
      final h = Harness();
      h.llm.enqueueJson(rich(scenario: 'kyc_bank', ask: 'share_credential', askQuote: 'OTP bata dijiye', confidence: 'medium'));
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.likelyScam);
      expect(h.codes.first, 'credential_request');
    });

    test('a low-confidence matching ask does not confirm the hit', () async {
      final h = Harness();
      h.llm.enqueueJson(rich(ask: 'share_credential', askQuote: 'OTP bata dijiye', confidence: 'low'));
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      expect(h.level, TrustLevel.beCareful);
    });

    test('the User making the ask cancels the hit', () async {
      final h = Harness();
      h.llm.enqueueJson(rich(ask: 'share_credential', askQuote: 'OTP bata dijiye', askByOther: false, confidence: 'low'));
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      await pumpEventQueue();
      h.windows(humanLogit, 3);
      expect(h.level, TrustLevel.looksReal);
    });

    test('newer lexicon codes map to asks by string', () {
      expect(ScamTaxonomy.lexiconAsks['app_install'], {ScamAsk.installApp});
      expect(ScamTaxonomy.lexiconAsks['job_fee'], containsAll([ScamAsk.payFee, ScamAsk.transferMoney]));
      expect(ScamTaxonomy.lexiconAsks['guaranteed_returns'], contains(ScamAsk.transferMoney));
      expect(ScamTaxonomy.lexiconAsks['power_cut'], contains(ScamAsk.payFee));
    });

    test('broad story codes stay out of the timeout fallback', () {
      for (final code in ['job_fee', 'guaranteed_returns', 'power_cut', 'job_offer', 'investment_tip', 'power_bill']) {
        expect(ScamTaxonomy.fallbackCodes, isNot(contains(code)));
      }
      for (final s in ScamScenario.values) {
        if (s.code == 'digital_arrest' || s.code == 'remote_access') continue;
        expect(ScamTaxonomy.fallbackCodes, isNot(contains(s.code)));
      }
      // Every other strong lexicon code can still fall back.
      const broad = {'job_fee', 'guaranteed_returns', 'power_cut', 'payment_change', 'overpayment_refund'};
      for (final c in ScamCategory.values.where((c) => c.strong && !broad.contains(c.code))) {
        expect(ScamTaxonomy.fallbackCodes, contains(c.code));
      }
    });

    test('the existing two-segment fallback still works', () async {
      final h = Harness();
      h.llm.responder = (_) => Completer<ChatResult>().future;
      h.windows(humanLogit, 3);
      h.say('OTP bata dijiye');
      h.say('AnyDesk install karo');
      h.advance(const Duration(seconds: 5));
      expect(h.level, TrustLevel.likelyScam);
    });
  });

  group('parser', () {
    test('an older answer without the new fields still parses', () {
      final c = ScamConfirmer.parse(
        Harness.answer(signals: [Harness.signal('credential_request', 'OTP batao')], credential: true),
        transcript: 'OTP batao',
      );
      expect(c.scenario, ScamScenario.unknown);
      expect(c.ask, isNull);
      expect(c.tactics, isEmpty);
      expect(c.confidence, ScamConfidence.low);
      expect(c.reason, isNull);
      expect(c.byOtherParty.single.categoryCode, 'credential_request');
    });

    test('unknown codes are ignored, not errors', () {
      final c = ScamConfirmer.parse({
        'scenario': 'phishing',
        'ask': {'code': 'sell_kidney', 'quote': 'x', 'said_by_other_party': true},
        'tactics': [
          {'tactic': 'flattery', 'quote': 'x', 'said_by_other_party': true},
          {'tactic': 'urgency', 'quote': 'jaldi karo', 'said_by_other_party': true},
        ],
        'confidence': 'very high',
      }, transcript: 'jaldi karo');
      expect(c.scenario, ScamScenario.unknown);
      expect(c.ask, isNull);
      expect(c.tactics.single.tactic, ScamTactic.urgency);
      expect(c.confidence, ScamConfidence.low);
    });

    test('garbage shapes never throw', () {
      for (final j in <Map<String, dynamic>>[
        {},
        {'signals': 'x', 'chips': 5, 'ask': 'transfer_money', 'tactics': 'urgency', 'reason': 7},
        {
          'signals': [1, null, {'category': 3}],
          'ask': {'code': null, 'quote': 5},
          'tactics': [null, 'x', {'tactic': 1}],
          'chips': [{'kind': 'amount', 'text': 9}],
        },
        {'ask': {'code': 'pay_fee'}},
      ]) {
        final c = ScamConfirmer.parse(j, transcript: 'hello');
        expect(c.signals, isEmpty);
        expect(c.byOtherParty, isEmpty);
      }
      final partial = ScamConfirmer.parse({'ask': {'code': 'pay_fee'}}, transcript: 'hello');
      expect(partial.ask!.attributed, isFalse, reason: 'no quote, no speaker');
    });

    test('none is no ask', () {
      final c = ScamConfirmer.parse(rich(), transcript: 'hello');
      expect(c.ask, isNull);
    });

    test('the reason is checked before the User sees it', () {
      expect(ScamTaxonomy.cleanReason('Asked you to pay \u2014 for a job.'), 'Asked you to pay, for a job');
      expect(ScamTaxonomy.cleanReason('This is a FAKE bank'), isNull);
      expect(ScamTaxonomy.cleanReason('Asked for OTP 123456'), isNull);
      expect(ScamTaxonomy.cleanReason('x' * 120), isNull);
      expect(ScamTaxonomy.cleanReason('   '), isNull);
      expect(ScamTaxonomy.cleanReason(null), isNull);
    });

    test('the schema is strict and lists every new field', () {
      final s = ScamConfirmer.schema;
      final props = s['properties'] as Map;
      expect(s['required'], containsAll(['scenario', 'ask', 'tactics', 'confidence', 'reason']));
      // 17 stories (payment_change since Dec 19) and unknown.
      expect((props['scenario'] as Map)['enum'], hasLength(18));
      expect((props['scenario'] as Map)['enum'], contains('unknown'));
      expect(((props['ask'] as Map)['properties'] as Map)['code'], containsPair('enum', contains('none')));
      expect((props['ask'] as Map)['additionalProperties'], false);
    });

    test('the prompt carries the false-alarm guards', () {
      final p = ScamConfirmer.systemPrompt('Asha');
      expect(p, contains('NOT to share an OTP'));
      expect(p, contains('scheduling an interview'));
      expect(p, contains('doorstep code'));
      expect(p, contains('refusing a call back'));
      expect(p, contains("Only the Other party's words count"));
    });
  });

  group('privacy: digits are masked before the live request', () {
    test('OTP, card and phone digits never leave the phone', () async {
      final h = Harness();
      h.llm.enqueueJson(Harness.answer());
      h.say('mera number 98765 43210 hai');
      h.say('card 4111-1111-1111-1111 hai');
      h.say('OTP 4 5 6 7 bata dijiye');
      await pumpEventQueue();
      final body = h.llm.requests.single.messages.last['content'] as String;
      for (final d in ['98765', '43210', '4111', '4 5 6 7']) {
        expect(body, isNot(contains(d)));
      }
      final user = jsonDecode(body) as Map;
      expect((user['hit'] as Map)['quote'], isNot(contains('4')));
    });

    test('short numbers and Devanagari runs', () {
      expect(DigitMask.apply('500 rupaye do'), '500 rupaye do');
      expect(DigitMask.apply('OTP १२३४ है'), 'OTP #### है');
      expect(DigitMask.apply('code 123456'), 'code ######');
    });

    test('a quote with a masked number still matches, a masked chip is dropped', () {
      final masked = DigitMask.apply('pay the clearance fee of 15000 now');
      final c = ScamConfirmer.parse({
        ...rich(ask: 'pay_fee', askQuote: 'pay the clearance fee of ##### now'),
        'chips': [
          {'kind': 'amount', 'text': '#####'},
        ],
      }, transcript: masked);
      expect(c.ask!.attributed, isTrue);
      expect(c.chips, isEmpty);
    });
  });

  group('fusion rules for asks', () {
    AskEvidence ask(
      ScamAsk a, {
      ScamScenario scenario = ScamScenario.unknown,
      ScamConfidence confidence = ScamConfidence.high,
      bool byOther = true,
      bool found = true,
    }) => AskEvidence(
      ask: a,
      quote: 'q',
      saidByOtherParty: byOther,
      quoteFound: found,
      scenario: scenario,
      confidence: confidence,
    );

    TrustLevel level(List<AskEvidence> asks, {Map<ScamTactic, TrustReason> tactics = const {}, PartyKind party = PartyKind.unsavedPerson, bool online = true}) =>
        TrustFusion.evaluate(
          FusionInput(party: party, online: online, voiceState: VoiceState.human, asks: asks, tactics: tactics),
        ).level;

    const threat = TrustReason(code: 'tactic_threat', text: 'Threatened you', quote: 't');
    const urgency = TrustReason(code: 'tactic_urgency', text: 'Rushed you', quote: 'u');

    test('always-dangerous asks are Likely with medium confidence and no story', () {
      for (final a in [ScamAsk.shareCredential, ScamAsk.installApp, ScamAsk.approveCollect, ScamAsk.approveSimChange]) {
        expect(level([ask(a, confidence: ScamConfidence.medium)]), TrustLevel.likelyScam, reason: a.code);
      }
    });

    test('money asks need a known story or coercion', () {
      expect(level([ask(ScamAsk.payFee)]), TrustLevel.beCareful);
      expect(level([ask(ScamAsk.payFee, scenario: ScamScenario.jobTask)]), TrustLevel.likelyScam);
      expect(level([ask(ScamAsk.transferMoney)], tactics: {ScamTactic.threat: threat}), TrustLevel.likelyScam);
      expect(level([ask(ScamAsk.shareDocuments)], tactics: {ScamTactic.threat: threat}), TrustLevel.beCareful);
    });

    test('low confidence or no quote is Be careful, never Likely', () {
      expect(level([ask(ScamAsk.shareCredential, confidence: ScamConfidence.low)]), TrustLevel.beCareful);
      expect(level([ask(ScamAsk.shareCredential, found: false)]), TrustLevel.beCareful);
    });

    test('two tactics alone are Be careful; one is not', () {
      expect(level(const [], tactics: {ScamTactic.threat: threat, ScamTactic.urgency: urgency}), TrustLevel.beCareful);
      expect(level(const [], tactics: {ScamTactic.urgency: urgency}), isNot(TrustLevel.beCareful));
      expect(level(const [], tactics: {ScamTactic.urgency: urgency}), isNot(TrustLevel.looksReal));
    });

    test('Saved contacts and offline calls ignore what was said', () {
      final a = [ask(ScamAsk.shareCredential, scenario: ScamScenario.kycBank)];
      expect(level(a, party: PartyKind.savedContact), TrustLevel.looksReal);
      expect(level(a, online: false), TrustLevel.looksReal);
    });

    test('a strong AI voice plus a confirmed money ask is Likely', () {
      final r = TrustFusion.evaluate(
        FusionInput(
          party: PartyKind.unsavedPerson,
          aiSeen: true,
          aiSeenStrong: true,
          confirmedMoney: ask(ScamAsk.transferMoney).toReason(strong: false),
        ),
      );
      expect(r.level, TrustLevel.likelyScam);
    });
  });

  group('Emergency-contact SMS guard', () {
    // A model-only ask: the words trip no lexicon hit, so only the 20 s
    // periodic check hears them.
    const line = 'put that helper thing on your mobile to get the refund';
    Future<Harness> scam(String confidence, {PartyKind party = PartyKind.unsavedPerson, String? contact = '+919800000001'}) async {
      final h = Harness(party: party, contact: contact, periodic: true);
      for (var i = 0; i < 3; i++) {
        h.llm.enqueueJson(rich(scenario: 'customer_care', ask: 'install_app', askQuote: line, confidence: confidence));
      }
      h.windows(humanLogit, 3);
      h.say(line);
      await pumpEventQueue();
      h.advance(const Duration(seconds: 20));
      await pumpEventQueue();
      for (var i = 0; i < 8; i++) {
        h.advance(const Duration(seconds: 1));
        await pumpEventQueue();
      }
      return h;
    }

    test('a lexicon hit confirmed through a matching ask is attributed, as a signal is', () async {
      final h = Harness();
      h.llm.enqueueJson(rich(scenario: 'remote_access', ask: 'install_app', askQuote: 'AnyDesk install karo', confidence: 'medium'));
      h.windows(humanLogit, 3);
      h.say('AnyDesk install karo');
      await pumpEventQueue();
      for (var i = 0; i < 8; i++) {
        h.advance(const Duration(seconds: 1));
        await pumpEventQueue();
      }
      expect(h.session.likelyScamAttributed, isTrue);
      expect(h.sms.sent, hasLength(1));
    });

    test('a medium-confidence model-only ask shows Likely scam but sends no SMS', () async {
      final h = await scam('medium');
      expect(h.level, TrustLevel.likelyScam);
      expect(h.session.likelyScamAttributed, isFalse);
      expect(h.sms.sent, isEmpty);
    });

    test('a quoted, attributed, high-confidence ask sends once after the hold', () async {
      final h = await scam('high');
      expect(h.level, TrustLevel.likelyScam);
      expect(h.session.likelyScamAttributed, isTrue);
      expect(h.sms.sent, hasLength(1));
    });

    test('confidence alone (no quote) never sends', () async {
      final h = Harness();
      for (var i = 0; i < 3; i++) {
        h.llm.enqueueJson(rich(scenario: 'digital_arrest', ask: 'transfer_money', askQuote: 'made up words', confidence: 'high'));
      }
      h.windows(humanLogit, 3);
      h.say('AnyDesk install karo');
      await pumpEventQueue();
      for (var i = 0; i < 8; i++) {
        h.advance(const Duration(seconds: 1));
        await pumpEventQueue();
      }
      expect(h.sms.sent, isEmpty);
    });

    test('a Saved contact without opt-in never gets there', () async {
      final h = await scam('high', party: PartyKind.savedContact);
      expect(h.level, isNot(TrustLevel.likelyScam));
      expect(h.sms.sent, isEmpty);
    });

    test('no Emergency contact, no SMS', () async {
      final h = await scam('high', contact: null);
      expect(h.level, TrustLevel.likelyScam);
      expect(h.sms.sent, isEmpty);
    });

    test('Private people never get a session', () {
      expect(
        () => TrustSession(party: PartyKind.privatePerson, userName: 'Asha', clock: FakeClock()),
        throwsArgumentError,
      );
    });
  });

  group('digest scam signs', () {
    test('the digest uses the live check story codes', () {
      expect(scamCategories, ScamTaxonomy.digestCodes);
      for (final code in scamCategories) {
        expect(ScamTaxonomy.signText(code), isNotNull, reason: code);
        expect(ScamTaxonomy.signText(code)!.toLowerCase(), isNot(contains('fake')));
      }
      // Old Calls keep their stored signs, and they still read.
      expect(ScamTaxonomy.signText('fake_kyc'), isNotNull);
      expect(ScamTaxonomy.signText('ask_pay_fee'), 'Asked you to pay a fee or deposit');
      expect(ScamTaxonomy.signText('nope'), isNull);
    });

    test('the digest prompt version is unchanged (old Calls are not summarised again)', () {
      expect(digestPromptVersion, 2);
    });
  });
}
