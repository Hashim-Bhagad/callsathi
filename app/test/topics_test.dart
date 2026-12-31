// Topics: the Topics choice on Calls, one card per topic, the topic
// page with its automatic quote comparison, Rename, and "Not part of this"
// with Undo. Private people's calls stay out.
import 'package:callsathi/data/providers.dart';
import 'package:callsathi/data/topics.dart';
import 'package:callsathi/features/calls/call_detail_screen.dart';
import 'package:callsathi/features/calls/compare_quotes_screen.dart';
import 'package:callsathi/features/calls/topic_screen.dart';
import 'package:callsathi/router/router.dart';
import 'package:callsathi/ui/format.dart';
import 'package:callsathi_core/callsathi_core.dart' show MemoryDatabase;
import 'package:callsathi_core/memory.dart' show Topic, TopicBit;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers.dart';

ProviderContainer _container(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(Scaffold).first));

const _day = 86400000;

int _person(MemoryDatabase m, String name, String number) {
  m.db.execute(
    "INSERT INTO person(display_name, name_source, contact_lookup_key, is_sample, updated_at) VALUES (?, 'saved', ?, 0, 0)",
    [name, 'lk:$name'],
  );
  final id = m.db.lastInsertRowId;
  m.db.execute('INSERT INTO person_phone(person_id, e164) VALUES (?, ?)', [id, number]);
  return id;
}

/// One call: each line is a turn and a passage; [item] is named on the
/// first passage, and [paise] makes it a price.
int _call(MemoryDatabase m, int person, String number, int daysAgo, List<String> lines, {String? item, int? paise}) {
  m.db.execute(
    'INSERT INTO call(person_id, source_key, e164, direction, started_at, duration_s, is_sample, ingest_state) '
    "VALUES (?, ?, ?, 'out', ?, 90, 0, 'indexed')",
    [person, 'test:$person:$daysAgo', number, DateTime.now().millisecondsSinceEpoch - daysAgo * _day],
  );
  final call = m.db.lastInsertRowId;
  for (final (i, line) in lines.indexed) {
    m.db.execute(
      "INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, 'other', ?, ?, ?)",
      [call, i, i * 4000, i * 4000 + 3500, line],
    );
    m.db.execute(
      'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en) '
      "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, '')",
      [call, person, i, i, i, i * 4000, i * 4000 + 3500, line, line],
    );
    if (i != 0) continue;
    final passage = m.db.lastInsertRowId;
    if (item != null) {
      m.db.execute("INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text) VALUES (?, ?, 0, 'item', ?)", [
        passage,
        call,
        item,
      ]);
    }
    if (paise != null) {
      m.db.execute(
        "INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit) VALUES (?, ?, 0, 'amount', ?, ?, 'paise')",
        [passage, call, '₹${paise ~/ 100}', paise],
      );
    }
  }
  return call;
}

typedef _Steel = ({int ramesh, int suresh, int vikas});

/// Two suppliers quote TMT steel (GST included both times), then the site
/// engineer says when it is needed. With [quotes] off, nobody gives a price.
_Steel _steel(ProviderContainer c, {bool quotes = true}) {
  final m = c.read(memoryDatabaseProvider);
  final r = _person(m, 'Ramesh', '+919811100001');
  final s = _person(m, 'Suresh', '+919811100002');
  final v = _person(m, 'Vikas', '+919811100003');
  final ids = (
    ramesh: _call(m, r, '+919811100001', 3, [
      quotes ? 'TMT steel 62 rupaye per kg, GST included.' : 'TMT steel ka stock aa gaya hai.',
      'Delivery 2 din mein.',
    ], item: 'TMT steel', paise: quotes ? 6200 : null),
    suresh: _call(m, s, '+919811100002', 2, [
      quotes ? 'TMT steel 60 rupaye per kg, GST included.' : 'TMT steel bhej denge.',
    ], item: 'TMT steel', paise: quotes ? 6000 : null),
    vikas: _call(m, v, '+919811100003', 1, ['TMT steel Friday tak site pe chahiye.'], item: 'TMT steel'),
  );
  c.read(memoryActionsProvider).refresh();
  return ids;
}

Future<void> _openTopics(WidgetTester tester) async {
  await openTab(tester, 'Calls');
  await tester.tap(find.byKey(const Key('callsShow-topics')));
  await tester.pumpAndSettle();
}

Future<void> _open(WidgetTester tester, ProviderContainer c, String route) async {
  c.read(routerProvider).push(route);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('All stays the default; Topics shows one card per topic instead of the feed', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final ids = _steel(c);
    await tester.pumpAndSettle();

    // All is selected: the feed is there.
    await openTab(tester, 'Calls');
    expect(find.byKey(ValueKey('call-${ids.vikas}')), findsOneWidget);

    await _openTopics(tester);
    expect(find.byKey(ValueKey('call-${ids.vikas}')), findsNothing);
    final topic = c.read(topicsProvider).single;
    final card = find.byKey(ValueKey('topic-${topic.key}'));
    expect(card, findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('TMT steel')), findsOneWidget);
    expect(
      find.descendant(of: card, matching: find.text('3 calls · 3 people · ${formatDayMonth(topic.lastAt)}')),
      findsOneWidget,
    );
    // The newest two calls, one line each, with who said it.
    expect(find.descendant(of: card, matching: find.textContaining('Vikas\u2002TMT steel Friday')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('Suresh\u2002TMT steel 60')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.textContaining('Ramesh:')), findsNothing);
    expect(find.descendant(of: card, matching: find.text('QUOTES')), findsOneWidget);
    expect(find.descendant(of: card, matching: find.text('SAMPLE')), findsNothing);
    expectNoFakeWord(tester);

    // The card opens the topic page (registered before ':id').
    await tester.tap(card);
    await tester.pumpAndSettle();
    expect(find.byType(TopicScreen), findsOneWidget);
    expect(find.byType(CallDetailScreen), findsNothing);

    // Back on Calls, All brings the feed back.
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('callsShow-all')));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey('call-${ids.vikas}')), findsOneWidget);
  });

  testWidgets('Topics says plainly when there is nothing yet', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final m = c.read(memoryDatabaseProvider);
    final p = _person(m, 'Ramesh', '+919811100001');
    _call(m, p, '+919811100001', 1, ['TMT steel 62 rupaye per kg.'], item: 'TMT steel');
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();
    await _openTopics(tester);
    expect(find.text('No topics yet'), findsOneWidget);
    expect(find.text('Topics appear once two calls are about the same thing.'), findsOneWidget);
  });

  testWidgets('topic page: quotes compared on top, then who said what, newest call first, lines open the moment', (
    tester,
  ) async {
    await pumpApp(tester);
    final c = _container(tester);
    final ids = _steel(c);
    await tester.pumpAndSettle();
    final topic = c.read(topicsProvider).single;
    expect(topic.quoteCallIds, [ids.suresh, ids.ramesh]);
    await _open(tester, c, Routes.topic(topic.key));

    expect(find.text('TMT steel'), findsOneWidget);
    final quotes = find.byKey(const Key('topicQuotes'));
    expect(quotes, findsOneWidget);
    expect(find.descendant(of: quotes, matching: find.text('₹60 per kg')), findsOneWidget);
    expect(find.descendant(of: quotes, matching: find.text('₹62 per kg')), findsOneWidget);
    // Lowest only where the comparison says so: Suresh's row, not Ramesh's.
    expect(
      find.descendant(of: find.byKey(ValueKey('topicQuote-${ids.suresh}')), matching: find.text('LOWEST')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(ValueKey('topicQuote-${ids.ramesh}')), matching: find.text('LOWEST')),
      findsNothing,
    );
    // What nobody said is a question to ask.
    expect(find.descendant(of: quotes, matching: find.textContaining('Ask Ramesh: ')), findsOneWidget);
    expect(find.descendant(of: quotes, matching: find.textContaining('validity')), findsWidgets);

    // Calls newest first, each with the Person's name.
    final vikas = tester.getTopLeft(find.byKey(ValueKey('topicCall-${ids.vikas}'))).dy;
    final suresh = tester.getTopLeft(find.byKey(ValueKey('topicCall-${ids.suresh}'))).dy;
    expect(vikas, lessThan(suresh));
    expectNoFakeWord(tester);

    // A line opens its call at that moment.
    final line = find.byKey(ValueKey('topicLine-${ids.ramesh}-1'));
    await tester.scrollUntilVisible(line, 200, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(line);
    await tester.pumpAndSettle();
    final detail = tester.widget<CallDetailScreen>(find.byType(CallDetailScreen));
    expect(detail.callId, ids.ramesh);
    expect(detail.seekToMs, 4000);
    c.read(routerProvider).pop();
    await tester.pumpAndSettle();

    // The full table is one tap away, with the same calls.
    final full = find.byKey(const Key('openFullComparison'));
    await tester.scrollUntilVisible(full, -200, scrollable: find.byType(Scrollable).first);
    await tester.tap(full);
    await tester.pumpAndSettle();
    expect(tester.widget<CompareQuotesScreen>(find.byType(CompareQuotesScreen)).callIds, [ids.suresh, ids.ramesh]);
  });

  testWidgets('topic quotes card ignores a later price for a different item in the same call', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final m = c.read(memoryDatabaseProvider);
    final r = _person(m, 'Ramesh', '+919811100011');
    final s = _person(m, 'Suresh', '+919811100012');
    final rCall = _call(m, r, '+919811100011', 2, [
      'TMT 60 rupaye kilo.',
      'Binding wire 75 rupaye kilo.',
    ], item: 'TMT', paise: 6000);
    // Tag passage 1 of Ramesh's call as binding wire so it does not join the TMT topic.
    final wirePassage = m.db.select('SELECT id FROM passage WHERE call_id = ? AND idx = 1', [rCall]).single['id'] as int;
    m.db.execute(
      "INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text) VALUES (?, ?, 1, 'item', 'binding wire')",
      [wirePassage, rCall],
    );
    m.db.execute(
      "INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit) VALUES (?, ?, 1, 'amount', '₹75', 7500, 'paise')",
      [wirePassage, rCall],
    );
    final sCall = _call(m, s, '+919811100012', 1, ['TMT 62 rupaye kilo.'], item: 'TMT', paise: 6200);
    c.read(memoryActionsProvider).refresh();
    await tester.pumpAndSettle();

    final tmt = c.read(topicsProvider).singleWhere((t) => t.title == 'TMT');
    await _open(tester, c, Routes.topic(tmt.key));
    expect(find.byKey(const Key('topicLowestWords')), findsOneWidget);
    expect(find.text('Ramesh is lowest, at ₹60 per kg.'), findsOneWidget);
    expect(find.descendant(of: find.byKey(ValueKey('topicQuote-$rCall')), matching: find.text('LOWEST')), findsOneWidget);
    expect(find.descendant(of: find.byKey(ValueKey('topicQuote-$sCall')), matching: find.text('LOWEST')), findsNothing);
    expect(find.textContaining('₹75'), findsNothing);
  });

  testWidgets('topic page without prices has no comparison; a gone topic says so', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    _steel(c, quotes: false);
    await tester.pumpAndSettle();
    final topic = c.read(topicsProvider).single;
    expect(topic.hasQuotes, isFalse);
    await _open(tester, c, Routes.topic(topic.key));
    expect(find.text('TMT steel'), findsOneWidget);
    expect(find.byKey(const Key('topicQuotes')), findsNothing);
    expect(find.byKey(const Key('openFullComparison')), findsNothing);
    expect(find.text('Who said what'), findsOneWidget);

    await _open(tester, c, Routes.topic('999-0'));
    expect(find.text('This topic is no longer here'), findsOneWidget);
  });

  testWidgets('Rename keeps the topic and says that the same title joins two topics', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    _steel(c);
    await tester.pumpAndSettle();
    final topic = c.read(topicsProvider).single;
    await _open(tester, c, Routes.topic(topic.key));

    await tester.tap(find.byKey(const Key('topicMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('topicRename')));
    await tester.pumpAndSettle();
    expect(find.text('Give two topics the same title to join them.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('topicTitleField')), '  Steel for Baner  ');
    await tester.tap(find.byKey(const Key('topicRenameSave')));
    await tester.pumpAndSettle();

    expect(find.text('Steel for Baner'), findsOneWidget);
    expect(find.text('NAMED BY YOU'), findsOneWidget);
    final renamed = c.read(topicsProvider).single;
    expect(renamed.title, 'Steel for Baner');
    expect(renamed.byUser, isTrue);
    expect(renamed.callIds.length, 3);
  });

  testWidgets('"Not part of this" takes a call out, and Undo puts it back', (tester) async {
    await pumpApp(tester);
    final c = _container(tester);
    final ids = _steel(c);
    await tester.pumpAndSettle();
    final topic = c.read(topicsProvider).single;
    // The key names the oldest call: the page follows the topic when it goes.
    expect(topic.key, startsWith('${ids.ramesh}-'));
    await _open(tester, c, Routes.topic(topic.key));

    final menu = find.byKey(ValueKey('topicCallMenu-${ids.ramesh}'));
    await tester.scrollUntilVisible(menu, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('notPartOf-${ids.ramesh}')));
    await tester.pumpAndSettle();

    expect(find.byKey(ValueKey('topicCall-${ids.ramesh}')), findsNothing);
    expect(find.text('This topic is no longer here'), findsNothing);
    expect(find.textContaining('2 calls · 2 people'), findsOneWidget);
    expect(c.read(topicsProvider).single.callIds, isNot(contains(ids.ramesh)));
    expect(find.text('Taken out of this topic.'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(c.read(topicsProvider).single.callIds, containsAll([ids.ramesh, ids.suresh, ids.vikas]));
    await tester.scrollUntilVisible(
      find.byKey(ValueKey('topicCall-${ids.ramesh}')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byKey(ValueKey('topicCall-${ids.ramesh}')), findsOneWidget);
  });

  testWidgets('Topics and the topic page fit at 200% text, with 48 dp lines', (tester) async {
    await pumpApp(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final c = _container(tester);
    final ids = _steel(c);
    await tester.pumpAndSettle();
    await _openTopics(tester);
    expect(tester.takeException(), isNull);
    final topic = c.read(topicsProvider).single;
    await _open(tester, c, Routes.topic(topic.key));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(ValueKey('topicQuote-${ids.suresh}'))).height, greaterThanOrEqualTo(48));
    final line = find.byKey(ValueKey('topicLine-${ids.vikas}-0'));
    await tester.scrollUntilVisible(line, 200, scrollable: find.byType(Scrollable).first);
    expect(tester.getSize(line).height, greaterThanOrEqualTo(48));
  });

  test("a Private person's calls are taken out; a topic left with one call goes unless the User named it", () {
    TopicBit bit(int call, int person) => TopicBit(
      callId: call,
      passageIdx: 0,
      personId: person,
      person: 'P$person',
      startedAt: call * 1000,
      atMs: 0,
      line: 'line',
    );
    Topic topic(List<TopicBit> bits, {bool byUser = false}) =>
        Topic(
          title: 'Steel',
          byUser: byUser,
          bits: bits,
          quoteCallIds: [for (final b in bits) b.callId],
          quoteTurnRanges: {
            for (final b in bits) b.callId: const [(from: 0, to: 1)],
          },
          isSample: false,
        );

    final three = topic([bit(3, 3), bit(2, 2), bit(1, 1)]);
    final two = topic([bit(5, 5), bit(4, 4)]);
    final named = topic([bit(7, 7), bit(6, 6)], byUser: true);
    final out = withoutCalls([three, two, named], {2, 4, 6});
    expect(out.length, 2);
    expect(out[0].callIds, [3, 1]);
    expect(out[0].quoteCallIds, [3, 1]);
    expect(out[0].quoteTurnRanges[3], [(from: 0, to: 1)]);
    expect(out[1].callIds, [7]);
    expect(identical(withoutCalls([three], {}).single, three), isTrue);
  });
}
