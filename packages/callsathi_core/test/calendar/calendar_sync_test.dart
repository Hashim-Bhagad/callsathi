import 'dart:convert';

import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:test/test.dart';

import '../memory/memory_builders.dart';

void main() {
  // Wednesday 16 Dec 2026, 10:00 IST.
  final now = istMs(2026, 12, 16, 10);
  const hours = WorkHours();

  group('free or busy', () {
    final busy = [
      BusyBlock(startMs: istMs(2026, 12, 17, 16), endMs: istMs(2026, 12, 17, 17), title: 'Site visit'),
      BusyBlock(startMs: istMs(2026, 12, 17), endMs: istMs(2026, 12, 18), title: 'Birthday', allDay: true),
    ];

    test('a slot inside an event is busy, with its title', () {
      final c = checkSlot(busy, istMs(2026, 12, 17, 16, 30), istMs(2026, 12, 17, 17));
      expect(c.free, isFalse);
      expect(c.label, 'Busy: Site visit');
    });

    test('touching an event is free, and all-day events never block', () {
      final c = checkSlot(busy, istMs(2026, 12, 17, 17), istMs(2026, 12, 17, 17, 30));
      expect(c.free, isTrue);
      expect(c.label, 'Free');
      expect(checkSlot(busy, istMs(2026, 12, 17, 11), istMs(2026, 12, 17, 11, 30)).free, isTrue);
    });

    test('busy: the next free slots that day', () {
      final alt = alternativeSlots(busy,
          startMs: istMs(2026, 12, 17, 16), endMs: istMs(2026, 12, 17, 16, 30), hours: hours, nowMs: now);
      expect(alt, [istMs(2026, 12, 17, 17), istMs(2026, 12, 17, 17, 30), istMs(2026, 12, 17, 18)]);
    });

    test('a full afternoon moves on to the next working day, skipping Sunday', () {
      final sat = [BusyBlock(startMs: istMs(2026, 12, 19, 15), endMs: istMs(2026, 12, 19, 19), title: 'Shop')];
      final alt = alternativeSlots(sat,
          startMs: istMs(2026, 12, 19, 18), endMs: istMs(2026, 12, 19, 18, 30), hours: hours, nowMs: now);
      expect(alt, [istMs(2026, 12, 21, 9), istMs(2026, 12, 21, 9, 30), istMs(2026, 12, 21, 10)]);
    });

    test('the working hours are a setting', () {
      const late = WorkHours(startMinutes: 11 * 60, endMinutes: 13 * 60);
      final slots = freeSlots(const [], afterMs: istMs(2026, 12, 16, 12, 30), hours: late, count: 2);
      expect(slots, [istMs(2026, 12, 16, 12, 30), istMs(2026, 12, 17, 11)]);
      expect(WorkHours.fromJson(late.toJson()).startMinutes, 11 * 60);
      expect(WorkHours.fromJson({'start': 900, 'end': 100}).startMinutes, 9 * 60, reason: 'a broken setting falls back');
    });

    test('suggested times are spread out: at most 2 a day', () {
      final busy = [BusyBlock(startMs: istMs(2026, 12, 17, 9), endMs: istMs(2026, 12, 17, 11), title: 'x')];
      final slots = freeSlots(busy, afterMs: istMs(2026, 12, 16, 18, 45), hours: hours);
      expect(slots, [istMs(2026, 12, 17, 11), istMs(2026, 12, 17, 12, 30), istMs(2026, 12, 18, 9)]);
      expect(freeTimesLine(slots), "I'm free Thu 11:00, Thu 12:30 or Fri 09:00.");
      expect(freeTimesLine(slots.take(1).toList()), "I'm free Thu 11:00.");
      expect(freeTimesLine(const []), isNull);
    });

    test('free stretches in a range', () {
      final r = freeRanges(busy, istMs(2026, 12, 17, 12), istMs(2026, 12, 17, 18));
      expect(r, [(istMs(2026, 12, 17, 12), istMs(2026, 12, 17, 16)), (istMs(2026, 12, 17, 17), istMs(2026, 12, 17, 18))]);
    });
  });

  group('CalendarSync', () {
    late Mem mem;
    late InMemoryCalendar cal;
    late CalendarSync sync;
    late int sharma, call, owe, owed;

    setUp(() {
      mem = Mem();
      cal = InMemoryCalendar();
      sync = CalendarSync(mem.m, cal, clock: FakeClock(now));
      sharma = mem.person(name: 'Sharma ji');
      call = mem.call(sharma, istMs(2026, 12, 15, 12));
      owe = mem.promise(call, sharma, what: 'Deliver 200 bags', dueAt: istMs(2026, 12, 18, 23, 59) + 59999);
      owed = mem.promise(call, sharma, owedBy: 'other', what: 'Pay ₹8,000', dueAt: istMs(2026, 12, 19, 15));
      mem.m.db.execute("INSERT INTO task(promise_id, title, due_at, state) VALUES (?, 'Deliver 200 bags', NULL, 'draft')", [owe]);
    });

    test('adds a Promise to the primary Google calendar with a plain title and no call words', () async {
      final r = await sync.addPromise(owe);
      expect(r.status, CalendarAddStatus.added);
      final e = cal.events[r.eventId]!;
      expect(e.calendarId, '1');
      expect(e.spec.title, 'Deliver 200 bags · Sharma ji');
      expect(e.spec.startMs, istMs(2026, 12, 18, 9), reason: 'a date-only due starts the working day');
      expect(e.spec.endMs, istMs(2026, 12, 18, 9, 30));
      expect(e.spec.reminderMinutes, 30);
      expect(e.spec.description, 'You promised this to Sharma ji on a call on 15 Dec.\nAdded by CallSathi');
      final task = mem.m.db.select('SELECT state, target, external_ref FROM task WHERE promise_id = ?', [owe]).first;
      expect(task['state'], 'confirmed');
      expect(task['target'], 'calendar');
      expect(task['external_ref'], r.eventId);
    });

    test('one owed to the User is a follow-up at its time', () async {
      final r = await sync.addPromise(owed);
      expect(cal.events[r.eventId]!.spec.title, 'Follow up: Pay ₹8,000 · Sharma ji');
      expect(cal.events[r.eventId]!.spec.startMs, istMs(2026, 12, 19, 15));
    });

    test('never adds the same item twice', () async {
      final first = await sync.addPromise(owe);
      final again = await sync.addPromise(owe, title: 'Something else');
      expect(again.status, CalendarAddStatus.alreadyAdded);
      expect(again.eventId, first.eventId);
      expect(cal.events, hasLength(1));
      expect([for (final c in sync.upcoming()) c.promiseId], [owed]);
      final bulk = await sync.addAll([owe, owed]);
      expect(bulk.added, 1);
      expect(cal.events, hasLength(2));
      expect(sync.upcoming(), isEmpty);
    });

    test('adds it again once the User deleted it in their calendar', () async {
      final first = await sync.addPromise(owe);
      cal.events.remove(first.eventId);
      final r = await sync.addPromise(owe);
      expect(r.status, CalendarAddStatus.added);
      expect(r.eventId, isNot(first.eventId));
    });

    test('the confirm card edits are written', () async {
      final r = await sync.addPromise(owe, title: '  Bags for Sharma  ', startMs: istMs(2026, 12, 18, 11));
      expect(cal.events[r.eventId]!.spec.title, 'Bags for Sharma');
      expect(cal.events[r.eventId]!.spec.endMs, istMs(2026, 12, 18, 11, 30));
    });

    test('upcoming leaves out undated, past, closed and Possible Promises', () {
      mem.promise(call, sharma, what: 'No date');
      mem.promise(call, sharma, what: 'Past', dueAt: istMs(2026, 12, 15, 12));
      mem.promise(call, sharma, what: 'Done', dueAt: istMs(2026, 12, 20, 12), status: 'done');
      mem.promise(call, sharma, what: 'Maybe', dueAt: istMs(2026, 12, 20, 12), confidence: 0.4);
      final list = sync.upcoming();
      expect([for (final c in list) c.what], ['Deliver 200 bags', 'Pay ₹8,000']);
      expect(list.first.userOwes, isTrue);
      expect(list.first.spec.title, 'Deliver 200 bags · Sharma ji');
    });

    test('a changed due date offers to update the event', () async {
      final r = await sync.addPromise(owed);
      expect(await sync.changes(), isEmpty);
      mem.m.db.execute('UPDATE promise SET due_at = ? WHERE id = ?', [istMs(2026, 12, 21, 12), owed]);
      final c = (await sync.changeFor(owed))!;
      expect(c.kind, CalendarChangeKind.moved);
      expect(c.newStartMs, istMs(2026, 12, 21, 12));
      expect(await sync.applyMove(c), isTrue);
      expect(cal.events[r.eventId]!.spec.startMs, istMs(2026, 12, 21, 12));
      expect(cal.events[r.eventId]!.spec.endMs, istMs(2026, 12, 21, 12, 30));
      expect(await sync.changes(), isEmpty);
      expect(cal.events, hasLength(1));
    });

    test('keeping the old time is not asked again', () async {
      await sync.addPromise(owed);
      mem.m.db.execute('UPDATE promise SET due_at = ? WHERE id = ?', [istMs(2026, 12, 21, 12), owed]);
      sync.dismissMove((await sync.changeFor(owed))!);
      expect(await sync.changes(), isEmpty);
    });

    test('a done Promise offers to remove or keep its event', () async {
      final r = await sync.addPromise(owe);
      await sync.addPromise(owed);
      mem.m.db.execute("UPDATE promise SET status = 'done' WHERE id IN (?, ?)", [owe, owed]);
      final changes = await sync.changes();
      expect([for (final c in changes) c.kind], [CalendarChangeKind.closed, CalendarChangeKind.closed]);
      expect(await sync.remove('promise:$owe'), isTrue);
      expect(cal.events.containsKey(r.eventId), isFalse);
      sync.keep('promise:$owed');
      expect(await sync.changes(), isEmpty);
      expect(cal.events, hasLength(1));
    });

    test('without permission: the draft fallback, nothing written or remembered', () async {
      cal.state = CalendarAccess.denied;
      final r = await sync.addPromise(owe);
      expect(r.status, CalendarAddStatus.needsDraft);
      expect(r.spec!.title, 'Deliver 200 bags · Sharma ji');
      expect(cal.events, isEmpty);
      expect(sync.linkFor('promise:$owe'), isNull);
      expect(await sync.check(istMs(2026, 12, 17, 16), istMs(2026, 12, 17, 17)), isNull);
      final bulk = await sync.addAll([owe, owed]);
      expect(bulk, (added: 0, stoppedBy: CalendarAddStatus.needsDraft));
    });

    test('no writable calendar also falls back to the draft', () async {
      final none = InMemoryCalendar(calendars: const [
        DeviceCalendarInfo(id: '9', name: 'Holidays', accountName: 'x', accountType: 'com.google', writable: false),
      ]);
      final r = await CalendarSync(mem.m, none, clock: FakeClock(now)).addPromise(owe);
      expect(r.status, CalendarAddStatus.needsDraft);
    });

    test('the chosen calendar is used, Google first by default', () async {
      expect((await sync.targetCalendar())!.id, '1');
      sync.saveSettings(const CalendarSettings(calendarId: '2'));
      final r = await sync.addPromise(owe);
      expect(cal.events[r.eventId]!.calendarId, '2');
      final sorted = sortCalendars(const [
        DeviceCalendarInfo(id: 'a', name: 'Phone', accountName: 'Phone', accountType: 'LOCAL'),
        DeviceCalendarInfo(id: 'b', name: 'Work', accountName: 'me@gmail.com', accountType: 'com.google'),
        DeviceCalendarInfo(id: 'c', name: 'me@gmail.com', accountName: 'me@gmail.com', accountType: 'com.google', isPrimary: true),
      ]);
      expect([for (final c in sorted) c.id], ['c', 'b', 'a']);
    });

    test('a guessed name never goes into an event; the role does', () async {
      mem.m.db.execute("UPDATE person SET name_source = 'inferred', contact_lookup_key = NULL, role = 'tile supplier' WHERE id = ?", [sharma]);
      final r = await sync.addPromise(owe);
      expect(cal.events[r.eventId]!.spec.title, 'Deliver 200 bags · Tile supplier');
      expect(cal.events[r.eventId]!.spec.description, isNot(contains('Sharma')));
    });

    test('a Person deleted or made Private: their events are removed', () async {
      final r = await sync.addPromise(owe);
      mem.m.db.execute('DELETE FROM person WHERE id = ?', [sharma]);
      expect(await sync.changes(), isEmpty);
      expect(cal.events.containsKey(r.eventId), isFalse);
      expect(sync.links(), isEmpty);
      expect((await sync.addCallback(personId: sharma, atMs: istMs(2026, 12, 17, 11))).status, CalendarAddStatus.failed);
    });

    test('a Person erased or made Private: their meeting and call-back events and links go too', () async {
      final p = await sync.addPromise(owe);
      final cb = await sync.addCallback(personId: sharma, atMs: istMs(2026, 12, 17, 11), about: 'about tile rates');
      final m = await sync.addMeeting(callId: call, time: parseMeetingTime('kal 4 baje milte hain', nowMs: now)!);
      // An unrelated Person's call-back stays.
      final other = mem.person(name: 'Patel');
      final keep = await sync.addCallback(personId: other, atMs: istMs(2026, 12, 17, 12));
      mem.m.db.execute('DELETE FROM person WHERE id = ?', [sharma]);

      // No permission yet: nothing can be deleted, but the name is gone from Memory.
      cal.state = CalendarAccess.denied;
      expect(await sync.removeOrphans(), 0);
      final stored = [for (final r in mem.m.db.select("SELECT value FROM meta WHERE key LIKE 'calendar_link:%'")) r['value'] as String];
      expect(stored, hasLength(4), reason: 'event ids are kept to try again');
      expect(stored.where((v) => v.contains('Sharma')), isEmpty);

      cal.state = CalendarAccess.granted;
      expect(await sync.removeOrphans(), 3);
      expect(cal.events.keys, [keep.eventId]);
      expect([for (final l in sync.links()) l.source], ['callback:$other:${istMs(2026, 12, 17, 12)}']);
      expect([p.eventId, cb.eventId, m.eventId].where(cal.events.containsKey), isEmpty);
    });

    test('"Remove from calendar" without permission keeps the link and says no', () async {
      final r = await sync.addPromise(owe);
      mem.m.db.execute("UPDATE promise SET status = 'done' WHERE id = ?", [owe]);
      cal.state = CalendarAccess.denied;
      expect(await sync.remove('promise:$owe'), isFalse);
      expect(sync.linkFor('promise:$owe'), isNotNull);
      expect(cal.events.containsKey(r.eventId), isTrue);
      cal.state = CalendarAccess.granted;
      expect(await sync.remove('promise:$owe'), isTrue);
      expect(cal.events.containsKey(r.eventId), isFalse);
    });

    test('callbacks and meetings: once each', () async {
      final cb = await sync.addCallback(personId: sharma, atMs: istMs(2026, 12, 17, 11), about: 'about tile rates');
      expect(cal.events[cb.eventId]!.spec.title, 'Call back Sharma ji about tile rates');
      expect((await sync.addCallback(personId: sharma, atMs: istMs(2026, 12, 17, 11))).status,
          CalendarAddStatus.alreadyAdded);
      final t = parseMeetingTime('kal 4 baje milte hain', nowMs: now)!;
      final m = await sync.addMeeting(callId: call, time: t);
      expect(cal.events[m.eventId]!.spec.title, 'Meet Sharma ji');
      expect(cal.events[m.eventId]!.spec.description, 'Agreed on a call on 15 Dec.\nAdded by CallSathi');
      expect((await sync.addMeeting(callId: call, time: t)).status, CalendarAddStatus.alreadyAdded);
    });

    test('free or busy and alternatives read the calendar', () async {
      cal.others.add(BusyBlock(startMs: istMs(2026, 12, 17, 16), endMs: istMs(2026, 12, 17, 17), title: 'Site visit'));
      final c = (await sync.check(istMs(2026, 12, 17, 16), istMs(2026, 12, 17, 16, 30)))!;
      expect(c.label, 'Busy: Site visit');
      expect(await sync.alternatives(istMs(2026, 12, 17, 16), istMs(2026, 12, 17, 16, 30)),
          [istMs(2026, 12, 17, 17), istMs(2026, 12, 17, 17, 30), istMs(2026, 12, 17, 18)]);
      expect(await sync.suggestTimes(), [istMs(2026, 12, 16, 11), istMs(2026, 12, 16, 12, 30), istMs(2026, 12, 17, 9)]);
    });

    test('for a time long past, the free slots offered leave out meetings on the days offered', () async {
      // Due 6 Dec, now 16 Dec 10:00: the next slots are today and tomorrow.
      cal.others.addAll([
        BusyBlock(startMs: istMs(2026, 12, 6, 16), endMs: istMs(2026, 12, 6, 17), title: 'Old visit'),
        BusyBlock(startMs: istMs(2026, 12, 16, 10), endMs: istMs(2026, 12, 16, 18, 30), title: 'Site visit'),
        BusyBlock(startMs: istMs(2026, 12, 17, 9), endMs: istMs(2026, 12, 17, 10), title: 'Bank'),
      ]);
      expect(await sync.alternatives(istMs(2026, 12, 6, 16), istMs(2026, 12, 6, 16, 30)),
          [istMs(2026, 12, 16, 18, 30), istMs(2026, 12, 17, 10), istMs(2026, 12, 17, 10, 30)]);
    });

    test('an event CallSathi wrote does not clash with itself, only with others', () async {
      final t = parseMeetingTime('kal 4 baje milte hain', nowMs: now)!;
      final source = 'meeting:$call:${t.startMs}';
      Future<String> label({String? source}) async => (await sync.check(t.startMs, t.endOrDefault, source: source))!.label;
      expect(await label(source: source), 'Free');
      await sync.addMeeting(callId: call, time: t);
      expect(await label(source: source), 'Free');
      expect(await label(), 'Busy: Meet Sharma ji', reason: 'any other item still sees it');
      cal.others.add(BusyBlock(startMs: t.startMs, endMs: t.endOrDefault, title: 'Meet Sharma ji'));
      expect(await label(source: source), 'Busy: Meet Sharma ji', reason: 'a second one like it is not its own');
      cal.others
        ..clear()
        ..add(BusyBlock(startMs: t.startMs, endMs: t.endOrDefault, title: 'Site visit'));
      expect(await label(source: source), 'Busy: Site visit');
    });

    group('a new row that gets the id of a deleted one', () {
      late String eventId;
      setUp(() async => eventId = (await sync.addPromise(owed)).eventId!);

      /// Deletes the Person, then a new Person, Call and Promise take the ids.
      Future<int> reuse(Future<void> Function() between) async {
        mem.m.db.execute('DELETE FROM person WHERE id = ?', [sharma]);
        await between();
        final p = mem.person(name: 'Patel');
        final id = mem.promise(mem.call(p, istMs(2026, 12, 16, 9)), p, owedBy: 'other', what: 'Send bill', dueAt: istMs(2026, 12, 18, 12));
        // The first Promise takes the first free id; the second is [owed]'s.
        final second = mem.promise(call, p, owedBy: 'other', what: 'Send samples', dueAt: istMs(2026, 12, 18, 15));
        expect([id, second], contains(owed), reason: 'SQLite gives the id again');
        return owed;
      }

      Future<void> expectNotInherited(int id) async {
        expect(sync.linkFor('promise:$id'), isNull);
        expect([for (final c in sync.upcoming()) c.promiseId], contains(id));
        cal.state = CalendarAccess.granted;
        expect(await sync.removeOrphans(), 1);
        expect(cal.events.containsKey(eventId), isFalse);
        expect(sync.links(), isEmpty);
      }

      test('without permission it does not take over the event, which goes once permission is back', () async {
        cal.state = CalendarAccess.denied;
        await expectNotInherited(await reuse(sync.removeOrphans));
      });

      test('nor when the link was blanked by an older version under the old id', () async {
        cal.state = CalendarAccess.denied;
        final id = await reuse(() async {
          final l = sync.linkFor('promise:$owed')!;
          mem.m.setMeta(l.key, jsonEncode(l.copyWith(title: '').toJson()));
        });
        await sync.removeOrphans();
        await expectNotInherited(id);
      });
    });

    test('a date-only Promise due today after working-day start moves to the next half hour; others keep their slot', () {
      final afternoon = CalendarSync(mem.m, cal, clock: FakeClock(istMs(2026, 12, 16, 15, 10)));
      final todayDateOnly = istMs(2026, 12, 16, 23, 59) + 59999;
      expect(afternoon.slotForDue(todayDateOnly), (startMs: istMs(2026, 12, 16, 15, 30), endMs: istMs(2026, 12, 16, 16)));
      // Exactly on a half hour advances to the next one so the start is in the future.
      final onTheHour = CalendarSync(mem.m, cal, clock: FakeClock(istMs(2026, 12, 16, 15)));
      expect(onTheHour.slotForDue(todayDateOnly), (startMs: istMs(2026, 12, 16, 15, 30), endMs: istMs(2026, 12, 16, 16)));
      // Before the working day starts, today's date-only due stays at 09:00.
      final early = CalendarSync(mem.m, cal, clock: FakeClock(istMs(2026, 12, 16, 8, 30)));
      expect(early.slotForDue(todayDateOnly), (startMs: istMs(2026, 12, 16, 9), endMs: istMs(2026, 12, 16, 9, 30)));
      // Tomorrow's date-only due and an explicit timed due today keep their own times.
      expect(afternoon.slotForDue(istMs(2026, 12, 17, 23, 59) + 59999).startMs, istMs(2026, 12, 17, 9));
      expect(afternoon.slotForDue(istMs(2026, 12, 16, 10)).startMs, istMs(2026, 12, 16, 10));
    });

    test('isLocal is true only for LOCAL calendars, not synced work accounts', () {
      const local = DeviceCalendarInfo(id: '1', name: 'Phone', accountName: 'Phone', accountType: 'LOCAL');
      const google = DeviceCalendarInfo(id: '2', name: 'Main', accountName: 'a@example.com', accountType: 'com.google');
      const work = DeviceCalendarInfo(
        id: '3',
        name: 'Work',
        accountName: 'a@work.example',
        accountType: 'com.microsoft.office.outlook',
      );
      expect((local.isLocal, local.isGoogle), (true, false));
      expect((google.isLocal, google.isGoogle), (false, true));
      expect((work.isLocal, work.isGoogle), (false, false));
    });

    test('dropMissing forgets events deleted in the calendar app and leaves intact or unpermitted links alone', () async {
      final p = await sync.addPromise(owe);
      final kept = await sync.addPromise(owed);
      final t = parseMeetingTime('kal 4 baje milte hain', nowMs: now)!;
      final m = await sync.addMeeting(callId: call, time: t);

      // User deletes the user-owed Promise and the meeting in their calendar app.
      cal.events.remove(p.eventId);
      cal.events.remove(m.eventId);

      // Without calendar permission, nothing is dropped.
      cal.state = CalendarAccess.denied;
      expect(await sync.dropMissing(), 0);
      expect(sync.linkFor('promise:$owe'), isNotNull);
      expect(sync.linkFor('meeting:$call:${t.startMs}'), isNotNull);

      // With permission, changes() drops missing links and resets the Task so it can be added again.
      cal.state = CalendarAccess.granted;
      expect(await sync.changes(), isEmpty);
      expect(sync.linkFor('promise:$owe'), isNull);
      expect(sync.linkFor('meeting:$call:${t.startMs}'), isNull);
      expect(sync.linkFor('promise:$owed')?.eventId, kept.eventId, reason: 'existing event stays linked');
      final task = mem.m.db.select('SELECT state, target, external_ref FROM task WHERE promise_id = ?', [owe]).single;
      expect((task['state'], task['target'], task['external_ref']), ('draft', 'local', null));
      expect([for (final c in sync.upcoming()) c.promiseId], [owe]);
    });
  });
}
