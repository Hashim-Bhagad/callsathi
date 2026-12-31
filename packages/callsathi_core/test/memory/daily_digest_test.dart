import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'memory_builders.dart';

void main() {
  // Tue Dec 15 2026, 8 pm IST.
  final now = istMs(2026, 12, 15, 20);

  group('daily digest', () {
    test('an empty day returns null, so nothing is posted', () {
      final b = Mem();
      expect(composeDailyDigest(b.m, nowMs: now, utcOffset: ist), isNull);

      // Only yesterday's calls, a sample call today, a done Promise and a
      // Promise due in three days: still nothing to report.
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 14, 12));
      b.call(p, istMs(2026, 12, 15, 10), sample: true);
      b.call(p, istMs(2026, 12, 15, 11), replay: true);
      b.promise(c, p, dueAt: istMs(2026, 12, 15, 23), status: 'done');
      b.promise(c, p, dueAt: istMs(2026, 12, 18, 23));
      b.promise(c, p, dueAt: istMs(2026, 12, 15, 23), confidence: 0.4); // possible, not firm
      expect(composeDailyDigest(b.m, nowMs: now, utcOffset: ist), isNull);
    });

    test('the day boundary follows the +05:30 offset, not UTC', () {
      final b = Mem();
      final p = b.person(name: 'Raju', role: 'courier');
      // 00:10 IST on Dec 15 is still Dec 14 in UTC: it counts as today.
      b.call(p, istMs(2026, 12, 15, 0, 10));
      // 23:50 IST on Dec 14 is Dec 14 in UTC too, but yesterday locally.
      b.call(p, istMs(2026, 12, 14, 23, 50));
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.callCount, 1);
      expect(d.title, 'Today: 1 call');
      expect(d.body, ['Called: Raju (courier)']);

      // With a zero offset "today" is Dec 15 UTC, and both calls fall on Dec 14 UTC.
      final utc = composeDailyDigest(b.m, nowMs: now, utcOffset: Duration.zero);
      expect(utc, isNull);
    });

    test('who called, what the User owes (overdue first) and what is owed by tomorrow', () {
      final b = Mem();
      final ramesh = b.person(name: 'Ramesh Tiles', role: 'tile supplier');
      final mehta = b.person(name: 'Mehta');
      final raju = b.person(name: 'Raju', role: 'courier');
      final anil = b.person(name: 'Anil');
      final unsaved = b.person(saved: false);
      final old = b.call(ramesh, istMs(2026, 12, 10, 11));
      b.call(ramesh, istMs(2026, 12, 15, 9));
      b.call(mehta, istMs(2026, 12, 15, 10));
      b.call(raju, istMs(2026, 12, 15, 11), direction: 'missed');
      b.call(anil, istMs(2026, 12, 15, 12));
      b.call(unsaved, istMs(2026, 12, 15, 13), e164: '+919811122233');
      b.promise(old, ramesh, what: 'Send the advance', amountPaise: 500000, dueAt: istMs(2026, 12, 12, 23, 59));
      b.promise(old, ramesh, what: 'Confirm 20 boxes', dueAt: istMs(2026, 12, 16, 23, 59));
      b.promise(old, ramesh, owedBy: 'other', what: 'Send the tile quote', dueAt: istMs(2026, 12, 15, 23, 59));
      // Owed to the User and overdue: not a digest line.
      b.promise(old, ramesh, owedBy: 'other', what: 'Old invoice', dueAt: istMs(2026, 12, 1, 23, 59));

      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.callCount, 5);
      expect(d.peopleCount, 5);
      expect(d.youOweCount, 2);
      expect(d.overdueCount, 1);
      expect(d.owedToYouCount, 1);
      expect(d.title, 'Today: 5 calls · You owe 2 by tomorrow (1 overdue) · Owed to you 1');
      expect(d.body, [
        'Called: Anil, Raju (courier), Mehta +2 more',
        'You owe Ramesh Tiles (tile supplier): Send the advance (₹5,000) · overdue, 12 Dec',
        'You owe Ramesh Tiles (tile supplier): Confirm 20 boxes · tomorrow',
        'Ramesh Tiles (tile supplier) owes you: Send the tile quote · today',
      ]);
    });

    test('undated and later Promises are counted on one "Also open" line, never listed', () {
      final b = Mem();
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 15, 9));
      b.promise(c, p, what: 'Bring samples'); // no date
      b.promise(c, p, what: 'Pay the fitter', dueAt: istMs(2026, 12, 20, 12));
      b.promise(c, p, owedBy: 'other', what: 'Send the bill'); // no date
      b.promise(c, p, what: 'Maybe call back', confidence: 0.3); // possible: left out
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.laterYouOwe, 2);
      expect(d.laterOwedToYou, 1);
      expect(d.body.last, 'Also open, no date or later: 2 you owe, 1 owed to you');

      // On their own they never post a digest.
      final quiet = Mem();
      final q = quiet.person(name: 'Anil');
      quiet.promise(quiet.call(q, istMs(2026, 12, 10, 9)), q, what: 'Bring samples');
      expect(composeDailyDigest(quiet.m, nowMs: now, utcOffset: ist), isNull);
    });

    test('Feat M2: a Promise waiting for "Check who owes" is neither listed nor counted', () {
      final b = Mem();
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 10, 11));
      final unsure = b.promise(c, p, dueAt: istMs(2026, 12, 15, 23, 59));
      final later = b.promise(c, p, what: 'Bring samples');
      b.m.db.execute('UPDATE promise SET needs_review = 1 WHERE id IN (?, ?)', [unsure, later]);
      expect(composeDailyDigest(b.m, nowMs: now, utcOffset: ist), isNull);

      // Once the User confirms who owes it, it is listed.
      b.m.db.execute('UPDATE promise SET user_confirmed = 1 WHERE id = ?', [unsure]);
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.body, ['You owe Ramesh Tiles: Send the advance · today']);
      expect(d.laterYouOwe, 0);
    });

    test('Jobs L4: names follow the widget rule, never a bare number or an unmarked guess', () {
      final b = Mem();
      final unsaved = b.person(saved: false);
      final guessed = b.person(name: 'Raju', saved: false);
      b.m.db.execute("UPDATE person SET name_evidence = 'self_intro' WHERE id = ?", [guessed]);
      final unproven = b.person(name: 'Sunil', saved: false);
      final first = b.call(unsaved, istMs(2026, 12, 15, 9), e164: '+919811122233');
      final second = b.call(guessed, istMs(2026, 12, 15, 10));
      b.call(unproven, istMs(2026, 12, 15, 11));
      b.promise(second, guessed, owedBy: 'other', what: 'Bring the parcel', dueAt: istMs(2026, 12, 16, 23, 59));
      b.promise(first, unsaved, what: 'Pay the deposit', dueAt: istMs(2026, 12, 16, 23, 59));
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.body, [
        'Called: Probably: Raju, 2 unsaved people',
        'You owe Unsaved person: Pay the deposit · tomorrow',
        'Probably: Raju owes you: Bring the parcel · tomorrow',
      ]);
      expect(d.peopleCount, 3);
      expect(d.body.join(' '), isNot(contains('+91')));
      expect(d.body.join(' '), isNot(contains('Sunil')));
    });

    test('Feat L3: a time today that has passed is overdue in both directions', () {
      final b = Mem();
      final p = b.person(name: 'Raju');
      final c = b.call(p, istMs(2026, 12, 15, 9));
      b.promise(c, p, what: 'Send the photos', dueAt: istMs(2026, 12, 15, 12));
      b.promise(c, p, owedBy: 'other', what: 'Bring the parcel', dueAt: istMs(2026, 12, 15, 12));
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.overdueCount, 1);
      expect(d.body, [
        'Called: Raju',
        'You owe Raju: Send the photos · overdue, today 12:00',
        'Raju owes you: Bring the parcel · overdue, today 12:00',
      ]);
    });

    test('a day with no calls but a Promise due still gets a digest', () {
      final b = Mem();
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 10, 11));
      b.promise(c, p, dueAt: istMs(2026, 12, 15, 23, 59));
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.title, 'Today: no calls · You owe 1 by tomorrow');
      expect(d.body, ['You owe Ramesh Tiles: Send the advance · today']);
    });

    test('east of India, date-only Promises follow their IST day rather than shifting a day ahead', () {
      final b = Mem();
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 1, 10));
      // 3 Dec 20:00 Singapore (UTC+8) = 3 Dec 12:00 UTC = 3 Dec 17:30 IST.
      const sgt = Duration(hours: 8);
      final nowSgt = DateTime.utc(2026, 12, 3, 12).millisecondsSinceEpoch;
      b.promise(c, p, what: 'Pay old bill', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 2)));
      b.promise(c, p, what: 'Send today quote', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 3)));
      b.promise(c, p, what: 'Ship tomorrow order', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 4)));
      b.promise(c, p, what: 'Later visit', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 5)));
      // A timed Promise earlier today (12:00 IST = 14:30 SGT) still shows its local clock time.
      b.promise(c, p, what: 'Call warehouse', dueAt: istMs(2026, 12, 3, 12));

      final d = composeDailyDigest(b.m, nowMs: nowSgt, utcOffset: sgt)!;
      expect(d.youOweCount, 4);
      expect(d.overdueCount, 2);
      expect(d.laterYouOwe, 1);
      expect(d.body, [
        'You owe Ramesh Tiles: Pay old bill · overdue, 2 Dec',
        'You owe Ramesh Tiles: Call warehouse · overdue, today 14:30',
        'You owe Ramesh Tiles: Send today quote · today',
        '+1 more',
        'Also open, no date or later: 1 you owe',
      ]);
      expect(d.youOwe[3].line, 'You owe Ramesh Tiles: Ship tomorrow order · tomorrow');
    });

    test('west of India, date-only Promises still match today and tomorrow in local calendar days', () {
      final b = Mem();
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 1, 10));
      // 3 Dec 20:00 UTC (4 Dec 01:30 IST).
      final nowUtc = DateTime.utc(2026, 12, 3, 20).millisecondsSinceEpoch;
      b.promise(c, p, what: 'Pay old bill', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 2)));
      b.promise(c, p, what: 'Send today quote', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 3)));
      b.promise(c, p, what: 'Ship tomorrow order', dueAt: endOfIstDayMs(DateTime.utc(2026, 12, 4)));

      final d = composeDailyDigest(b.m, nowMs: nowUtc, utcOffset: Duration.zero)!;
      expect(d.overdueCount, 1);
      expect(d.body, [
        'You owe Ramesh Tiles: Pay old bill · overdue, 2 Dec',
        'You owe Ramesh Tiles: Send today quote · today',
        'You owe Ramesh Tiles: Ship tomorrow order · tomorrow',
      ]);
    });
  });
}
