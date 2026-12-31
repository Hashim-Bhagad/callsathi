// Research screens with offline doubles: the confirm sheet is the only way
// to spend, the result screen with 0, 1 and 3 sources, plain-word states,
// and a reply draft that is only ever sent by the User.
import 'package:callsathi/platform/providers.dart' show logProvider;
import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/providers.dart';
import 'package:callsathi/research/research_action.dart';
import 'package:callsathi/research/research_screen.dart';
import 'package:callsathi/research/store.dart';
import 'package:callsathi/theme/theme.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers.dart';
import 'research_doubles.dart';

class RecordingOutbox implements ResearchOutbox {
  final copied = <String>[];
  final shared = <String>[];
  final opened = <Uri>[];
  @override
  Future<void> copy(String text) async => copied.add(text);
  @override
  Future<void> share(String text) async => shared.add(text);
  @override
  Future<bool> open(Uri url) async {
    opened.add(url);
    return true;
  }
}

class Ui {
  final h = Harness();
  final outbox = RecordingOutbox();

  Future<void> pump(WidgetTester tester, Widget home) async {
    await usePhone(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          researchKeyValueProvider.overrideWithValue(h.kv),
          researchClockProvider.overrideWithValue(h.clock.call),
          researchClientProvider.overrideWithValue(h.client),
          researchSchedulerProvider.overrideWithValue(h.scheduler),
          researchOutboxProvider.overrideWithValue(outbox),
          logProvider.overrideWithValue(h.log),
        ],
        child: MaterialApp(
          theme: buildCallSathiTheme(),
          home: home is ResearchScreen ? home : Scaffold(body: Center(child: home)),
        ),
      ),
    );
    await settle(tester);
  }

  /// A finished job in storage, as the background engine leaves it.
  Future<ResearchJob> seedReady(ResearchSearchResponse body) async {
    final job = await h.queue.approve(tmt);
    h.client.answers.add(body);
    return (await h.queue.run(job.id))!;
  }
}

/// Spinners never settle; pump a few frames instead.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> scrollTo(WidgetTester tester, Finder f) =>
    tester.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);

void main() {
  group('confirm before spend', () {
    const said = ResearchPrefill(
      item: 'TMT bar',
      size: '10 mm',
      grade: 'Fe500',
      unit: 'kg',
      city: 'Pune',
      words: 'Main Pune ka TMT rate check karke batata hoon',
    );

    testWidgets('a suggestion opens the sheet; only "Search web" approves, and it searches in the background', (
      tester,
    ) async {
      final ui = Ui();
      await ui.pump(tester, const ResearchAction.suggestion(said));
      await tester.tap(find.text('Look this up?'));
      await settle(tester);

      expect(find.text(tmtText), findsOneWidget, reason: 'the exact public query is shown');
      expect(find.textContaining('batata hoon'), findsOneWidget);
      expect(find.text('Only you see this. It is not searched.'), findsOneWidget);
      expect(ui.h.kv.values, isEmpty);

      await tester.tap(find.text('Not now'));
      await settle(tester);
      expect(ui.h.kv.values, isEmpty);
      expect(ui.h.client.sent, isEmpty);
      expect(ui.h.scheduler.scheduled, isEmpty);

      await tester.tap(find.text('Look this up?'));
      await settle(tester);
      await tester.tap(find.text('Search web'));
      await settle(tester);

      expect(ui.h.kv.values, hasLength(1));
      expect(ui.h.scheduler.scheduled, hasLength(1));
      expect(ui.h.client.sent, isEmpty, reason: 'the search runs as background work, not in the tap');
      expect(ui.h.kv.values.values.single.contains('batata'), isFalse);
      expect(find.byType(ResearchScreen), findsOneWidget);
      expect(find.textContaining('Waiting to search'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('an incomplete suggestion opens the form, which cannot search until it is filled', (tester) async {
      final ui = Ui();
      await ui.pump(
        tester,
        const ResearchAction.suggestion(
          ResearchPrefill(item: 'TMT bar', size: '10 mm', grade: 'Fe500', city: 'Pune'),
        ),
      );
      await tester.tap(find.text('Look this up?'));
      await settle(tester);

      expect(find.text('Check a rate'), findsOneWidget);
      await tester.tap(find.text('Review search'));
      await settle(tester);
      expect(find.text('Pick a unit'), findsOneWidget);
      expect(find.text('Search web'), findsNothing);

      await tester.tap(find.byKey(const Key('research-unit')));
      await settle(tester);
      await tester.tap(find.text('per kg').last);
      await settle(tester);
      await tester.tap(find.text('Review search'));
      await settle(tester);
      expect(find.byKey(const Key('research-public-query')), findsOneWidget);
      expect(ui.h.kv.values, isEmpty, reason: 'still only reviewing');
      await tester.tap(find.text('Search web'));
      await settle(tester);
      expect(ui.h.kv.values, hasLength(1));
    });

    testWidgets('personal details in a field block the search', (tester) async {
      final ui = Ui();
      await ui.pump(tester, const ResearchAction.row());
      await tester.tap(find.byTooltip('New search'));
      await settle(tester);
      await tester.enterText(find.byKey(const Key('research-item')), 'Ravi 9876543210');
      await tester.enterText(find.byKey(const Key('research-city')), 'Pune');
      await tester.tap(find.text('Review search'));
      await settle(tester);
      expect(find.text('Only the item, size, grade, unit and city can be searched'), findsOneWidget);
      expect(find.text('Search web'), findsNothing);
      expect(ui.h.kv.values, isEmpty);
    });
  });

  group('result screen', () {
    testWidgets('0 sources: the honest gap and a dealer enquiry draft', (tester) async {
      final ui = Ui();
      await ui.seedReady(response([]));
      await ui.pump(tester, const ResearchScreen());

      expect(find.byKey(const Key('research-none')), findsOneWidget);
      expect(find.text('No comparable local prices found'), findsOneWidget);
      expect(find.byKey(const Key('research-strong')), findsNothing);
      expect(find.textContaining('Checked at'), findsOneWidget);
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, startsWith('Hi, what is your current rate for Fe500 TMT bar 10 mm per kg in Pune?'));
      expect(draft, isNot(contains('₹')));
      expectNoFakeWord(tester);
    });

    testWidgets('1 source: a single dated listing, never called a range', (tester) async {
      final ui = Ui();
      await ui.seedReady(response([onePrice('a.example.in', '₹54')]));
      await ui.pump(tester, const ResearchScreen());

      expect(find.text('One listing: ₹54 per kg'), findsOneWidget);
      expect(find.text('Only one seller found, so this is not a range.'), findsOneWidget);
      expect(find.byKey(const Key('research-strong')), findsNothing);
      expect(find.text('PRICES USED (1)'), findsOneWidget);
      expect(find.text('a.example.in'), findsOneWidget);
      expect(find.textContaining('Dated 18 Dec 2026 · checked '), findsOneWidget);
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, contains('I found one listing at ₹54 per kg in Pune'));
      expect(draft, contains('https://a.example.in/rates'));

      await tester.tap(find.text('a.example.in'));
      await settle(tester);
      expect(ui.outbox.opened, [Uri.parse('https://a.example.in/rates')]);
    });

    testWidgets('3 sources: low to high range citing each end, dated links, checked time', (tester) async {
      final ui = Ui();
      await ui.seedReady(fixtureResponse());
      await ui.pump(tester, const ResearchScreen());
      final expected = fixture()['expected'] as Map<String, dynamic>;

      expect(find.text(expected['summary'] as String), findsOneWidget);
      expect(find.byKey(const Key('research-strong')), findsOneWidget);
      expect(
        find.text('In Pune. Low: deccan-traders.example, 17 Dec 2026. High: mahasteel-dealers.example, 15 Dec 2026.'),
        findsOneWidget,
      );
      expect(find.text('PRICES USED (3)'), findsOneWidget);
      await scrollTo(tester, find.text('OTHER PAGES CHECKED (2)'));
      expect(find.text('OTHER PAGES CHECKED (2)'), findsOneWidget, reason: 'the copied blog post and "starting at"');
      await scrollTo(tester, find.text('TMT bars Pune'));
      expect(find.textContaining('No date on the page'), findsOneWidget);
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, expected['draft']);
    });

    testWidgets('going Back after a second search shows the second result, not the first', (tester) async {
      final ui = Ui();
      await ui.seedReady(response([onePrice('a.example.in', '₹54')]));
      await ui.pump(tester, const ResearchScreen());
      expect(find.text('One listing: ₹54 per kg'), findsOneWidget);

      await tester.tap(find.byTooltip('New search'));
      await settle(tester);
      await tester.enterText(find.byKey(const Key('research-item')), 'Onion');
      await tester.enterText(find.byKey(const Key('research-city')), 'Nashik');
      await tester.tap(find.byKey(const Key('research-unit')));
      await settle(tester);
      await tester.tap(find.text('per kg').last);
      await settle(tester);
      await scrollTo(tester, find.text('Review search'));
      await tester.tap(find.text('Review search'));
      await settle(tester);
      await tester.tap(find.text('Search web'));
      await settle(tester);

      const onion = 'Onion price in Nashik INR per kg';
      ui.h.client.answers.add(
        response(query: onion, [
          page('b.example.in', ['Onion ₹21/kg in Nashik'], published: '2026-12-18'),
        ]),
      );
      final job = (await ui.h.queue.list()).single;
      await ui.h.queue.run(job.id);
      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(find.text('One listing: ₹21 per kg'), findsOneWidget);

      await tester.pageBack();
      await settle(tester);
      expect(find.text(onion), findsOneWidget);
      expect(find.text('One listing: ₹21 per kg'), findsOneWidget);
      expect(find.text('One listing: ₹54 per kg'), findsNothing);
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, contains('₹21 per kg in Nashik for Onion'));
    });

    testWidgets('an edited draft stays when the same result is read again', (tester) async {
      final ui = Ui();
      await ui.seedReady(response([]));
      await ui.pump(tester, const ResearchScreen());
      await tester.enterText(find.byKey(const Key('research-draft')), 'Bhai, rate confirm karo');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(find.text('Bhai, rate confirm karo'), findsOneWidget);
    });

    testWidgets('saved results are labelled with their first check time', (tester) async {
      final ui = Ui();
      await ui.h.queue.keepEarlierResult(tmt, fixtureResponse());
      await ui.pump(tester, const ResearchScreen());
      expect(find.text('SAVED RESULT'), findsOneWidget);
      expect(find.textContaining('Saved earlier. First checked at'), findsOneWidget);
      expect(ui.h.client.sent, isEmpty);
    });
  });

  group('the draft is never sent automatically', () {
    testWidgets('opening a result sends nothing; Copy and Share go only on tap, with the edited text', (tester) async {
      final ui = Ui();
      await ui.seedReady(fixtureResponse());
      await ui.pump(tester, const ResearchScreen());
      await tester.pump(const Duration(seconds: 5));
      expect(ui.outbox.shared, isEmpty);
      expect(ui.outbox.copied, isEmpty);
      expect(ui.outbox.opened, isEmpty);

      await scrollTo(tester, find.text('Share'));
      expect(find.text('CallSathi never sends this. You choose who gets it in WhatsApp.'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('research-draft')), 'Bhai, rate confirm karo');
      await tester.tap(find.text('Share'));
      await settle(tester);
      expect(ui.outbox.shared, ['Bhai, rate confirm karo']);
      await tester.tap(find.text('Copy'));
      await settle(tester);
      expect(ui.outbox.copied, ['Bhai, rate confirm karo']);
      expect(ui.outbox.shared, hasLength(1));
    });

    testWidgets('dismiss deletes the stored result', (tester) async {
      final ui = Ui();
      await ui.seedReady(response([]));
      await ui.pump(tester, const ResearchScreen());
      await scrollTo(tester, find.text('Dismiss and delete'));
      await tester.tap(find.text('Dismiss and delete'));
      await settle(tester);
      expect(ui.h.kv.values, isEmpty);
      expect(find.text('No research yet'), findsOneWidget);
    });
  });

  group('plain-word states', () {
    Future<Ui> pending(WidgetTester tester, ResearchProblem? failure, {bool stop = false}) async {
      final ui = Ui();
      final job = await ui.h.queue.approve(tmt);
      if (failure != null) {
        if (failure == ResearchProblem.offline) {
          ui.h.online = false;
        } else {
          ui.h.client.answers.add(ResearchException(failure));
        }
        await ui.h.queue.run(job.id);
      }
      await ui.pump(tester, const ResearchScreen());
      return ui;
    }

    String state(WidgetTester tester) => tester.widget<Text>(find.byKey(const Key('research-state'))).data!;

    testWidgets('offline', (tester) async {
      await pending(tester, ResearchProblem.offline);
      expect(state(tester), startsWith('You are offline. CallSathi will search again when you are back online'));
      expect(find.text('Cancel search'), findsOneWidget);
    });

    testWidgets('quota used up', (tester) async {
      await pending(tester, ResearchProblem.quota);
      expect(state(tester), "Today's web searches are used up. Try again tomorrow.");
      expect(find.text('Dismiss'), findsOneWidget);
      expect(find.text('Cancel search'), findsNothing);
    });

    testWidgets('Worker disabled', (tester) async {
      await pending(tester, ResearchProblem.disabled);
      expect(state(tester), 'Web search is off in this version of CallSathi.');
    });

    testWidgets('cancel deletes storage and says a sent request cannot be recalled', (tester) async {
      final ui = await pending(tester, null);
      expect(state(tester), startsWith('Waiting to search'));
      await tester.tap(find.text('Cancel search'));
      await settle(tester);
      expect(ui.h.kv.values, isEmpty);
      expect(ui.h.scheduler.cancelled, hasLength(1));
      expect(find.textContaining('Search cancelled'), findsOneWidget);
      expect(find.text('No research yet'), findsOneWidget);
      expectNoFakeWord(tester);
    });
  });

  testWidgets('the Today row shows the count and opens the form from its plus', (tester) async {
    final ui = Ui();
    await ui.seedReady(response([]));
    await ui.pump(tester, const ResearchAction.row());
    expect(find.text('Research'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('Result ready'), findsOneWidget);
    await tester.tap(find.byTooltip('New search'));
    await settle(tester);
    expect(find.text('Check a rate'), findsOneWidget);
  });

  testWidgets('the Today row says Searching while a search waits, and never Result ready once it failed', (tester) async {
    final ui = Ui();
    final job = await ui.h.queue.approve(tmt);
    await ui.pump(tester, const ResearchAction.row());
    expect(find.text('Searching'), findsOneWidget);

    ui.h.client.answers.add(ResearchException(ResearchProblem.quota));
    await ui.h.queue.run(job.id);
    ProviderScope.containerOf(tester.element(find.byType(ResearchAction))).invalidate(researchJobsProvider);
    await settle(tester);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('Search did not finish'), findsOneWidget);
    expect(find.text('Result ready'), findsNothing);
  });

  group('Home research tile', () {
    Future<void> pumpHome(WidgetTester tester, Harness h) async {
      await pumpApp(
        tester,
        overrides: [
          researchKeyValueProvider.overrideWithValue(h.kv),
          researchClockProvider.overrideWithValue(h.clock.call),
          researchClientProvider.overrideWithValue(h.client),
          researchSchedulerProvider.overrideWithValue(h.scheduler),
          logProvider.overrideWithValue(h.log),
        ],
      );
      final tile = find.byKey(const Key('homeResearch'));
      await dragUntilFound(tester, tile, find.byType(Scrollable).first);
      await tester.ensureVisible(tile);
      await settle(tester);
    }

    Finder tileText(String text) => find.descendant(of: find.byKey(const Key('homeResearch')), matching: find.text(text));

    testWidgets('updates on Home when a background search finishes while Home stays open', (tester) async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      await pumpHome(tester, h);
      expect(tileText('Searching'), findsOneWidget);

      // The background engine finishes the job in storage.
      h.client.answers.add(response([onePrice('a.example.in', '₹62')]));
      await h.queue.run(job.id);

      await tester.pump(const Duration(seconds: 2));
      await settle(tester);
      expect(tileText('Result ready'), findsOneWidget);
      expect(tileText('Searching'), findsNothing);
    });

    testWidgets('updates on Home after cold-start resumeDue finishes a due job', (tester) async {
      final h = Harness(background: false);
      await h.queue.approve(tmt);
      h.client.answers.add(response([onePrice('a.example.in', '₹62')]));
      await pumpHome(tester, h);
      expect(tileText('Result ready'), findsOneWidget);
      expect(tileText('Searching'), findsNothing);
    });

    testWidgets('clears an expired result on app resume and updates on pull to refresh', (tester) async {
      final h = Harness();
      final job = await h.queue.approve(tmt);
      h.client.answers.add(response([onePrice('a.example.in', '₹62')]));
      await h.queue.run(job.id);
      await pumpHome(tester, h);
      expect(tileText('Result ready'), findsOneWidget);

      // 24 hours pass: resuming the app sweeps the expired job.
      h.clock.advance(ResearchStore.ttl);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(tileText('Check a public rate before you reply'), findsOneWidget);
      expect(tileText('Result ready'), findsNothing);

      // Pull to refresh picks up a result that arrived meanwhile.
      final next = await h.queue.approve(tmt);
      h.client.answers.add(response([onePrice('a.example.in', '₹61')]));
      await h.queue.run(next.id);
      final scrollable = find.byType(Scrollable).first;
      await tester.drag(scrollable, const Offset(0, 600));
      await tester.pumpAndSettle();
      await tester.fling(scrollable, const Offset(0, 300), 1000);
      await tester.pumpAndSettle();
      await dragUntilFound(tester, find.byKey(const Key('homeResearch')), scrollable);
      await settle(tester);
      expect(tileText('Result ready'), findsOneWidget);
    });
  });
}
