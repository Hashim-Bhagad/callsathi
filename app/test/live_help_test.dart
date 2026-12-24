// "Help me on calls with Ramesh": the overlay offer after a tap, the question
// on the call page, the Settings list and the switch on a Person's page. It is
// only ever turned on by the User (ADR-0007).
import 'package:callsathi/data/live_help.dart';
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/sample_data.dart' show SampleKeys;
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/live_help/live_help_ui.dart' show liveHelpSubtitle;
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/overlay/overlay_widgets.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show LiveHelp;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

/// A real (not Sample) indexed call with a Saved contact where a price for
/// steel was said.
({int call, int person}) _business(
  MemoryDatabase m, {
  String name = 'Ramesh',
  String level = 'looks_real',
  bool saved = true,
}) {
  final db = m.db, now = DateTime.now().millisecondsSinceEpoch;
  db.execute(
    'INSERT INTO person(display_name, name_source, contact_lookup_key, last_call_at, updated_at) VALUES (?, ?, ?, ?, 0)',
    [name, saved ? 'saved' : 'user', saved ? 'lk:$name' : null, now],
  );
  final person = db.lastInsertRowId;
  db.execute(
    'INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, trust_level, ingest_state) '
    "VALUES (?, ?, '+919812300001', 'in', ?, ?, 60, ?, 'indexed')",
    [person, 'test:$name', now - 3600000, now - 3540000, level],
  );
  final call = db.lastInsertRowId;
  const said = 'Steel ka rate 60 rupaye kilo hai';
  db.execute(
    "INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, 0, 'other', 0, 1500, ?)",
    [call, said],
  );
  db.execute(
    'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en) '
    "VALUES (?, ?, 0, 0, 0, 0, 1500, ?, 'Steel is ₹60 per kg.', 'steel rate')",
    [call, person, said],
  );
  final passage = db.lastInsertRowId;
  for (final (kind, raw, value) in [('amount', '60 rupaye kilo', 6000), ('item', 'steel', null)]) {
    db.execute(
      'INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num) VALUES (?, ?, 0, ?, ?, ?)',
      [passage, call, kind, raw, value],
    );
  }
  return (call: call, person: person);
}

void main() {
  late MemoryDatabase m;
  var told = 0;

  setUp(() {
    m = MemoryDatabase.inMemory();
    told = 0;
  });
  tearDown(() => m.close());

  Future<ProviderContainer> app(WidgetTester tester, {bool audio = true, double text = 1}) async {
    tester.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpApp(
      tester,
      overrides: [memoryDatabaseProvider.overrideWithValue(m), liveHelpChangedProvider.overrideWithValue(() => told++)],
    );
    final c = ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));
    if (audio) await c.read(profileProvider.notifier).setRecordingOptIn(true);
    return c;
  }

  Future<void> open(WidgetTester tester, ProviderContainer c, String route) async {
    c.read(routerProvider).push(route);
    await tester.pumpAndSettle();
  }

  final ask = find.byKey(const Key('liveHelpAsk'));

  group('the question on the call page', () {
    // Off screen it is not built, so go through the whole page.
    Future<bool> asks(WidgetTester tester) async {
      final page = find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first;
      for (var i = 0; i < 12 && ask.evaluate().isEmpty; i++) {
        await tester.drag(page, const Offset(0, -300));
        await tester.pumpAndSettle();
      }
      return ask.evaluate().isNotEmpty;
    }

    testWidgets('Turn on stores the yes and tells the Guard; Undo takes it back', (tester) async {
      final b = _business(m);
      final c = await app(tester);
      await open(tester, c, Routes.call(b.call));
      expect(await asks(tester), isTrue);
      expect(find.text('Help me on calls with Ramesh?'), findsOneWidget);
      expect(find.textContaining('Sarvam'), findsWidgets, reason: 'it says where the audio goes');
      expectNoFakeWord(tester);
      expect(LiveHelp(m).isOn(b.person), isFalse, reason: 'showing it turns nothing on');
      await tester.ensureVisible(find.byKey(const Key('liveHelpTurnOn')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('liveHelpTurnOn')));
      await tester.pumpAndSettle();
      expect(LiveHelp(m).isOn(b.person), isTrue);
      expect(told, 1);
      expect(ask, findsNothing);
      expect(find.text('On for calls with Ramesh. Change it in Settings.'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(LiveHelp(m).isOn(b.person), isFalse);
      expect(told, 2);
      expect(await asks(tester), isTrue);
    });

    testWidgets('Not now hides it and turns nothing on', (tester) async {
      final b = _business(m);
      final c = await app(tester);
      await open(tester, c, Routes.call(b.call));
      expect(await asks(tester), isTrue);
      await tester.ensureVisible(find.byKey(const Key('liveHelpNotNow')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('liveHelpNotNow')));
      await tester.pumpAndSettle();
      expect(ask, findsNothing);
      expect(LiveHelp(m).isOn(b.person), isFalse);
    });

    testWidgets('not asked: a warning, an Unsaved person, or call audio off', (tester) async {
      final risky = _business(m, name: 'Risky', level: 'be_careful');
      final unsaved = _business(m, name: 'Unsaved', saved: false);
      final fine = _business(m, name: 'Fine');
      final c = await app(tester);
      for (final b in [risky, unsaved]) {
        await open(tester, c, Routes.call(b.call));
        expect(await asks(tester), isFalse);
        c.read(routerProvider).pop();
        await tester.pumpAndSettle();
      }
      await c.read(profileProvider.notifier).setRecordingOptIn(false);
      await open(tester, c, Routes.call(fine.call));
      expect(await asks(tester), isFalse);
      // The same call with audio on does ask.
      await c.read(profileProvider.notifier).setRecordingOptIn(true);
      await tester.pumpAndSettle();
      final page = find.descendant(of: find.byType(CallDetailScreen), matching: find.byType(Scrollable)).first;
      await tester.drag(page, const Offset(0, 5000));
      await tester.pumpAndSettle();
      expect(await asks(tester), isTrue);
    });

    testWidgets('a Sample call never asks', (tester) async {
      final c = await app(tester);
      final id =
          c.read(memoryRepoProvider).memory.db.select('SELECT id FROM call WHERE source_key = ?', [
                SampleKeys.ramesh,
              ]).single['id']
              as int;
      await open(tester, c, Routes.call(id));
      expect(await asks(tester), isFalse);
    });

    testWidgets('fits at the largest text size', (tester) async {
      final b = _business(m, name: 'Ramesh Steel and Hardware Traders');
      final c = await app(tester, text: 2);
      await open(tester, c, Routes.call(b.call));
      expect(await asks(tester), isTrue);
      expect(tester.takeException(), isNull);
    });
  });

  group('Settings', () {
    Future<void> sheet(WidgetTester tester, ProviderContainer c) async {
      await open(tester, c, Routes.settings);
      final tile = find.byKey(const Key('liveHelpTile'));
      await dragUntilFound(tester, tile, find.byType(Scrollable).last);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      await tester.tap(tile);
      await tester.pumpAndSettle();
    }

    testWidgets('lists people with a switch each, and turns on all at once', (tester) async {
      final a = _business(m, name: 'Asif'), b = _business(m, name: 'Bala');
      final c = await app(tester);
      await sheet(tester, c);
      expectNoFakeWord(tester);
      await tester.tap(find.byKey(Key('liveHelp:${a.person}')));
      await tester.pumpAndSettle();
      expect(LiveHelp(m).isOn(a.person), isTrue);
      expect(LiveHelp(m).isOn(b.person), isFalse);
      await tester.tap(find.byKey(Key('liveHelp:${a.person}')));
      await tester.pumpAndSettle();
      expect(LiveHelp(m).isOn(a.person), isFalse);
      await tester.tap(find.text('Turn on for all 2'));
      await tester.pumpAndSettle();
      expect([LiveHelp(m).isOn(a.person), LiveHelp(m).isOn(b.person)], [true, true]);
      expect(told, 3);
      expect(find.byKey(const Key('liveHelpAll')), findsNothing);
    });

    testWidgets('nobody yet, and call audio off, are said', (tester) async {
      final c = await app(tester, audio: false, text: 2);
      await sheet(tester, c);
      expect(find.byKey(const Key('liveHelpEmpty')), findsOneWidget);
      expect(find.byKey(const Key('liveHelpAudioOff')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('with "Check words on every call" on, everyone is covered', (tester) async {
      final a = _business(m, name: 'Asif');
      final c = await app(tester);
      await c.read(profileProvider.notifier).setLiveCheckAllCalls(true);
      await sheet(tester, c);
      expect(find.byKey(const Key('liveHelpAllOn')), findsOneWidget);
      final s = tester.widget<SwitchListTile>(find.byKey(Key('liveHelp:${a.person}')));
      expect((s.value, s.onChanged), (true, null));
      expect(LiveHelp(m).isOn(a.person), isFalse, reason: 'their own yes is not written');
    });

    test('the row says how many', () {
      expect(liveHelpSubtitle(on: 1, found: 3, all: false), 'On for 1 saved contact');
      expect(liveHelpSubtitle(on: 0, found: 1, all: false), 'Off. 1 saved contact talks business with you.');
      expect(liveHelpSubtitle(on: 0, found: 0, all: false), 'Off. Choose saved contacts you talk business with.');
    });
  });

  testWidgets('the Person page has the switch for a Saved contact only', (tester) async {
    final a = _business(m, name: 'Asif'), u = _business(m, name: 'Unsaved', saved: false);
    final c = await app(tester);
    final tile = find.byKey(const Key('liveHelpPersonSwitch'));
    await open(tester, c, Routes.person(u.person));
    expect(tile, findsNothing);
    await open(tester, c, Routes.person(a.person));
    await dragUntilFound(tester, tile, find.byType(Scrollable).last);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect(LiveHelp(m).isOn(a.person), isTrue);
    expect(tester.widget<SwitchListTile>(tile).value, isTrue);
  });

  group('the offer on the call card', () {
    const real = TrustState(level: TrustLevel.looksReal);
    LiveCallView view({TrustState trust = real, bool streaming = true, bool replay = false, String? name = 'Ramesh'}) =>
        LiveCallView(trust: trust, otherPartyName: name, speakerOn: true, streaming: streaming, replay: replay);
    Future<void> card(WidgetTester tester, LiveCallView v, {bool offer = true, VoidCallback? onTap}) => tester
        .pumpWidget(themed(OverlayCard(view: v, helpOffer: offer, onHelpEveryCall: onTap ?? () {}, haptics: false)));
    final button = find.byKey(const Key('helpEveryCall')), on = find.byKey(const Key('helpEveryCallOn'));

    testWidgets('says it is on only once the Guard has stored it', (tester) async {
      await usePhone(tester);
      var taps = 0;
      await card(tester, view(), onTap: () => taps++);
      expect(find.text('Do this on every call with Ramesh'), findsOneWidget);
      expectNoFakeWord(tester);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      expect(taps, 1);
      expect(on, findsNothing, reason: 'not stored yet');
      await card(tester, view(), offer: false);
      expect(button, findsNothing);
      expect(on, findsOneWidget);
      // The next call starts clean.
      await card(tester, view(name: 'Bala'), offer: false);
      expect(on, findsNothing);
    });

    testWidgets('never beside a warning, on a replay, before a tap, or without the offer', (tester) async {
      await usePhone(tester);
      for (final (why, v, offer) in [
        ('a warning', view(trust: const TrustState(level: TrustLevel.beCareful)), true),
        ('a likely scam', view(trust: const TrustState(level: TrustLevel.likelyScam)), true),
        ('a replay', view(replay: true), true),
        ('not streaming', view(streaming: false), true),
        ('an Unsaved person', view(name: null), true),
        ('no offer', view(), false),
      ]) {
        await card(tester, v, offer: offer);
        expect(button, findsNothing, reason: why);
        expect(on, findsNothing, reason: why);
      }
    });
  });
}
