// Debug → Demo tools: set up a mentor demo on a test phone. Every tool is
// labelled on screen and touches no real call, contact or message.
import 'package:callsathi/data/chats.dart' show newTermsProvider;
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/quote_compare.dart' show quoteComparisonProvider;
import 'package:callsathi/data/sample_data.dart' show SampleKeys, SupplierExampleKeys;
import 'package:callsathi/features/chats/chat_cards.dart';
import 'package:callsathi/features/debug/demo_data.dart';
import 'package:callsathi/features/debug/demo_tools.dart';
import 'package:callsathi/platform/platform_api.dart';
import 'package:callsathi/platform/providers.dart' show widgetRefresherProvider;
import 'package:callsathi/theme/theme.dart';
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show QuoteField;
import 'package:callsathi_core/testing.dart' as fx show RecordingWidgetRefresher;
import 'package:callsathi_core/trust.dart' show SoftVoice;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

Future<FakePlatformApi> pumpCard(WidgetTester tester, {FakePlatformApi? api}) async {
  await usePhone(tester);
  final platform = api ?? FakePlatformApi();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [platformApiProvider.overrideWithValue(platform)],
      child: MaterialApp(
        theme: buildCallSathiTheme(),
        home: const Scaffold(body: SingleChildScrollView(child: DemoToolsCard())),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return platform;
}

void main() {
  group('Prepare supplier replay', () {
    testWidgets('asks the Guard, then says what is ready', (tester) async {
      final api = await pumpCard(tester);
      await tester.tap(find.byKey(const Key('demoPrepareSupplier')));
      await tester.pumpAndSettle();
      expect(api.demos, [GuardDemo.supplier]);
      expect(find.textContaining('₹59/sq ft'), findsOneWidget);
      expect(find.textContaining('₹60/kg'), findsOneWidget);
      expectNoFakeWord(tester);
    });

    testWidgets('says to turn on call protection when it is off', (tester) async {
      final api = await pumpCard(tester, api: FakePlatformApi()..replayOutcome = ReplayOutcome.notRunning);
      await tester.tap(find.byKey(const Key('demoPrepareSupplier')));
      await tester.pumpAndSettle();
      expect(api.demos, [GuardDemo.supplier]);
      expect(find.text('Turn on call protection first, then try again.'), findsOneWidget);
    });
  });

  testWidgets('Add supplier examples says where to look', (tester) async {
    await pumpCard(tester);
    await tester.ensureVisible(find.byKey(const Key('demoSupplierExamples')));
    await tester.tap(find.byKey(const Key('demoSupplierExamples')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Open Calls, then More, then Compare quotes.'), findsOneWidget);
    expectNoFakeWord(tester);
  });

  group('Preview warning', () {
    testWidgets('Unusual voice: the real soft pill and card, labelled simulated, tagged Replay', (tester) async {
      await pumpCard(tester);
      await tester.tap(find.byKey(const Key('demoPreview_unusualVoice')));
      await tester.pumpAndSettle();
      expect(find.text(warningPreviewLabel), findsOneWidget);
      expect(find.text(SoftVoice.short), findsOneWidget);
      expect(find.text('Be careful'), findsNothing);
      expect(find.text('REPLAY'), findsOneWidget);
      await tester.tap(find.text(SoftVoice.short));
      await tester.pumpAndSettle();
      expect(find.text(SoftVoice.title), findsOneWidget);
      expect(find.text(SoftVoice.advice), findsOneWidget);
      expect(find.text(warningPreviewLabel), findsOneWidget);
      for (final s in visibleStrings(tester)) {
        expect(RegExp(r'\bAI\b').hasMatch(s), isFalse, reason: 'the soft level never says AI: $s');
      }
      expectNoFakeWord(tester);
    });

    testWidgets('AI voice: Be careful with the AI-made reason, labelled simulated', (tester) async {
      await pumpCard(tester);
      await tester.tap(find.byKey(const Key('demoPreview_aiVoice')));
      await tester.pumpAndSettle();
      expect(find.text(warningPreviewLabel), findsOneWidget);
      expect(find.text('Be careful'), findsOneWidget);
      await tester.tap(find.text('Be careful'));
      await tester.pumpAndSettle();
      expect(find.textContaining('The voice sounds AI-made'), findsWidgets);
      expect(find.text(warningPreviewLabel), findsOneWidget);
      expectNoFakeWord(tester);
    });
  });

  group('Demo workday', () {
    late MemoryDatabase db;
    late fx.RecordingWidgetRefresher widget;
    late ProviderContainer c;
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      db = MemoryDatabase.inMemory();
      widget = fx.RecordingWidgetRefresher();
      c = ProviderContainer(
        overrides: [
          sharedPrefsProvider.overrideWithValue(prefs),
          memoryDatabaseProvider.overrideWithValue(db),
          widgetRefresherProvider.overrideWithValue(widget),
        ],
      );
    });
    tearDown(() {
      c.dispose();
      db.close();
    });

    test('loads ordinary rows the screens and widget treat as the User\'s own, once', () async {
      expect(c.read(usingSampleProvider), isTrue);
      expect(await c.read(demoDataProvider).loadWorkday(), DemoWorkdayStatus.added);
      expect(c.read(usingSampleProvider), isFalse, reason: 'not the Sample: ordinary rows');
      final owe = c.read(openPromisesProvider).where((p) => p.owedBy == OwedBy.user).map((p) => p.what).toList();
      expect(owe, containsAll(['Send Vikram the flooring quote', "Visit Vikram's site", 'Send ₹5,000 advance to Ramesh']));
      await pumpEventQueue();
      expect(widget.last?.youOwe, 3, reason: 'the home screen widget is redrawn');
      expect(await c.read(demoDataProvider).loadWorkday(), DemoWorkdayStatus.alreadyThere);
    });

    test('refuses when Memory has a call of the User\'s own', () async {
      final store = db.db;
      store.execute("INSERT INTO person(display_name, name_source, updated_at) VALUES ('Real', 'saved', 0)");
      store.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at, duration_s) VALUES (?, 'log:1', '+12025550199', 'in', 0, 30)",
        [db.db.lastInsertRowId],
      );
      expect(await c.read(demoDataProvider).loadWorkday(), DemoWorkdayStatus.realCallsExist);
      expect(db.db.select("SELECT 1 FROM call WHERE source_key LIKE 'demo:%'"), isEmpty);
      expect(await c.read(demoDataProvider).removeWorkday(), 0);
      expect(db.db.select('SELECT 1 FROM call'), hasLength(1), reason: 'the real call stays');
    });

    test('the Slack sample shows on Promises labelled, and Remove takes everything away', () async {
      expect(await c.read(demoDataProvider).addSlackSample(), isFalse);
      await c.read(demoDataProvider).loadWorkday();
      expect(await c.read(demoDataProvider).addSlackSample(), isTrue);
      final x = c.read(newTermsProvider).single;
      expect((x.amountPaise, x.fact.amountPaise), (500000, 600000));
      expect(x.fact.sourceName, sampleSlackSourceName);
      expect(await c.read(demoDataProvider).removeWorkday(), 2);
      expect(db.db.select('SELECT 1 FROM call'), isEmpty);
      expect(db.db.select('SELECT 1 FROM chat_source'), isEmpty);
      expect(c.read(newTermsProvider), isEmpty);
      await pumpEventQueue();
      expect(widget.last?.youOwe, 0);
    });

    test('Add supplier examples: two Sample steel quotes Compare quotes reads, in the Sample only', () async {
      expect(c.read(demoDataProvider).addSupplierExamples(), (added: 2, showing: true));
      expect(db.db.select('SELECT 1 FROM call'), isEmpty, reason: "never the User's own Memory");
      final sample = c.read(sampleDatabaseProvider);
      final ids = [
        for (final k in [SupplierExampleKeys.first, SupplierExampleKeys.second])
          sample.db.select('SELECT id FROM call WHERE source_key = ? AND is_sample = 1', [k]).single['id'] as int,
      ];
      expect(c.read(memoryRepoProvider).calls(limit: 150).map((x) => x.id), containsAll(ids), reason: 'in the picker');
      final q = c.read(quoteComparisonProvider(ids.join(',')));
      final (a, b) = (q.columns[0], q.columns[1]);
      expect([a[QuoteField.item]?.text, b[QuoteField.item]?.text], ['Fe500 TMT', 'Fe500 TMT']);
      expect([a[QuoteField.quantity]?.text, b[QuoteField.quantity]?.text], ['2 tons', '2 tons']);
      expect([a[QuoteField.unitPrice]?.text, b[QuoteField.unitPrice]?.text], ['₹65 per kg', '₹63 per kg']);
      expect(a[QuoteField.freight]?.text, 'Free delivery');
      expect(b[QuoteField.freight], isNull, reason: 'only one freight term: the other is a question');
      expect(q.unitPrice.lowest, {ids[1]});
      expect(q.columns.every((x) => x.isSample && !x.canRead), isTrue, reason: 'Read quote details skips the Sample');
      expect(c.read(demoDataProvider).addSupplierExamples(), (added: 0, showing: true));

      final people = {for (final p in c.read(memoryRepoProvider).people()) p.displayName: p};
      for (final name in ['Balaji Steel', 'Om Steel Traders']) {
        final supplier = people[name]!;
        expect(supplier.callCount, 1, reason: '$name has one call');
        expect(supplier.lastCallAt, isNotNull, reason: '$name has a last call date');
      }

      await c.read(demoDataProvider).loadWorkday();
      expect(c.read(demoDataProvider).addSupplierExamples().showing, isFalse);
      expect(supplierExamplesText((added: 0, showing: false)), contains('remove the demo workday first'));
    });

    test('Preview pending inquiry: a Sample copy with live text only, and Remove takes it away', () async {
      final r = c.read(demoDataProvider).addPendingInquiry();
      expect(r.showing, isTrue);
      expect(db.db.select('SELECT 1 FROM call'), isEmpty, reason: "never the User's own Memory");
      final repo = c.read(memoryRepoProvider);
      final pending = repo.callDetail(r.callId!)!;
      expect(pending.call.ingestState, IngestState.transcribing);
      expect(pending.call.isSample, isTrue);
      expect(pending.turns, isEmpty);
      expect(pending.liveLines.first.text, contains('Main Vikram bol raha hoon'));
      expect(repo.calls(limit: 1).single.id, r.callId, reason: 'at the top of Calls');
      final finished = c.read(sampleDatabaseProvider).db.select('SELECT id FROM call WHERE source_key = ?', [SampleKeys.inquiry]);
      expect(repo.callDetail(finished.single['id'] as int)!.turns, isNotEmpty, reason: 'the finished call is unchanged');
      expect(c.read(demoDataProvider).addPendingInquiry().callId, r.callId, reason: 'once');
      expect(c.read(demoDataProvider).removePendingInquiry(), isTrue);
      expect(c.read(memoryRepoProvider).callDetail(r.callId!), isNull);
      expect(c.read(demoDataProvider).removePendingInquiry(), isFalse);
    });

    testWidgets('the New terms card says Sample Slack comparison', (tester) async {
      await tester.runAsync(() async {
        await c.read(demoDataProvider).loadWorkday();
        await c.read(demoDataProvider).addSlackSample();
      });
      await usePhone(tester);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: themed(NewTermsCard(terms: c.read(newTermsProvider).single)),
        ),
      );
      expect(find.byKey(const Key('sampleSlackTag')), findsOneWidget);
      expect(find.text('Message'), findsOneWidget);
      expectNoFakeWord(tester);
    });
  });
}
