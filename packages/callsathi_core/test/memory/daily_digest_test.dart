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
        'Called: +919811122233, Anil, Raju (courier) +2 more',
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

    test('a day with no calls but a Promise due still gets a digest', () {
      final b = Mem();
      final p = b.person(name: 'Ramesh Tiles');
      final c = b.call(p, istMs(2026, 12, 10, 11));
      b.promise(c, p, dueAt: istMs(2026, 12, 15, 23, 59));
      final d = composeDailyDigest(b.m, nowMs: now, utcOffset: ist)!;
      expect(d.title, 'Today: no calls · You owe 1 by tomorrow');
      expect(d.body, ['You owe Ramesh Tiles: Send the advance · today']);
    });
  });
}
