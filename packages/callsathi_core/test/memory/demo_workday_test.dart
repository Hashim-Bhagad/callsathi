// Debug "Load demo workday" and the local "Sample Slack comparison": ordinary
// rows that the widget, Calendar import and Slack matching treat as the
// User's own, never written next to real calls. Offline, fakes only.
import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'memory_builders.dart' show istMs;

void main() {
  late MemoryDatabase m;
  late MemoryStore store;
  late FakeClock clock;
  setUp(() async {
    m = MemoryDatabase.inMemory();
    // 19 Dec 2026, 15:00 IST.
    clock = FakeClock(istMs(2026, 12, 19, 15));
    store = MemoryStore(m, gate: await PrivateGate.open(m, FakeSecretStore()), clock: clock);
  });
  tearDown(() => m.close());

  int n(String sql) => m.db.select(sql).first['n'] as int;
  DateTime day(int ms) => istDate(ms);

  test('two ordinary indexed calls and three confirmed Promises the User owes', () async {
    final llm = FakeLlmClient();
    final r = await seedDemoWorkday(store, llm: llm);
    expect(r.status, DemoWorkdayStatus.added);
    expect(r.callIds, hasLength(2));
    expect(n("SELECT count(*) AS n FROM call WHERE is_sample = 0 AND is_replay = 0 AND ingest_state = 'indexed'"), 2);
    expect(n("SELECT count(*) AS n FROM call WHERE source_key LIKE '$demoWorkdaySourcePrefix%'"), 2);
    expect(llm.pending, 0);

    final promises = [for (final id in r.promiseIds) store.promises.byId(id)!];
    expect([for (final p in promises) p.what], [
      'Send Vikram the flooring quote',
      "Visit Vikram's site",
      'Send ₹5,000 advance to Ramesh',
    ]);
    expect(promises.every((p) => p.owedBy == OwedBy.user && p.userConfirmed), isTrue);
    final today = day(clock.nowMs());
    expect([for (final p in promises) day(p.dueAt!).difference(today).inDays], [0, 1, 2]);
    expect(promises.last.amountPaise, 500000);

    // The home-screen widget counts them, soonest first.
    final widget = RecordingWidgetRefresher();
    await store.promises.refreshWidget(widget);
    expect(widget.last!.youOwe, 3);
    expect(widget.last!.nextThree.first, contains('flooring quote'));

    // Calendar's "Add upcoming" lists all three.
    final upcoming = CalendarSync(m, InMemoryCalendar(), clock: clock).upcoming();
    expect([for (final c in upcoming) c.promiseId], r.promiseIds);
  });

  test('a second tap adds nothing', () async {
    await seedDemoWorkday(store, llm: FakeLlmClient());
    final again = await seedDemoWorkday(store, llm: FakeLlmClient());
    expect(again.status, DemoWorkdayStatus.alreadyThere);
    expect(n('SELECT count(*) AS n FROM call'), 2);
    expect(n('SELECT count(*) AS n FROM promise'), 3);
  });

  test('never runs next to the User\'s own calls', () async {
    final real = store.people.ensureForNumber('+12025550199');
    store.calls.insertCall(
      personId: real,
      sourceKey: 'log:1',
      e164: '+12025550199',
      direction: CallDirection.incoming,
      startedAtMs: clock.nowMs() - 3600000,
      endedAtMs: clock.nowMs() - 3500000,
      durationS: 100,
    );
    expect(hasRealCalls(m), isTrue);
    final r = await seedDemoWorkday(store, llm: FakeLlmClient());
    expect(r.status, DemoWorkdayStatus.realCallsExist);
    expect(n('SELECT count(*) AS n FROM call'), 1);
    expect(n('SELECT count(*) AS n FROM promise'), 0);
  });

  test('Sample rows do not count as real calls', () async {
    await seedSampleMemory(m, llm: FakeLlmClient(), embeddings: FakeEmbeddingApi(dimensions: 64), clock: clock, store: store);
    expect(hasRealCalls(m), isFalse);
    expect((await seedDemoWorkday(store, llm: FakeLlmClient())).status, DemoWorkdayStatus.added);
  });

  group('Sample Slack comparison', () {
    test('needs the demo workday', () {
      expect(seedSampleSlackComparison(store), isFalse);
      expect(n('SELECT count(*) AS n FROM chat_fact'), 0);
    });

    test('₹6,000 on Slack against ₹5,000 on the call, same date, labelled', () async {
      await seedDemoWorkday(store, llm: FakeLlmClient());
      clock.advance(const Duration(minutes: 5));
      expect(seedSampleSlackComparison(store), isTrue);
      expect(seedSampleSlackComparison(store), isTrue, reason: 'again: nothing new');
      final chat = ChatStore(m, clock: clock);
      final x = chat.mismatches().single;
      expect(x.what, 'Send ₹5,000 advance to Ramesh');
      expect((x.callAmountPaise, x.fact.amountPaise), (500000, 600000));
      expect(x.difference.amount, isTrue);
      expect(x.difference.due, isFalse, reason: 'the same date');
      expect(x.fact.sourceName, sampleSlackSourceName);
      expect(x.fact.personName, 'Ramesh');
      expect(n('SELECT count(*) AS n FROM chat_fact'), 1);

      clearSampleSlackComparison(m);
      expect(chat.mismatches(), isEmpty);
      expect(n('SELECT count(*) AS n FROM chat_source'), 0);
      expect(n("SELECT count(*) AS n FROM promise WHERE amount_paise = 500000 AND status = 'open'"), 1,
          reason: 'the call Promise stays as it was');
    });
  });
}
