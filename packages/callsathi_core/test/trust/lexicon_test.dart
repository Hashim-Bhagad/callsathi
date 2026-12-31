import 'package:callsathi_core/trust.dart';
import 'package:test/test.dart';

Set<String> cats(String text) => {for (final h in ScamLexicon.scan(text)) h.category.code};

void main() {
  group('strong: credential noun within 6 tokens of a request verb', () {
    final cases = {
      'English': 'please tell me the OTP you received',
      'English read out': 'read out the six digit OTP',
      'Hinglish': 'sir OTP bata dijiye',
      'Hinglish PIN': 'apna UPI pin daalo abhi',
      'Hindi': 'अपना ओटीपी बताइए',
      'Marathi': 'तुमचा ओटीपी सांगा',
      'Marathi romanised': 'OTP sanga lagech',
      'Tamil': 'உங்கள் ஓடிபி சொல்லுங்க',
      'Tamil romanised': 'OTP sollunga sir',
      'CVV': 'card ka CVV share karo',
      'password': 'net banking password bhejo',
    };
    cases.forEach((lang, text) {
      test(lang, () {
        final hits = ScamLexicon.scan(text, segmentIndex: 4);
        final h = hits.firstWhere((h) => h.category == ScamCategory.credentialRequest);
        expect(h.strong, isTrue);
        expect(h.quote, text, reason: 'short segments quote the exact original words');
        expect(h.segmentIndex, 4);
      });
    });

    test('the reason names the credential', () {
      final h = ScamLexicon.scan('apna CVV batao').single;
      expect(h.reasonText, 'Asked for your CVV');
    });

    test('a noun far from the verb is not a hit', () {
      expect(cats('OTP aaya hai kya main baad mein aapko yeh sab kuch zaroor batata hoon bata'),
          isNot(contains('credential_request')));
    });

    test('a bare credential noun is not a hit', () {
      expect(cats('OTP aa gaya'), isEmpty);
    });

    test('postal PIN code is not a credential request, while banking PIN code still is', () {
      for (final safe in [
        'apna PIN code bata dijiye',
        'delivery ke liye area pin code batao',
        'पिनकोड बताइए',
        'अपना पिन कोड बता दीजिए',
        'pincode share karo sir',
        'courier wala bol raha hoon, parcel ke liye pin code bataiye',
        'credit card delivery ke liye address ka pin code bataiye',
        'aapka credit card deliver karna hai, pin code bataiye',
        'आपका डेबिट कार्ड घर भेजना है, पिन कोड बताइए',
        'UPI se payment kar dijiye aur pin code bata dijiye address ke liye',
        'payment ho gaya, ab apna pin code bhej do',
        'please tell me your area PIN code',
        'share your PIN code for the delivery',
        'डिलीवरी के लिए अपना पिन कोड बताइए',
        'अपने एरिया का पिनकोड बता दो',
      ]) {
        expect(cats(safe), isNot(contains('credential_request')), reason: safe);
      }
      for (final risky in [
        'apna UPI PIN code bata dijiye',
        'ATM PIN code batao',
        'bank card ka PIN code share karo',
        'apna MPIN code bataiye',
        'अपना यूपीआई पिन कोड बताइए',
        'Main SBI bank se bol raha hoon, apna PIN code bataiye',
        'bank se bol raha hoon, address verify karna hai, ATM ka PIN code batao',
        'PIN code bataiye apne ATM ka',
        'tell me your debit card PIN code',
        'अपने एटीएम का पिन कोड बताइए',
        'बैंक से बोल रहा हूं, अपना पिन कोड बताइए',
        'अपना पिन बताइए',
        'apna pin batao',
      ]) {
        expect(cats(risky), contains('credential_request'), reason: risky);
      }
    });

    test('long segments quote the match with context, exactly as said', () {
      const text = 'namaste ji main bank se nahi bol raha hoon bas ek kaam tha aap mujhe woh OTP bata dijiye na please abhi';
      final h = ScamLexicon.scan(text).firstWhere((h) => h.category == ScamCategory.credentialRequest);
      expect(text, contains(h.quote));
      expect(h.quote, contains('OTP bata'));
      expect(h.quote.length, lessThan(text.length));
    });
  });

  group('strong: other categories', () {
    test('digital arrest, in English, Hindi and Tamil', () {
      expect(cats('you are under digital arrest'), contains('digital_arrest'));
      expect(cats('आप डिजिटल अरेस्ट में हैं'), contains('digital_arrest'));
      expect(cats('டிஜிட்டல் அரெஸ்ட் ஆகிவிட்டீர்கள்'), contains('digital_arrest'));
    });

    test('CBI, police or customs with parcel or drugs', () {
      expect(cats('Mumbai police bol raha hoon, aapke parcel mein drugs mile'), contains('digital_arrest'));
      expect(cats('customs department, your parcel is held'), contains('digital_arrest'));
      expect(cats('पुलिस आपको गिरफ्तार करेगी'), contains('digital_arrest'));
      expect(cats('पोलीस अटक करतील'), contains('digital_arrest'));
      expect(cats('போலீஸ் உங்களை கைது செய்யும்'), contains('digital_arrest'));
    });

    test('police alone or a parcel alone is not strong', () {
      expect(cats('police station ke paas hai dukaan'), isNot(contains('digital_arrest')));
      expect(cats('aapka parcel kal aayega'), isNot(contains('digital_arrest')));
      expect(cats('कस्टमर का पार्सल आ गया'), isNot(contains('digital_arrest')), reason: 'customer is not customs');
    });

    test('remote-access apps', () {
      for (final t in ['AnyDesk download karo', 'install team viewer', 'QuickSupport app kholo', 'screen share kijiye', 'एनीडेस्क डाउनलोड करो']) {
        expect(cats(t), contains('remote_access'), reason: t);
      }
    });

    test('KYC with expire, block or suspend', () {
      expect(cats('your KYC has expired'), contains('fake_kyc'));
      expect(cats('KYC nahi kiya to account block ho jayega'), contains('fake_kyc'));
      expect(cats('आपका केवाईसी बंद हो जाएगा'), contains('fake_kyc'));
      expect(cats('KYC documents ready rakhna'), isNot(contains('fake_kyc')));
    });

    test('scan or collect request to receive money', () {
      expect(cats('yeh QR scan karo, refund aa jayega'), contains('collect_request'));
      expect(cats('collect request accept karo, paise milenge'), contains('collect_request'));
      expect(cats('scan karke payment kar do'), isNot(contains('collect_request')), reason: 'paying by scan is normal');
    });
  });

  group('app install and remote access', () {
    test('more remote-access apps', () {
      for (final t in [
        'please install AnyViewer',
        'Splashtop kholiye',
        'open Chrome Remote Desktop',
        'HelpWire download karo',
        'main aapko remote support de raha hoon',
        'mujhe remote access chahiye',
        'टीमव्यूअर डाउनलोड करो',
        'रिमोट एक्सेस दीजिए',
      ]) {
        final h = ScamLexicon.scan(t).where((h) => h.category == ScamCategory.remoteAccess).toList();
        expect(h, hasLength(1), reason: t);
        expect(h.single.strong, isTrue);
      }
    });

    test('told to install an app, an APK or a link: strong', () {
      for (final t in [
        'install this app',
        'download this APK I am sending',
        'download from this link',
        'app download karo abhi',
        'link bhej raha hoon, install kar lo',
        'apk file bhej raha hoon, khol ke dekho',
        'यह ऐप डाउनलोड करो',
        'लिंक से ऐप इंस्टॉल कीजिए',
        'एपीके फाइल भेज रहा हूँ',
      ]) {
        final h = ScamLexicon.scan(t).where((h) => h.category == ScamCategory.appInstall).toList();
        expect(h, hasLength(1), reason: t);
        expect(h.single.strong, isTrue);
        expect(h.single.reasonText, 'Asked you to install an app');
      }
    });

    test('a bare app, download or install is not a hit', () {
      for (final t in [
        'I downloaded the app yesterday',
        'app khul nahi raha',
        'download ho gaya',
        'install karo',
        'installed the new update',
        'ऐप अच्छा है',
      ]) {
        expect(cats(t), isNot(contains('app_install')), reason: t);
      }
    });

    test('a named remote-access app is reported as remote access, not twice', () {
      expect(cats('AnyDesk app install karo'), {'remote_access'});
    });
  });

  group('job and task scams', () {
    test('a job or task with a fee or deposit: strong', () {
      for (final t in [
        'pay the registration fee for the internship',
        'job confirm karne ke liye security deposit dena hoga',
        'refundable deposit for the work from home job',
        'telegram task ke liye 500 rupaye pay karo',
        'joining ke liye fees dena hoga',
        'training fee bharo, phir naukri pakki',
        'नौकरी के लिए फीस जमा करो',
        'जॉइनिंग फीस भरनी होगी',
        'registration fee nahi doge to job cancel ho jayegi',
        'bina registration fee ke job nahi milegi',
        'processing fee nahi bhara to job nahi milegi',
        'security deposit nahi kiya to offer letter cancel ho jayega',
        'रजिस्ट्रेशन फीस नहीं दोगे तो जॉब कैंसल हो जाएगी',
        'बिना रजिस्ट्रेशन फीस के नौकरी नहीं मिलेगी',
        'without registration fee you will not get the job',
        "without registration fee, you won't get the job",
      ]) {
        final h = ScamLexicon.scan(t).where((h) => h.category.code.startsWith('job_')).toList();
        expect(h.map((h) => h.category), [ScamCategory.jobFee], reason: '$t: strong hides its weak sibling');
        expect(h.single.reasonText, 'Offered a job for a fee');
      }
    });

    test('work from home or paid tasks alone: weak only', () {
      for (final t in [
        'we have a work from home role',
        'part-time job hai, daily payout milega',
        'bas like and subscribe karna hai, per task 50 rupaye',
        'rate the hotel and earn',
        'ghar baithe kamaye 5000 roz',
        'घर बैठे कमाएं',
        'पार्ट टाइम जॉब है',
      ]) {
        final hits = ScamLexicon.scan(t);
        expect(hits.map((h) => h.category), [ScamCategory.jobOffer], reason: t);
        expect(hits.single.strong, isFalse);
      }
    });

    test('an ordinary recruiter call has no strong hit', () {
      for (final t in [
        'Hi, I am calling from Infosys HR about the software engineer job. Are you free for an interview tomorrow?',
        'there is no registration fee for this job',
        'you can join this job without registration fee',
        'we charge zero processing fee for this internship',
        'no security deposit is needed for this job',
        'is naukri ke liye koi fees nahi hai',
        'bina registration fee ke job milegi',
        'bina fee ke job hai, koi charge nahi hai',
        'is job mein registration fee nahi deni hai',
        'aapko processing fee nahi bharna hai is job ke liye',
        'job interview ke liye koi fees nahi lagti',
        'is job ke liye aap koi registration fee nahi denge',
        'इस नौकरी के लिए कोई रजिस्ट्रेशन फीस नहीं है',
        'बिना किसी फीस के जॉब मिलेगी',
        'इस जॉब में कोई डिपॉजिट नहीं देना है',
        'internship ka offer letter mail kar diya hai',
      ]) {
        expect(ScamLexicon.scan(t).where((h) => h.strong), isEmpty, reason: t);
      }
    });

    test('a fee or deposit with no job is not a job hit', () {
      expect(cats('flat ka security deposit kitna hai'), isNot(contains('job_fee')));
      expect(cats('school ki fees jama karni hai'), isEmpty);
    });
  });

  group('investment scams', () {
    test('a returns promise alone: weak only', () {
      for (final t in [
        'guaranteed returns, double your money in a week',
        'stock tips group join kijiye',
        'trading tips milenge roz',
        'paisa double ho jayega',
        'पैसा डबल हो जाएगा',
      ]) {
        final hits = ScamLexicon.scan(t);
        expect(hits.map((h) => h.category), [ScamCategory.investmentTip], reason: t);
        expect(hits.single.strong, isFalse);
      }
    });

    test('a returns promise with an investment: strong', () {
      for (final t in [
        'invest 10000 and get guaranteed returns',
        'crypto investment with guaranteed profit',
        'trading mein paisa lagao, paisa double pakka',
        'शेयर बाजार में निवेश करो, पैसा डबल',
      ]) {
        final h = ScamLexicon.scan(t).where((h) => h.category == ScamCategory.guaranteedReturns).toList();
        expect(h, hasLength(1), reason: t);
        expect(h.single.reasonText, 'Promised guaranteed returns');
        expect(cats(t), isNot(contains('investment_tip')), reason: t);
      }
    });

    test('ordinary money talk is not an investment hit', () {
      expect(cats('maine mutual fund mein invest kiya hai'), isEmpty);
      expect(cats('stock khatam ho gaya, kal aayega'), isEmpty);
    });
  });

  group('electricity disconnection scams', () {
    test('a disconnection threat with call this number, pay now or tonight: strong', () {
      for (final t in [
        'your electricity will be disconnected tonight',
        'bijli kat jayegi, is number pe call karo',
        'aaj raat light connection cut ho jayega, pay now',
        'आज रात बिजली कट जाएगी',
        'बिजली का कनेक्शन कट होगा, इस नंबर पर कॉल करें',
      ]) {
        final h = ScamLexicon.scan(t).where((h) => h.category.code.startsWith('power_')).toList();
        expect(h.map((h) => h.category), [ScamCategory.powerCut], reason: t);
        expect(h.single.reasonText, 'Threatened to cut your electricity');
      }
    });

    test('a threat or a bill update alone: weak only', () {
      for (final t in ['bijli kat jayegi', 'electricity will be disconnected', 'aapka bill update nahi hua', 'बिल अपडेट करना है']) {
        final hits = ScamLexicon.scan(t);
        expect(hits.map((h) => h.category), [ScamCategory.powerBill], reason: t);
        expect(hits.single.strong, isFalse);
      }
    });

    test('tonight or call this number alone is not a hit', () {
      expect(cats('tonight we will deliver the tiles'), isEmpty);
      expect(cats('kal subah light chali gayi thi'), isEmpty);
    });
  });

  group('codes', () {
    test('every code parses back, old stored codes included', () {
      for (final c in ScamCategory.values) {
        expect(ScamCategory.fromCode(c.code), c);
      }
      for (final old in [
        'credential_request',
        'digital_arrest',
        'remote_access',
        'fake_kyc',
        'collect_request',
        'urgency',
        'secrecy',
        'authority',
        'account_block',
        'money_request',
      ]) {
        expect(ScamCategory.fromCode(old)?.code, old);
      }
      expect(ScamCategory.fromCode('no_such_code'), isNull);
    });

    test('reasons are plain: no em dash, never "fake"', () {
      for (final c in ScamCategory.values) {
        expect(c.reasonText, isNot(contains('\u2014')));
        expect(c.reasonText.toLowerCase(), isNot(contains('fake')));
      }
    });
  });

  group('weak categories in all five language groups', () {
    final cases = <String, Map<String, String>>{
      'urgency': {
        'en': 'do it immediately',
        'hinglish': 'turant karo',
        'hi': 'तुरंत कीजिए',
        'mr': 'लगेच करा',
        'ta': 'உடனே செய்யுங்கள்',
      },
      'secrecy': {
        'en': "don't tell anyone",
        'hinglish': 'kisi ko mat batana',
        'hi': 'किसी को मत बताना',
        'mr': 'कोणाला सांगू नका',
        'ta': 'யாருக்கும் சொல்லாதே',
      },
      'authority': {
        'en': 'I am the director',
        'hinglish': 'ceo bol raha hu',
        'hi': 'मैं अधिकारी हूँ',
        'mr': 'मी अधिकारी आहे',
        'ta': 'நான் அதிகாரி',
      },
      'account_block': {
        'en': 'your account blocked today',
        'hinglish': 'account band ho jayega',
        'hi': 'खाता ब्लॉक हो जाएगा',
        'mr': 'खाते बंद होईल',
        'ta': 'கணக்கு முடக்கப்படும்',
      },
      'money_request': {
        'en': 'send money now',
        'hinglish': 'paise bhejo',
        'hi': 'पैसे भेजो',
        'mr': 'पैसे पाठवा',
        'ta': 'பணம் அனுப்புங்கள்',
      },
    };
    cases.forEach((cat, byLang) {
      byLang.forEach((lang, text) {
        test('$cat ($lang)', () {
          final hits = ScamLexicon.scan(text).where((h) => h.category.code == cat).toList();
          expect(hits, hasLength(1), reason: text);
          expect(hits.single.strong, isFalse);
        });
      });
    });
  });

  group('matching', () {
    test('Latin script matches whole words only: "pin" never matches "spinning"', () {
      expect(cats('the spinning wheel, please tell'), isEmpty);
      expect(cats('pinpoint it and tell me'), isEmpty);
      expect(cats('tell me your pin'), contains('credential_request'));
      expect(cats('secretary se baat karo'), isEmpty, reason: '"secret" inside "secretary"');
      expect(cats('URGENT'), contains('urgency'), reason: 'case-insensitive');
    });

    test('Indic scripts match as substrings', () {
      // "गुप्त" inside "गुप्तता", "तुरंत" glued to a particle.
      expect(cats('इसकी गुप्तता रखें'), contains('secrecy'));
      expect(cats('तुरंतही'), contains('urgency'));
    });

    test('one hit per category per segment, strong first', () {
      final hits = ScamLexicon.scan('turant turant OTP batao, urgent hai');
      expect(hits.where((h) => h.category == ScamCategory.urgency), hasLength(1));
      expect(hits.first.category, ScamCategory.credentialRequest);
    });

    test('ordinary business talk has no hits', () {
      for (final t in [
        '20 boxes tiles ka rate 12000 hai',
        'kal subah delivery ho jayegi',
        'payment UPI se kar dena',
        'नमस्ते, माल कल पहुंचेगा',
      ]) {
        expect(cats(t), isEmpty, reason: t);
      }
    });
  });
}
