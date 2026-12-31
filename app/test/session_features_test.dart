import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/router/router.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/features/memory/ask_screen.dart' show DraftCard;
import 'package:callsathi/features/memory/ask_source_quote.dart' show AskSourceRow;
import 'package:callsathi/features/memory/notes_screen.dart';
import 'package:callsathi/features/memory/person_screen.dart';
import 'package:callsathi/features/promises/promise_tile.dart' show PromiseTile, dueLabel;
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/callsathi_core.dart' show OwedBy;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

void main() {
  final instant = [
    askBackendProvider.overrideWith((ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero)),
  ];

  testWidgets('To do: Sunita (you owe her a delivery) can be called in one tap, and People opens her page', (tester) async {
    final (_, api) = await pumpApp(tester);
    final card = find.byKey(const Key('toDoCard'));
    // Titled like her Call row: her name was inferred, so "Probably: ".
    expect(find.descendant(of: card, matching: find.text('Probably: Sunita, customer')), findsOneWidget);
    await tester.tap(find.descendant(of: card, matching: find.byTooltip(RegExp(r'^Call .*Sunita'))).first);
    await tester.pump();
    expect(api.dialed, contains('+919812345604'));

    await openTab(tester, 'People');
    await tester.tap(find.text('Probably: Sunita, customer'));
    await tester.pumpAndSettle();
    expect(find.byType(PersonScreen), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('a Person page says the name once: the app bar shows it only after the header scrolls away', (tester) async {
    await pumpApp(tester);
    await openTab(tester, 'People');
    await tester.tap(find.text('+91 90045 21132'));
    await tester.pumpAndSettle();
    expect(find.byType(PersonScreen), findsOneWidget);

    // No name: the button does not repeat the number, and the call row leads with when.
    expect(find.bySemanticsLabel('Ask about this number'), findsOneWidget);
    final title = find.descendant(of: find.byType(AppBar), matching: find.byType(AnimatedOpacity));
    expect(tester.widget<AnimatedOpacity>(title).opacity, 0);
    expect(find.bySemanticsLabel('+91 90045 21132'), findsOneWidget, reason: 'the hidden title is not read twice');

    // A long page: the name comes back in the app bar once the header is gone.
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Ramesh, tile supplier'));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Ask about Ramesh'), findsOneWidget);
    // The last amount says what it is, like the Promise lines. Before 13:15 the Sample calls move back a day and the
    // line gives the date instead of "yesterday"; round3_start_people_debug_test checks both wordings.
    expect(find.textContaining(RegExp(r'^Last amount: ₹12,000 (yesterday|on \d{1,2} [A-Z][a-z]+)$')), findsOneWidget);
    expect(tester.widget<AnimatedOpacity>(title).opacity, 0);
    await tester.drag(find.byType(ListView).first, const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedOpacity>(title).opacity, 1);
  });

  testWidgets('Ask about this Person binds the session; the chip widens it (with Undo) and New conversation clears it', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openTab(tester, 'People');
    await tester.tap(find.text('Ramesh, tile supplier'));
    await tester.pumpAndSettle();

    final askAbout = find.byKey(const Key('askAboutPerson'));
    await tester.ensureVisible(askAbout);
    await tester.pumpAndSettle();
    await tester.tap(askAbout);
    await tester.pumpAndSettle();

    final chip = find.byKey(const Key('askBoundPerson'));
    expect(chip, findsOneWidget);
    expect(find.descendant(of: chip, matching: find.textContaining('About Ramesh')), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(chip));
    expect(container.read(askPersonProvider), isNotNull);

    // Ask a question, then start over: the screen clears and the binding goes.
    await tester.enterText(find.byKey(const Key('askField')), 'What did the tile guy quote?');
    await tester.pump();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider), hasLength(1));

    // Removing the chip widens the search to everyone and keeps the conversation.
    final boundId = container.read(askPersonProvider);
    await tester.tap(find.byTooltip('Ask about everyone'));
    await tester.pumpAndSettle();
    expect(container.read(askPersonProvider), isNull);
    expect(container.read(askControllerProvider), hasLength(1));
    expect(find.byKey(const Key('askBoundPerson')), findsNothing);
    expect(find.text('Now asking about everyone.'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(container.read(askPersonProvider), boundId);
    expect(find.byKey(const Key('askBoundPerson')), findsOneWidget);

    await tester.tap(find.byKey(const Key('askNewConversation')));
    await tester.pumpAndSettle();
    expect(container.read(askControllerProvider), isEmpty);
    expect(container.read(askPersonProvider), isNull);
    expect(find.byKey(const Key('askBoundPerson')), findsNothing);
  });

  testWidgets('Settings: Pitch mode is off by default and is saved for the Guard', (tester) async {
    final (prefs, _) = await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();

    final pitch = find.byKey(const Key('pitchModeSwitch'));
    await tester.scrollUntilVisible(pitch, 200, scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(pitch);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(pitch).value, isFalse);
    await tester.tap(pitch);
    await tester.pumpAndSettle();
    expect(prefs.getBool(ProfileKeys.pitchMode), isTrue);
    expect(tester.widget<SwitchListTile>(pitch).value, isTrue);

    expect(find.byKey(const Key('dailyDigestSwitch')), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('Confirming a dated Promise saves the Task first; it is on the calendar only if the calendar opened',
      (tester) async {
    final (_, api) = await pumpApp(tester);
    await openList(tester, 'Promises');
    final repo = ProviderScope.containerOf(tester.element(find.text('Send ₹5,000 advance to Ramesh'))).read(memoryRepoProvider);
    Map<String, Object?>? taskFor(String what) => repo.memory.db
        .select('SELECT t.state, t.target FROM task t JOIN promise p ON p.id = t.promise_id WHERE p.what = ?', [what])
        .firstOrNull;
    Future<void> confirm(String what) async {
      // A SnackBar left by the last confirm must not cover this row, and
      // where the row sits depends on the time zone ("Today" vs a date).
      tester.state<ScaffoldMessengerState>(find.byType(ScaffoldMessenger).first).clearSnackBars();
      await tester.pumpAndSettle();
      final row = find.ancestor(of: find.text(what), matching: find.byType(PromiseTile));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(find.descendant(of: row, matching: find.widgetWithText(ActionChip, 'Add to calendar')));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
      await tester.pumpAndSettle();
    }

    // No calendar app: the Task is kept here and not marked as on the calendar.
    api.calendarOpens = false;
    await confirm('Send ₹5,000 advance to Ramesh');
    expect(find.text("Couldn't open your calendar. The Task is still saved here."), findsOneWidget);
    expect(taskFor('Send ₹5,000 advance to Ramesh'), {'state': 'confirmed', 'target': 'local'});

    api.calendarOpens = true;
    await confirm('Send a fitter to Mehta ji');
    expect(api.calendarDrafts.map((d) => d.title), ['Send a fitter to Mehta ji']);
    expect(taskFor('Send a fitter to Mehta ji'), {'state': 'confirmed', 'target': 'calendar'});
  });

  testWidgets('a cited Note opens Notes scrolled to it; a Task stays in the app; an Event opens the calendar with its end',
      (tester) async {
    late MemoryRepo repo;
    final (_, api) = await pumpApp(tester, overrides: [
      askBackendProvider.overrideWith((ref) => _ScriptedBackend(repo = ref.watch(memoryRepoProvider))),
    ]);
    await openTab(tester, 'Ask');
    await tester.enterText(find.byKey(const Key('askField')), 'What is my tile pitch?');
    await tester.pump();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pumpAndSettle();

    // The Task: confirmed in Memory, nothing opened outside the app.
    final drafts = find.byType(DraftCard);
    expect(drafts, findsNWidgets(2));
    await tester.ensureVisible(drafts.first);
    await tester.tap(find.descendant(of: drafts.first, matching: find.widgetWithText(OutlinedButton, 'Confirm')));
    await tester.pumpAndSettle();
    expect(find.text('Add this Task?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Add Task'));
    await tester.pumpAndSettle();
    expect(find.text('Task added'), findsOneWidget);
    expect(api.calendarDrafts, isEmpty);
    final task = repo.memory.db
        .select('SELECT title, due_at, state, target FROM task WHERE promise_id = ?', [_ScriptedBackend.promiseId(repo)]);
    // As the card showed it, not as the Promise has it.
    expect(task.single['title'], 'Deliver tiles to Sunita');
    expect(task.single['due_at'], _ScriptedBackend.taskDueAt);
    expect(task.single['state'], 'confirmed');
    expect(task.single['target'], 'local');

    // The Event: the composer gets the start and end from the re-check.
    await tester.ensureVisible(drafts.last);
    await tester.tap(find.descendant(of: drafts.last, matching: find.widgetWithText(OutlinedButton, 'Confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Open calendar'));
    await tester.pumpAndSettle();
    expect(api.calendarDrafts, hasLength(1));
    expect(api.calendarDrafts.single.end, DateTime.fromMillisecondsSinceEpoch(_ScriptedBackend.endAt));
    expect(find.text('Opened. Finish it there.'), findsOneWidget);

    // The Note chip.
    final chip = find.widgetWithText(AskSourceRow, 'Note: Tile pitch');
    await tester.ensureVisible(chip);
    await tester.tap(chip);
    await tester.pumpAndSettle();
    expect(find.byType(NotesScreen), findsOneWidget);
    expect(find.byKey(const Key('notesFocused')), findsOneWidget);
    expect(find.text('CITED IN ASK'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  testWidgets('Promises shows the day the User confirmed for a Task, apart from the words that were said', (tester) async {
    await pumpApp(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    final repo = container.read(memoryRepoProvider);
    final p = repo.promises().firstWhere((p) => p.owedBy == OwedBy.user && p.isFirm);
    repo.memory.db.execute("UPDATE promise SET due_at = NULL, due_phrase = 'jaldi' WHERE id = ?", [p.id]);
    final day = DateTime.now().add(const Duration(days: 40)).millisecondsSinceEpoch;
    container.read(memoryActionsProvider).run((r) => r.confirmTask(p.id, toCalendar: false, task: (title: p.what, dueAt: day)));
    await openList(tester, 'Promises');
    final row = find.byKey(ValueKey('promise-${p.id}'));
    await dragUntilFound(tester, row, find.byType(Scrollable).last);
    expect(find.descendant(of: row, matching: find.text(dueLabel(day, null, overdue: false))), findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('"jaldi"')), findsOneWidget);
  });

  testWidgets('a Proof clip can be unpinned and pinned again from its Call (story 80)', (tester) async {
    await pumpApp(tester);
    final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    final db = container.read(memoryRepoProvider).memory.db;
    final callId = db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.raju]).single['id'] as int;
    db.execute(
      "INSERT INTO proof_clip(call_id, t_start_ms, t_end_ms, quote_original, file_path, pinned, created_at) VALUES (?, 1000, 4000, 'Parcel aaya hai', '/sample/proof/clip.m4a', 1, 1)",
      [callId],
    );
    final clipId = db.lastInsertRowId;
    container.read(memoryActionsProvider).refresh();
    container.read(routerProvider).push(Routes.call(callId));
    await tester.pumpAndSettle();

    final pin = find.byKey(ValueKey('clipPin-$clipId'));
    await dragUntilFound(tester, pin, find.byType(Scrollable).first);
    await tester.ensureVisible(pin);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Unpin clip'), findsOneWidget);
    await tester.tap(pin);
    await tester.pumpAndSettle();
    expect(db.select('SELECT pinned FROM proof_clip WHERE id = ?', [clipId]).single['pinned'], 0);
    expect(find.textContaining('Clip unpinned.'), findsOneWidget);
    expect(find.byTooltip('Pin clip'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(db.select('SELECT pinned FROM proof_clip WHERE id = ?', [clipId]).single['pinned'], 1);
    expectNoFakeWord(tester);
  });
}

/// One answer citing a Note, with a Task draft and an Event draft.
class _ScriptedBackend implements AskBackend {
  _ScriptedBackend(this.repo);
  final MemoryRepo repo;

  static const startAt = 1767600000000;
  static const endAt = startAt + 30 * 60000;
  static const taskDueAt = startAt - 86400000;

  static int promiseId(MemoryRepo r) =>
      r.memory.db.select("SELECT id FROM promise WHERE owed_by = 'user' ORDER BY id LIMIT 1").first['id'] as int;

  @override
  bool get isSample => true;

  @override
  void newConversation() {}

  @override
  Stream<AskEvent> ask(String question, {int? personId}) async* {
    final db = repo.memory.db;
    final noteId = db.select("SELECT id FROM note WHERE kind = 'pitch' LIMIT 1").first['id'] as int;
    db.execute('INSERT INTO note_section(note_id, idx, body) VALUES (?, 0, ?)', [noteId, 'Kajaria GVT 2x2: ₹48 per sq ft.']);
    final sectionId = db.lastInsertRowId;
    yield AskAnswerEvent(AskAnswer(
      text: 'Your pitch says Kajaria GVT 2x2 is ₹48 per sq ft.',
      notes: [NoteSource(noteSectionId: sectionId, label: 'Note: Tile pitch')],
      drafts: [
        DraftAction(
          kind: DraftKind.task,
          title: 'Deliver tiles to Sunita',
          promiseId: promiseId(repo),
          dueAtMs: taskDueAt,
        ),
        const DraftAction(kind: DraftKind.calendar, title: 'Deliver tiles to Sunita', dueAtMs: startAt),
      ],
    ));
  }

  @override
  Future<List<Citation>> sources(String question, {int? personId}) async => const [];

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async =>
      ConfirmCheck.ok(draft.kind == DraftKind.calendar ? const {'task_id': 1, 'start_at': startAt, 'end_at': endAt} : const {});
}
