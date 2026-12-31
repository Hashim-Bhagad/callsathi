import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'memory_builders.dart';

void main() {
  // Tue Dec 15 2026, 8 pm IST.
  final now = istMs(2026, 12, 15, 20);

  group('missedTriageScore', () {
    test('overdue money the User owes weighs most; attempts are capped', () {
      expect(missedTriageScore(youOweOverdue: 1), greaterThan(missedTriageScore(youOweOpen: 1)));
      expect(missedTriageScore(youOweOpen: 1), greaterThan(missedTriageScore(owedToYouOverdue: 1)));
      expect(missedTriageScore(owedToYouOverdue: 1), greaterThan(missedTriageScore(owedToYouOpen: 1)));
      expect(missedTriageScore(missedCount: 50), missedTriageScore(missedCount: triageMaxAttemptsScored));
      expect(missedTriageScore(missedCount: 50), lessThan(missedTriageScore(youOweOpen: 1, missedCount: 1)));
      // Redialling never outranks anything pending, even the smallest Promise.
      expect(missedTriageScore(missedCount: 50), lessThan(missedTriageScore(owedToYouOpen: 1)));
      expect(missedTriageScore(), 0);
    });
  });

  group('rankMissedCalls', () {
    test('nothing missed: an empty list', () {
      expect(rankMissedCalls(Mem().m, nowMs: now), isEmpty);
    });

    test('ranked by what is pending, overdue first, not by time', () {
      final b = Mem();
      final ramesh = b.person(name: 'Ramesh Tiles', role: 'tile supplier');
      final mehta = b.person(name: 'Mehta');
      final raju = b.person(name: 'Raju', role: 'courier');
      final rOld = b.call(ramesh, istMs(2026, 12, 1, 10), direction: 'out');
      final mOld = b.call(mehta, istMs(2026, 12, 2, 10));
      b.promise(rOld, ramesh, amountPaise: 500000, dueAt: istMs(2026, 12, 12, 23, 59));
      b.promise(mOld, mehta, amountPaise: 1200000, dueAt: istMs(2026, 12, 18, 23, 59));
      // Raju called last, but nothing is pending with him.
      b.call(ramesh, istMs(2026, 12, 15, 9), direction: 'missed', e164: '+919820011111');
      for (final h in [10, 11, 12]) {
        b.call(mehta, istMs(2026, 12, 15, h), direction: 'missed');
      }
      b.call(raju, istMs(2026, 12, 15, 18), direction: 'missed');

      final items = rankMissedCalls(b.m, nowMs: now);
      expect([for (final i in items) i.personId], [ramesh, mehta, raju]);

      final r = items[0];
      expect(r.label, 'Ramesh Tiles (tile supplier)');
      expect(r.displayName, 'Ramesh Tiles');
      expect(r.role, 'tile supplier');
      expect(r.e164, '+919820011111');
      expect(r.missedCount, 1);
      expect(r.openPromiseCount, 1);
      expect(r.risky, isFalse);
      expect(r.reason, 'You owe ₹5,000, overdue since 12 Dec · called once');

      expect(items[1].missedCount, 3);
      expect(items[1].lastMissedAt, istMs(2026, 12, 15, 12));
      expect(items[1].reason, 'You owe ₹12,000, by Fri 18 Dec · called 3 times');
      expect(items[2].reason, 'Called once');
    });

    test('a Promise whose owner needs a check counts only once the User confirmed it', () {
      final b = Mem();
      final raju = b.person(name: 'Raju');
      final p = b.promise(b.call(raju, istMs(2026, 12, 10, 10)), raju, amountPaise: 800000, dueAt: istMs(2026, 12, 18, 23, 59));
      b.m.db.execute('UPDATE promise SET needs_review = 1 WHERE id = ?', [p]);
      b.call(raju, istMs(2026, 12, 15, 9), direction: 'missed');

      final unsure = rankMissedCalls(b.m, nowMs: now).single;
      expect(unsure.reason, 'Called once');
      expect(unsure.openPromiseCount, 0);
      expect(unsure.score, missedTriageScore(missedCount: 1));

      b.m.db.execute('UPDATE promise SET user_confirmed = 1, confidence = 0.4 WHERE id = ?', [p]);
      expect(rankMissedCalls(b.m, nowMs: now).single.reason, 'You owe ₹8,000, by Fri 18 Dec · called once');
    });

    test('a later callback, in or out, removes the Person; old, sample and replay misses are ignored', () {
      final b = Mem();
      final anil = b.person(name: 'Anil');
      final sunil = b.person(name: 'Sunil');
      final old = b.person(name: 'Old');
      final demo = b.person(name: 'Demo');
      b.call(anil, istMs(2026, 12, 15, 9), direction: 'missed');
      b.call(anil, istMs(2026, 12, 15, 9, 30), direction: 'out');
      b.call(sunil, istMs(2026, 12, 14, 9), direction: 'missed');
      b.call(sunil, istMs(2026, 12, 14, 19), direction: 'in');
      b.call(old, istMs(2026, 12, 5, 9), direction: 'missed');
      b.call(demo, istMs(2026, 12, 15, 9), direction: 'missed', sample: true);
      b.call(demo, istMs(2026, 12, 15, 10), direction: 'missed', replay: true);
      expect(rankMissedCalls(b.m, nowMs: now), isEmpty);

      // Sunil misses again after the callback: back in, counting only the new miss.
      b.call(sunil, istMs(2026, 12, 15, 11), direction: 'missed');
      final items = rankMissedCalls(b.m, nowMs: now);
      expect([for (final i in items) i.personId], [sunil]);
      expect(items.single.missedCount, 1);

      // A wider window brings the old miss in.
      expect(rankMissedCalls(b.m, nowMs: now, window: const Duration(days: 14)).map((i) => i.personId), [sunil, old]);
    });

    test('risky calls sink to the bottom and are flagged, whatever is pending', () {
      final b = Mem();
      final scam = b.person(name: 'Bank KYC');
      final raju = b.person(name: 'Raju', role: 'courier');
      final careful = b.person(saved: false);
      final c = b.call(scam, istMs(2026, 12, 1, 10));
      b.promise(c, scam, amountPaise: 9900000, dueAt: istMs(2026, 12, 10, 23, 59));
      for (final h in [10, 11, 12, 13]) {
        b.call(scam, istMs(2026, 12, 15, h), direction: 'missed', trust: h == 13 ? 'likely_scam' : 'unchecked');
      }
      b.call(careful, istMs(2026, 12, 15, 19), direction: 'missed', trust: 'be_careful');
      b.call(raju, istMs(2026, 12, 15, 8), direction: 'missed');

      final items = rankMissedCalls(b.m, nowMs: now);
      expect([for (final i in items) i.personId], [raju, scam, careful]);
      expect(items[0].risky, isFalse);
      expect(items[1].risky, isTrue);
      expect(items[1].trustLevel, TrustLevel.likelyScam);
      expect(items[1].reason, startsWith('Likely scam call · '));
      expect(items[2].risky, isTrue);
      expect(items[2].label, 'Unsaved number');
      expect(items[2].displayName, isNull);
      expect(items[2].reason, 'Be careful: flagged call · called once');
    });

    test('a soft voice level call is risky but never "Be careful"', () {
      final b = Mem();
      final soft = b.person(saved: false);
      final strong = b.person(saved: false);
      final sc = b.call(soft, istMs(2026, 12, 15, 18), direction: 'missed', trust: 'be_careful');
      b.m.db.execute('UPDATE call SET trust_reasons_json = ? WHERE id = ?', ['[{"code":"voice_unsure","text":"Voice sounds unusual. Check who this is.","strong":false}]', sc]);
      final hc = b.call(strong, istMs(2026, 12, 15, 17), direction: 'missed', trust: 'be_careful');
      b.m.db.execute('UPDATE call SET trust_reasons_json = ? WHERE id = ?', [
        '[{"code":"ai_voice","text":"The voice sounds AI-made","strong":false}]',
        hc,
      ]);
      final items = {for (final i in rankMissedCalls(b.m, nowMs: now)) i.personId: i};
      expect(items[soft]!.risky, isTrue, reason: 'still something to check');
      expect(items[soft]!.softVoice, isTrue);
      expect(items[soft]!.reason, 'Called once');
      expect(items[strong]!.softVoice, isFalse);
      expect(items[strong]!.reason, 'Be careful: flagged call · called once');
    });

    test('storedSoftVoice reads the stored level and reasons', () {
      expect(storedSoftVoice('be_careful', '[{"code":"voice_unsure","text":"Voice sounds unusual. Check who this is.","strong":false}]'), isTrue);
      expect(storedSoftVoice('likely_scam', '[{"code":"voice_unsure","text":"Voice sounds unusual. Check who this is.","strong":false}]'), isFalse);
      expect(storedSoftVoice('be_careful', '[]'), isFalse);
      expect(storedSoftVoice('be_careful', 'not json'), isFalse);
      expect(storedSoftVoice('be_careful', null), isFalse);
    });

    test('equal scores: the more recent miss first', () {
      final b = Mem();
      final a = b.person(name: 'A');
      final z = b.person(name: 'Z');
      b.call(a, istMs(2026, 12, 15, 9), direction: 'missed');
      b.call(z, istMs(2026, 12, 15, 10), direction: 'missed');
      expect(rankMissedCalls(b.m, nowMs: now).map((i) => i.personId), [z, a]);
    });
  });
}
