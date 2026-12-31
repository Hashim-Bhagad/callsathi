// "Add to Google Calendar": the bulk import preview, the direct add from a
// Promise with its confirm card, the date-change update, and the draft
// fallback when calendar permission is denied.
import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calendar/calendar_flow.dart';
import 'package:callsathi/features/calendar/calendar_import_screen.dart';
import 'package:callsathi/features/calendar/meeting_times_card.dart';
import 'package:callsathi/features/memory/ask_screen.dart' show DraftCard;
import 'package:callsathi/features/promises/promise_tile.dart';
import 'package:callsathi/features/today/today_screen.dart' show callbacksOf;
import 'package:callsathi/platform/adapters/device_calendar_channel.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// The User's own Memory: Sharma (saved), one Task the User owes and one
/// Promise owed to the User, both dated after "now".
class _Seed {
  _Seed() {
    final d = db.db;
    d.execute(
      "INSERT INTO person(display_name, name_source, contact_lookup_key, updated_at) VALUES ('Sharma ji', 'saved', 'lk:sharma', 0)",
    );
    person = d.lastInsertRowId;
    d.execute("INSERT INTO person_phone(person_id, e164) VALUES (?, '+919800000002')", [person]);
    d.execute(
      'INSERT INTO call(person_id, source_key, e164, direction, started_at, trust_level) '
      "VALUES (?, 'real-1', '+919800000002', 'in', ?, 'looks_real')",
      [person, at(-1, 12)],
    );
    call = d.lastInsertRowId;
    d.execute(
      'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) '
      "VALUES (?, 0, 'other', 0, 4000, 'Theek hai, kal 4 baje site pe milte hain')",
      [call],
    );
    owe = _promise('user', 'Deliver 200 bags', at(1, 11));
    d.execute("INSERT INTO task(promise_id, title, due_at, state) VALUES (?, 'Deliver 200 bags', ?, 'draft')", [owe, at(1, 11)]);
    owed = _promise('other', 'Pay ₹8,000', at(2, 15));
  }

  final db = MemoryDatabase.inMemory();
  late final int person, call, owe, owed;
  int _keys = 0;

  /// [days] after 16 Dec 2026 at [hour]:00 in India, whatever zone the
  /// test runs in.
  static int at(int days, int hour) =>
      DateTime.utc(2026, 12, 16 + days, hour).subtract(const Duration(hours: 5, minutes: 30)).millisecondsSinceEpoch;

  int _promise(String owedBy, String what, int dueAt) {
    db.db.execute(
      'INSERT INTO promise(call_id, person_id, owed_by, what, due_at, status, confidence, extraction_key) '
      "VALUES (?, ?, ?, ?, ?, 'open', 0.9, ?)",
      [call, person, owedBy, what, dueAt, 'k${_keys++}'],
    );
    return db.db.lastInsertRowId;
  }
}

/// A phone with its own set of calendars, which keeps each draft's text.
class _Phone extends FakePlatformApi {
  _Phone([this._calendar]);
  final InMemoryCalendar? _calendar;
  final draftTexts = <String?>[];

  @override
  InMemoryCalendar get calendar => _calendar ?? super.calendar;

  @override
  Future<bool> openCalendarDraft({required String title, required DateTime start, DateTime? end, String? description}) {
    if (calendarOpens) draftTexts.add(description);
    return super.openCalendarDraft(title: title, start: start, end: end, description: description);
  }
}

Future<(_Seed, FakePlatformApi)> _pump(
  WidgetTester tester, {
  CalendarAccess access = CalendarAccess.granted,
  FakePlatformApi? phone,
}) async {
  pinAppClock(() => DateTime.fromMillisecondsSinceEpoch(_Seed.at(0, 10)));
  addTearDown(() => pinAppClock(null));
  final seed = _Seed();
  final api = phone ?? FakePlatformApi();
  api.calendar.state = access;
  await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(seed.db)]);
  await openList(tester, 'Promises');
  return (seed, api);
}

/// Ask's confirm-time re-check, answering as the core does for an event.
class _AskBackend implements AskBackend {
  _AskBackend(this.payload);
  final Map<String, Object?> payload;
  int confirms = 0;

  @override
  bool get isSample => false;

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async {
    confirms++;
    return ConfirmCheck.ok(payload);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

Finder _tileOf(String what) => find.ancestor(of: find.text(what), matching: find.byType(PromiseTile));

Finder _addChip(String what) =>
    find.descendant(of: _tileOf(what), matching: find.widgetWithText(ActionChip, 'Add to calendar'));

void _clearSnackBars(WidgetTester tester) =>
    tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();

const _phoneNote =
    'This event is saved on this phone, not to a Google account. CallSathi adds no call words or quotes.';

void main() {
  testWidgets('bulk import: a preview with tick boxes, then each chosen one added once', (tester) async {
    final (seed, api) = await _pump(tester, access: CalendarAccess.denied);
    api.calendar.grantOnRequest = true;

    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    // The reason first, then Android's own dialog (granted here).
    expect(find.text(calendarRationale), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarAllow')));
    await tester.pumpAndSettle();
    expect(api.calendar.requests, 1);

    expect(find.byType(CalendarImportScreen), findsOneWidget);
    expect(find.text('Deliver 200 bags · Sharma ji'), findsOneWidget);
    expect(find.text('Follow up: Pay ₹8,000 · Sharma ji'), findsOneWidget);
    expect(find.text(calendarCloudNote), findsOneWidget);
    expect(find.text('Goes to you@gmail.com'), findsOneWidget);
    expect(find.text('Add 2 to calendar'), findsOneWidget);
    expectNoFakeWord(tester);

    // Leave the follow-up out.
    await tester.tap(find.byKey(ValueKey('import-${seed.owed}')));
    await tester.pump();
    expect(find.text('Add 1 to calendar'), findsOneWidget);
    await tester.tap(find.byKey(const Key('importAdd')));
    await tester.pumpAndSettle();

    expect(api.calendar.events.values.map((e) => e.spec.title), ['Deliver 200 bags · Sharma ji']);
    expect(api.calendarDrafts, isEmpty);
    expect(find.text('Added 1 to Google Calendar.'), findsOneWidget);
    // Back on Promises: only the one left out is offered again.
    expect(find.text('Add upcoming to Google Calendar (1)'), findsOneWidget);
    expect(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.text('ON CALENDAR')), findsOneWidget);

    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    expect(find.byType(CheckboxListTile), findsOneWidget, reason: 'the one already added is not listed again');
    await tester.tap(find.byKey(const Key('importAdd')));
    await tester.pumpAndSettle();
    expect(api.calendar.events, hasLength(2));
    expect(find.byKey(const Key('addUpcomingToCalendar')), findsNothing);
  });

  testWidgets('Add to calendar on a Promise: one confirm card with free or busy, written once', (tester) async {
    final (seed, api) = await _pump(tester);
    final due = _Seed.at(1, 11);
    api.calendar.others.add(BusyBlock(startMs: due, endMs: due + 3600000, title: 'Site visit'));

    final tile = _tileOf('Deliver 200 bags');
    await tester.tap(find.descendant(of: tile, matching: find.widgetWithText(ActionChip, 'Add to calendar')));
    await tester.pumpAndSettle();

    expect(find.text('Add to Google Calendar?'), findsOneWidget);
    expect(find.text('Busy: Site visit'), findsOneWidget);
    expect(find.text('Reminder 30 min before'), findsOneWidget);
    expect(find.text(calendarCloudNote), findsOneWidget);
    // The first free slot after the clash.
    final alt = due + 3600000;
    await tester.tap(find.byKey(ValueKey('calendarAlt-$alt')));
    await tester.pumpAndSettle();
    expect(find.text('Free'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('calendarTitleField')), 'Bags for Sharma');
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();

    final e = api.calendar.events.values.single;
    expect(e.spec.title, 'Bags for Sharma');
    expect(e.spec.startMs, alt);
    expect(e.spec.description, contains('Added by CallSathi'));
    expect(api.calendarDrafts, isEmpty);
    expect(find.text('Added to Google Calendar.'), findsOneWidget);
    final task = seed.db.db.select('SELECT state, target FROM task WHERE promise_id = ?', [seed.owe]).single;
    expect('${task['state']}/${task['target']}', 'confirmed/calendar');
    expect(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.text('ON CALENDAR')), findsOneWidget);

    // One owed to the User is offered too, as a follow-up.
    await tester.tap(find.text('Owed to you (1)'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: _tileOf('Pay ₹8,000'), matching: find.widgetWithText(ActionChip, 'Add to calendar')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Follow up: Pay ₹8,000 · Sharma ji'), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(api.calendar.events, hasLength(2));
  });

  testWidgets('a changed due date offers to update the event', (tester) async {
    final (seed, api) = await _pump(tester);
    final sync = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first)).read(calendarSyncProvider);
    final r = await sync.addPromise(seed.owe);
    final moved = _Seed.at(3, 14);
    seed.db.db.execute('UPDATE promise SET due_at = ? WHERE id = ?', [moved, seed.owe]);
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first)).read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();

    expect(find.text('The date changed. Update the calendar event?'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('calendarApply-${seed.owe}')));
    await tester.pumpAndSettle();
    expect(api.calendar.events[r.eventId]!.spec.startMs, moved);
    expect(find.text('The date changed. Update the calendar event?'), findsNothing);
    expect(api.calendar.events, hasLength(1));
  });

  testWidgets('permission denied: the calendar app draft, nothing written', (tester) async {
    final (_, api) = await _pump(tester, access: CalendarAccess.denied);
    await tester.tap(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.widgetWithText(ActionChip, 'Add to calendar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarAllow')));
    await tester.pumpAndSettle();
    // Android said no: the draft re-check as before.
    expect(find.text('Add to your calendar?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
    await tester.pumpAndSettle();
    expect(api.calendarDrafts.map((d) => d.title), ['Deliver 200 bags']);
    expect(api.calendar.events, isEmpty);
  });

  testWidgets('a call back in the Sample opens the calendar draft and writes nothing', (tester) async {
    final (_, api) = await pumpApp(tester, platform: FakePlatformApi()..calendar.state = CalendarAccess.granted);
    final c = _container(tester);
    expect(c.read(usingSampleProvider), isTrue);
    final row = c.read(memoryRepoProvider).memory.db
        .select('SELECT c.id FROM call c JOIN person p ON p.id = c.person_id '
            "WHERE p.contact_lookup_key IS NOT NULL AND c.trust_level != 'likely_scam' ORDER BY c.started_at DESC LIMIT 1")
        .single;
    final call = row['id'] as int;
    final due = DateTime.now().add(const Duration(hours: 2)).millisecondsSinceEpoch;
    expect(c.read(memoryActionsProvider).run((r) => callbacksOf(r).schedule(call, due)), isTrue);
    c.read(routerProvider).go(Routes.call(call));
    await tester.pumpAndSettle();
    final button = find.byKey(const Key('callBackCalendar'));
    await dragUntilFound(tester, button, find.byType(Scrollable).first);
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.text(sampleDraftNote), findsOneWidget);
    expectNoFakeWord(tester);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(api.calendarDrafts, isEmpty);

    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
    await tester.pumpAndSettle();
    expect(api.calendarDrafts.single.title, startsWith('Call back '));
    expect(api.calendar.events, isEmpty);
  });

  testWidgets('a meeting time said on a call: Free or Busy, then added once', (tester) async {
    final (seed, api) = await _pump(tester);
    // "kal" on a call made 15 Dec: 16 Dec at 16:00.
    final at = _Seed.at(0, 16);
    api.calendar.others.add(BusyBlock(startMs: at, endMs: at + 3600000, title: 'Site visit'));
    _container(tester).read(routerProvider).go(Routes.call(seed.call));
    await tester.pumpAndSettle();

    final add = find.byKey(ValueKey('meetingAdd-$at'));
    await tester.scrollUntilVisible(add, 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Times said on this call'), findsOneWidget);
    expect(find.byKey(ValueKey('meetingFreeBusy-$at')), findsOneWidget);
    expect(find.text('Busy: Site visit'), findsOneWidget);
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Meet Sharma ji'), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();

    final e = api.calendar.events.values.single;
    expect(e.spec.title, 'Meet Sharma ji');
    expect(e.spec.startMs, at);
    expect(e.spec.description, isNot(contains('baje')), reason: 'no call words in the event');
    expect(e.spec.description, contains('Added by CallSathi'));
    expect(find.byKey(ValueKey('meetingAdd-$at')), findsNothing);
    expect(find.text('Busy: Site visit'), findsOneWidget);
    // Without that visit, its own event is not a clash.
    api.calendar.others.clear();
    _container(tester).read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.byKey(ValueKey('meetingFreeBusy-$at'))).data, 'Free');
  });

  testWidgets('Settings: choose the calendar CallSathi writes to', (tester) async {
    final (_, api) = await _pump(tester);
    _container(tester).read(routerProvider).go(Routes.settings);
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('calendarTargetTile'));
    await tester.scrollUntilVisible(tile, 300, scrollable: find.byType(Scrollable).first);
    // The Chats (Slack) section above can leave it built but just off-screen.
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(find.text('Working hours for suggestions'), findsOneWidget);
    expect(find.textContaining('09:00 to 19:00'), findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calendarOption-2')));
    await tester.pumpAndSettle();
    expect(_container(tester).read(calendarSyncProvider).settings.calendarId, '2');
    expect(find.textContaining('Stays on this phone'), findsOneWidget);
    expect(api.calendar.events, isEmpty);
  });

  testWidgets('Suggest a time on a Person: three free times, ready for WhatsApp', (tester) async {
    final (seed, api) = await _pump(tester);
    _container(tester).read(routerProvider).go(Routes.person(seed.person));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('suggestTime')));
    await tester.pumpAndSettle();
    final line = tester.widget<SelectableText>(find.byKey(const Key('suggestedTimes'))).data!;
    expect(line, startsWith("I'm free Wed 11:00"));
    expect(' or '.allMatches(line), hasLength(1));
    await tester.tap(find.byKey(const Key('suggestWhatsApp')));
    await tester.pumpAndSettle();
    expect(api.messages.single.text, line);
    expect(api.messages.single.e164, '+919800000002');
  });

  testWidgets("Ask's add_event card: confirmed, then written to the calendar once", (tester) async {
    pinAppClock(() => DateTime.fromMillisecondsSinceEpoch(_Seed.at(0, 10)));
    addTearDown(() => pinAppClock(null));
    await usePhone(tester);
    final seed = _Seed();
    final task = seed.db.db.select('SELECT id FROM task WHERE promise_id = ?', [seed.owe]).single['id'] as int;
    final start = _Seed.at(1, 11);
    final backend = _AskBackend({'task_id': task, 'title': 'Deliver 200 bags', 'start_at': start});
    final api = FakePlatformApi()..calendar.state = CalendarAccess.granted;
    await tester.pumpWidget(ProviderScope(
      overrides: [
        platformApiProvider.overrideWithValue(api),
        memoryDatabaseProvider.overrideWithValue(seed.db),
        askBackendProvider.overrideWithValue(backend),
      ],
      child: themed(DraftCard(
        draft: DraftAction(kind: DraftKind.calendar, title: 'Deliver 200 bags', dueAtMs: start, promiseId: seed.owe),
      )),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(OutlinedButton, 'Confirm'));
    await tester.pumpAndSettle();
    expect(backend.confirms, 1);
    expect(find.text('Add to Google Calendar?'), findsOneWidget);
    expect(find.text('Free'), findsOneWidget);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();

    final e = api.calendar.events.values.single;
    expect(e.spec.title, 'Deliver 200 bags');
    expect(e.spec.startMs, start);
    expect(e.spec.description, 'You promised this to Sharma ji on a call on 15 Dec.\nAdded by CallSathi');
    expect(api.calendarDrafts, isEmpty);
    final t = seed.db.db.select('SELECT target FROM task WHERE id = ?', [task]).single;
    expect(t['target'], 'calendar');
    // No other app opened, so the card does not send the User to one.
    expect(find.text('On your calendar'), findsOneWidget);
    expect(find.text('Opened. Finish it there.'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Confirm'), findsNothing);
  });

  testWidgets('erasing a Person takes their call-back and meeting events off the calendar, and the links with the name', (
    tester,
  ) async {
    final (seed, api) = await _pump(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
    final sync = container.read(calendarSyncProvider);
    await sync.addCallback(personId: seed.person, atMs: _Seed.at(1, 10));
    await sync.addMeeting(callId: seed.call, time: parseMeetingTime('kal 4 baje milte hain', nowMs: _Seed.at(0, 10))!);
    expect(api.calendar.events, hasLength(2));

    await container.read(memoryActionsProvider).runAsync((r) => r.deletePerson(seed.person));
    await tester.pumpAndSettle();

    expect(api.calendar.events, isEmpty);
    expect(seed.db.db.select("SELECT key FROM meta WHERE key LIKE 'calendar_link:%'"), isEmpty);
  });

  testWidgets('a calendar that is not a Google one: the card, the bulk list and the notes do not say Google', (
    tester,
  ) async {
    final (_, api) = await _pump(tester);
    _container(tester).read(calendarSyncProvider).saveSettings(const CalendarSettings(calendarId: '2'));

    await tester.tap(_addChip('Deliver 200 bags'));
    await tester.pumpAndSettle();
    expect(find.text('Add to your calendar?'), findsOneWidget);
    expect(find.text('Add to Google Calendar?'), findsNothing);
    expect(find.text('Goes to Phone'), findsOneWidget);
    expect(find.text(_phoneNote), findsOneWidget);
    expect(find.text(calendarCloudNote), findsNothing);
    expectNoFakeWord(tester);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(api.calendar.events.values.single.calendarId, '2');
    expect(find.text('Added to your calendar.'), findsOneWidget);
    expect(find.text('Added to Google Calendar.'), findsNothing);

    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, 'Add to your calendar'), findsOneWidget);
    expect(find.text('Goes to Phone'), findsOneWidget);
    expect(find.text(_phoneNote), findsOneWidget);
    expect(find.text(calendarCloudNote), findsNothing);
    await tester.tap(find.byKey(const Key('importAdd')));
    await tester.pumpAndSettle();
    expect(api.calendar.events.values.map((e) => e.calendarId), ['2', '2']);
    expect(find.text('Added 1 to your calendar.'), findsOneWidget);
  });

  testWidgets('bulk add with Calendar allowed but no calendar that takes events says so, not "Allow Calendar"', (
    tester,
  ) async {
    final phone = _Phone(
      InMemoryCalendar(
        grantOnRequest: false,
        calendars: const [
          DeviceCalendarInfo(
            id: '9',
            name: 'Holidays in India',
            accountName: 'you@gmail.com',
            accountType: DeviceCalendarInfo.googleAccountType,
            writable: false,
          ),
        ],
      ),
    );
    // Calendar refused: the advice is to allow it, as before.
    await _pump(tester, access: CalendarAccess.denied, phone: phone);
    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarAllow')));
    await tester.pumpAndSettle();
    expect(
      find.text('Allow Calendar to add them all at once. You can still add each one from its Promise.'),
      findsOneWidget,
    );

    // Allowed, but the only calendar is read-only.
    phone.calendar.state = CalendarAccess.granted;
    _clearSnackBars(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();
    expect(
      find.text('No calendar on this phone takes new events. Add your Google account in Android settings.'),
      findsOneWidget,
    );
    expect(find.textContaining('Allow Calendar'), findsNothing);
    expect(find.byType(CalendarImportScreen), findsNothing);
    expectNoFakeWord(tester);

    // One Promise still goes to the calendar app's draft, and its card names no calendar.
    _clearSnackBars(tester);
    await tester.pumpAndSettle();
    await tester.tap(_addChip('Deliver 200 bags'));
    await tester.pumpAndSettle();
    expect(find.text('Add to your calendar?'), findsOneWidget);
    expect(find.text('CallSathi adds no call words or quotes.'), findsOneWidget);
    expect(find.textContaining('Goes to'), findsNothing);
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(phone.calendarDrafts.map((d) => d.title), ['Deliver 200 bags · Sharma ji']);
    expect(phone.calendar.events, isEmpty);
    expect(find.textContaining('Added to'), findsNothing);
  });

  testWidgets('a meeting time with no calendar and no calendar app: says the calendar could not open', (tester) async {
    final (seed, api) = await _pump(tester, access: CalendarAccess.unavailable);
    final at = _Seed.at(0, 16);
    _container(tester).read(routerProvider).go(Routes.call(seed.call));
    await tester.pumpAndSettle();
    final add = find.byKey(ValueKey('meetingAdd-$at'));
    await tester.scrollUntilVisible(add, 200, scrollable: find.byType(Scrollable).first);
    // Built already, but still under the fold.
    await tester.ensureVisible(add);
    await tester.pumpAndSettle();

    api.calendarOpens = false;
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(find.text("Couldn't open your calendar."), findsOneWidget);
    expect(api.calendarDrafts, isEmpty);

    // With a calendar app the draft opens and nothing is said.
    _clearSnackBars(tester);
    await tester.pumpAndSettle();
    api.calendarOpens = true;
    await tester.tap(add);
    await tester.pumpAndSettle();
    expect(api.calendarDrafts.map((d) => d.title), ['Meet Sharma ji']);
    expect(find.text("Couldn't open your calendar."), findsNothing);
    expect(api.calendar.events, isEmpty);
  });

  testWidgets('a later meeting time keeps its own Free or Busy once an earlier one has passed', (tester) async {
    pinAppClock(() => DateTime.fromMillisecondsSinceEpoch(_Seed.at(0, 10)));
    addTearDown(() => pinAppClock(null));
    await usePhone(tester);
    final seed = _Seed();
    final api = FakePlatformApi()..calendar.state = CalendarAccess.granted;
    final first = MeetingTime(startMs: _Seed.at(0, 16), phrase: 'kal 4 baje');
    final later = MeetingTime(startMs: _Seed.at(1, 11), phrase: 'parson 11 baje');
    api.calendar.others.add(BusyBlock(startMs: first.startMs, endMs: first.startMs + 3600000, title: 'Site visit'));
    final times = ValueNotifier([first, later]);
    addTearDown(times.dispose);
    String label(MeetingTime m) => tester.widget<Text>(find.byKey(ValueKey('meetingFreeBusy-${m.startMs}'))).data!;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [platformApiProvider.overrideWithValue(api), memoryDatabaseProvider.overrideWithValue(seed.db)],
        child: themed(
          ValueListenableBuilder(
            valueListenable: times,
            builder: (_, shown, _) => MeetingTimesCard(callId: seed.call, times: shown),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(label(first), 'Busy: Site visit');
    expect(label(later), 'Free');

    // The page redraws after the first time has passed; Memory did not change.
    times.value = [later];
    await tester.pumpAndSettle();
    expect(label(later), 'Free');
    expect(find.text('Busy: Site visit'), findsNothing);
  });

  testWidgets('the calendar app draft for a Promise says who made it, either way round', (tester) async {
    final phone = _Phone();
    final (seed, _) = await _pump(tester, access: CalendarAccess.unavailable, phone: phone);
    Future<void> draft(String what) async {
      _clearSnackBars(tester);
      await tester.pumpAndSettle();
      await tester.tap(_addChip(what));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
      await tester.pumpAndSettle();
    }

    await draft('Deliver 200 bags');
    expect(phone.calendarDrafts.last.title, 'Deliver 200 bags');
    expect(phone.draftTexts.last, 'Promised to Sharma ji on a call on 15 Dec.');

    await tester.tap(find.text('Owed to you (1)'));
    await tester.pumpAndSettle();
    await draft('Pay ₹8,000');
    expect(phone.draftTexts.last, 'Promised by Sharma ji on a call on 15 Dec.');
    expect(phone.calendarDrafts.last.title, 'Follow up: Pay ₹8,000');

    // No calendar app: one owed to the User has no Task to speak of.
    phone.calendarOpens = false;
    await draft('Pay ₹8,000');
    expect(find.text("Couldn't open your calendar."), findsOneWidget);
    expect(find.textContaining('Task is still saved'), findsNothing);
    expect(seed.db.db.select('SELECT 1 FROM task WHERE promise_id = ?', [seed.owed]), isEmpty);
    expect(phone.calendarDrafts, hasLength(2));
  });

  test('calendar permission reason states what goes into an event and never claims nothing from calls does', () {
    expect(calendarRationale, isNot(contains('Nothing from your calls')));
    expect(calendarRationale, contains('Promise'));
    expect(calendarRationale, contains('name'));
    expect(calendarRationale, contains('call date'));
    expect(calendarRationale, contains('never the words said on the call'));
  });

  testWidgets('Add upcoming moves a date-only Promise due today to the next half hour and leaves past timed ones unticked', (
    tester,
  ) async {
    pinAppClock(() => DateTime.fromMillisecondsSinceEpoch(_Seed.at(0, 15)));
    addTearDown(() => pinAppClock(null));
    final seed = _Seed();
    final todayDateOnly = seed._promise('user', 'Send invoice today', _Seed.at(0, 23) + 59 * 60000 + 59999);
    final pastTimed = seed._promise('other', 'Morning follow-up', _Seed.at(0, 10));
    final api = FakePlatformApi()..calendar.state = CalendarAccess.granted;
    await pumpApp(tester, platform: api, overrides: [memoryDatabaseProvider.overrideWithValue(seed.db)]);
    await openList(tester, 'Promises');

    await tester.tap(find.byKey(const Key('addUpcomingToCalendar')));
    await tester.pumpAndSettle();

    final dateOnlyRow = tester.widget<CheckboxListTile>(find.byKey(ValueKey('import-$todayDateOnly')));
    final pastRow = tester.widget<CheckboxListTile>(find.byKey(ValueKey('import-$pastTimed')));
    final futureRow = tester.widget<CheckboxListTile>(find.byKey(ValueKey('import-${seed.owe}')));
    expect(dateOnlyRow.value, isTrue, reason: 'today date-only moved to 15:30');
    expect(pastRow.value, isFalse, reason: 'today 10:00 has passed at 15:00');
    expect(futureRow.value, isTrue);
    expect(
      find.descendant(of: find.byKey(ValueKey('import-$todayDateOnly')), matching: find.textContaining('15:30 to 16:00')),
      findsOneWidget,
    );
    // Adding writes only the ticked items (3 of 4), with today's at 15:30.
    await tester.tap(find.byKey(const Key('importAdd')));
    await tester.pumpAndSettle();
    expect(api.calendar.events, hasLength(3));
    final addedToday = api.calendar.events.values.firstWhere((e) => e.spec.title.contains('Send invoice today'));
    expect(addedToday.spec.startMs, _Seed.at(0, 15) + 30 * 60000);
  });

  testWidgets('a synced work calendar says it syncs with that account, never Stays on this phone', (tester) async {
    final phone = _Phone(
      InMemoryCalendar(
        calendars: const [
          DeviceCalendarInfo(
            id: '1',
            name: 'you@example.com',
            accountName: 'you@example.com',
            accountType: DeviceCalendarInfo.googleAccountType,
            isPrimary: true,
          ),
          DeviceCalendarInfo(
            id: '2',
            name: 'Phone',
            accountName: 'Phone',
            accountType: DeviceCalendarInfo.localAccountType,
          ),
          DeviceCalendarInfo(
            id: '3',
            name: 'Work',
            accountName: 'you@work.example',
            accountType: 'com.microsoft.office.outlook',
          ),
        ],
      ),
    );
    await _pump(tester, phone: phone);
    _container(tester).read(routerProvider).go(Routes.settings);
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('calendarTargetTile'));
    await tester.scrollUntilVisible(tile, 300, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: find.byKey(const ValueKey('calendarOption-2')), matching: find.text('On this phone only')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('calendarOption-3')),
        matching: find.text('you@work.example · Syncs with this account'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('calendarOption-3')));
    await tester.pumpAndSettle();

    expect(find.text('Work (you@work.example). Syncs with this account.'), findsOneWidget);
    expect(find.textContaining('Stays on this phone'), findsNothing);

    // Confirm card note also reflects account sync, never "saved on this phone".
    _container(tester).read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    await tester.tap(_addChip('Deliver 200 bags'));
    await tester.pumpAndSettle();
    expect(
      find.text('This event syncs with you@work.example. CallSathi adds no call words or quotes.'),
      findsOneWidget,
    );
    expect(find.textContaining('saved on this phone'), findsNothing);
  });

  testWidgets('deleting an event in the calendar app clears On calendar and restores Add to calendar on resume', (
    tester,
  ) async {
    final (seed, api) = await _pump(tester);
    final at = _Seed.at(0, 16);

    // Add both a user-owed Promise and a meeting time to the calendar.
    await tester.tap(_addChip('Deliver 200 bags'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.text('ON CALENDAR')), findsOneWidget);
    expect(_addChip('Deliver 200 bags'), findsNothing);

    _container(tester).read(routerProvider).go(Routes.call(seed.call));
    await tester.pumpAndSettle();
    final addMeeting = find.byKey(ValueKey('meetingAdd-$at'));
    await tester.scrollUntilVisible(addMeeting, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(addMeeting);
    await tester.pumpAndSettle();
    await tester.tap(addMeeting);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('calendarConfirm')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('meetingAdd-$at')), findsNothing);
    expect(find.text('ON CALENDAR'), findsWidgets);

    // User deletes both events in their calendar app, then returns to CallSathi.
    api.calendar.events.clear();
    for (final st in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(st);
    }
    await tester.pumpAndSettle();

    expect(find.byKey(ValueKey('meetingAdd-$at')), findsOneWidget);

    _container(tester).read(routerProvider).go(Routes.promises);
    await tester.pumpAndSettle();
    expect(find.descendant(of: _tileOf('Deliver 200 bags'), matching: find.text('ON CALENDAR')), findsNothing);
    expect(_addChip('Deliver 200 bags'), findsOneWidget);
    expect(find.text('Add upcoming to Google Calendar (2)'), findsOneWidget);
  });

  testWidgets('a calendar that cannot be read does not count as a deleted event', (tester) async {
    const channel = MethodChannel('callsathi/calendar');
    const calendar = ChannelDeviceCalendar();
    final messenger = tester.binding.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    messenger.setMockMethodCallHandler(channel, (_) async => throw MissingPluginException());
    expect(await calendar.exists('7'), isTrue);
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'CALENDAR'));
    expect(await calendar.exists('7'), isTrue);
    messenger.setMockMethodCallHandler(channel, (_) async => throw PlatformException(code: 'PERMISSION'));
    expect(await calendar.exists('7'), isFalse);
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    expect(await calendar.exists('7'), isFalse);
  });
}
