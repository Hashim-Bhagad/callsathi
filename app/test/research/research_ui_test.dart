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
  Future<ResearchJob> seedReady(List<ResearchSourceRow> rows, {ResultOrigin origin = ResultOrigin.live}) async {
    final job = await h.queue.approve(tmt);
    h.client.answers.add(response(rows, origin: origin));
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
    const said = ResearchSuggestion(
      item: 'TMT 10 mm',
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
      await ui.pump(tester, const ResearchAction.suggestion(ResearchSuggestion(item: 'TMT 10 mm', city: 'Pune')));
      await tester.tap(find.text('Look this up?'));
      await settle(tester);

      expect(find.text('Check a rate'), findsOneWidget);
      await tester.tap(find.text('Review search'));
      await settle(tester);
      expect(find.text('Add the grade, or type Any'), findsOneWidget);
      expect(find.text('Pick a unit'), findsOneWidget);
      expect(find.text('Search web'), findsNothing);

      await tester.enterText(find.byKey(const Key('research-grade')), 'Fe500');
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
      await tester.enterText(find.byKey(const Key('research-grade')), 'Any');
      await tester.enterText(find.byKey(const Key('research-city')), 'Pune');
      await tester.tap(find.text('Review search'));
      await settle(tester);
      expect(find.text('Only the item, grade, unit and city can be searched'), findsOneWidget);
      expect(find.text('Search web'), findsNothing);
      expect(ui.h.kv.values, isEmpty);
    });
  });

  group('result screen', () {
    testWidgets('0 sources: the honest gap and a dealer enquiry draft', (tester) async {
      final ui = Ui();
      await ui.seedReady([]);
      await ui.pump(tester, const ResearchScreen());

      expect(find.byKey(const Key('research-none')), findsOneWidget);
      expect(find.text('No comparable local prices found'), findsOneWidget);
      expect(find.byKey(const Key('research-range')), findsNothing);
      expect(find.textContaining('Checked at'), findsOneWidget);
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, contains('Can you share your current rate for TMT 10 mm Fe500 per kg in Pune'));
      expect(draft, isNot(contains('₹')));
      expectNoFakeWord(tester);
    });

    testWidgets('1 source: a single dated listing, never called a range', (tester) async {
      final ui = Ui();
      await ui.seedReady([row('Seller A', 54, dated: DateTime(2026, 12, 18))]);
      await ui.pump(tester, const ResearchScreen());

      expect(find.text('One listing: ₹54 per kg'), findsOneWidget);
      expect(find.byKey(const Key('research-range')), findsNothing);
      expect(find.text('Seller A'), findsOneWidget);
      expect(find.textContaining('Dated 18 Dec'), findsOneWidget);
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, contains('one listing at ₹54 per kg'));
      expect(draft, contains('https://example.in/seller-a'));

      await tester.tap(find.text('Seller A'));
      await settle(tester);
      expect(ui.outbox.opened, [Uri.parse('https://example.in/seller-a')]);
    });

    testWidgets('3 sources: low to high range citing each end, dated links, checked time', (tester) async {
      final ui = Ui();
      await ui.seedReady([
        row('Seller A', 54, dated: DateTime(2026, 12, 18)),
        row('Seller B', 52, host: 'b.example.in'),
        row('Seller C', 58, host: 'c.example.in', dated: DateTime(2026, 12, 17)),
      ]);
      await ui.pump(tester, const ResearchScreen());

      expect(find.text('₹52 to ₹58 per kg'), findsOneWidget);
      expect(find.textContaining('From 3 sellers in Pune. Low: Seller B. High: Seller C.'), findsOneWidget);
      expect(find.text('SOURCES (3)'), findsOneWidget);
      await scrollTo(tester, find.text('Seller C'));
      expect(find.textContaining('No date on the page'), findsOneWidget);
      expect(find.textContaining(' · checked '), findsNWidgets(3));
      final draft = tester.widget<TextField>(find.byKey(const Key('research-draft'))).controller!.text;
      expect(draft, startsWith('I found ₹52 to ₹58 per kg in Pune for TMT 10 mm Fe500. Can you confirm GST and delivery?'));
      expect('\n'.allMatches(draft).length, 3, reason: 'one dated link per source');
    });

    testWidgets('a copied listing from the same publisher does not make a range', (tester) async {
      final ui = Ui();
      await ui.seedReady([row('Seller A', 54), row('Seller A', 56, host: 'mirror.example.in'), row('Seller B', 60, unit: 'tonne')]);
      await ui.pump(tester, const ResearchScreen());
      expect(find.text('One listing: ₹54 per kg'), findsOneWidget);
    });

    testWidgets('saved and sample results are labelled with their first check time', (tester) async {
      final ui = Ui();
      await ui.seedReady([row('Seller A', 54)], origin: ResultOrigin.saved);
      await ui.pump(tester, const ResearchScreen());
      expect(find.text('SAVED RESULT'), findsOneWidget);
      expect(find.textContaining('Saved earlier. First checked at'), findsOneWidget);
    });
  });

  group('the draft is never sent automatically', () {
    testWidgets('opening a result sends nothing; Copy and Share go only on tap, with the edited text', (tester) async {
      final ui = Ui();
      await ui.seedReady([row('Seller A', 54), row('Seller B', 52, host: 'b.example.in')]);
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
      await ui.seedReady([]);
      await ui.pump(tester, const ResearchScreen());
      await scrollTo(tester, find.text('Dismiss and delete'));
      await tester.tap(find.text('Dismiss and delete'));
      await settle(tester);
      expect(ui.h.kv.values, isEmpty);
      expect(find.text('No research yet'), findsOneWidget);
    });
  });

  group('plain-word states', () {
    Future<Ui> pending(WidgetTester tester, ResearchFailure? failure, {bool stop = false}) async {
      final ui = Ui();
      final job = await ui.h.queue.approve(tmt);
      if (failure != null) {
        if (failure == ResearchFailure.offline) {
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
      await pending(tester, ResearchFailure.offline);
      expect(state(tester), startsWith('You are offline. CallSathi will search again when you are back online'));
      expect(find.text('Cancel search'), findsOneWidget);
    });

    testWidgets('quota used up', (tester) async {
      await pending(tester, ResearchFailure.quota);
      expect(state(tester), "Today's web searches are used up. Try again tomorrow.");
      expect(find.text('Dismiss'), findsOneWidget);
      expect(find.text('Cancel search'), findsNothing);
    });

    testWidgets('Worker disabled', (tester) async {
      await pending(tester, ResearchFailure.disabled);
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
    await ui.seedReady([]);
    await ui.pump(tester, const ResearchAction.row());
    expect(find.text('Research'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    expect(find.text('Result ready'), findsOneWidget);
    await tester.tap(find.byTooltip('New search'));
    await settle(tester);
    expect(find.text('Check a rate'), findsOneWidget);
  });
}
