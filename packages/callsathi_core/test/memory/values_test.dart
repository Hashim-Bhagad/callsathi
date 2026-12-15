import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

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
      expect(parseAmountPaise('₹12,000'), 1200000);
      expect(parseAmountPaise('Rs. 12000/-'), 1200000);
      expect(parseAmountPaise('12k'), 1200000);
      expect(parseAmountPaise('1.5 lakh'), 15000000);
      expect(parseAmountPaise('dedh lakh'), 15000000);
      expect(parseAmountPaise('2 crore'), 2000000000);
      expect(parseAmountPaise('पाँच सौ रुपये'), 50000);
      expect(parseAmountPaise('no amount'), isNull);
    });

    test('formatted the Indian way', () {
      expect(formatRupees(1200000), '₹12,000');
      expect(formatRupees(12000000), '₹1,20,000');
      expect(formatRupees(1200050), '₹12,000.50');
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
