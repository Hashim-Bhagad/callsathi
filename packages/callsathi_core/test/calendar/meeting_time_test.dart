import 'package:callsathi_core/calendar.dart';
import 'package:test/test.dart';

import '../memory/memory_builders.dart' show istMs;

void main() {
  // Wednesday 16 Dec 2026, 10:00 IST.
  final now = istMs(2026, 12, 16, 10);

  MeetingTime parse(String s) => parseMeetingTime(s, nowMs: now)!;

  group('Hinglish', () {
    test('"kal 4 baje milte hain" is tomorrow 16:00, the half guessed', () {
      final m = parse('Theek hai, kal 4 baje milte hain');
      expect(m.startMs, istMs(2026, 12, 17, 16));
      expect(m.endMs, isNull);
      expect(m.endOrDefault, istMs(2026, 12, 17, 16, 30));
      expect(m.halfGuessed, isTrue);
      expect(m.dayGuessed, isFalse);
      expect(m.phrase, contains('4 baje'));
    });

    test('"parso subah 11 baje" is the day after tomorrow at 11:00', () {
      final m = parse('parso subah 11 baje site pe aa jaana');
      expect(m.startMs, istMs(2026, 12, 18, 11));
      expect(m.halfGuessed, isFalse);
    });

    test('"shaam saadhe 5 baje" is 17:30', () {
      expect(parse('aaj shaam saadhe 5 baje call karta hoon').startMs, istMs(2026, 12, 16, 17, 30));
    });

    test('"kal 3 se 5 baje" is a range', () {
      final m = parse('kal 3 se 5 baje free hoon');
      expect(m.startMs, istMs(2026, 12, 17, 15));
      expect(m.endMs, istMs(2026, 12, 17, 17));
    });

    test('"11 se 1 baje" runs past noon', () {
      final m = parse('kal 11 se 1 baje aa jaiye');
      expect(m.startMs, istMs(2026, 12, 17, 11));
      expect(m.endMs, istMs(2026, 12, 17, 13));
    });

    test('a number word hour: "kal char baje"', () {
      expect(parse('kal char baje milo').startMs, istMs(2026, 12, 17, 16));
    });

    test('"Mangalvar dopahar 2 baje"', () {
      expect(parse('Mangalvar dopahar 2 baje meeting').startMs, istMs(2026, 12, 22, 14));
    });
  });

  group('Hindi (Devanagari)', () {
    test('"कल 4 बजे मिलते हैं"', () {
      expect(parse('कल 4 बजे मिलते हैं').startMs, istMs(2026, 12, 17, 16));
    });

    test('"परसों सुबह दस बजे"', () {
      expect(parse('परसों सुबह दस बजे आइए').startMs, istMs(2026, 12, 18, 10));
    });

    test('Devanagari digits: "कल ४ बजे"', () {
      expect(parse('कल ४ बजे').startMs, istMs(2026, 12, 17, 16));
    });
  });

  group('English', () {
    test('"Tuesday at 11" is next Tuesday 11:00', () {
      final m = parse("Let's meet Tuesday at 11");
      expect(m.startMs, istMs(2026, 12, 22, 11));
      expect(m.halfGuessed, isTrue);
    });

    test('"Friday 3 to 4 pm"', () {
      final m = parse('Friday 3 to 4 pm works');
      expect(m.startMs, istMs(2026, 12, 18, 15));
      expect(m.endMs, istMs(2026, 12, 18, 16));
    });

    test('"tomorrow at 4:30 pm"', () {
      expect(parse('call me tomorrow at 4:30 pm').startMs, istMs(2026, 12, 17, 16, 30));
    });

    test('"4.30pm" and "10am"', () {
      expect(parse('tomorrow 4.30pm').startMs, istMs(2026, 12, 17, 16, 30));
      expect(parse('tomorrow 10am').startMs, istMs(2026, 12, 17, 10));
    });

    test('a 24-hour time', () {
      expect(parse('kal 14:30 pe').startMs, istMs(2026, 12, 17, 14, 30));
    });

    test('no day said: the next time that clock time comes round', () {
      final m = parse('at 9 am');
      expect(m.startMs, istMs(2026, 12, 17, 9));
      expect(m.dayGuessed, isTrue);
      expect(parse('at 11 am').startMs, istMs(2026, 12, 16, 11));
    });
  });

  group('not a time', () {
    for (final s in [
      'kal tak 200 bags bhej dunga',
      'rate 12.50 rupees per piece',
      'at 20 bags we stop',
      'Friday ko payment',
      '9876543210 pe call karo',
    ]) {
      test('"$s"', () => expect(parseMeetingTime(s, nowMs: now), isNull));
    }
  });

  group('detectMeetingTime needs meeting words or a day', () {
    test('a meeting', () {
      expect(detectMeetingTime('kal 4 baje milte hain', nowMs: now), isNotNull);
      expect(detectMeetingTime('Tuesday at 11', nowMs: now), isNotNull);
    });

    test('a time with no meeting and no day', () {
      expect(detectMeetingTime('4 baje wala batch late tha', nowMs: now), isNull);
    });

    test('meetingTimesIn keeps one per start time', () {
      final all = meetingTimesIn([
        'kal 4 baje milte hain',
        'haan kal 4 baje theek hai, milte hain',
        'aur parso 11 baje site visit',
      ], nowMs: now);
      expect([for (final m in all) m.startMs], [istMs(2026, 12, 17, 16), istMs(2026, 12, 18, 11)]);
    });
  });
}
