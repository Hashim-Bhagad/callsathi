// The in-call research hand-off: core's live suggestion mapped onto the
// form in one place, "Look this up" on the overlay opening the confirm sheet
// once (never searching), replays kept out of Today, and Research on Today.
import 'package:callsathi/data/clock.dart';
import 'package:callsathi/platform/deep_links.dart';
import 'package:callsathi/platform/platform_api.dart' show FakePlatformApi;
import 'package:callsathi/platform/providers.dart' show logProvider;
import 'package:callsathi/research/confirm_sheet.dart';
import 'package:callsathi/research/contract.dart';
import 'package:callsathi/research/handoff.dart';
import 'package:callsathi/research/providers.dart';
import 'package:callsathi/research/query.dart';
import 'package:callsathi/research/research_form.dart';
import 'package:callsathi/research/research_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi_core/brain.dart' show ResearchKind, ResearchSuggestion;
import 'package:flutter/services.dart' show MethodCall;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers.dart';
import 'research_doubles.dart';

ResearchSuggestion said({
  String id = 'a1b2c3d4e5f6a7b8c9d0',
  String? item = 'TMT bar',
  String? grade = '10 mm Fe500',
  String? location = 'Pune',
  String? unit = 'kg',
  bool replay = false,
  int atMs = 0,
}) => ResearchSuggestion(
  id: id,
  sequence: 1,
  callToken: 'tok',
  kind: ResearchKind.price,
  detectedAtMs: atMs,
  offer: true,
  item: item,
  grade: grade,
  location: location,
  unit: unit,
  replay: replay,
);

Future<(Harness, FakePlatformApi)> pumpWithResearch(WidgetTester tester) async {
  final h = Harness();
  final (_, api) = await pumpApp(
    tester,
    overrides: [
      researchKeyValueProvider.overrideWithValue(h.kv),
      researchClockProvider.overrideWithValue(h.clock.call),
      researchClientProvider.overrideWithValue(h.client),
      researchSchedulerProvider.overrideWithValue(h.scheduler),
      logProvider.overrideWithValue(h.log),
    ],
  );
  return (h, api);
}

/// Spinners never settle; pump a few frames instead.
Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> guardSays(WidgetTester tester, FakePlatformApi api, String type, ResearchSuggestion s) async {
  api.guardMessagesController.add({'type': type, 'suggestion': s.toJson()});
  await frames(tester);
}

void main() {
  group('mapping core suggestion -> form', () {
    test('location is the city, the size leaves the grade, no words, steel for TMT', () {
      final p = prefillFromSuggestion(said());
      expect(p.item, 'TMT bar');
      expect(p.size, '10 mm');
      expect(p.grade, 'Fe500');
      expect(p.city, 'Pune');
      expect(p.unit, 'kg');
      expect(p.words, isNull);
      expect(p.replay, isFalse);
      expect(p.category, ResearchCategory.steel);
      expect(ResearchQueries.publicText(p.toFields()), tmtText);
    });

    test('missing fields stay missing, so the form asks for them', () {
      final p = prefillFromSuggestion(said(location: null, unit: null, grade: null, item: 'cement'));
      expect(p.size, isNull);
      expect(p.grade, isNull);
      expect(p.category, ResearchCategory.material);
      final check = ResearchQueries.check(p.toFields());
      expect(check.ok, isFalse);
      expect(check.problems.keys, containsAll([ResearchField.city, ResearchField.unit]));
    });

    test('a replay stays labelled', () {
      expect(prefillFromSuggestion(said(replay: true)).replay, isTrue);
    });

    test('three-digit and decimal mm sizes prefill intact', () {
      final pipe = prefillFromSuggestion(said(item: 'pipe', grade: '110 mm'));
      expect(pipe.size, '110 mm');
      expect(pipe.grade, isNull);
      final sheet = prefillFromSuggestion(said(item: 'sheet', grade: '1.5 mm Fe500'));
      expect(sheet.size, '1.5 mm');
      expect(sheet.grade, 'Fe500');
    });

    test('the launch link carries typed fields only and is checked again on the way in', () {
      final link = researchOpenLink(said(replay: true));
      expect(link, startsWith('/research?open=a1b2c3d4e5f6a7b8c9d0'));
      final back = suggestionFromLink(Uri.parse(link))!;
      expect([back.item, back.grade, back.location, back.unit, back.replay], ['TMT bar', '10 mm Fe500', 'Pune', 'kg', true]);

      // A tampered link: the bad field is dropped, a bad id is no suggestion.
      final bad = suggestionFromLink(Uri.parse('/research?open=x1&item=a@b.com&city=Pune'))!;
      expect(bad.item, isNull);
      expect(suggestionFromLink(Uri.parse('/research?open=../../x&item=TMT')), isNull);
      expect(suggestionFromLink(Uri.parse('/research')), isNull);

      expect(DeepLinks.route('/research'), '/research');
      expect(DeepLinks.route('/research?open=x1&item=TMT&phone=9800000002'), '/research?open=x1&item=TMT');
    });
  });

  group('researchOpen from the overlay', () {
    testWidgets('opens the confirm sheet once over Research; nothing is stored or searched', (tester) async {
      final (h, api) = await pumpWithResearch(tester);
      final s = said();

      await guardSays(tester, api, ResearchSuggestion.openMessageType, s);
      expect(find.byType(ResearchConfirmSheet), findsOneWidget);
      expect(find.text(tmtText), findsOneWidget, reason: 'the exact public query is shown');
      expect(find.text('Only you see this. It is not searched.'), findsNothing, reason: 'core carries no words');
      expect(find.byKey(const Key('research-replay')), findsNothing);

      // The Guard's launch link for the same suggestion, and a repeat: no second sheet.
      await DeepLinks.handleRouteCall(MethodCall('route', researchOpenLink(s)));
      await guardSays(tester, api, ResearchSuggestion.openMessageType, s);
      expect(find.byType(ResearchConfirmSheet), findsOneWidget);

      await tester.tap(find.text('Not now'));
      await frames(tester);
      expect(find.byType(ResearchScreen), findsOneWidget);
      expect(h.kv.values, isEmpty);
      expect(h.scheduler.scheduled, isEmpty);
      expect(h.client.sent, isEmpty);

      // Back returns to where the User was.
      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
      c.read(routerProvider).pop();
      await frames(tester);
      expect(find.byType(ResearchScreen), findsNothing);
      h.log.expectClean(['TMT', 'Fe500', 'Pune']);
      expectNoFakeWord(tester);
    });

    testWidgets('an incomplete suggestion opens the form; a replay is labelled', (tester) async {
      final (_, api) = await pumpWithResearch(tester);
      await guardSays(tester, api, ResearchSuggestion.openMessageType, said(id: 'b1', location: null));
      expect(find.byType(ResearchFormScreen), findsOneWidget);
      expect(find.byType(ResearchConfirmSheet), findsNothing);
      // Filled in from the call; only the city is left to type.
      String field(String name) => tester.widget<TextField>(find.byKey(Key('research-$name'))).controller!.text;
      expect([field('item'), field('size'), field('grade'), field('city')], ['TMT bar', '10 mm', 'Fe500', '']);
      await tester.enterText(find.byKey(const Key('research-city')), 'Pune');
      await tester.tap(find.text('Review search'));
      await frames(tester);
      expect(
        find.descendant(of: find.byType(ResearchConfirmSheet), matching: find.text(tmtText)),
        findsOneWidget,
        reason: 'the sheet shows the filled-in public query',
      );
      await tester.tap(find.text('Not now'));
      await frames(tester);

      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
      c.read(routerProvider).go(Routes.calls);
      await frames(tester);
      await guardSays(tester, api, ResearchSuggestion.openMessageType, said(id: 'b2', replay: true));
      expect(find.byKey(const Key('research-replay')), findsOneWidget);
      expect(find.text('From a replayed call'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('a cold start from the launch link opens the same sheet', (tester) async {
      final (h, _) = await pumpWithResearch(tester);
      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
      c.read(routerProvider).go(researchOpenLink(said(id: 'c1')));
      await frames(tester);
      expect(find.byType(ResearchConfirmSheet), findsOneWidget);
      await tester.tap(find.text('Search web'));
      await frames(tester);
      expect(h.kv.values, hasLength(1));
      expect(h.scheduler.scheduled, hasLength(1));
      expect(find.byType(ResearchScreen), findsOneWidget, reason: 'no second Research screen on top');
    });
  });

  group('Home', () {
    testWidgets('the Research row sits on Home; plus opens the form', (tester) async {
      await pumpWithResearch(tester);
      await tester.ensureVisible(find.byKey(const Key('homeResearch')));
      await frames(tester);
      expect(find.text('Research'), findsOneWidget);
      expect(find.text('Check a public rate before you reply'), findsOneWidget);

      await tester.tap(find.byTooltip('New search'));
      await frames(tester);
      expect(find.byType(ResearchFormScreen), findsOneWidget);
    });

    testWidgets('the Research tile says a failed search did not finish, not that a result is ready', (tester) async {
      final (h, _) = await pumpWithResearch(tester);
      final job = await h.queue.approve(tmt);
      h.client.answers.add(ResearchException(ResearchProblem.quota));
      await h.queue.run(job.id);
      ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first)).invalidate(researchJobsProvider);
      await frames(tester);

      final tile = find.byKey(const Key('homeResearch'));
      await tester.ensureVisible(tile);
      await frames(tester);
      expect(find.descendant(of: tile, matching: find.text('Search did not finish')), findsOneWidget);
      expect(find.text('Result ready'), findsNothing);
    });

    testWidgets('a suggestion says the day of its call, also when the app is opened days later', (tester) async {
      var now = DateTime(2026, 12, 14, 20);
      pinAppClock(() => now);
      addTearDown(() => pinAppClock(null));
      final (_, api) = await pumpWithResearch(tester);
      await guardSays(tester, api, ResearchSuggestion.messageType, said(id: 'live1', atMs: now.millisecondsSinceEpoch));
      expect(find.text('Said on a call today'), findsOneWidget);

      for (final (later, words) in [
        (DateTime(2026, 12, 15, 9), 'Said on a call yesterday'),
        (DateTime(2026, 12, 16, 9), 'Said on a call Mon 14 Dec'),
      ]) {
        for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden, AppLifecycleState.paused]) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        now = later;
        for (final s in [AppLifecycleState.hidden, AppLifecycleState.inactive, AppLifecycleState.resumed]) {
          tester.binding.handleAppLifecycleStateChanged(s);
        }
        await frames(tester);
        expect(find.text(words), findsOneWidget);
        expect(find.text('Said on a call today'), findsNothing);
      }
    });

    testWidgets('a suggestion from a call waits on Home; a replay never does', (tester) async {
      final (h, api) = await pumpWithResearch(tester);
      await guardSays(tester, api, ResearchSuggestion.messageType, said(id: 'live1'));
      await guardSays(tester, api, ResearchSuggestion.messageType, said(id: 'replay1', item: 'cement', replay: true));

      final c = ProviderScope.containerOf(tester.element(find.byType(MaterialApp).first));
      expect(c.read(researchInboxProvider).map((s) => s.id), ['live1']);
      expect(find.byKey(const Key('researchSuggestion-live1')), findsOneWidget);
      expect(find.byKey(const Key('researchSuggestion-replay1')), findsNothing);
      expect(find.textContaining('cement'), findsNothing);

      await tester.tap(find.text('Look this up?'));
      await frames(tester);
      expect(find.byType(ResearchConfirmSheet), findsOneWidget);
      expect(h.client.sent, isEmpty);
      await tester.tap(find.text('Not now'));
      await frames(tester);
      expect(find.byKey(const Key('researchSuggestion-live1')), findsNothing, reason: 'reviewed ones leave Home');
    });
  });
}
