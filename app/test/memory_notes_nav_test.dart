import 'package:callsathi/app.dart';
import 'package:callsathi/data/memory_repo.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/memory/ask_history_screen.dart';
import 'package:callsathi/features/memory/notes_screen.dart';
import 'package:callsathi/features/memory/people_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart' show PitchSectionInset;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(CallSathiApp)));

/// Real Memory with one call, so the screens show it and not the sample.
MemoryDatabase _realMemory() {
  final db = MemoryDatabase.inMemory();
  db.db.execute(
    "INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Mehta ji', 'saved', 0)",
  );
  db.db.execute("INSERT INTO person_phone(e164, person_id) VALUES ('+919800000002', 1)");
  db.db.execute(
    'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, ended_at, duration_s, ingest_state, '
    "audio_path, audio_source, pinned) VALUES (1, 1, 'k1', '+919800000002', 'in', 1765800000000, 1765800060000, 60, "
    "'indexed', NULL, 'none', 0)",
  );
  return db;
}

void main() {
  testWidgets('the bottom bar names four places: Calls, Memory, Notes, Promises', (tester) async {
    await pumpApp(tester);
    final labels = tester
        .widgetList<NavigationDestination>(find.byType(NavigationDestination))
        .map((d) => d.label)
        .toList();
    expect(labels, ['Calls', 'Memory', 'Notes', 'Promises']);

    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();
    expect(find.byType(NotesScreen), findsOneWidget);
    // A tab, not a pushed page: Settings sits in its app bar, no Back arrow.
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.byType(BackButton), findsNothing);
  });

  testWidgets('Memory names its places in words, and Settings is the only icon in its app bar', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('Memory'));
    await tester.pumpAndSettle();
    final appBarButtons = find.descendant(of: find.byType(AppBar), matching: find.byType(IconButton));
    expect(appBarButtons, findsOneWidget);
    expect(find.byTooltip('Settings'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'People'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, 'Past questions'), findsOneWidget);
    // Nothing to start over yet.
    expect(find.text('New question'), findsNothing);

    await tester.tap(find.text('People'));
    await tester.pumpAndSettle();
    expect(find.byType(PeopleScreen), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Past questions'));
    await tester.pumpAndSettle();
    expect(find.byType(AskHistoryScreen), findsOneWidget);
  });

  testWidgets('asking about a Person shows New question, which starts over', (tester) async {
    await pumpApp(tester);
    _containerOf(tester).read(routerProvider).go('${Routes.memory}?person=1');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('askBoundPerson')), findsOneWidget);
    await tester.tap(find.text('New question'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('askBoundPerson')), findsNothing);
    expect(find.text('New question'), findsNothing);
  });

  testWidgets('older links to /memory/notes still open Notes, over Memory', (tester) async {
    await pumpApp(tester);
    _containerOf(tester).read(routerProvider).go('/memory/notes');
    await tester.pumpAndSettle();
    expect(find.byType(NotesScreen), findsOneWidget);
    expect(find.byType(BackButton), findsOneWidget);
  });

  testWidgets('Notes holds the Pitch mode switch; it is the same setting as in Settings', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();
    final c = _containerOf(tester);
    expect(c.read(profileProvider).pitchMode, isFalse);
    expect(find.text('Pitch mode is off'), findsOneWidget);
    expect(find.textContaining('Call audio then goes to Sarvam'), findsOneWidget, reason: 'said before turning it on');

    await tester.tap(find.byKey(const Key('notesPitchModeSwitch')));
    await tester.pumpAndSettle();
    expect(c.read(profileProvider).pitchMode, isTrue);
    expect(find.text('Pitch mode is on'), findsOneWidget);

    c.read(routerProvider).push(Routes.settings);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const Key('pitchModeSwitch')), 200, scrollable: find.byType(Scrollable).first);
    expect(tester.widget<SwitchListTile>(find.byKey(const Key('pitchModeSwitch'))).value, isTrue);
  });

  testWidgets('a Pitch Note lists its parts, and the preview shows each one as the call card does', (tester) async {
    final real = _realMemory();
    addTearDown(real.close);
    final long = List.filled(30, 'Free site visit within 5 km.').join(' ');
    MemoryRepo(real).addNote(
      title: 'Tile pitch',
      kind: 'pitch',
      body: '# Rates\nKajaria GVT 2x2: ₹48 per sq ft.\n# Delivery\n$long',
    );
    MemoryRepo(real).addNote(title: 'Discount', body: 'Ramesh gives 5% off on 50 boxes or more.');
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();

    expect(find.text('Pitch Notes'), findsOneWidget);
    expect(find.textContaining('2 parts'), findsOneWidget);
    expect(find.text('Rates'), findsOneWidget);
    expect(find.text('Delivery'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Other Notes'), 300, scrollable: find.byType(Scrollable).first);
    await tester.scrollUntilVisible(find.text('See it on a call'), -300, scrollable: find.byType(Scrollable).first);

    await tester.tap(find.text('See it on a call'));
    await tester.pumpAndSettle();
    expect(find.text('On a call'), findsOneWidget);
    final insets = tester.widgetList<PitchSectionInset>(find.byType(PitchSectionInset)).toList();
    expect(insets.map((i) => i.heading), ['Rates', 'Delivery']);
    // The brain sends 240 characters; the card shows 3 lines of them.
    expect(insets.last.body!.length, 240);
    expect(PitchSectionInset.maxLines, 3);
    expectNoFakeWord(tester);
  });

  testWidgets('no Pitch Notes yet: the list says so and offers one, already marked Pitch', (tester) async {
    final real = _realMemory();
    addTearDown(real.close);
    MemoryRepo(real).addNote(title: 'Discount', body: 'Ramesh gives 5% off on 50 boxes or more.');
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('notesNoPitch')), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'New Pitch Note'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isTrue);
    expect(find.textContaining('Start a line with #'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('noteBody')), '# Rates\nFitter charges ₹500 a day');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(real.db.select("SELECT kind FROM note WHERE body LIKE '%Fitter%'").single['kind'], 'pitch');
    expect(find.byKey(const Key('notesNoPitch')), findsNothing);
  });

  testWidgets('with no Notes at all, the empty state starts a Pitch Note', (tester) async {
    final real = _realMemory();
    addTearDown(real.close);
    await pumpApp(tester, overrides: [memoryDatabaseProvider.overrideWithValue(real)]);
    await tester.tap(find.text('Notes'));
    await tester.pumpAndSettle();
    expect(find.text('Write your pitch'), findsOneWidget);
    await tester.tap(find.text('New Pitch Note'));
    await tester.pumpAndSettle();
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isTrue);
  });
}
