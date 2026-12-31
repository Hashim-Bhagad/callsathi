// Today: the Callback queue. One row per Person, merged from callback times
// the User set, Promises the User owes, New inquiries and missed calls.
import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'memory_builders.dart';

/// [Mem] plus inquiry cards, transcript turns and a clock.
class TodayMem extends Mem {
  // Sat Dec 19 2026, 11 am IST.
  final clock = FakeClock(istMs(2026, 12, 19, 11));
  late final repo = CallbackRepository(m, clock);

  List<CallbackRow> today({bool includeSample = false}) =>
      callbacksToday(m, nowMs: clock.nowMs(), includeSample: includeSample);

  void turn(int callId, int idx, int tStartMs, [String text = 'Tiles ka rate batao']) => m.db.execute(
    "INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, 'other', ?, ?, ?)",
    [callId, idx, tStartMs, tStartMs + 3000, text],
  );

  void inquiry(int callId, {String want = 'A quote for 200 boxes of floor tiles', String? next, String state = 'new'}) =>
      m.db.execute(
        'INSERT INTO inquiry(call_id, brief_json, state, proc_version, created_at, updated_at) VALUES (?, ?, ?, ?, 0, 0)',
        [
          callId,
          jsonEncode({
            'want': {'text': want, 'turn_idx': 0},
            if (next != null) 'next_step': {'text': next, 'turn_idx': 1},
          }),
          state,
          'inquiry:v1@test',
        ],
      );

  String inquiryState(int callId) => m.db.select('SELECT state FROM inquiry WHERE call_id = ?', [callId]).first['state'] as String;
}

void main() {
  test('nothing pending: an empty list', () {
    expect(TodayMem().today(), isEmpty);
  });

  test('a New inquiry is due, with why and its source line', () {
    final b = TodayMem();
    final p = b.person(saved: false);
    final c = b.call(p, istMs(2026, 12, 18, 17), e164: '+919811122233');
    b.turn(c, 0, 4000);
    b.inquiry(c);

    final row = b.today().single;
    expect(row.personId, p);
    expect(row.label, 'Unsaved number');
    expect(row.e164, '+919811122233');
    expect(row.canDial, isTrue);
    expect(row.primary.kind, CallbackKind.inquiry);
    expect(row.primary.callId, c);
    expect(row.primary.tStartMs, 4000);
    expect(row.primary.reason, 'Asked about a quote for 200 boxes of floor tiles yesterday. Not called back yet');
    expect(row.inquiryCallIds, [c]);
  });

  test('an inquiry goes once they have talked since, not for a call nobody answered', () {
    final b = TodayMem();
    final p = b.person(saved: false);
    final c = b.call(p, istMs(2026, 12, 18, 17));
    b.inquiry(c);
    final back = b.call(p, istMs(2026, 12, 18, 18), direction: 'out');
    void talked(int seconds) => b.m.db.execute('UPDATE call SET duration_s = ? WHERE id = ?', [seconds, back]);

    talked(0);
    expect(b.today().single.primary.reason, endsWith('Not called back yet'));
    talked(300);
    expect(b.today(), isEmpty);
    expect(b.inquiryState(c), 'new');

    // They asked for something else on that call.
    b.inquiry(back, want: 'A sample tile');
    expect(b.today().single.primary.callId, back);
  });

  test('"Call back today" at a time: due today, then overdue once the time passes', () {
    final b = TodayMem();
    final p = b.person(name: 'Gupta Traders');
    final c = b.call(p, istMs(2026, 12, 17, 12));
    b.turn(c, 0, 0);
    b.turn(c, 1, 9000, 'Kal shaam tak quote bhej dunga');
    b.inquiry(c, next: 'Send a quote');
    expect(b.repo.schedule(c, istMs(2026, 12, 19, 16)), isTrue);

    var row = b.today().single;
    expect(row.items, hasLength(1), reason: 'the inquiry is folded into the callback, not listed twice');
    expect(row.primary.kind, CallbackKind.callback);
    expect(row.overdue, isFalse);
    expect(row.primary.tStartMs, 9000, reason: 'the agreed next step is the source line');
    expect(row.primary.reason,
        "Asked about a quote for 200 boxes of floor tiles on 17 Dec, you said you'd call back today at 16:00");

    b.clock.now = istMs(2026, 12, 19, 17);
    row = b.today().single;
    expect(row.overdue, isTrue);
    expect(b.repo.openOnCall(c)?.dueAt, istMs(2026, 12, 19, 16));
  });

  test('snoozed or set for tomorrow: off Today until then', () {
    final b = TodayMem();
    final p = b.person(name: 'Neha');
    final c = b.call(p, istMs(2026, 12, 19, 9));
    b.inquiry(c);
    b.promise(c, p, what: 'Send the price list', dueAt: istMs(2026, 12, 19, 23, 59));
    expect(b.today().single.items, hasLength(2));

    b.repo.reschedule(p, callId: c, dueAtMs: istMs(2026, 12, 20, 10));
    expect(b.today(), isEmpty);
    expect(b.inquiryState(c), 'new', reason: 'a snooze is not a follow-up');

    b.clock.now = istMs(2026, 12, 20, 9);
    final row = b.today().single;
    expect(row.primary.kind, CallbackKind.promise, reason: 'the Promise is now overdue');
    expect(row.primary.reason, 'Asked about a quote for 200 boxes of floor tiles yesterday. '
        'You promised: Send the price list, overdue since 19 Dec');
    expect(row.items.map((i) => i.kind), [CallbackKind.promise, CallbackKind.callback]);
    expect(row.items[1].reason, contains("you said you'd call back today at 10:00"));
  });

  test('after the call: "Tomorrow" marks the inquiry Followed up', () {
    final b = TodayMem();
    final p = b.person(saved: false);
    final c = b.call(p, istMs(2026, 12, 19, 9));
    b.inquiry(c);
    b.repo.reschedule(p, callId: c, dueAtMs: istMs(2026, 12, 20, 10), talked: true);
    expect(b.inquiryState(c), 'followed_up');
    expect(b.today(), isEmpty);
    b.clock.now = istMs(2026, 12, 20, 11);
    expect(b.today().single.primary.kind, CallbackKind.callback);
  });

  test('Not a lead is hidden, and stays hidden', () {
    final b = TodayMem();
    final p = b.person(saved: false);
    final c = b.call(p, istMs(2026, 12, 19, 9));
    b.inquiry(c);
    final other = b.person(saved: false);
    b.inquiry(b.call(other, istMs(2026, 12, 18, 9)), state: 'not_lead');
    expect(b.today().map((r) => r.personId), [p]);

    b.repo.notALead(p, callId: c);
    expect(b.inquiryState(c), 'not_lead');
    expect(b.today(), isEmpty);
  });

  test('Done closes the callback and the missed calls; a Promise still due stays', () {
    final b = TodayMem();
    final p = b.person(name: 'Ramesh Tiles');
    final c = b.call(p, istMs(2026, 12, 18, 10));
    b.inquiry(c);
    b.promise(c, p, what: 'Send the quote', dueAt: istMs(2026, 12, 19, 23, 59));
    b.call(p, istMs(2026, 12, 19, 10), direction: 'missed');
    b.repo.schedule(c, istMs(2026, 12, 19, 12));

    // The callback time was set after the missed call: it answers for it.
    final row = b.today().single;
    expect(row.items.map((i) => i.kind), [CallbackKind.callback, CallbackKind.promise]);
    expect(row.primary.reason, contains("you said you'd call back today at 12:00"));

    b.clock.advance(const Duration(minutes: 5));
    b.repo.done(p, callId: c);
    expect(b.inquiryState(c), 'followed_up');
    final after = b.today().single;
    expect(after.items.map((i) => i.kind), [CallbackKind.promise]);
    expect(after.primary.reason, contains('You promised: Send the quote, due today'));

    // They miss a call again later: back on Today.
    b.clock.advance(const Duration(hours: 1));
    b.call(p, b.clock.nowMs(), direction: 'missed');
    expect(b.today().single.items.map((i) => i.kind), [CallbackKind.promise, CallbackKind.missed]);
  });

  test('Promises: only firm ones the User owes, due today or overdue', () {
    final b = TodayMem();
    final p = b.person(name: 'Mehta');
    final c = b.call(p, istMs(2026, 12, 15, 10));
    b.turn(c, 0, 0);
    final money = b.promise(c, p, amountPaise: 500000, dueAt: istMs(2026, 12, 16, 23, 59));
    b.m.db.execute('UPDATE promise SET turn_idx = 0 WHERE id = ?', [money]);
    b.promise(c, p, what: 'Pay the deposit', owedBy: 'other', dueAt: istMs(2026, 12, 18, 23, 59));
    b.promise(c, p, what: 'Maybe visit', confidence: 0.3, dueAt: istMs(2026, 12, 19, 12));
    b.promise(c, p, what: 'Send samples', dueAt: istMs(2026, 12, 20, 12));
    b.promise(c, p, what: 'Done already', status: 'done', dueAt: istMs(2026, 12, 19, 12));
    b.promise(c, p, what: 'No date');

    final row = b.today().single;
    expect(row.items, hasLength(1));
    expect(row.primary.kind, CallbackKind.promise);
    expect(row.primary.promiseId, money);
    expect(row.primary.tStartMs, 0);
    expect(row.primary.reason, 'You owe ₹5,000, overdue since 16 Dec');
    expect(row.overdue, isTrue);
  });

  test('one row per Person, most pressing Person first, risky missed calls last', () {
    final b = TodayMem();
    final lead = b.person(saved: false);
    final owes = b.person(name: 'Owes');
    final later = b.person(name: 'Later');
    final missed = b.person(name: 'Missed');
    final scam = b.person(saved: false);

    b.inquiry(b.call(lead, istMs(2026, 12, 19, 8)));
    final oc = b.call(owes, istMs(2026, 12, 14, 10));
    b.promise(oc, owes, what: 'Deliver tiles', dueAt: istMs(2026, 12, 18, 23, 59));
    b.call(owes, istMs(2026, 12, 19, 9), direction: 'missed');
    final lc = b.call(later, istMs(2026, 12, 18, 10));
    b.repo.schedule(lc, istMs(2026, 12, 19, 18));
    b.call(missed, istMs(2026, 12, 19, 10), direction: 'missed');
    b.call(scam, istMs(2026, 12, 19, 10, 30), direction: 'missed', trust: 'likely_scam');

    final rows = b.today();
    expect(rows.map((r) => r.personId), [owes, later, lead, missed, scam]);
    expect(rows[0].items.map((i) => i.kind), [CallbackKind.promise, CallbackKind.missed]);
    expect(rows[1].primary.reason, "Call yesterday, you said you'd call back today at 18:00");
    expect(rows[3].primary.reason, 'Called once');
    expect(rows[4].risky, isTrue);
    expect(rows[4].canDial, isFalse, reason: 'no one-tap call back to a Likely scam number');
  });

  test('a missed soft voice level call: risky, flagged soft, never "Be careful"', () {
    final b = TodayMem();
    final p = b.person(saved: false);
    final c = b.call(p, istMs(2026, 12, 19, 10), direction: 'missed', trust: 'be_careful');
    b.m.db.execute('UPDATE call SET trust_reasons_json = ? WHERE id = ?', ['[{"code":"voice_unsure","text":"Voice sounds unusual. Check who this is.","strong":false}]', c]);
    final row = b.today().single;
    expect(row.risky, isTrue);
    expect(row.softVoice, isTrue);
    expect(row.primary.reason, 'Called once');
    expect(row.canDial, isTrue);
  });

  test('a Likely scam call is never a lead; sample and replay calls stay out unless the User set a time', () {
    final b = TodayMem();
    final scammer = b.person(saved: false);
    b.inquiry(b.call(scammer, istMs(2026, 12, 19, 9), trust: 'likely_scam'));
    final demo = b.person(saved: false);
    b.inquiry(b.call(demo, istMs(2026, 12, 19, 9), sample: true));
    final replay = b.person(saved: false);
    final rc = b.call(replay, istMs(2026, 12, 19, 9), replay: true);
    b.inquiry(rc);
    expect(b.today(), isEmpty);
    expect(b.today(includeSample: true).map((r) => r.personId), [demo]);

    b.repo.schedule(rc, istMs(2026, 12, 19, 15));
    final row = b.today().single;
    expect(row.personId, replay);
    expect(row.primary.isReplay, isTrue);
  });

  test('a callback time left by an older Call with the same id is ignored', () {
    final b = TodayMem();
    final p = b.person(name: 'Asha');
    final c = b.call(p, istMs(2026, 12, 19, 10));
    // Written before this Call started: it belonged to a deleted Call.
    b.m.setMetaJson(callbackKey(c), {'due': istMs(2026, 12, 19, 12), 'state': 'open', 'set': istMs(2026, 12, 1)});
    expect(b.today(), isEmpty);
    expect(b.repo.openOnCall(c), isNull);
  });

  test('a new "Call back today" replaces the open one for that Person', () {
    final b = TodayMem();
    final p = b.person(name: 'Asha');
    final c1 = b.call(p, istMs(2026, 12, 17, 10));
    final c2 = b.call(p, istMs(2026, 12, 18, 10));
    b.repo.schedule(c1, istMs(2026, 12, 19, 12));
    b.repo.schedule(c2, istMs(2026, 12, 19, 15));
    expect(b.repo.openOnCall(c1), isNull);
    final row = b.today().single;
    expect(row.items.single.callId, c2);
  });

  test('a Private person never appears, and their callback times go with them', () async {
    final b = TodayMem();
    final gate = PrivateGate.withKey(b.m, Uint8List.fromList(List.generate(32, (i) => i)));
    final store = MemoryStore(b.m, gate: gate, clock: b.clock);
    final lifecycle = PersonLifecycle(store: store, files: FakeAudioFiles(), vectors: RecordingVectorIndex());
    final p = b.person(name: 'Mummy');
    b.m.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000000', ?)", [p]);
    final c = b.call(p, istMs(2026, 12, 19, 9));
    b.inquiry(c);
    b.repo.schedule(c, istMs(2026, 12, 19, 12));
    expect(b.today(), hasLength(1));

    await lifecycle.markPrivate(p);
    expect(b.today(), isEmpty);
    expect(b.m.getMeta(callbackKey(c)), isNull);
  });
}
