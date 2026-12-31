import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'memory_builders.dart' show istMs;

void main() {
  group('E.164 for Indian numbers', () {
    test('every common way of writing a mobile number', () {
      for (final raw in ['098765 43210', '+91 98765-43210', '0091 9876543210', '919876543210', '9876543210', ' (98765) 43210 ']) {
        expect(normaliseE164(raw), '+919876543210', reason: raw);
      }
    });

    test('foreign numbers keep their code; short codes and sender ids are not numbers', () {
      expect(normaliseE164('+1 415 555 0100'), '+14155550100');
      expect(normaliseE164('VM-HDFCBK'), isNull);
      expect(normaliseE164('121'), isNull);
      expect(normaliseE164(''), isNull);
      expect(normaliseOrRaw(' 121 '), '121');
    });
  });

  group('amounts in paise', () {
    test('spoken and written rupees', () {
      expect(parseAmountPaise('12 hazaar'), 1200000);
      expect(parseAmountPaise('barah hazaar'), 1200000);
      expect(parseAmountPaise('barah hazaar paanch sau'), 1250000);
      expect(parseAmountPaise('barah hazaar,paanch sau'), 1250000);
      expect(parseAmountPaise('₹12,000'), 1200000);
      expect(parseAmountPaise('Rs. 12000/-'), 1200000);
      expect(parseAmountPaise('12k'), 1200000);
      expect(parseAmountPaise('1.5 lakh'), 15000000);
      expect(parseAmountPaise('dedh lakh'), 15000000);
      expect(parseAmountPaise('2 crore'), 2000000000);
      expect(parseAmountPaise('पाँच सौ रुपये'), 50000);
      expect(parseAmountPaise('no amount'), isNull);
    });

    test('Feat H1: fraction words, the numbers from 21 to 99, and compounds', () {
      expect(parseAmountPaise('saadhe teen hazaar'), 350000);
      expect(parseAmountPaise('sadhe teen hazaar'), 350000);
      expect(parseAmountPaise('saade paanch sau'), 55000);
      expect(parseAmountPaise('paune do hazaar'), 175000);
      expect(parseAmountPaise('sawa do lakh'), 22500000);
      expect(parseAmountPaise('sava lakh'), 12500000);
      expect(parseAmountPaise('sava sau'), 12500);
      expect(parseAmountPaise('paune sau'), 7500);
      expect(parseAmountPaise('saadhe 3 hazaar'), 350000);
      expect(parseAmountPaise('ek lakh saath hazaar'), 16000000);
      expect(parseAmountPaise('sath hazaar'), 6000000);
      expect(parseAmountPaise('pachpan hazaar'), 5500000);
      expect(parseAmountPaise('ikkis sau'), 210000);
      expect(parseAmountPaise('bais hazaar'), 2200000);
      expect(parseAmountPaise('pachattar hazaar'), 7500000);
      expect(parseAmountPaise('do hazaar aur paanch sau'), 250000);
      expect(parseAmountPaise('teen sau pachas'), 35000);
      expect(parseAmountPaise('two thousand five hundred'), 250000);
      expect(parseAmountPaise('one hundred twenty five'), 12500);
      expect(parseAmountPaise('fifteen hundred'), 150000);
      expect(parseAmountPaise('साढ़े तीन हज़ार'), 350000);
    });

    test('Devanagari number words', () {
      expect(parseAmountPaise('एक सौ पच्चीस रुपये'), 12500);
      expect(parseAmountPaise('तीस हजार'), 3000000);
      expect(parseAmountPaise('सात सौ'), 70000);
      expect(parseAmountPaise('आठ हजार पांच सौ'), 850000);
      expect(parseAmountPaise('सात सौ पचास'), 75000);
      expect(parseAmountPaise('छह लाख पचास हजार'), 65000000);
      expect(parseAmountPaise('नौ सौ निन्यानवे रुपये'), 99900);
      expect(parseAmountPaise('सात सौ सत्तर रुपये'), 77000);
      expect(parseAmountPaise('आठ सौ अस्सी'), 88000);
      expect(parseAmountPaise('तीस हजार सत्तर'), 3007000);
      expect(parseAmountPaise('एक लाख पैंतीस हजार'), 13500000);
      expect(parseAmountPaise('ग्यारह हजार पांच सौ'), 1150000);
      expect(parseAmountPaise('अड़तीस हजार सड़सठ रुपये'), 3806700);
    });

    test('Feat H1: words that do not read as one amount give null, so the model value is used', () {
      expect(parseAmountPaise('ek lakh kuch hazaar'), isNull, reason: 'an unknown word between a number and its multiplier');
      expect(parseAmountPaise('paanch ya hazaar'), isNull);
      expect(parseAmountPaise('ek lakh kuch do hazaar'), isNull);
      expect(parseAmountPaise('saadhe lagbhag teen hazaar'), isNull);
      expect(parseAmountPaise('das bees hazaar'), isNull, reason: 'a range, not 30,000');
      expect(parseAmountPaise('5000 se 6000'), isNull);
      expect(parseAmountPaise('do lakh hazaar'), isNull);
      // A multiplier with no readable number before it never returns only the tail.
      expect(parseAmountPaise('a hundred and fifty'), isNull);
      expect(parseAmountPaise('a thousand five hundred'), isNull);
      expect(parseAmountPaise('hazaar paanch sau'), isNull);
      expect(parseAmountPaise('kuch hazaar paanch sau'), isNull);
      expect(parseAmountPaise('शंभर हजार पांच सौ'), isNull);
      expect(parseAmountPaise('ke saath hazaar paanch sau'), isNull);
      // "che" is Marathi/Gujarati ("of"/"is"), read as 6 only before a multiplier.
      expect(parseAmountPaise('che sau'), 60000);
      expect(parseAmountPaise('paanch sau che'), 50000);
      expect(parseAmountPaise('500 che'), 50000);
      // Only partly understood.
      expect(parseAmountPaise('aath sau pannaas-saath rupaye'), isNull);
      expect(parseAmountPaise('nau sau ninyanaway rupaye'), isNull, reason: 'a spelling the table does not have');
      expect(parseAmountPaise('nau sau ninyanaway'), isNull);
      expect(parseAmountPaise('एक हजार पाचशे रुपये'), isNull);
      expect(parseAmountPaise('दोनशे सत्तर'), isNull);
      expect(parseAmountPaise('दोन हजार'), isNull);
      // Ranges.
      expect(parseAmountPaise('paanch sau chhe sau'), isNull);
      expect(parseAmountPaise('5,6 hazaar'), isNull);
      expect(parseAmountPaise('paanch-chhe hazaar'), isNull);
      // Two readings.
      expect(parseAmountPaise('ek lakh pachas'), isNull);
      expect(parseAmountPaise('1 lakh 20'), isNull);
      expect(parseAmountPaise('paanch hazaar do'), isNull);
      expect(parseAmountPaise('paanch hazaar das din'), isNull);
      expect(parseAmountPaise('ek sau do rupaye'), 10200);
      expect(parseAmountPaise('पांच सौ छै'), 50000);
      // Words around a clear amount are fine.
      for (final (text, rupees) in [
        ('₹5,20,000', 520000), ('₹62 per kg', 62), ('450 rupaye box', 450), ('Rs. 12,500/- only', 12500), ('advance 5000', 5000), //
        ('paanch hazaar advance', 5000), ('do hazaar rupaye ka', 2000), ('barah sau pachas rupaye kilo', 1250), ('1.5 lakh cash', 150000), //
        ('dedh lakh tak', 150000), ('ek lakh bees hazaar', 120000), ('one lakh twenty five thousand', 125000), ('ढाई लाख रुपये', 250000), //
        ('२५,००० रुपये', 25000), ('तीन हजार रुपये महीना', 3000), ('1 lakh 20 hazaar', 120000), ('साढ़े सात सौ रुपये', 750), //
      ]) {
        expect(parseAmountPaise(text), rupees * 100, reason: text);
      }
      expect(parseAmountPaise('lagbhag paanch hazaar tak'), 500000);
    });

    test('"saath" is 60 in an amount and "with" after any other word', () {
      expect(parseAmountPaise('saath hazaar'), 6000000);
      expect(parseAmountPaise('ek lakh saath hazaar'), 16000000);
      expect(parseAmountPaise('Raju ke saath do hazaar'), 200000);
      expect(parseAmountPaise('uske saath paanch sau'), 50000);
      expect(parseAmountPaise('do hazaar Raju ke saath'), 200000);
      expect(parseAmountPaise('ke saath hazaar'), isNull, reason: 'no number of its own: the model value is used');
      // Hindi has one word for 62: "saath do" is not it. English does split.
      expect(parseAmountPaise('saath do hazaar'), isNull);
      expect(parseAmountPaise('bees paanch hazaar'), isNull);
      expect(parseAmountPaise('twenty-five thousand'), 2500000);
    });

    test('formatted the Indian way', () {
      expect(formatRupees(1200000), '₹12,000');
      expect(formatRupees(12000000), '₹1,20,000');
      expect(formatRupees(1200050), '₹12,000.50');
    });

    test('Devanagari digits and non-descending multiplier scales', () {
      expect(parseAmountPaise('१२ हजार'), 1200000);
      expect(parseAmountPaise('५००० रुपये'), 500000);
      expect(parseAmountPaise('₹१२,०००'), 1200000);
      expect(parseAmountPaise('12 hazaar 5000'), isNull);
      expect(parseAmountPaise('12 hazaar aur 5000'), isNull);
      expect(parseAmountPaise('do hazaar paanch lakh'), isNull);
      expect(parseAmountPaise('12 hazaar 500'), 1250000);
    });

    test('extractNumbers normalises words, multipliers, Devanagari digits and keeps precision', () {
      expect(extractNumbers('20 box ka barah hazaar hoga'), {'20', '12000'});
      expect(extractNumbers('12 hazaar aur 5000 advance'), {'12000', '5000'});
      expect(extractNumbers('12 hazaar 5000 advance'), {'12000', '5000'});
      expect(extractNumbers('do hazaar aur paanch sau'), {'2500'});
      expect(extractNumbers('१२ हजार, ५००, 1.5 lakh, 12k'), {'12000', '500', '150000'});
      expect(extractNumbers('Raju ke saath ₹1,20,000.00 aur ₹68.50'), {'120000', '68.5'});
      expect(extractNumbers('Order 123456789012345678'), {'123456789012345678'});
      expect(extractNumbers('will do paint tin one-time', skipAmbiguousStandalone: true), isEmpty);
      expect(extractNumbers('do hazaar', skipAmbiguousStandalone: true), {'2000'});
      expect(extractNumbers('che sau'), {'600'});
      expect(extractNumbers('paanch sau che'), {'500'});
      expect(extractNumbers('500 che'), {'500'});
      expect(extractNumbers('नौ सौ निन्यानवे रुपये'), {'999'});
    });
  });

  group('Feat L3: a time said in the due phrase', () {
    test('a clear time is read in IST', () {
      expect(dueTimeOfDayMinutes('aaj dopahar 12 baje tak'), 12 * 60);
      expect(dueTimeOfDayMinutes('12 baje tak'), 12 * 60);
      expect(dueTimeOfDayMinutes('kal shaam 7 baje'), 19 * 60);
      expect(dueTimeOfDayMinutes('subah 9 baje tak'), 9 * 60);
      expect(dueTimeOfDayMinutes('dopahar 2 baje'), 14 * 60);
      expect(dueTimeOfDayMinutes('raat 9 baje'), 21 * 60);
      expect(dueTimeOfDayMinutes('shaam saadhe 5 baje'), 17 * 60 + 30);
      expect(dueTimeOfDayMinutes('kal 5 pm'), 17 * 60);
      expect(dueTimeOfDayMinutes('by 10:30 am'), 10 * 60 + 30);
      expect(dueTimeOfDayMinutes('subah das baje'), 10 * 60);
      expect(dueTimeOfDayMinutes('कल शाम 5 बजे'), 17 * 60);
      expect(dueTimeOfDayMinutes('कल शाम साढ़े पांच बजे'), 17 * 60 + 30);
      expect(dueTimeOfDayMinutes('நாளை காலை 9 மணிக்கு'), 9 * 60);
    });

    test('a time written with a dot keeps its hour and minutes', () {
      for (final (said, minutes) in [
        ('kal 4.10 pm tak bhej dunga', 16 * 60 + 10),
        ('2.05 pm', 14 * 60 + 5),
        ('11.12 am', 11 * 60 + 12),
        ('kal 5.30 pm', 17 * 60 + 30),
        ('kal 5.30pm', 17 * 60 + 30),
        ('by 9.45 a.m.', 9 * 60 + 45),
        ('kal shaam 4.10 baje', 16 * 60 + 10),
        ('कल शाम 4.10 बजे', 16 * 60 + 10),
        ('कल शाम ४.१० बजे तक', 16 * 60 + 10),
      ]) {
        expect(dueTimeOfDayMinutes(said), minutes, reason: said);
      }
      expect(dueTimeOfDayMinutes('subah 9.5 baje'), isNull, reason: 'never 5 am');
      expect(resolveDueAtMs('kal 4.10 pm', null, istMs(2026, 12, 30, 15)), istMs(2026, 12, 31, 16, 10));
    });

    test('a dot in a date, an amount or a sentence leaves the time as it was', () {
      for (final (said, minutes) in [
        ('25.12.2026 ko 5 pm', 17 * 60),
        ('25.12 ko shaam 5 baje', 17 * 60),
        ('Rs 12.50 kal 5 pm tak', 17 * 60),
        ('1.5 lakh kal 5 pm tak', 17 * 60),
        ('डेढ़ लाख यानी 1.5 लाख कल शाम 5 बजे', 17 * 60),
        ('Friday. 5 pm', 17 * 60),
        ('kal.5 pm', 17 * 60),
        ('kal 5 p.m.', 17 * 60),
        ('kal 4:10 pm', 16 * 60 + 10),
        ('kal subah 9 baje. Pakka.', 9 * 60),
        ('2.5 ton maal kal tak', null),
        ('kal 4.10 tak', null),
        ('kal 62.50 ke rate pe', null),
        ('5.30 pm nahi', null),
        ('4.10 pm ya 5.30 pm', null),
        ('raat 12.00 baje', null),
        ('subah 10.30 se 2 baje', null),
        ('subah 10:30 se 2 baje', null),
      ]) {
        expect(dueTimeOfDayMinutes(said), minutes, reason: said);
      }
    });

    test('no time, or one that is not clear, gives null (end of day)', () {
      expect(dueTimeOfDayMinutes('kal tak'), isNull);
      expect(dueTimeOfDayMinutes(null), isNull);
      expect(dueTimeOfDayMinutes('kal 5 baje'), isNull, reason: 'morning or evening?');
      expect(dueTimeOfDayMinutes('raat 12 baje tak'), isNull, reason: 'the end of the day is the default');
      expect(dueTimeOfDayMinutes('12 baje nahi, shaam 7 baje'), isNull, reason: 'negated');
      expect(dueTimeOfDayMinutes('subah ya shaam 7 baje'), isNull);
      expect(dueTimeOfDayMinutes('5 pm or 7 pm'), isNull);
      for (final s in ['कल 5 बजे', 'रात 12 बजे', 'शाम 5 बजे नहीं', 'शाम को 5 लोग', 'सुबह दस से दो बजे तक', 'காலை 9 மணி நேரம்']) {
        expect(dueTimeOfDayMinutes(s), isNull, reason: s);
      }
    });

    test('the time lands on that IST day', () {
      final ms = istDayTimeMs(DateTime.utc(2025, 12, 6), 12 * 60);
      expect(ms, DateTime.utc(2025, 12, 6, 6, 30).millisecondsSinceEpoch);
    });

    test('a time alone uses the next occurrence, with an explicit date taking priority', () {
      final day = DateTime.utc(2026, 12, 15);
      final call = istDayTimeMs(day, 10 * 60);
      expect(resolveDueAtMs('12 baje', null, call), istDayTimeMs(day, 12 * 60));
      expect(resolveDueAtMs('shaam 7 baje', null, call), istDayTimeMs(day, 19 * 60));
      expect(resolveDueAtMs('subah 9 baje', null, call), istDayTimeMs(DateTime.utc(2026, 12, 16), 9 * 60));
      expect(resolveDueAtMs('12 baje', '2026-12-17', call), istDayTimeMs(DateTime.utc(2026, 12, 17), 12 * 60));
      expect(resolveDueAtMs('aaj 5 baje', null, call), endOfIstDayMs(day));
      expect(resolveDueAtMs('कल शाम 5 बजे', null, call), istDayTimeMs(DateTime.utc(2026, 12, 16), 17 * 60));
      expect(resolveDueAtMs('நாளை காலை 9 மணிக்கு', null, call), istDayTimeMs(DateTime.utc(2026, 12, 16), 9 * 60));
      expect(resolveDueAtMs('நாளை மறுநாள் மாலை 5 மணிக்கு', null, call), istDayTimeMs(DateTime.utc(2026, 12, 17), 17 * 60));
      // A Monday that is not read: no date, never today.
      expect(resolveDueAtMs('திங்கட்கிழமை மாலை 5 மணிக்கு', null, call), isNull);
      expect(resolveDueAtMs('shaam 7 baje – pakka', null, call), istDayTimeMs(day, 19 * 60));
      expect(resolveDueAtMs(null, null, call), isNull);
    });
  });

  group('due phrases against the call date (IST)', () {
    // Sat Dec 6 2025, 11:16 IST.
    const call = 1765000000000;
    DateTime d(int y, int m, int day) => DateTime.utc(y, m, day);

    test('relative words', () {
      expect(resolveDuePhrase('kal tak', call), d(2025, 12, 7));
      expect(resolveDuePhrase('parso', call), d(2025, 12, 8));
      expect(resolveDuePhrase('aaj shaam', call), d(2025, 12, 6));
      expect(resolveDuePhrase('agle hafte', call), d(2025, 12, 13));
      expect(resolveDuePhrase('3 din mein', call), d(2025, 12, 9));
      expect(resolveDuePhrase('naalai', call), d(2025, 12, 7));
      expect(resolveDuePhrase('aaj se 10 din mein', call), d(2025, 12, 16));
      expect(resolveDuePhrase('3 days from today', call), d(2025, 12, 9));
      expect(resolveDuePhrase('kal se 5 din', call), d(2025, 12, 12));
      expect(resolveDuePhrase('आज से 10 दिन में', call), d(2025, 12, 16));
      expect(resolveDuePhrase('aaj se do hafte mein', call), d(2025, 12, 20));
    });

    test('a span from a day that is not a due day', () {
      for (final s in ['aaj se 10 din pehle', 'kal se 5 din tak', 'aaj se 2 mahine mein', 'aaj se 3 working days mein', '3 दिन पहले', 'उद्या नको']) {
        expect(resolveDuePhrase(s, call), isNull, reason: s);
      }
      expect(resolveDueAtMs('aaj se 2 mahine mein', '2026-02-06', call), endOfIstDayMs(d(2026, 2, 6)));
      expect(resolveDuePhrase('kal se 5 din ki chutti', call), d(2025, 12, 7));
      expect(resolveDuePhrase('aaj se kaam shuru', call), d(2025, 12, 6));
      expect(resolveDuePhrase('उद्या देतो', call), d(2025, 12, 7));
    });

    test('weekdays are the next one, never today', () {
      expect(resolveDuePhrase('shukravar tak', call), d(2025, 12, 12));
      expect(resolveDuePhrase('by Monday', call), d(2025, 12, 8));
      expect(resolveDuePhrase('shanivar', call), d(2025, 12, 13));
    });

    test('a day of the month already past rolls to next month', () {
      expect(resolveDuePhrase('10 tarikh', call), d(2025, 12, 10));
      expect(resolveDuePhrase('5 tarikh ko', call), d(2026, 1, 5));
    });

    test('next month with a day number resolves in the following month', () {
      final dec3 = istDayTimeMs(d(2026, 12, 3), 10 * 60);
      expect(resolveDuePhrase('agle mahine ki 10 tarikh ko de dunga', dec3), d(2027, 1, 10));
      expect(resolveDuePhrase('next month 10 tarikh', dec3), d(2027, 1, 10));
      expect(resolveDuePhrase('the 10th of next month', dec3), d(2027, 1, 10));
      expect(resolveDuePhrase('अगले महीने की 10 तारीख', dec3), d(2027, 1, 10));
      final dec30 = istDayTimeMs(d(2026, 12, 30), 10 * 60);
      expect(resolveDuePhrase('agle mahine ki 31 tarikh', dec30), d(2027, 1, 31));
      expect(resolveDuePhrase('10 tarikh', dec3), d(2026, 12, 10));
      expect(resolveDuePhrase('agle mahine ki 31 tarikh', istDayTimeMs(d(2027, 1, 5), 0)), isNull, reason: 'no 31 February');
      for (final s in ['next month', 'next month Monday', 'next to next month 10 tarikh']) {
        expect(resolveDuePhrase(s, dec3), isNull, reason: s);
      }
    });

    test('plain calendar dates with a month name or slash resolve directly', () {
      final dec16 = istDayTimeMs(d(2026, 12, 16), 10 * 60);
      expect(resolveDuePhrase('25 December ko shaam 4 baje milte hain', dec16), d(2026, 12, 25));
      expect(resolveDuePhrase('25/12 ko 4 baje milte hain', dec16), d(2026, 12, 25));
      expect(resolveDuePhrase('December 25', dec16), d(2026, 12, 25));
      expect(resolveDuePhrase('5 March', dec16), d(2027, 3, 5));
      expect(resolveDuePhrase('25 दिसंबर तक', dec16), d(2026, 12, 25));
      expect(resolveDuePhrase('25/12/2026', dec16), d(2026, 12, 25));
      expect(resolveDuePhrase('5 March 2028', dec16), d(2028, 3, 5));
      expect(resolveDuePhrase('the 5th of March 2028', dec16), d(2028, 3, 5));
      expect(resolveDuePhrase('फरवरी महीने की 15 तारीख को', dec16), d(2027, 2, 15));
      expect(resolveDueAtMs('3 Dec', '2026-12-03', dec16), endOfIstDayMs(d(2026, 12, 3)), reason: 'just gone, not next year');
      expect(resolveDueAtMs('25 December', '2027-12-25', dec16), endOfIstDayMs(d(2027, 12, 25)), reason: 'the model read the rest');
    });

    test('numbers that only look like a date are not one', () {
      final dec16 = istDayTimeMs(d(2026, 12, 16), 10 * 60);
      for (final s in [
        '24/7', '24/7 available', '2/3 log', '1/2 inch', 'by 10/12 boxes', '3/4 kaam ho gaya', '5 mar gaye', '5 may be late', //
        '3 ya 4 March', '3-4 March', 'March 5 to 7', 'March 20 percent', '20 March se 25 March', 'दिसंबर में', '25 December 2025', //
        '3 Dec', 'Friday, 3 Dec', '3 तारीख दिसंबर 2025 को',
      ]) {
        expect(resolveDuePhrase(s, dec16), isNull, reason: s);
      }
    });

    test('"next week" with a weekday is that day of next week', () {
      // Mon Dec 7 2026, 10:00 IST.
      final monday = istDayTimeMs(d(2026, 12, 7), 10 * 60);
      expect(resolveDuePhrase('agle hafte Friday tak', monday), d(2026, 12, 18));
      expect(resolveDuePhrase('Friday next week', monday), d(2026, 12, 18));
      expect(resolveDuePhrase('next week Monday', monday), d(2026, 12, 14));
      expect(resolveDuePhrase('अगले हफ्ते शुक्रवार तक', monday), d(2026, 12, 18));
      expect(resolveDuePhrase('next week Tuesday', istDayTimeMs(d(2026, 12, 13), 10 * 60)), d(2026, 12, 15));
      expect(resolveDuePhrase('agle hafte', monday), d(2026, 12, 14));
      expect(resolveDuePhrase('sun, agle hafte bhej dunga', monday), d(2026, 12, 14), reason: '"sun" is listen here');
      expect(resolveDuePhrase('Friday tak', monday), d(2026, 12, 11));
    });

    test('a day number with a month named is in that month', () {
      // Wed Dec 2 2026, 10:00 IST.
      final dec2 = istDayTimeMs(d(2026, 12, 2), 10 * 60);
      for (final s in ['by the 5th of March', 'the 5th March', '5 tarikh March', 'March ki 5 tarikh tak', 'March the 5th']) {
        expect(resolveDuePhrase(s, dec2), d(2027, 3, 5), reason: s);
      }
      expect(resolveDuePhrase('the 5th of December', dec2), d(2026, 12, 5));
      expect(resolveDuePhrase('the 1st of December', dec2), d(2027, 12, 1));
      expect(resolveDuePhrase('the 29th of February', dec2), d(2028, 2, 29));
      expect(resolveDuePhrase('the 5th of May', dec2), d(2027, 5, 5));
      expect(resolveDuePhrase('5 tarikh May tak', dec2), d(2027, 5, 5));
      expect(resolveDueAtMs('by the 5th of March', '2027-03-05', dec2), endOfIstDayMs(d(2027, 3, 5)));
    });

    test('a month that does not belong to the day number changes nothing', () {
      final dec2 = istDayTimeMs(d(2026, 12, 2), 10 * 60);
      expect(resolveDuePhrase('the 5th may be late', dec2), d(2026, 12, 5));
      expect(resolveDuePhrase('5 tarikh ko, March ka rent bhi', dec2), d(2026, 12, 5));
      expect(resolveDueAtMs('5th March', '2027-03-05', dec2), endOfIstDayMs(d(2027, 3, 5)));
    });

    test('a day number and a month not read in full: the date the model resolved', () {
      final dec2 = istDayTimeMs(d(2026, 12, 2), 10 * 60);
      for (final s in ['the 5th or 6th of March', '5 tarikh ko March mein']) {
        expect(resolveDueAtMs(s, '2027-03-05', dec2), endOfIstDayMs(d(2027, 3, 5)), reason: s);
      }
      expect(resolveDueAtMs('the 5th of March 2028', '2028-03-05', dec2), endOfIstDayMs(d(2028, 3, 5)));
      expect(resolveDueAtMs('the 5th of March', '2026-03-05', dec2), endOfIstDayMs(d(2027, 3, 5)));
      expect(resolveDueAtMs('the 5th of March', null, dec2), endOfIstDayMs(d(2027, 3, 5)));
      expect(resolveDueAtMs('kal tak, may be', '2026-12-09', dec2), endOfIstDayMs(d(2026, 12, 3)));
    });

    test('the IST date, not the UTC date, near midnight', () {
      // 2025-12-06 20:00 UTC is Dec 7 01:30 IST.
      final lateUtc = DateTime.utc(2025, 12, 6, 20).millisecondsSinceEpoch;
      expect(resolveDuePhrase('kal', lateUtc), d(2025, 12, 8));
      expect(formatDay(lateUtc), '7 Dec');
    });

    test('unknown words resolve to nothing', () {
      expect(resolveDuePhrase('jaldi', call), isNull);
      expect(resolveDuePhrase(null, call), isNull);
    });
  });
}
