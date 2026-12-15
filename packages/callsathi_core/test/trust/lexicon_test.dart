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
