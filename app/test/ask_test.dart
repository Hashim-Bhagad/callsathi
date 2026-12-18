import 'dart:async';

import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/models.dart' show PersonRow;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/features/memory/ask_screen.dart' show askSuggestions;
import 'package:callsathi/features/memory/person_screen.dart';
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// A backend that plans and then never answers (the 6 s fallback case).
class _SlowBackend implements AskBackend {
  _SlowBackend(this.inner);
  final AskBackend inner;
  final _never = StreamController<AskEvent>();

  @override
  bool get isSample => true;

  @override
  void newConversation() {}

  @override
  Stream<AskEvent> ask(String question, {int? personId}) async* {
    yield const AskStepEvent(
      AgentStep(index: 0, kind: AgentStepKind.planning, label: 'Planning: what to look up', elapsedMs: 5),
    );
    yield* _never.stream;
  }

  @override
  Future<List<Citation>> sources(String question, {int? personId}) => inner.sources(question, personId: personId);

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) => inner.confirm(draft);
}

Future<void> openMemory(WidgetTester tester) async {
  await tester.tap(find.text('Memory'));
  await tester.pumpAndSettle();
}

Future<void> ask(WidgetTester tester, String q) async {
  await tester.enterText(find.byKey(const Key('askField')), q);
  // The send button enables on the next frame.
  await tester.pump();
  await tester.tap(find.byKey(const Key('askSend')));
  await tester.pumpAndSettle();
}

void main() {
  final instant = [
    askBackendProvider.overrideWith((ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero)),
  ];

  testWidgets('Enter asks the question: the field is one wrapping line, not multiline', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    final field = find.descendant(of: find.byKey(const Key('askField')), matching: find.byType(EditableText));
    // Android sends a hardware Enter as the search action only for a non-multiline field.
    expect(tester.widget<EditableText>(field).keyboardType, TextInputType.text);
    expect(tester.widget<EditableText>(field).maxLines, 3);
    await tester.enterText(find.byKey(const Key('askField')), 'What did the tile guy quote?');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('Ramesh quoted ₹12,000 for 20 boxes'), findsOneWidget);
  });

  testWidgets('a cited answer with a step trace, labelled Sample; the chip opens the call at that moment', (
    tester,
  ) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    await ask(tester, 'What did the tile guy quote?');

    expect(find.textContaining('Ramesh quoted ₹12,000 for 20 boxes'), findsOneWidget);
    expect(find.text('SAMPLE'), findsOneWidget);
    expect(find.textContaining('STEPS'), findsOneWidget);
    // Step trace is collapsible.
    expect(find.text("Searching calls: 'tile quote', 2 found"), findsNothing);
    await tester.tap(find.textContaining('STEPS'));
    await tester.pumpAndSettle();
    expect(find.text("Searching calls: 'tile quote', 2 found"), findsOneWidget);

    final chip = find.textContaining('Ramesh ·').first;
    expect(tester.widget<Text>(chip).data, endsWith('· 00:09'));
    await tester.tap(chip);
    await tester.pumpAndSettle();
    final detail = tester.widget<CallDetailScreen>(find.byType(CallDetailScreen));
    expect(detail.seekToMs, 9700);
    expectNoFakeWord(tester);
  });

  testWidgets('numbers no Passage supports are tagged unverified; drafts wait for Confirm', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    await ask(tester, 'When does Mehta ji pay?');
    expect(find.text('UNVERIFIED'), findsOneWidget);
    expect(find.text('DRAFT'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Confirm'));
    await tester.pumpAndSettle();
    expect(find.text('Open your calendar with this event?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Confirm'), findsOneWidget);
    expect(find.textContaining('Starts '), findsOneWidget);
  });

  testWidgets('a short role query takes the fast path to Person cards', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    await ask(tester, 'mailman');
    expect(find.text('Probably: Raju, courier (dakiya)'), findsOneWidget);
    await tester.tap(find.text('Probably: Raju, courier (dakiya)'));
    await tester.pumpAndSettle();
    expect(find.byType(PersonScreen), findsOneWidget);
  });

  testWidgets('nothing found: says so and shows the closest calls', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    await ask(tester, 'Did anyone mention the cement price?');
    expect(find.text("I couldn't find that in your calls."), findsOneWidget);
  });

  testWidgets('offline: keyword results are labelled', (tester) async {
    await pumpApp(
      tester,
      overrides: [
        askBackendProvider.overrideWith(
          (ref) => SampleAskBackend(ref.watch(memoryRepoProvider), stepDelay: Duration.zero, offline: true),
        ),
      ],
    );
    await openMemory(tester);
    await ask(tester, 'parcel from jaipur');
    expect(find.text('OFFLINE RESULTS'), findsOneWidget);
  });

  testWidgets('after the timeout: source cards and Retry', (tester) async {
    await pumpApp(
      tester,
      overrides: [
        askTimeoutProvider.overrideWithValue(const Duration(seconds: 6)),
        askBackendProvider.overrideWith((ref) => _SlowBackend(SampleAskBackend(ref.watch(memoryRepoProvider)))),
      ],
    );
    await openMemory(tester);
    await tester.enterText(find.byKey(const Key('askField')), 'tile delivery friday');
    await tester.pump();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pump();
    expect(find.text('Planning: what to look up'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(find.textContaining('taking longer than usual'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.textContaining('Ramesh ·'), findsWidgets);
    // Headed by the call: a Passage holds both sides of it.
    expect(find.textContaining('Call with Ramesh ·'), findsWidgets);
  });

  group('Try questions fit the Memory they ask', () {
    PersonRow person(int id, String? name, {String source = 'saved', int? last, String? number}) => PersonRow(
      id: id,
      displayName: name,
      nameSource: source,
      role: null,
      org: null,
      contactLookupKey: source == 'saved' ? 'k$id' : null,
      callCount: 1,
      lastCallAt: last,
      isSample: false,
      brief: null,
      numbers: [number ?? '+9198765432$id$id'],
      nameEvidence: null,
    );

    test('the sample Memory keeps its own questions', () {
      expect(askSuggestions(sample: true, people: const []), contains('When does Mehta ji pay?'));
    });

    test('your own calls: questions any Memory can answer, then your latest named caller', () {
      final people = [
        person(1, 'Sunil', last: 100),
        person(2, 'Priya', last: 300),
        person(3, null, source: 'inferred', last: 900), // unsaved, newest
      ];
      expect(askSuggestions(sample: false, people: people), [
        'What do I owe this week?',
        'Who owes me money?',
        'What did Priya say last time?',
      ]);
      expect(askSuggestions(sample: false, people: const []), ['What do I owe this week?', 'Who owes me money?']);
    });

    testWidgets('the field hint names Raju only while the sample is shown', (tester) async {
      await pumpApp(tester, overrides: [usingSampleProvider.overrideWithValue(false)]);
      await openMemory(tester);
      expect(find.text('Maine kya promise kiya?'), findsOneWidget);
      expect(find.text('Raju ne kya promise kiya?'), findsNothing);
    });

    test('a session about one Person asks about them, by name or as "they"', () {
      expect(askSuggestions(sample: true, bound: person(1, 'Ramesh'), people: const []), [
        'What did Ramesh say last time?',
        'What do I owe Ramesh?',
        'What does Ramesh owe me?',
      ]);
      expect(
        askSuggestions(
          sample: false,
          bound: person(2, null, source: 'inferred'),
          people: const [],
        ),
        ['What did they say last time?', 'What do I owe them?', 'What do they owe me?'],
      );
    });
  });
}
