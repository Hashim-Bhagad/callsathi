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

    test('fraction words in a time range set start and end minutes', () {
      final a = parse('kal saadhe 3 se 5 baje milte hain');
      expect((a.startMs, a.endMs), (istMs(2026, 12, 17, 15, 30), istMs(2026, 12, 17, 17)));
      final b = parse('kal paune 4 se 5 baje milte hain');
      expect((b.startMs, b.endMs), (istMs(2026, 12, 17, 15, 45), istMs(2026, 12, 17, 17)));
      final c = parse('kal 3 se saadhe 4 baje milte hain');
      expect((c.startMs, c.endMs), (istMs(2026, 12, 17, 15), istMs(2026, 12, 17, 16, 30)));
      final d = parse('kal sava 3 se paune 5 baje milte hain');
      expect((d.startMs, d.endMs), (istMs(2026, 12, 17, 15, 15), istMs(2026, 12, 17, 16, 45)));
      final e = parse('kal raat paune 12 se 1 baje call karna');
      expect((e.startMs, e.endMs), (istMs(2026, 12, 17, 23, 45), istMs(2026, 12, 18, 1)));
      for (final s in ['kal saadhe 3 se 4 lakh ka maal aayega', 'kal shaam saadhe 3 se 4 ghante lagenge']) {
        expect(parseMeetingTime(s, nowMs: now), isNull, reason: s);
      }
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

  group('midnight', () {
    test('"kal raat 12 baje" is the end of tomorrow, not noon', () {
      final m = parse('kal raat 12 baje call karna');
      expect(m.startMs, istMs(2026, 12, 18, 0));
      expect(m.halfGuessed, isFalse);
      expect(parse('aaj raat sava 12 baje call karna').startMs, istMs(2026, 12, 17, 0, 15));
      expect(parse('aaj raat paune 12 baje call karna').startMs, istMs(2026, 12, 16, 23, 45));
      expect(parse('raat 12 baje call karna').startMs, istMs(2026, 12, 17, 0));
    });

    test('a night range ends at midnight or runs past it', () {
      final till = parse('kal raat 10 se 12 baje free hoon');
      expect((till.startMs, till.endMs), (istMs(2026, 12, 17, 22), istMs(2026, 12, 18, 0)));
      final past = parse('kal raat 12 se 1 baje call karna');
      expect((past.startMs, past.endMs), (istMs(2026, 12, 18, 0), istMs(2026, 12, 18, 1)));
    });

    test('"raat" about something else leaves 12 as noon', () {
      for (final s in [
        'ok kal 12 baje milte hain, good night',
        'raat ko flight hai, kal 12 baje milte hain',
      ]) {
        expect(parse(s).startMs, istMs(2026, 12, 17, 12), reason: s);
      }
      final m = parse('kal 12 se 1 baje milte hain, good night');
      expect((m.startMs, m.endMs), (istMs(2026, 12, 17, 12), istMs(2026, 12, 17, 13)));
      expect(parse('raat ko flight hai, kal 12 baje milte hain').halfGuessed, isTrue);
    });

    test('"raat" said with the 12 is midnight', () {
      for (final s in [
        'kal raat ko 12 baje call karna',
        'kal raat ke 12 baje call karna',
        'kal 12 baje raat ko call karna',
        'tomorrow night at 12, call me',
        'कल रात 12 बजे कॉल करना',
      ]) {
        expect(parse(s).startMs, istMs(2026, 12, 18, 0), reason: s);
      }
    });

    test('a greeting does not set the hour', () {
      expect(parse('good morning, kal 4 baje milte hain').startMs, istMs(2026, 12, 17, 16));
    });

    test('noon and other night hours stay as they are', () {
      expect(parse('kal dopahar 12 baje milte hain').startMs, istMs(2026, 12, 17, 12));
      expect(parse('kal 12 baje milte hain').startMs, istMs(2026, 12, 17, 12));
      expect(parse('kal raat 9 baje call karna').startMs, istMs(2026, 12, 17, 21));
      expect(parse('kal raat 2 baje flight, call karna').startMs, istMs(2026, 12, 17, 2));
    });
  });

  group('a count is not a time', () {
    test('the clock time said after it is read', () {
      for (final s in [
        'kal 2 se 3 log shaam 5 baje aayenge',
        'kal 2 se 3 carpenter shaam 5 baje aayenge',
        'कल 2 से 3 लोग शाम 5 बजे आएंगे',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.endMs), (istMs(2026, 12, 17, 17), null), reason: s);
      }
    });

    test('with no clock time there is no meeting time', () {
      for (final s in [
        'kal shaam ko 2 se 3 log aayenge',
        'kal subah 10 to 12 bags lekar aana',
        'शाम को 2 से 3 लोग आएंगे',
        'kal shaam ko 2 se 3 ghante lagenge',
        'कल शाम को 2 से 3 घंटे लगेंगे',
        'कल सुबह 2 से 3 दिन की बात हुई',
        'कल शाम को 10 से 12 हज़ार दे दूंगा',
      ]) {
        expect(parseMeetingTime(s, nowMs: now), isNull, reason: s);
      }
    });

    test('a range with only a part of the day is still a range', () {
      for (final s in [
        'kal shaam 3 se 5 free hoon',
        'kal shaam ko 3 se 5 aana, 6 baje nikalna hai',
        'kal 3 se 5 shaam ko milte hain',
        'kal 3 se 5 shaam ko milte hain, 6 baje tak free ho jaunga',
        'tomorrow evening 3 to 5, I leave at 6 pm',
        'call me between 3 and 5 tomorrow, I leave at 6 pm',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.endMs), (istMs(2026, 12, 17, 15), istMs(2026, 12, 17, 17)), reason: s);
      }
    });
  });

  group('a turn with "nahi" or "not"', () {
    test('the day said for the time is kept', () {
      for (final s in [
        'Aaj nahi, kal 4 baje milte hain',
        'aaj main nahi aa paunga, kal 4 baje milte hain',
        'आज नहीं, कल 4 बजे मिलते हैं',
        'koi baat nahi, kal 4 baje milte hain',
        'kal 4 baje milte hain, bhoolna mat',
        'kal 4 baje milte hain, aaj time nahi hai',
        'Friday nahi, kal 4 baje milte hain',
        'Not Friday, tomorrow at 4',
        'today is not possible, tomorrow at 4 works',
        'aaj aur parso nahi, kal 4 baje milte hain',
        'आज और परसों नहीं, कल 4 बजे मिलते हैं',
        'Friday meeting hai, aaj nahi, kal 4 baje aana',
        'Not Monday or Tuesday, tomorrow at 4 pm',
        'why not tomorrow at 4 pm?',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.dayGuessed), (istMs(2026, 12, 17, 16), false), reason: s);
      }
      expect(parse('kal nahi, aaj 4 baje milte hain').startMs, istMs(2026, 12, 16, 16));
      expect(parse('Friday not Saturday at 4').startMs, istMs(2026, 12, 18, 16));
    });

    test('a list of days turned down is skipped', () {
      for (final s in [
        'kal aur parso nahi, Friday 4 baje milte hain',
        'kal meeting hai, aaj nahi, Friday 4 baje',
        'Not Monday or Tuesday, Friday at 4 pm',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.dayGuessed), (istMs(2026, 12, 18, 16), false), reason: s);
      }
    });

    test('a "nahi" that may be about this time asks for a check', () {
      for (final s in [
        '4 baje milte hain, aaj nahi, kal',
        'kal 4 baje aana possible nahi hai',
        'main nahi aa paunga kal 4 baje',
        'I can not come tomorrow at 4 pm',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.dayGuessed), (istMs(2026, 12, 17, 16), true), reason: s);
      }
    });

    test('the words shown are the words said together', () {
      expect(parse('kal aur parso nahi, Friday 4 baje milte hain').phrase, 'friday 4 baje milte hain');
      expect(parse('why not tomorrow at 4 pm').phrase, 'tomorrow at 4 pm');
    });

    test('a day turned down with no other day leaves the day to check', () {
      final m = parse('kal nahi, 4 baje call karna');
      expect((m.startMs, m.dayGuessed), (istMs(2026, 12, 16, 16), true));
    });

    test('a time turned down is not offered', () {
      for (final s in [
        'kal 4 baje nahi aa paunga',
        'kal 4:30 baje nahi aa paunga',
        'कल 4:30 बजे नहीं आ पाऊंगा',
        'tomorrow at 4 pm nahi ho payega',
        'tomorrow at 10 pm nahi ho payega',
        'tomorrow at 4 not possible',
        'kal shaam 3 se 5 baje nahi aa paunga',
        'kal 3 baje se 5 baje tak nahi milunga',
      ]) {
        expect(parseMeetingTime(s, nowMs: now), isNull, reason: s);
      }
      expect(parse('kal 4 baje nahi, parso 5 baje milte hain').startMs, istMs(2026, 12, 18, 17));
      expect(parse('4 baje mat bhoolna, call karna').startMs, istMs(2026, 12, 16, 16));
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

    test('"Friday next week" and a named month', () {
      expect(parse('Friday next week at 11 am').startMs, istMs(2026, 12, 25, 11));
      expect(parse('5 tarikh March ko 11 baje milte hain').startMs, istMs(2027, 3, 5, 11));
    });

    test('a calendar date with a month name or slash date sets the day', () {
      final dec = parse('25 December ko shaam 4 baje milte hain');
      expect((dec.startMs, dec.dayGuessed), (istMs(2026, 12, 25, 16), false));
      final slash = parse('25/12 ko 4 baje milte hain');
      expect((slash.startMs, slash.dayGuessed), (istMs(2026, 12, 25, 16), false));
      expect(detectMeetingTime('25 December ko shaam 4 baje', nowMs: now)?.startMs, istMs(2026, 12, 25, 16));
      expect(detectMeetingTime('25/12 ko 4 baje', nowMs: now)?.startMs, istMs(2026, 12, 25, 16));
      expect(parse('25 दिसंबर को शाम 4 बजे मिलते हैं').startMs, istMs(2026, 12, 25, 16));
      expect(parse('5 तारीख को 4 बजे मिलते हैं').startMs, istMs(2027, 1, 5, 16));
      expect(parse('25 December nahi, 28 December ko 4 baje milte hain').startMs, istMs(2026, 12, 28, 16));
    });

    test('numbers that are not a date leave the day to check', () {
      for (final s in [
        '24/7 support hai, 4 baje call karna',
        '2/3 log aayenge, 4 baje milte hain',
        '1/2 inch pipe lekar 4 baje aana',
        'main 5 may be late, 4 baje milte hain',
        '3 ya 4 March ko 4 baje milte hain',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.dayGuessed), (istMs(2026, 12, 16, 16), true), reason: s);
      }
      expect(detectMeetingTime('15 December ko 4 baje mile the', nowMs: now), isNull, reason: 'yesterday');
      expect(detectMeetingTime('December ka 4 baje wala batch late tha', nowMs: now), isNull);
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

  group('a morning range that ends at 12', () {
    test('ends at noon', () {
      for (final s in [
        'kal subah 10 se 12 baje milte hain',
        'कल सुबह 10 से 12 बजे मिलते हैं',
        'कल सुबह दस से बारह बजे मिलते हैं',
        'tomorrow morning 10 to 12, call me',
        'kal subah 10-12 baje free hoon',
      ]) {
        final m = parse(s);
        expect((m.startMs, m.endMs), (istMs(2026, 12, 17, 10), istMs(2026, 12, 17, 12)), reason: s);
        expect(m.halfGuessed, isFalse, reason: s);
      }
      expect(parse('kal subah 11 se paune 12 baje milte hain').endMs, istMs(2026, 12, 17, 11, 45));
      expect(parse('kal subah 10 se saadhe 12 baje milte hain').endMs, istMs(2026, 12, 17, 12, 30));
    });

    test('other ranges and counts stay as they were', () {
      for (final (s, start, end) in [
        ('kal subah 10 se 11 baje milte hain', istMs(2026, 12, 17, 10), istMs(2026, 12, 17, 11)),
        ('kal subah 11 se 1 baje milte hain', istMs(2026, 12, 17, 11), istMs(2026, 12, 17, 13)),
        ('कल सुबह 9 से 11 बजे मिलते हैं', istMs(2026, 12, 17, 9), istMs(2026, 12, 17, 11)),
        ('kal 10 se 12 baje milte hain', istMs(2026, 12, 17, 10), istMs(2026, 12, 17, 12)),
        ('kal raat 10 se 12 baje call karna', istMs(2026, 12, 17, 22), istMs(2026, 12, 18, 0)),
        ('kal dopahar 12 se 2 baje milte hain', istMs(2026, 12, 17, 12), istMs(2026, 12, 17, 14)),
      ]) {
        final m = parse(s);
        expect((m.startMs, m.endMs), (start, end), reason: s);
      }
      for (final s in [
        'kal subah 12 baje milte hain',
        'kal subah 10 se 12 log aayenge',
        'kal subah 10 to 12 bags lekar aana',
        'कल सुबह 10 से 12 लोग आएंगे',
        'kal subah 10-12 kilo bhej dena',
      ]) {
        expect(parseMeetingTime(s, nowMs: now), isNull, reason: s);
      }
    });
  });

  group('a price after "at"', () {
    test('is not a meeting time', () {
      for (final s in [
        'Tomorrow I can deliver at 10 rupees per piece',
        'kal at 5 percent discount',
        'kal at 5% discount de dunga',
        'kal at 5 per cent discount',
        'kal at 8.50 per piece bhej dunga',
        'kal at ₹10 bhej dunga',
        'kal at Rs 10 bhej dunga',
        'kal delivery at 10/kg',
        'kal delivery at 10/- per piece',
        'tomorrow at 9 to 10 rupees a piece',
        'tomorrow at 12 each',
        'kal at 2 lakh final karte hain',
        'कल at 10 रुपये भेज दूंगा',
      ]) {
        expect(detectMeetingTime(s, nowMs: now), isNull, reason: s);
      }
    });

    test('a time after "at" still is', () {
      for (final (s, start) in [
        ('Tomorrow at 10', istMs(2026, 12, 17, 10)),
        ('tomorrow at 10, 2 boxes le aana', istMs(2026, 12, 17, 10)),
        ('tomorrow at 10. Rupees 500 lekar aana', istMs(2026, 12, 17, 10)),
        ('kal at 11 per milte hain', istMs(2026, 12, 17, 11)),
        ('kal at 11 bags ready honge', istMs(2026, 12, 17, 11)),
        ('tomorrow at 4 pm, 10 rupees per piece', istMs(2026, 12, 17, 16)),
        ('tomorrow at 4:30, rate 5 percent kam', istMs(2026, 12, 17, 16, 30)),
        ('kal at 4 milte hain', istMs(2026, 12, 17, 16)),
        ('कल at 11 मिलते हैं', istMs(2026, 12, 17, 11)),
        ('at 10 rupees per piece, kal 4 baje milte hain', istMs(2026, 12, 17, 16)),
        ('Friday at 12 a colleague will come', istMs(2026, 12, 18, 12)),
      ]) {
        expect(detectMeetingTime(s, nowMs: now)?.startMs, start, reason: s);
      }
    });
  });

  group('"sun" is listen', () {
    test('it sets no day', () {
      for (final s in ['Sun, 4 baje milte hain', 'Arre sun, 4 baje call karna']) {
        final m = detectMeetingTime(s, nowMs: now)!;
        expect((m.startMs, m.dayGuessed), (istMs(2026, 12, 16, 16), true), reason: s);
      }
      expect(parse('sun, kal 4 baje milte hain').startMs, istMs(2026, 12, 17, 16));
      expect(parse('Sun, Friday ko 4 baje milte hain').startMs, istMs(2026, 12, 18, 16));
      expect(parse('sun, agle hafte Friday 4 baje milte hain').startMs, istMs(2026, 12, 25, 16));
    });

    test('a named weekday still does', () {
      for (final (s, day) in [
        ('Sunday 4 baje milte hain', 20),
        ('Sunday ko shaam 4 baje', 20),
        ('ravivar ko 4 baje milte hain', 20),
        ('रविवार को 4 बजे मिलते हैं', 20),
        ('Let us meet Sunday at 4', 20),
        ('Sun, Sunday 4 baje milte hain', 20),
        ('Monday 4 baje milte hain', 21),
        ('somvar ko 4 baje milte hain', 21),
        ('शनिवार को 4 बजे मिलते हैं', 19),
        ('Saturday at 4 pm', 19),
      ]) {
        final m = parse(s);
        expect((m.startMs, m.dayGuessed), (istMs(2026, 12, day, 16), false), reason: s);
      }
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
