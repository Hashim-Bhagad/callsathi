/// Scam-talk tier 1: a lexicon on the phone (FINAL_PLAN 6.2), ported from
/// VoiceGuard's `linguistic.py` and extended. English, Hindi, Marathi, Tamil
/// and Hinglish. Latin-script terms match whole words only ("pin" never
/// matches "spinning"); Indic-script terms match as substrings, because
/// vowel signs break word boundaries in the middle of a word.
library;

import 'dart:math' as math;

import 'package:meta/meta.dart';

/// Scam-talk categories. [code] is the `TrustReason.code`; codes are stored
/// (`trust_event.value`), so an existing code never changes. A scam type that
/// is weak alone and strong in a clear combination has two categories: the
/// strong one and its weak sibling (a strong hit hides its sibling's weak
/// hit in the same segment).
enum ScamCategory {
  credentialRequest('credential_request', true, 'Asked for your OTP, PIN or password'),
  digitalArrest('digital_arrest', true, 'Threatened you with arrest'),
  remoteAccess('remote_access', true, 'Asked for remote access to your phone'),
  fakeKyc('fake_kyc', true, 'Said your KYC will expire or be blocked'),
  collectRequest('collect_request', true, 'Asked you to scan or approve a request to get money'),
  appInstall('app_install', true, 'Asked you to install an app'),
  jobFee('job_fee', true, 'Offered a job for a fee'),
  guaranteedReturns('guaranteed_returns', true, 'Promised guaranteed returns'),
  powerCut('power_cut', true, 'Threatened to cut your electricity'),
  // A payment-detail change is strong so tier 2 checks who said it, but
  // fusion gives Likely scam only with a second sign
  // (`ScamTaxonomy.secondSignCodes`): genuine suppliers do change banks.
  paymentChange('payment_change', true, 'Said their bank account or UPI ID has changed'),
  overpaymentRefund('overpayment_refund', true, 'Said they paid you extra by mistake and want it back'),
  urgency('urgency', false, 'Rushed you'),
  secrecy('secrecy', false, 'Asked you to keep it secret'),
  authority('authority', false, 'Claimed to be an official'),
  accountBlock('account_block', false, 'Threatened to block your account'),
  moneyRequest('money_request', false, 'Asked for money'),
  jobOffer('job_offer', false, 'Offered work from home or paid tasks'),
  investmentTip('investment_tip', false, 'Offered trading tips or big returns'),
  powerBill('power_bill', false, 'Warned about your electricity bill'),
  newNumber('new_number', false, 'Said they are calling from a new number');

  const ScamCategory(this.code, this.strong, this.reasonText);
  final String code;
  final bool strong;
  final String reasonText;

  static ScamCategory? fromCode(String code) {
    for (final c in values) {
      if (c.code == code) return c;
    }
    return null;
  }
}

/// One lexicon hit.
@immutable
class LexiconHit {
  const LexiconHit({
    required this.category,
    required this.term,
    required this.quote,
    required this.segmentIndex,
    this.segmentStartS,
    this.credential,
  });

  final ScamCategory category;
  bool get strong => category.strong;

  /// The lexicon entry (or entries, "otp+bata") that matched.
  final String term;

  /// The exact original-language words, never a rewrite.
  final String quote;

  /// Which final segment it came from (the caller's numbering).
  final int segmentIndex;
  final double? segmentStartS;

  /// For a credential request: OTP, PIN, CVV or password.
  final String? credential;

  /// "Asked for your OTP"
  String get reasonText => credential == null ? category.reasonText : 'Asked for your $credential';

  Map<String, Object?> toJson() => {
    'category': category.code,
    'strong': strong,
    'term': term,
    'quote': quote,
    'segment': segmentIndex,
    if (segmentStartS != null) 'start_s': segmentStartS,
    if (credential != null) 'credential': credential,
  };

  @override
  String toString() => 'LexiconHit(${category.code}, "$quote")';
}

class _Span {
  const _Span(this.start, this.end, this.term);
  final int start;
  final int end;
  final String term;
}

class _Token {
  const _Token(this.start, this.end, this.text, this.lower, this.latin);
  final int start;
  final int end;
  final String text;
  final String lower;
  final bool latin;
}

/// The lexicon. All matching is pure and synchronous (well under 2 ms).
abstract final class ScamLexicon {
  // ---------------------------------------------------------------------
  // Strong: a credential noun within 6 tokens of a request verb.
  // ---------------------------------------------------------------------

  static const proximityTokens = 6;

  /// Credential noun -> the word used in the reason.
  static const credentialNouns = <String, String>{
    'otp': 'OTP',
    'otps': 'OTP',
    'ओटीपी': 'OTP',
    'ஓடிபி': 'OTP',
    'pin': 'PIN',
    'mpin': 'PIN',
    'पिन': 'PIN',
    'cvv': 'CVV',
    'सीवीवी': 'CVV',
    'password': 'password',
    'passcode': 'password',
    'पासवर्ड': 'password',
    'கடவுச்சொல்': 'password',
    'பாஸ்வேர்டு': 'password',
  };

  /// Request verbs (single tokens). Indic ones match as substrings of a token.
  static const requestVerbs = <String>{
    // Hindi / Hinglish
    'bata', 'batao', 'bataiye', 'bataye', 'batayiye', 'batado', 'bolo', 'boliye', 'bhejo', 'bhej',
    'bhejiye', 'bhejdo', 'daalo', 'dalo', 'daaliye', 'daliye', 'likho', 'padho', 'dedo', 'dijiye', 'dijiyega',
    'बताओ', 'बता', 'बताइए', 'बताइये', 'बोलो', 'बोलिए', 'भेजो', 'भेजिए', 'भेज', 'डालो', 'शेयर', 'दीजिए', 'दीजिये',
    // Marathi
    'sanga', 'saanga', 'sangaa', 'sangha', 'pathva', 'सांगा', 'सांग', 'पाठवा',
    // Tamil
    'sollunga',
    'sollu',
    'sollungal',
    'anuppunga',
    'anuppu',
    'சொல்லுங்க',
    'சொல்லுங்கள்',
    'சொல்லு',
    'அனுப்புங்க',
    'அனுப்பு',
    // English
    'share', 'tell', 'send', 'give', 'forward', 'type', 'enter', 'provide', 'confirm', 'read',
  };

  /// Request verbs of two tokens (Latin).
  static const requestVerbPhrases = <List<String>>[
    ['read', 'out'],
    ['bol', 'do'],
    // "OTP de do" (L5). A bare "de" or "दे" is too common to stand alone.
    ['de', 'do'],
    ['दे', 'दो'],
  ];

  // ---------------------------------------------------------------------
  // Strong: single terms and co-occurrences in one segment.
  // ---------------------------------------------------------------------

  static const digitalArrestTerms = <String>[
    'digital arrest',
    'डिजिटल अरेस्ट',
    'डिजिटल गिरफ्तारी',
    'டிஜிட்டல் அரெஸ்ட்',
  ];

  static const enforcementTerms = <String>[
    'cbi',
    'police',
    'customs',
    'custom department',
    'ncb',
    'narcotics',
    'crime branch',
    'cyber cell',
    'cyber crime',
    'पुलिस',
    'सीबीआई',
    'कस्टम्स',
    'कस्टम विभाग',
    'पोलीस',
    'போலீஸ்',
    'காவல்',
    'சிபிஐ',
  ];

  static const enforcementObjects = <String>[
    'parcel',
    'drugs',
    'drug',
    'arrest',
    'arrested',
    'warrant',
    'पार्सल',
    'ड्रग्स',
    'गिरफ्तार',
    'अरेस्ट',
    'वारंट',
    'अटक',
    'பார்சல்',
    'போதை',
    'கைது',
  ];

  static const remoteAccessTerms = <String>[
    'anydesk',
    'any desk',
    'teamviewer',
    'team viewer',
    'quicksupport',
    'quick support',
    'rustdesk',
    'airdroid',
    'screen share',
    'screen sharing',
    'share your screen',
    'share screen',
    'screenshare',
    'anyviewer',
    'any viewer',
    'splashtop',
    'chrome remote desktop',
    'helpwire',
    'remote support',
    'remote access',
    'remote desktop',
    'एनीडेस्क',
    'एनीव्यूअर',
    'टीमव्यूअर',
    'स्क्रीन शेयर',
    'रिमोट एक्सेस',
    'रिमोट सपोर्ट',
    'ஸ்கிரீன் ஷேர்',
  ];

  // App install: an install verb and an app, APK or link in one segment.
  // "I downloaded the app" never matches: "downloaded" is another word.

  static const installVerbs = <String>['install', 'download', 'इंस्टॉल', 'इंस्टाल', 'डाउनलोड'];

  static const installObjects = <String>[
    'app',
    'apps',
    'application',
    'apk',
    'apk file',
    'link',
    'ऐप',
    'एप्प',
    'एपीके',
    'लिंक',
  ];

  /// An APK is also sent or opened ("APK bhej raha hoon, kholo").
  static const apkTerms = <String>['apk', 'apk file', 'एपीके'];

  static const apkVerbs = <String>[
    'send',
    'sending',
    'sent',
    'open',
    'bhej',
    'bhejo',
    'bhej raha',
    'bheja',
    'kholo',
    'khol',
    'भेज',
    'खोल',
  ];

  // Job or task for a fee: a job or task word and a fee, deposit or "pay
  // first" in one segment, unless the fee is denied ("no registration fee").

  static const jobFeeTerms = <String>[
    'joining fee',
    'joining fees',
    'joining charge',
    'joining charges',
    'joining ke liye fees',
    'joining ke liye fee',
    'जॉइनिंग फीस',
    'ज्वाइनिंग फीस',
    'जॉइनिंग के लिए फीस',
    'ज्वाइनिंग के लिए फीस',
  ];

  static const jobTerms = <String>[
    'job',
    'jobs',
    'internship',
    'naukri',
    'naukari',
    'task',
    'tasks',
    'offer letter',
    'hiring',
    'vacancy',
    'placement',
    'work from home',
    'part-time',
    'part time',
    'नौकरी',
    'जॉब',
    'इंटर्नशिप',
    'टास्क',
  ];

  static const feeTerms = <String>[
    'fee',
    'fees',
    'registration fee',
    'registration charge',
    'registration charges',
    'processing fee',
    'training fee',
    'security deposit',
    'refundable deposit',
    'deposit',
    'pay first',
    'pay karo',
    'pay kijiye',
    'pay karna hoga',
    'pay karna padega',
    'jama karo',
    'jama karna',
    'फीस',
    'शुल्क',
    'डिपॉजिट',
    'जमा कर',
    'जमा करो',
    'जमा करना',
  ];

  /// Words that deny a fee next to it: "no fee", "koi fee nahi".
  static const _negationsBefore = <String>{'no', 'not', 'without', 'zero', 'koi', 'bina', 'कोई', 'बिना'};
  static const _negationsAfter = <String>{'nahi', 'nahin', 'nhi', 'नहीं', 'नही'};

  // Investment: a returns promise with an investment word in one segment.

  static const returnsPromises = <String>[
    'guaranteed returns',
    'guaranteed return',
    'guaranteed profit',
    'assured returns',
    'fixed returns',
    'double your money',
    'money will double',
    'paisa double',
    'paise double',
    'pakka profit',
    'गारंटीड रिटर्न',
    'गारंटी रिटर्न',
    'निश्चित रिटर्न',
    'पैसा डबल',
    'पैसे डबल',
  ];

  static const investmentTerms = <String>[
    'invest',
    'investment',
    'investing',
    'trading',
    'stock',
    'stocks',
    'shares',
    'share market',
    'crypto',
    'bitcoin',
    'ipo',
    'paise lagao',
    'paisa lagao',
    'whatsapp group',
    'telegram group',
    'निवेश',
    'इन्वेस्ट',
    'ट्रेडिंग',
    'शेयर बाजार',
    'शेयर मार्केट',
    'क्रिप्टो',
  ];

  // Electricity: a disconnection threat with "call this number", "pay now"
  // or "tonight" in one segment.

  static const powerCutThreats = <String>[
    'bijli kat jayegi',
    'bijli kat jaayegi',
    'bijli kaat di jayegi',
    'bijli cut ho jayegi',
    'bijli connection cut',
    'light kat jayegi',
    'light cut ho jayegi',
    'light connection cut',
    'electricity will be disconnected',
    'electricity will be cut',
    'electricity connection will be cut',
    'electricity connection will be disconnected',
    'power will be disconnected',
    'power will be cut',
    'power supply will be cut',
    'बिजली कट जा',
    'बिजली काट दी',
    'बिजली काट देंगे',
    'बिजली कनेक्शन कट',
    'बिजली का कनेक्शन कट',
    'लाइट कट जा',
  ];

  static const powerCutActions = <String>[
    'call this number',
    'call on this number',
    'call this no',
    'is number pe call',
    'is number par call',
    'is number pe phone',
    'is number par phone',
    'pay now',
    'pay immediately',
    'pay karo',
    'tonight',
    'today night',
    'aaj raat',
    'इस नंबर पर कॉल',
    'इस नंबर पे कॉल',
    'आज रात',
    'अभी भुगतान',
  ];

  // Payment details changed: the business email or phone compromise. A
  // supplier, client or "the boss on a new number" says the account or UPI
  // ID changed and asks to pay there. Sharing details for the first time
  // ("my account number is...", "is account mein bhejo") is normal and never
  // matches: a change word must be there.

  /// Change wording that is a hit on its own. "Into" the new or other
  /// account only: "dusre account se bhejta hoon" (paying from another
  /// account of one's own) is normal.
  static const paymentChangePhrases = <String>[
    'new account number',
    'new account details',
    'new bank account',
    'new bank details',
    'new upi',
    'new upi id',
    'to the new account',
    'to my new account',
    'in the new account',
    'into the new account',
    'to another account',
    'to a different account',
    'to my other account',
    'to the other account',
    'naya account',
    'naya account number',
    'naye account mein',
    'naye account me',
    'naye account pe',
    'naye account par',
    'nayi upi',
    'naya upi',
    'naye upi',
    'naya khata',
    'naye khate mein',
    'dusre account mein',
    'dusre account me',
    'dusre account pe',
    'doosre account mein',
    'doosre account me',
    'doosre account pe',
    'purana account band',
    'purana account bandh',
    'purane account mein mat',
    'purane account me mat',
    'purane account pe mat',
    'old account is closed',
    'old account closed',
    'old account is not working',
    'not to the old account',
    'नया खाता',
    'नए खाते में',
    'नये खाते में',
    'नया अकाउंट',
    'नए अकाउंट में',
    'नई यूपीआई',
    'नया यूपीआई',
    'दूसरे खाते में',
    'दूसरे अकाउंट में',
    'पुराना खाता बंद',
    'पुराना अकाउंट बंद',
    'पुराने खाते में मत',
    'पुराने अकाउंट में मत',
  ];

  /// "has changed" said of payment details ([paymentDetailTerms]), within
  /// [changeProximityTokens]. A bare "change" is left out: in Hinglish it is
  /// also loose money ("change nahi hai, UPI kar do").
  static const paymentChangeVerbs = <String>[
    'changed',
    'has changed',
    'change ho gaya',
    'change ho gayi',
    'change ho gaye',
    'change ho chuka',
    'change kar diya',
    'change kar diye',
    'change kar liya',
    'change kiya',
    'change hua',
    'badal gaya',
    'badal gayi',
    'badal gaye',
    'badal diya',
    'badal liya',
    'badla hai',
    'badli hai',
    'बदल गया',
    'बदल गई',
    'बदल गए',
    'बदल दिया',
    'बदल लिया',
    'चेंज हो गया',
    'चेंज हो गई',
    'चेंज कर दिया',
  ];

  static const paymentDetailTerms = <String>[
    'account',
    'account number',
    'account no',
    'bank account',
    'bank details',
    'account details',
    'upi',
    'upi id',
    'ifsc',
    'gpay number',
    'phonepe number',
    'paytm number',
    'khata',
    'khaata',
    'खाता',
    'खाते',
    'अकाउंट',
    'यूपीआई',
    'आईएफएससी',
  ];

  static const changeProximityTokens = 5;

  static const _changeNegations = <String>{'nahi', 'nahin', 'nhi', 'never', 'na', 'नहीं', 'नही'};
  static const _sameWords = <String>{'same', 'wahi', 'vahi', 'unchanged', 'वही'};

  /// "open a new account" is a bank's sales call, not a change. Opening a
  /// payment app ([paymentAppTerms]) is not opening an account.
  static const accountOpeningTerms = <String>['open', 'opening', 'khol', 'kholiye', 'kholna', 'kholo', 'खोल'];

  static const paymentAppTerms = <String>[
    'app',
    'phonepe',
    'phone pe',
    'gpay',
    'g pay',
    'google pay',
    'googlepay',
    'paytm',
    'bhim',
    'ऐप',
    'एप',
    'फोनपे',
    'फोन पे',
    'फ़ोनपे',
    'फ़ोन पे',
    'गूगल पे',
    'गूगलपे',
    'जीपे',
    'पेटीएम',
    'भीम',
  ];

  /// "I paid you extra by mistake, send it back".
  static const overpaymentTerms = <String>[
    'by mistake',
    'mistakenly',
    'accidentally',
    'wrongly sent',
    'wrong transfer',
    'paid extra',
    'extra payment',
    'excess payment',
    'galti se',
    'galati se',
    'zyada payment',
    'jyada payment',
    'zyada paise',
    'jyada paise',
    'zyada bhej',
    'jyada bhej',
    'गलती से',
    'ज़्यादा पैसे',
    'ज्यादा पैसे',
    'ज़्यादा पेमेंट',
    'ज्यादा पेमेंट',
  ];

  static const sendBackTerms = <String>[
    'wapas',
    'vapas',
    'waapas',
    'send back',
    'send it back',
    'pay back',
    'return it',
    'return the',
    'refund',
    'lauta',
    'lautao',
    'lauta do',
    'वापस',
    'लौटा',
    'रिफंड',
  ];

  static const newNumberTerms = <String>[
    'new number',
    'my new number',
    'calling from a new number',
    'naya number',
    'mera naya number',
    'naye number se',
    'dusre number se',
    'doosre number se',
    'mera number change',
    'mera number badal',
    'my number changed',
    'my number has changed',
    'नया नंबर',
    'नए नंबर',
    'दूसरे नंबर से',
    'मेरा नंबर बदल',
  ];

  static const kycTerms = <String>['kyc', 'केवाईसी', 'கேஒய்சி'];

  static const kycThreats = <String>[
    'expire',
    'expired',
    'expiring',
    'expiry',
    'block',
    'blocked',
    'suspend',
    'suspended',
    'band',
    'deactivate',
    'बंद',
    'ब्लॉक',
    'एक्सपायर',
    'निलंबित',
    'முடக்க',
    'காலாவதி',
  ];

  static const collectTerms = <String>['scan', 'collect request', 'qr code', 'स्कैन', 'कलेक्ट रिक्वेस्ट', 'ஸ்கேன்'];

  static const receiveMoneyTerms = <String>[
    'receive',
    'receiving',
    'refund',
    'cashback',
    'prize',
    'lottery',
    'paise milenge',
    'paisa milega',
    'paise aa jayenge',
    'credit ho jayega',
    'credit ho jayenge',
    'पैसे मिलेंगे',
    'पैसा मिलेगा',
    'रिफंड',
    'कैशबैक',
    'पैसे मिळतील',
    'பணம் கிடைக்கும்',
  ];

  // ---------------------------------------------------------------------
  // Weak (from linguistic.py, extended).
  // ---------------------------------------------------------------------

  static const weakTerms = <ScamCategory, List<String>>{
    ScamCategory.urgency: [
      'immediately',
      'urgent',
      'urgently',
      'right away',
      'right now',
      'turant',
      'abhi ke abhi',
      'jaldi karo',
      'emergency hai',
      'lagech',
      'तुरंत',
      'अभी के अभी',
      'जल्दी',
      'तात्काळ',
      'लगेच',
      'உடனே',
      'உடனடி',
      // Pressure to pay today.
      'aaj hi bhejo',
      'aaj hi bhej do',
      'aaj hi bhejna',
      'aaj hi payment karo',
      'aaj hi payment kar do',
      'aaj hi transfer karo',
      'aaj hi transfer kar do',
      'pay today',
      'pay it today',
      'transfer today',
      'आज ही भेजो',
      'आज ही भेज दो',
      'आज ही पेमेंट',
      'आज ही ट्रांसफर',
    ],
    ScamCategory.secrecy: [
      "don't tell anyone",
      'don’t tell anyone',
      'dont tell anyone',
      'do not tell',
      'confidential',
      'secret',
      'secret rakh',
      'kisi ko mat batana',
      'kisi ko mat bolna',
      'kisiko mat batana',
      'konala sangu naka',
      'yaarukkum sollathe',
      'किसी को मत बताना',
      'किसी को मत बोलना',
      'गुप्त',
      'कोणाला सांगू नका',
      'ரகசியம்',
      'யாருக்கும் சொல்லாதே',
    ],
    ScamCategory.authority: [
      'ceo',
      'director',
      'manager',
      'authorize',
      'officer',
      'rbi',
      'trai',
      'income tax',
      'ceo bol raha hu',
      'boss ka order',
      'boss here',
      'this is your boss',
      'boss bol raha',
      'aapka boss',
      'malik bol raha',
      'bank se bol raha',
      'अधिकारी',
      'सीईओ',
      'अधिकारी बोल रहा',
      'அதிகாரி',
    ],
    ScamCategory.accountBlock: [
      'account block',
      'account blocked',
      'account band',
      'account suspend',
      'account suspended',
      'account freeze',
      'khata band',
      'sim block',
      'sim band',
      'खाता ब्लॉक',
      'खाता बंद',
      'अकाउंट ब्लॉक',
      'खाते बंद',
      'கணக்கு முடக்க',
    ],
    ScamCategory.moneyRequest: [
      'transfer now',
      'transfer immediately',
      'wire transfer',
      'transfer kar',
      'transfer karo',
      'paise bhej',
      'paise bhejo',
      'send money',
      'pay now',
      'wire bhej',
      'paise pathva',
      'ट्रांसफर',
      'पैसे भेजो',
      'पैसे भेज',
      'पैसे पाठवा',
      'ट्रान्सफर',
      'பரிமாற்றம்',
      'பணம் அனுப்பு',
    ],
    // Weak alone: real recruiters call people about work from home too.
    ScamCategory.jobOffer: [
      'part-time job',
      'part time job',
      'work from home',
      'daily payout',
      'daily payment',
      'per task',
      'telegram task',
      'like and subscribe',
      'rate the hotel',
      'hotel rating task',
      'prepaid task',
      'ghar baithe kamaye',
      'ghar baithe kamaiye',
      'ghar baithe kamao',
      'ghar baithe paise',
      'ghar baithe earning',
      'घर बैठे कमाएं',
      'घर बैठे कमाए',
      'घर बैठे कमाओ',
      'घर बैठे पैसे',
      'पार्ट टाइम जॉब',
      'वर्क फ्रॉम होम',
    ],
    ScamCategory.investmentTip: [
      ...returnsPromises,
      'trading tips',
      'stock tips',
      'stock tips group',
      'share market tips',
      'crypto investment',
      'ट्रेडिंग टिप्स',
      'शेयर टिप्स',
    ],
    ScamCategory.powerBill: [
      ...powerCutThreats,
      'bill update',
      'bill not updated',
      'बिल अपडेट',
    ],
    // A caller who says they changed numbers is claiming to be someone the
    // User already knows. Weak alone; a second sign with a payment change.
    ScamCategory.newNumber: newNumberTerms,
  };

  /// A strong hit hides the weak hit of its own kind in the same segment.
  static const _weakSibling = <ScamCategory, ScamCategory>{
    ScamCategory.jobFee: ScamCategory.jobOffer,
    ScamCategory.guaranteedReturns: ScamCategory.investmentTip,
    ScamCategory.powerCut: ScamCategory.powerBill,
  };

  static final _tokenRe = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);
  static final _wsRe = RegExp(r'\s+');

  static bool isLatin(String s) {
    for (var i = 0; i < s.length; i++) {
      if (s.codeUnitAt(i) > 0x7f) return false;
    }
    return true;
  }

  static final List<MapEntry<String, String>> _indicCredentials = [
    for (final e in credentialNouns.entries)
      if (!isLatin(e.key)) e,
  ];

  static final List<String> _indicVerbs = [
    for (final v in requestVerbs)
      if (!isLatin(v)) v,
  ];

  static final _compiledDigitalArrest = _CompiledTerms(digitalArrestTerms);
  static final _compiledEnforcement = _CompiledTerms(enforcementTerms);
  static final _compiledEnforcementObjects = _CompiledTerms(enforcementObjects);
  static final _compiledRemoteAccess = _CompiledTerms(remoteAccessTerms);
  static final _compiledKyc = _CompiledTerms(kycTerms);
  static final _compiledKycThreats = _CompiledTerms(kycThreats);
  static final _compiledCollect = _CompiledTerms(collectTerms);
  static final _compiledReceiveMoney = _CompiledTerms(receiveMoneyTerms);
  static final _compiledInstallVerbs = _CompiledTerms(installVerbs);
  static final _compiledInstallObjects = _CompiledTerms(installObjects);
  static final _compiledApk = _CompiledTerms(apkTerms);
  static final _compiledApkVerbs = _CompiledTerms(apkVerbs);
  static final _compiledJobFee = _CompiledTerms(jobFeeTerms);
  static final _compiledJob = _CompiledTerms(jobTerms);
  static final _compiledFee = _CompiledTerms(feeTerms);
  static final _compiledReturns = _CompiledTerms(returnsPromises);
  static final _compiledInvestment = _CompiledTerms(investmentTerms);
  static final _compiledPowerThreats = _CompiledTerms(powerCutThreats);
  static final _compiledPowerActions = _CompiledTerms(powerCutActions);
  static final _compiledPaymentChange = _CompiledTerms(paymentChangePhrases);
  static final _compiledChangeVerbs = _CompiledTerms(paymentChangeVerbs);
  static final _compiledPaymentDetails = _CompiledTerms(paymentDetailTerms);
  static final _compiledAccountOpening = _CompiledTerms(accountOpeningTerms);
  static final _compiledPaymentApps = _CompiledTerms(paymentAppTerms);
  static final _clauseBreak = RegExp(r'[,.;।?!]');

  /// Between an app and an open word, these mean something else is opened
  /// through the app: "PhonePe se khol lijiye".
  static const _linkBreak = <String>{
    ...{'to', 'and', 'aur', 'or', 'ya', 'और', 'या'},
    ...{'in', 'on', 'through', 'using', 'via', 'se', 'mein', 'pe', 'par', 'से', 'में', 'पे', 'पर'},
  };
  static const _accountWords = <String>{'account', 'khata', 'khaata', 'खाता', 'अकाउंट'};
  static final _compiledOverpayment = _CompiledTerms(overpaymentTerms);
  static final _compiledSendBack = _CompiledTerms(sendBackTerms);
  static final List<(ScamCategory, _CompiledTerms)> _compiledWeak = [
    for (final e in weakTerms.entries) (e.key, _CompiledTerms(e.value)),
  ];

  /// Every hit in one final segment, at most one per category.
  static List<LexiconHit> scan(String text, {int segmentIndex = 0, double? segmentStartS}) {
    if (text.trim().isEmpty) return const [];
    // Curly quotes are one code unit like the straight one, so offsets and
    // quotes stay in place; "Don’t tell anyone" then matches as Latin (L5).
    text = text.replaceAll('\u2019', "'").replaceAll('\u2018', "'");
    final textAscii = isLatin(text);
    final tokens = _tokens(text, textAscii);
    final hits = <ScamCategory, LexiconHit>{};

    void add(ScamCategory c, _Span a, [_Span? b, String? credential]) {
      if (hits.containsKey(c)) return;
      final start = b == null ? a.start : math.min(a.start, b.start);
      final end = b == null ? a.end : math.max(a.end, b.end);
      hits[c] = LexiconHit(
        category: c,
        term: b == null ? a.term : '${a.term}+${b.term}',
        quote: _quote(text, tokens, start, end),
        segmentIndex: segmentIndex,
        segmentStartS: segmentStartS,
        credential: credential,
      );
    }

    // Credential noun within 6 tokens of a request verb.
    final nouns = <int, String>{};
    final verbs = <int>[];
    for (var i = 0; i < tokens.length; i++) {
      final t = tokens[i];
      final noun = _credentialOf(t);
      if (noun != null && !_isPostalPin(tokens, i)) nouns[i] = noun;
      if (_isVerb(t)) verbs.add(i);
    }
    if (nouns.isNotEmpty) {
      for (final p in requestVerbPhrases) {
        final pLen = p.length;
        for (var i = 0; i + pLen <= tokens.length; i++) {
          var ok = true;
          for (var k = 0; k < pLen; k++) {
            if (tokens[i + k].lower != p[k]) {
              ok = false;
              break;
            }
          }
          if (ok) verbs.add(i);
        }
      }
      outer:
      for (final n in nouns.entries) {
        for (final v in verbs) {
          if (v != n.key && (v - n.key).abs() <= proximityTokens) {
            final a = tokens[n.key], b = tokens[v];
            add(
              ScamCategory.credentialRequest,
              _Span(a.start, a.end, a.lower),
              _Span(b.start, b.end, b.lower),
              n.value,
            );
            break outer;
          }
        }
      }
    }

    final arrest = _compiledDigitalArrest.find(text, textAscii);
    if (arrest.isNotEmpty) add(ScamCategory.digitalArrest, arrest.first);
    if (!hits.containsKey(ScamCategory.digitalArrest)) {
      _pair(
        text,
        textAscii,
        _compiledEnforcement,
        _compiledEnforcementObjects,
        (a, b) => add(ScamCategory.digitalArrest, a, b),
      );
    }

    final remote = _compiledRemoteAccess.find(text, textAscii);
    if (remote.isNotEmpty) add(ScamCategory.remoteAccess, remote.first);

    _pair(text, textAscii, _compiledKyc, _compiledKycThreats, (a, b) => add(ScamCategory.fakeKyc, a, b));
    _pair(text, textAscii, _compiledCollect, _compiledReceiveMoney, (a, b) => add(ScamCategory.collectRequest, a, b));

    // A named remote-access app already says it better than "install an app".
    if (!hits.containsKey(ScamCategory.remoteAccess)) {
      void onInstall(_Span a, _Span b) => add(ScamCategory.appInstall, a, b);
      _pair(text, textAscii, _compiledInstallVerbs, _compiledInstallObjects, onInstall);
      if (!hits.containsKey(ScamCategory.appInstall)) {
        _pair(text, textAscii, _compiledApk, _compiledApkVerbs, onInstall);
      }
    }

    final jobFee = _compiledJobFee.find(text, textAscii).where((s) => !_feeDenied(text, tokens, s)).toList();
    if (jobFee.isNotEmpty) {
      add(ScamCategory.jobFee, jobFee.first);
    } else {
      _pairSpans(
        _compiledJob.find(text, textAscii),
        [
          for (final s in _compiledFee.find(text, textAscii))
            if (!_feeDenied(text, tokens, s)) s,
        ],
        (a, b) => add(ScamCategory.jobFee, a, b),
      );
    }

    _pair(text, textAscii, _compiledReturns, _compiledInvestment, (a, b) => add(ScamCategory.guaranteedReturns, a, b));
    _pair(text, textAscii, _compiledPowerThreats, _compiledPowerActions, (a, b) => add(ScamCategory.powerCut, a, b));

    // A bank's "open a new account" is not a change of payment details.
    if (!_hasAccountOpening(text, textAscii, tokens)) {
      final phrase = [
        for (final p in _compiledPaymentChange.find(text, textAscii))
          if (!_paymentPhraseDenied(text, tokens, p)) p,
      ];
      if (phrase.isNotEmpty) {
        add(ScamCategory.paymentChange, phrase.first);
      } else {
        // "has not changed", "change hua nahi hai", "account details same hain": no change.
        _pairNear(
          tokens,
          [
            for (final v in _compiledChangeVerbs.find(text, textAscii))
              if (!_changeVerbDenied(text, tokens, v)) v,
          ],
          [
            for (final d in _compiledPaymentDetails.find(text, textAscii))
              if (!_near(tokens, d, _sameWords, after: 2)) d,
          ],
          changeProximityTokens,
          (a, b) => add(ScamCategory.paymentChange, a, b),
        );
      }
    }
    _pair(
      text,
      textAscii,
      _compiledOverpayment,
      _compiledSendBack,
      (a, b) => add(ScamCategory.overpaymentRefund, a, b),
    );

    for (final (cat, compiled) in _compiledWeak) {
      final found = compiled.find(text, textAscii);
      if (found.isNotEmpty) add(cat, found.first);
    }
    for (final e in _weakSibling.entries) {
      if (hits.containsKey(e.key)) hits.remove(e.value);
    }
    // "purana account band hai" is the supplier's old account, not a threat
    // to the User's own.
    if (hits.containsKey(ScamCategory.paymentChange)) hits.remove(ScamCategory.accountBlock);

    final out = hits.values.toList()..sort((a, b) => a.category.index.compareTo(b.category.index));
    return out;
  }

  static void _pair(
    String text,
    bool textAscii,
    _CompiledTerms first,
    _CompiledTerms second,
    void Function(_Span, _Span) onPair,
  ) {
    final a = first.find(text, textAscii);
    if (a.isEmpty) return;
    _pairSpans(a, second.find(text, textAscii), onPair);
  }

  /// The first span of [b] that does not overlap a span of [a], paired with
  /// the first span of [a].
  static void _pairSpans(List<_Span> a, List<_Span> bAll, void Function(_Span, _Span) onPair) {
    if (a.isEmpty) return;
    for (final s in bAll) {
      var overlaps = false;
      for (final x in a) {
        if (s.start < x.end && x.start < s.end) {
          overlaps = true;
          break;
        }
      }
      if (!overlaps) {
        onPair(a.first, s);
        return;
      }
    }
  }

  /// True when the line has an open/kholo word not standing next to a payment
  /// app ("Open PhonePe", "GPay open karo", "फोनपे खोलो"). "Open a Paytm
  /// account" and "Paytm account kholiye" do open an account.
  static bool _hasAccountOpening(String text, bool textAscii, List<_Token> tokens) {
    final openings = _compiledAccountOpening.find(text, textAscii);
    if (openings.isEmpty) return false;
    final apps = _compiledPaymentApps.find(text, textAscii);
    int first(_Span s) => tokens.indexWhere((t) => t.end > s.start);
    int last(_Span s) => tokens.lastIndexWhere((t) => t.start < s.end);
    bool opens(_Span app, _Span open) {
      final after = app.start >= open.end;
      final (a, b) = after ? (open, app) : (app, open);
      final from = last(a), to = first(b);
      if (to - from > (after ? 3 : 2) || _clauseBreak.hasMatch(text.substring(a.end, b.start))) return false;
      final next = last(app) + 1;
      return !tokens
              .getRange(from + 1, to)
              .any((t) => _linkBreak.contains(t.lower) || _accountWords.contains(t.lower)) &&
          !(after && next < tokens.length && _accountWords.contains(tokens[next].lower));
    }

    return openings.any((o) => !apps.any((a) => opens(a, o)));
  }

  /// A token of [words] within [before] tokens before [s] or [after]
  /// tokens after it (Latin tokens compared lower-case, Indic as written).
  static bool _near(List<_Token> tokens, _Span s, Set<String> words, {int before = 0, int after = 0}) {
    final first = tokens.indexWhere((t) => t.end > s.start);
    final last = tokens.lastIndexWhere((t) => t.start < s.end);
    if (first < 0 || last < 0) return false;
    for (var i = math.max(0, first - before); i < first; i++) {
      if (words.contains(tokens[i].lower)) return true;
    }
    for (var i = last + 1; i <= math.min(tokens.length - 1, last + after); i++) {
      if (words.contains(tokens[i].lower)) return true;
    }
    return false;
  }

  /// The first pair of non-overlapping spans of [a] and [b] at most
  /// [maxTokens] tokens apart.
  static void _pairNear(
    List<_Token> tokens,
    List<_Span> a,
    List<_Span> b,
    int maxTokens,
    void Function(_Span, _Span) onPair,
  ) {
    if (a.isEmpty || b.isEmpty) return;
    int first(_Span s) => tokens.indexWhere((t) => t.end > s.start);
    int last(_Span s) => tokens.lastIndexWhere((t) => t.start < s.end);
    for (final x in a) {
      for (final y in b) {
        if (y.start < x.end && x.start < y.end) continue;
        final gap = y.start >= x.end ? first(y) - last(x) : first(x) - last(y);
        if (gap <= maxTokens) {
          onPair(x, y);
          return;
        }
      }
    }
  }

  /// "no registration fee", "bina deposit", "koi fees nahi", "फीस नहीं":
  /// a negation within two tokens of the fee. Threats that demand the fee
  /// ("registration fee nahi doge to job cancel", "bina fee ke job nahi
  /// milegi") are not denials.
  static bool _feeDenied(String text, List<_Token> tokens, _Span s) {
    final first = tokens.indexWhere((t) => t.end > s.start);
    final last = tokens.lastIndexWhere((t) => t.start < s.end);
    if (first < 0 || last < 0) return false;
    for (var i = math.max(0, first - 2); i < first; i++) {
      final w = tokens[i].lower;
      if (!_negationsBefore.contains(w)) continue;
      if (_withoutWords.contains(w) && _hasFeeThreatAfter(text, tokens, last)) continue;
      return true;
    }
    for (var i = last + 1; i <= math.min(tokens.length - 1, last + 2); i++) {
      if (!_negationsAfter.contains(tokens[i].lower)) continue;
      final next = i + 1 < tokens.length ? tokens[i + 1].lower : null;
      // "aap koi fee nahi denge" still says there is no fee.
      final any = tokens.sublist(math.max(0, first - 2), first).any((t) => _koiWords.contains(t.lower));
      if (!any && next != null && _feeThreatPayVerbs.contains(next)) continue;
      return true;
    }
    return false;
  }

  static const _withoutWords = <String>{'bina', 'without', 'बिना'};
  static const _feeThreatPayVerbs = <String>{
    'doge', 'denge', 'diya', 'di', 'diye', 'bhara', 'bhari', 'bhare', 'bharoge', 'bharenge', //
    'kiya', 'karoge', 'karenge', 'bheja', 'bhejoge',
    'दोगे', 'देंगे', 'दिया', 'दी', 'दिए', 'भरा', 'भरी', 'भरे', 'भरोगे', 'भरेंगे',
    'किया', 'करोगे', 'करेंगे', 'भेजा', 'भेजोगे',
  };
  static const _laterThreatNegations = <String>{'nahi', 'nahin', 'nhi', 'not', 'cannot', 'नहीं', 'नही'};
  static const _koiWords = <String>{'koi', 'कोई'};
  static final _sentenceBreak = RegExp(r'[.;।?!]');

  static bool _hasFeeThreatAfter(String text, List<_Token> tokens, int last) {
    for (var i = last + 1; i < tokens.length; i++) {
      if (_sentenceBreak.hasMatch(text.substring(tokens[i - 1].end, tokens[i].start))) return false;
      final w = tokens[i].lower;
      final contracted =
          w == 't' &&
          i > last + 1 &&
          (tokens[i - 1].lower == 'won' || tokens[i - 1].lower == 'can') &&
          text.substring(tokens[i - 1].end, tokens[i].start) == "'";
      if (!_laterThreatNegations.contains(w) && !contracted) continue;
      var deniedByKoi = false;
      for (var j = math.max(last + 1, i - 2); j < i; j++) {
        if (_koiWords.contains(tokens[j].lower)) {
          deniedByKoi = true;
          break;
        }
      }
      if (!deniedByKoi) return true;
    }
    return false;
  }

  static const _negationInterveners = <String>{
    'hi', 'bhi', 'to', 'toh', 'koi', 'abhi', 'tak', 'id', 'number', 'no', 'bana', 'bani', //
    'ही', 'भी', 'तो', 'कोई', 'अभी', 'तक', 'आईडी', 'नंबर', 'बना', 'बनी',
  };
  static const _afterNegationClosers = <String>{
    'hai', 'hain', 'he', 'h', 'tha', 'thi', 'the', 'hoga', 'hogi', 'hua', 'hui', 'hue', //
    'bana', 'bani', 'sir', 'ji', 'madam', 'bhai', 'bhaiya', 'abhi', 'tak',
    'है', 'हैं', 'था', 'थी', 'थे', 'होगा', 'होगी', 'हुआ', 'हुई', 'हुए', 'बना', 'बनी', 'सर', 'जी', 'अभी', 'तक',
  };
  static final _changeBeforeNegations = _negationsBefore.union(_changeNegations);

  static final _forbidTermRe = RegExp(r'(?:^|\s)(?:mat|not|मत)(?:\s|$)');

  /// True when a payment-change phrase is denied right after it ("koi naya
  /// account nahi hai"), skipping phrases that already forbid the old account.
  static bool _paymentPhraseDenied(String text, List<_Token> tokens, _Span s) {
    if (_forbidTermRe.hasMatch(s.term)) return false;
    return _deniedAfter(text, tokens, s);
  }

  /// True when a change verb is negated before it (ignoring the "no" of
  /// "account no") or right after it ("change hua nahi hai").
  static bool _changeVerbDenied(String text, List<_Token> tokens, _Span s) {
    final first = tokens.indexWhere((t) => t.end > s.start);
    if (first >= 0) {
      for (var i = math.max(0, first - 2); i < first; i++) {
        final w = tokens[i].lower;
        if (w == 'no' && i > 0 && tokens[i - 1].lower == 'account') continue;
        if (_changeBeforeNegations.contains(w)) return true;
      }
    }
    return _deniedAfter(text, tokens, s);
  }

  /// A negation within two tokens after [s] in the same clause ("change hua
  /// nahi hai", "naya account nahi hai"), excluding a "nahi" that belongs to
  /// a following verb ("naya account nahi mila", "change ho gaya nahi to...").
  static bool _deniedAfter(String text, List<_Token> tokens, _Span s) {
    final last = tokens.lastIndexWhere((t) => t.start < s.end);
    if (last < 0) return false;
    var prevEnd = s.end;
    for (var i = last + 1; i <= math.min(tokens.length - 1, last + 2); i++) {
      if (_clauseBreak.hasMatch(text.substring(prevEnd, tokens[i].start))) return false;
      if (i == last + 2 && !_negationInterveners.contains(tokens[last + 1].lower)) return false;
      if (_negationsAfter.contains(tokens[i].lower)) {
        if (i + 1 >= tokens.length) return true;
        if (_clauseBreak.hasMatch(text.substring(tokens[i].end, tokens[i + 1].start))) return true;
        if (_afterNegationClosers.contains(tokens[i + 1].lower)) return true;
        return false;
      }
      prevEnd = tokens[i].end;
    }
    return false;
  }

  static List<_Token> _tokens(String text, bool textAscii) => [
    for (final m in _tokenRe.allMatches(text)) _makeToken(m.start, m.end, m.group(0)!, textAscii),
  ];

  static _Token _makeToken(int start, int end, String s, bool textAscii) =>
      _Token(start, end, s, s.toLowerCase(), textAscii || isLatin(s));

  static const _bankWords = <String>{
    'upi', 'atm', 'card', 'debit', 'credit', 'bank', 'account', 'khata', 'khaata', 'transaction', //
    'gpay', 'phonepe', 'paytm', 'bhim', 'wallet', 'otp', 'cvv',
    'यूपीआई', 'एटीएम', 'कार्ड', 'डेबिट', 'क्रेडिट', 'बैंक', 'खाता', 'खाते', 'अकाउंट', 'फोनपे', 'पेटीएम', 'ओटीपी', 'सीवीवी',
  };
  static const _addressWords = <String>{
    'address', 'pata', 'area', 'city', 'sheher', 'shehar', 'ghar', 'delivery', 'deliver', 'parcel', 'courier', 'order', 'location', //
    'पता', 'पते', 'एड्रेस', 'एरिया', 'शहर', 'घर', 'डिलीवरी', 'डिलिवरी', 'डिलीवर', 'पार्सल', 'कूरियर', 'कोरियर', 'ऑर्डर', 'लोकेशन',
  };

  /// "PIN code" is the postal one, unless the nearest word that tells the two
  /// apart is about a bank: "ATM ka PIN code".
  static bool _isPostalPin(List<_Token> tokens, int i) {
    final word = tokens[i].lower;
    final next = i + 1 < tokens.length ? tokens[i + 1].lower : '';
    final isPinCode =
        word.contains('पिनकोड') ||
        ((word == 'pin' || word.startsWith('पिन')) && (next == 'code' || next.startsWith('कोड')));
    if (!isPinCode) return false;
    for (var d = 1; d < tokens.length; d++) {
      final near = {if (i >= d) tokens[i - d].lower, if (i + d < tokens.length) tokens[i + d].lower};
      if (near.any(_bankWords.contains)) return false;
      if (near.any(_addressWords.contains)) return true;
    }
    return true;
  }

  static String? _credentialOf(_Token t) {
    if (t.latin) return credentialNouns[t.lower];
    for (final e in _indicCredentials) {
      if (t.text.contains(e.key)) return e.value;
    }
    return null;
  }

  static bool _isVerb(_Token t) {
    if (t.latin) return requestVerbs.contains(t.lower);
    for (final v in _indicVerbs) {
      if (t.text.contains(v)) return true;
    }
    return false;
  }

  /// The exact words: the whole segment when short, else the match with two
  /// tokens of context on each side.
  static String _quote(String text, List<_Token> tokens, int start, int end) {
    if (tokens.length <= 12) return text.trim();
    var first = tokens.indexWhere((t) => t.end > start);
    var last = tokens.lastIndexWhere((t) => t.start < end);
    if (first < 0) first = 0;
    if (last < 0) last = tokens.length - 1;
    first = math.max(0, first - 2);
    last = math.min(tokens.length - 1, last + 2);
    return text.substring(tokens[first].start, tokens[last].end);
  }
}

class _CompiledTerms {
  _CompiledTerms(List<String> terms) {
    final latin = <(String, RegExp)>[];
    final bodies = <String>[];
    final indic = <String>[];
    for (final term in terms) {
      if (ScamLexicon.isLatin(term)) {
        final body = term.split(ScamLexicon._wsRe).map(RegExp.escape).join(r'\s+');
        bodies.add(body);
        latin.add((term, RegExp('(?<![a-z0-9])$body(?![a-z0-9])', caseSensitive: false)));
      } else {
        indic.add(term);
      }
    }
    _latinEntries = latin;
    _latinAny = bodies.isEmpty
        ? null
        : RegExp('(?<![a-z0-9])(?:${bodies.join('|')})(?![a-z0-9])', caseSensitive: false);
    _indicTerms = indic;
  }

  late final List<(String, RegExp)> _latinEntries;
  late final RegExp? _latinAny;
  late final List<String> _indicTerms;

  List<_Span> find(String text, bool textAscii) {
    List<_Span>? out;
    final any = _latinAny;
    if (any != null && any.hasMatch(text)) {
      out = <_Span>[];
      for (final (term, re) in _latinEntries) {
        for (final m in re.allMatches(text)) {
          out.add(_Span(m.start, m.end, term));
        }
      }
    }
    if (!textAscii) {
      for (final term in _indicTerms) {
        var i = text.indexOf(term);
        while (i >= 0) {
          (out ??= <_Span>[]).add(_Span(i, i + term.length, term));
          i = text.indexOf(term, i + term.length);
        }
      }
    }
    if (out == null || out.isEmpty) return const [];
    if (out.length > 1) out.sort((a, b) => a.start.compareTo(b.start));
    return out;
  }
}
