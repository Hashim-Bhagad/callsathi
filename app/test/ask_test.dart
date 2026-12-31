import 'dart:async';

import 'package:callsathi/data/ask_backend.dart';
import 'package:callsathi/data/models.dart' show PersonRow;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/memory/ask_controller.dart';
import 'package:callsathi/features/memory/ask_screen.dart' show DraftCard, askSuggestions;
import 'package:callsathi/features/memory/person_screen.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/ask.dart' show ConfirmCheck;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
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

/// A backend whose first run answers only after [late] completes (a slow
/// model), like the core's: it notes when its listener goes away (Stop).
/// Later runs answer at once.
class _LateBackend implements AskBackend {
  _LateBackend(this.inner);
  final AskBackend inner;
  final late = Completer<void>();
  var runs = 0;
  var cancelled = 0;

  @override
  bool get isSample => true;

  @override
  void newConversation() {}

  @override
  Stream<AskEvent> ask(String question, {int? personId}) {
    final first = ++runs == 1;
    final out = StreamController<AskEvent>(onCancel: () => cancelled++);
    out.add(const AskStepEvent(
      AgentStep(index: 0, kind: AgentStepKind.toolCall, label: 'Searching calls for: tile delivery', elapsedMs: 5),
    ));
    Future<void> answer(String text) async {
      if (!out.hasListener || out.isClosed) return;
      out.add(AskAnswerEvent(AskAnswer(text: text)));
      await out.close();
    }

    if (first) {
      unawaited(late.future.then((_) => answer('A late answer nobody asked for')));
    } else {
      unawaited(Future<void>.delayed(Duration.zero, () => answer('Ramesh delivers on Friday.')));
    }
    return out.stream;
  }

  @override
  Future<List<Citation>> sources(String question, {int? personId}) => inner.sources(question, personId: personId);

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) => inner.confirm(draft);
}

/// Answers each question as the test wrote it.
class _WrittenBackend implements AskBackend {
  _WrittenBackend(this.answers);
  final Map<String, AskAnswer> answers;

  @override
  bool get isSample => true;

  @override
  void newConversation() {}

  @override
  Stream<AskEvent> ask(String question, {int? personId}) => Stream.value(AskAnswerEvent(answers[question]!));

  @override
  Future<List<Citation>> sources(String question, {int? personId}) async => const [];

  @override
  Future<ConfirmCheck> confirm(DraftAction draft, {String? editedBody, String? editedTitle}) async =>
      ConfirmCheck.ok({'body': editedBody ?? draft.body});
}

Future<void> openMemory(WidgetTester tester) async {
  await openTab(tester, 'Ask');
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
    // Labelled Sample once, on the title; not again on the answer.
    expect(find.text('SAMPLE'), findsOneWidget);
    expect(find.byKey(const Key('sampleTitleTag')), findsOneWidget);
    // Steps are folded under the answer, with no time for canned steps.
    expect(find.text('4 steps'), findsOneWidget);
    final steps = tester.getTopLeft(find.byKey(const Key('askSteps')));
    expect(steps.dy, greaterThan(tester.getTopLeft(find.textContaining('Ramesh quoted ₹12,000 for 20 boxes')).dy));
    expect(find.text("Searching calls: 'tile quote', 2 found"), findsNothing);
    await tester.tap(find.text('4 steps'));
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
    expect(find.text('Draft event'), findsOneWidget);
    await tester.tap(find.widgetWithText(OutlinedButton, 'Confirm'));
    await tester.pumpAndSettle();
    expect(find.text('Open your calendar with this event?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(OutlinedButton, 'Confirm'), findsOneWidget);
    expect(find.textContaining('Starts '), findsOneWidget);
  });

  for (final (what, answer, shown) in [
    (
      'a live answer: the tag takes the place of the words, and no other amount is split',
      const AskAnswer(
        text: 'Ramesh quoted ₹450 per box. You asked for 5 (unverified) boxes by 5:30.',
        unverified: ['5'],
      ),
      'Ramesh quoted ₹450 per box. You asked for 5\uFFFC boxes by 5:30.',
    ),
    (
      'a live answer with the same number checked in one place and not in another',
      const AskAnswer(text: 'Raju said 500. Sunil said 500 (unverified) and 40kg (unverified).', unverified: ['500', '40kg']),
      'Raju said 500. Sunil said 500\uFFFC and 40kg\uFFFC.',
    ),
    (
      'a Sample answer lists the numbers only',
      const AskAnswer(text: 'He quoted ₹450, 5.5 and 1,5 for 5 boxes, or 45.', unverified: ['5', '₹450']),
      'He quoted ₹450\uFFFC, 5.5 and 1,5 for 5\uFFFC boxes, or 45.',
    ),
    ('nothing unverified', const AskAnswer(text: 'He wrote (unverified) himself.'), 'He wrote (unverified) himself.'),
  ]) {
    testWidgets('the unverified tag: $what', (tester) async {
      await pumpApp(tester, overrides: [
        askBackendProvider.overrideWithValue(_WrittenBackend({'q': answer})),
      ]);
      await openMemory(tester);
      await ask(tester, 'q');
      expect(visibleStrings(tester), contains(shown));
      expect(find.text('UNVERIFIED'), findsNWidgets('\uFFFC'.allMatches(shown).length));
    });
  }

  group('drafts of two turns, and the first turn is erased', () {
    late ProviderContainer c;
    late FakePlatformApi api;

    Future<void> twoDrafts(WidgetTester tester) async {
      final backend = _WrittenBackend({});
      (_, api) = await pumpApp(tester, overrides: [askBackendProvider.overrideWithValue(backend)]);
      c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      final sample = SampleAskBackend(c.read(memoryRepoProvider), stepDelay: Duration.zero);
      for (final (question, name, e164) in [
        ('What did the tile guy quote?', 'Ramesh', '+919800000001'),
        ('When does Mehta ji pay?', 'Mehta ji', '+919800000002'),
      ]) {
        final cited = (await sample.ask(question).toList()).whereType<AskAnswerEvent>().single.answer.citations;
        backend.answers[question] = AskAnswer(
          text: 'Draft ready.',
          // As many as the other turn: the two cards sit in the same place.
          citations: [cited.first],
          drafts: [
            DraftAction(kind: DraftKind.whatsapp, title: 'WhatsApp to $name', recipientName: name, e164: e164, body: 'Hello $name.'),
          ],
        );
      }
      await openMemory(tester);
      await ask(tester, 'What did the tile guy quote?');
      await ask(tester, 'When does Mehta ji pay?');
      expect(find.byType(DraftCard), findsNWidgets(2));
    }

    Future<void> confirm(WidgetTester tester, Finder card) async {
      final button = find.descendant(of: card, matching: find.widgetWithText(OutlinedButton, 'Confirm'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Open WhatsApp'));
      await tester.pumpAndSettle();
    }

    Future<void> eraseRamesh(WidgetTester tester) async {
      final ramesh = c.read(peopleProvider).firstWhere((p) => p.title.startsWith('Ramesh'));
      await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(ramesh.id));
      await tester.pumpAndSettle();
      expect(find.byType(DraftCard), findsOneWidget);
    }

    testWidgets('the other card keeps its own message, and is not done', (tester) async {
      await twoDrafts(tester);
      await confirm(tester, find.byType(DraftCard).first);
      await eraseRamesh(tester);
      expect(find.text('Hello Mehta ji.'), findsOneWidget);
      expect(find.text('Hello Ramesh.'), findsNothing);
      expect(find.text('Opened. Finish it there.'), findsNothing);
      await confirm(tester, find.byType(DraftCard));
      expect(api.messages.last, (channel: 'whatsapp', e164: '+919800000002', text: 'Hello Mehta ji.'));
    });

    testWidgets('the other card stays done', (tester) async {
      await twoDrafts(tester);
      await confirm(tester, find.byType(DraftCard).last);
      await eraseRamesh(tester);
      expect(find.text('Hello Mehta ji.'), findsOneWidget);
      expect(find.text('Opened. Finish it there.'), findsOneWidget);
    });
  });

  group('a link to ask about one Person', () {
    late ProviderContainer c;
    late int ramesh, mehta;

    Future<void> open(WidgetTester tester, String link) async {
      c.read(routerProvider).go(link);
      await tester.pumpAndSettle();
    }

    Future<void> start(WidgetTester tester) async {
      await pumpApp(tester, overrides: instant);
      c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp)));
      int named(String name) => c.read(peopleProvider).firstWhere((p) => p.title.startsWith(name)).id;
      ramesh = named('Ramesh');
      mehta = named('Mehta');
      await open(tester, '/memory?person=$ramesh');
      expect(c.read(askPersonProvider), ramesh);
    }

    testWidgets('works again after New question', (tester) async {
      await start(tester);
      await ask(tester, 'What did the tile guy quote?');
      await tester.tap(find.byKey(const Key('askNewConversation')));
      await tester.pumpAndSettle();
      expect(c.read(askPersonProvider), isNull);
      // Neither the tab nor Back is a link.
      await openTab(tester, 'Ask');
      await openTab(tester, 'Home');
      await openTab(tester, 'Ask');
      await tester.tap(find.byKey(const Key('askHistory')));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(c.read(askPersonProvider), isNull);

      await open(tester, '/memory?person=$ramesh');
      expect(c.read(askPersonProvider), ramesh);
      expect(find.byKey(const Key('askBoundPerson')), findsOneWidget);
    });

    testWidgets('works again after Ask was about someone else', (tester) async {
      await start(tester);
      unawaited(c.read(routerProvider).push(Routes.askAbout(mehta)));
      await tester.pumpAndSettle();
      expect(c.read(askPersonProvider), mehta);
      await open(tester, '/memory?person=$ramesh');
      expect(c.read(askPersonProvider), ramesh);
    });

    testWidgets('keeps a session about the same Person', (tester) async {
      await start(tester);
      await ask(tester, 'What did the tile guy quote?');
      await open(tester, '/memory?person=$ramesh');
      expect(c.read(askPersonProvider), ramesh);
      expect(c.read(askControllerProvider), hasLength(1));
    });
  });

  testWidgets('an example question asks itself when tapped; public rates are one labelled tap away', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    // Examples sit low, close to the field the thumb is on.
    final example = find.text('What did the tile guy quote?');
    // The list ends just above the field, however tall the screen.
    final gap = tester.getTopLeft(find.byKey(const Key('askField'))).dy -
        tester.getBottomLeft(find.byKey(const Key('askResearchEmpty'))).dy;
    expect(gap, lessThan(64));
    expect(find.text('mailman'), findsNothing, reason: 'examples read as questions');
    // No magnifier in the field: it is a question, not a search.
    expect(find.descendant(of: find.byKey(const Key('askField')), matching: find.byIcon(Icons.search)), findsNothing);
    expect(find.byTooltip('Look up a public rate online'), findsOneWidget);
    expect(find.byKey(const Key('askResearchEmpty')), findsOneWidget);
    await tester.tap(example);
    await tester.pumpAndSettle();
    expect(find.textContaining('Ramesh quoted ₹12,000 for 20 boxes'), findsOneWidget);
    expect(find.byKey(const Key('askResearchEmpty')), findsNothing);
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

  testWidgets('Stop: Send becomes Stop while Ask works; a stopped run shows no late answer and asks again', (
    tester,
  ) async {
    late _LateBackend backend;
    await pumpApp(
      tester,
      overrides: [
        askBackendProvider.overrideWith(
          (ref) => backend = _LateBackend(SampleAskBackend(ref.watch(memoryRepoProvider))),
        ),
      ],
    );
    await openMemory(tester);
    await tester.enterText(find.byKey(const Key('askField')), 'tile delivery friday');
    await tester.pump();
    await tester.tap(find.byKey(const Key('askSend')));
    await tester.pump();
    expect(find.text('Searching calls for: tile delivery'), findsOneWidget);
    expect(find.byKey(const Key('askStop')), findsOneWidget);
    expect(find.byKey(const Key('askSend')), findsNothing);

    // A long wait says so, and still offers Stop.
    await tester.pump(const Duration(seconds: 8));
    await tester.pump();
    expect(find.byKey(const Key('askStillLooking')), findsOneWidget);
    expect(find.byKey(const Key('askStop')), findsOneWidget);

    await tester.tap(find.byKey(const Key('askStop')));
    await tester.pump();
    expect(backend.cancelled, 1);
    expect(find.byKey(const Key('askStopped')), findsOneWidget);
    expect(find.byKey(const Key('askStop')), findsNothing);
    expect(find.textContaining('· stopped'), findsOneWidget);

    // The model answers after Stop: nothing of it appears.
    backend.late.complete();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.textContaining('A late answer', findRichText: true), findsNothing);
    expect(find.byKey(const Key('askStopped')), findsOneWidget);
    expectNoFakeWord(tester);

    // Ask again runs the same question afresh.
    await tester.tap(find.byKey(const Key('askAgain')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(backend.runs, 2);
    expect(find.text('Ramesh delivers on Friday.', findRichText: true), findsOneWidget);
    expect(find.byKey(const Key('askStopped')), findsNothing);
    await tester.pump(const Duration(seconds: 61)); // Let the loader finish.
  });

  testWidgets('a stopped question and its source cards leave the screen when a quoted Person is deleted', (
    tester,
  ) async {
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
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    await tester.tap(find.byKey(const Key('askStop')));
    await tester.pump();
    expect(find.byKey(const Key('askStopped')), findsOneWidget);
    expect(find.textContaining('Call with Ramesh ·'), findsWidgets);

    // A refresh with nobody erased keeps the stopped turn as it is.
    final c = ProviderScope.containerOf(tester.element(find.byKey(const Key('askField'))));
    c.read(memoryActionsProvider).refresh();
    await tester.pump();
    expect(find.textContaining('Call with Ramesh ·'), findsWidgets);
    expect(find.text('tile delivery friday'), findsOneWidget);

    final ramesh = c.read(peopleProvider).firstWhere((p) => p.title.startsWith('Ramesh')).id;
    await c.read(memoryActionsProvider).runAsync((r) => r.deletePerson(ramesh));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('Ramesh'), findsNothing);
    expect(find.text('tile delivery friday'), findsNothing);
    expect(find.byKey(const Key('askStopped')), findsNothing);
    expect(find.text(askMemoryChangedText), findsOneWidget);
  });

  testWidgets('Ask about one Person answers from their calls only, in the Sample too', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    final c = ProviderScope.containerOf(tester.element(find.byKey(const Key('askField'))));
    final repo = c.read(memoryRepoProvider);
    int named(String name) => c.read(peopleProvider).firstWhere((p) => p.title.contains(name)).id;
    final ramesh = named('Ramesh'), raju = named('Raju');
    int? owner(Citation cite) => repo.callDetail(cite.callId)?.call.person.id;
    Future<AskEvent> result(String q, {int? personId, bool offline = false}) async =>
        (await SampleAskBackend(repo, stepDelay: Duration.zero, offline: offline).ask(q, personId: personId).toList())
            .last;

    // The parcel is Raju's: asked about Ramesh, nothing of Raju's is shown.
    final parcel = (await result('Where is my parcel?', personId: ramesh) as AskAnswerEvent).answer;
    expect(parcel.options, isEmpty);
    expect(parcel.notFound, isTrue);
    expect(parcel.citations.map(owner), everyElement(ramesh));
    final offline = (await result('parcel from jaipur', personId: ramesh, offline: true) as AskAnswerEvent).answer;
    expect(offline.citations.map(owner), everyElement(ramesh));
    // A role is not looked up among everyone, and Promises are Ramesh's own.
    expect(await result('courier', personId: ramesh), isA<AskAnswerEvent>());
    final owed = (await result('What do I owe this week?', personId: ramesh) as AskAnswerEvent).answer;
    expect(owed.text, allOf(contains('advance to Ramesh'), isNot(contains('Mehta'))));
    expect(owed.citations.map(owner), everyElement(ramesh));

    // The Person's own calls still answer, and so does Ask about everyone.
    final quote = (await result('What did the tile guy quote?', personId: ramesh) as AskAnswerEvent).answer;
    expect(quote.text, contains('Ramesh quoted ₹12,000'));
    expect(quote.citations.map(owner), everyElement(ramesh));
    final mine = (await result('Where is my parcel?', personId: raju) as AskAnswerEvent).answer;
    expect(mine.options.map(owner), everyElement(raju));
    expect(mine.options, isNotEmpty);
    final everyone = (await result('Where is my parcel?') as AskAnswerEvent).answer;
    expect(everyone.options, isNotEmpty);
    expect(await result('courier'), isA<AskPeopleEvent>());
  });

  testWidgets('the Sample answers who owes the User, and what the User owes, each as asked', (tester) async {
    await pumpApp(tester, overrides: instant);
    await openMemory(tester);
    final c = ProviderScope.containerOf(tester.element(find.byKey(const Key('askField'))));
    final backend = SampleAskBackend(c.read(memoryRepoProvider), stepDelay: Duration.zero);
    Future<String> text(String q) async => ((await backend.ask(q).toList()).last as AskAnswerEvent).answer.text;
    for (final q in ['Who owes me money?', 'What does Mehta owe me?', 'What is owed to me?']) {
      expect(await text(q), startsWith('Owed to you'), reason: q);
    }
    for (final q in ['What do I owe this week?', 'What is due?']) {
      expect(await text(q), startsWith('You owe'), reason: q);
    }
  });

  testWidgets('the field hint follows the main language on calls; English for an English speaker', (tester) async {
    final (prefs, _) = await pumpApp(tester, overrides: [usingSampleProvider.overrideWithValue(false)]);
    await prefs.setString(ProfileKeys.language, 'English');
    ProviderScope.containerOf(tester.element(find.byType(MaterialApp))).invalidate(profileProvider);
    await tester.pumpAndSettle();
    await openMemory(tester);
    expect(find.text('What did I promise?'), findsOneWidget);
    expect(find.textContaining('Hindi, English or both'), findsOneWidget);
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
