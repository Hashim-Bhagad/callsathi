import 'dart:convert';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show AskHistory, AskTurnRecord;
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../memory/memory_builders.dart' show istMs;

void main() {
  late MemoryDatabase mdb;
  late BlobScanIndex index;
  late FakeLlmClient llm;
  late InMemoryCalendar cal;
  late AskService service;

  setUp(() {
    mdb = MemoryDatabase.inMemory();
    index = BlobScanIndex(mdb);
    llm = FakeLlmClient();
    cal = InMemoryCalendar(others: [
      BusyBlock(startMs: istMs(2026, 12, 18, 14), endMs: istMs(2026, 12, 18, 15), title: 'Site visit at Mehta ji'),
      BusyBlock(startMs: istMs(2026, 12, 18), endMs: istMs(2026, 12, 19), title: 'Holiday', allDay: true),
    ]);
    service = AskService(
      db: mdb,
      index: index,
      embeddings: FakeEmbeddingApi(),
      llm: llm,
      connectivity: FakeConnectivity(),
      clock: FakeClock(istMs(2026, 12, 16, 10)),
      calendar: cal,
    );
  });

  tearDown(() {
    index.evict();
    mdb.close();
  });

  Map<String, dynamic> toolResult() =>
      jsonDecode(llm.requests[1].messages.last['content'] as String) as Map<String, dynamic>;

  test('check_calendar is one of the fixed tools', () {
    expect(AskTools.names, contains('check_calendar'));
    final names = [for (final t in AskTools.definitions) (t['function'] as Map)['name']];
    expect(names, AskTools.names);
  });

  test('"Am I free Friday afternoon?": answered from the calendar, titles never sent to the model', () async {
    llm
      ..enqueueToolCalls([
        {'name': 'check_calendar', 'args': {'start': '2026-12-18T12:00', 'end': '2026-12-18T17:00'}},
      ])
      // The model's own words (and its invented time) are not used.
      ..enqueueText('You are free after 18:00.');
    final a = await service.ask('Am I free Friday afternoon?').answer;

    final r = toolResult();
    expect(r['calendar'], 'allowed');
    expect(r['busy'], [
      {'start': '2026-12-18T14:00', 'end': '2026-12-18T15:00'},
    ]);
    expect(r['free'], [
      {'start': '2026-12-18T12:00', 'end': '2026-12-18T14:00'},
      {'start': '2026-12-18T15:00', 'end': '2026-12-18T17:00'},
    ]);
    expect(llm.requests[1].messages.last['content'], isNot(contains('Mehta')));

    expect(a.outcome, AskOutcome.answered);
    expect(a.text,
        'Fri 18 Dec, 12:00 to 17:00: busy 14:00 to 15:00 (Site visit at Mehta ji). Free 12:00 to 14:00 and 15:00 to 17:00.');
    expect(a.text, isNot(contains('18:00')));
  });

  test('a free range says so', () async {
    llm
      ..enqueueToolCalls([
        {'name': 'check_calendar', 'args': {'start': '2026-12-18T09:00', 'end': '2026-12-18T12:00'}},
      ])
      ..enqueueText('Yes.');
    final a = await service.ask('Am I free Friday morning?').answer;
    expect(a.text, "Fri 18 Dec, 09:00 to 12:00: you're free.");
  });

  group('event titles stay on the phone after the answer', () {
    const asked = 'Am I free Friday afternoon?';
    const shown =
        'Fri 18 Dec, 12:00 to 17:00: busy 14:00 to 15:00 (Site visit at Mehta ji). Free 12:00 to 14:00 and 15:00 to 17:00.';
    const timesOnly = 'Fri 18 Dec, 12:00 to 17:00: busy 14:00 to 15:00. Free 12:00 to 14:00 and 15:00 to 17:00.';
    const checkFriday = {'name': 'check_calendar', 'args': {'start': '2026-12-18T12:00', 'end': '2026-12-18T17:00'}};

    String sentAfterTheSystemPrompt() => jsonEncode([for (final r in llm.requests) ...r.messages.skip(1)]);

    test('a follow-up gets the times only', () async {
      final convo = AskConversation();
      llm
        ..enqueueToolCalls([checkFriday])
        ..enqueueText('You are busy at 14:00.')
        ..enqueueText('Nothing.');
      final a = await service.ask(asked, conversation: convo).answer;
      expect(a.text, shown);
      await service.ask('What did Ramesh quote?', conversation: convo).answer;

      expect(sentAfterTheSystemPrompt(), isNot(contains('Mehta')));
      expect(llm.requests.last.messages.sublist(1, 3), [
        {'role': 'user', 'content': asked},
        {'role': 'assistant', 'content': timesOnly},
      ]);
    });

    test('so does one after a restart: Ask history holds the times only', () async {
      llm
        ..enqueueToolCalls([checkFriday])
        ..enqueueText('You are busy at 14:00.')
        ..enqueueText('Nothing.');
      final a = await service.ask(asked).answer;
      expect(a.text, shown);
      final history = AskHistory(mdb);
      history.add(AskTurnRecord(
        conversationId: 'c1',
        question: asked,
        createdAt: istMs(2026, 12, 16, 10),
        answer: askTurnAnswerOf(a),
      ));
      final turns = history.conversation('c1');
      expect(history.resolve(turns.single).text, timesOnly);

      await service.ask('What did Ramesh quote?', conversation: restoreAskConversation(history, turns)).answer;
      expect(sentAfterTheSystemPrompt(), isNot(contains('Mehta')));
      expect(llm.requests.last.messages.sublist(1, 3), [
        {'role': 'user', 'content': asked},
        {'role': 'assistant', 'content': timesOnly},
      ]);
    });
  });

  test('a whole day is named by its date, and ends at midnight', () async {
    Future<String> ask(String start, String end) async {
      llm
        ..enqueueToolCalls([
          {'name': 'check_calendar', 'args': {'start': start, 'end': end}},
        ])
        ..enqueueText('Yes.');
      return (await service.ask('Am I free?').answer).text;
    }

    expect(await ask('2026-12-17', '2026-12-17'), "Thu 17 Dec: you're free.");
    expect(await ask('2026-12-17T00:00', '2026-12-18T00:00'), "Thu 17 Dec: you're free.");
    expect(await ask('2026-12-18', '2026-12-18'),
        'Fri 18 Dec: busy 14:00 to 15:00 (Site visit at Mehta ji). Free 00:00 to 14:00 and 15:00 to midnight.');
    expect(await ask('2026-12-17T18:00', '2026-12-18T00:00'), "Thu 17 Dec, 18:00 to midnight: you're free.");
    expect(await ask('2026-12-17T00:00', '2026-12-17T12:00'), "Thu 17 Dec, 00:00 to 12:00: you're free.");
    expect(await ask('2026-12-17T00:00:00', '2026-12-17T00:00:30'), "Thu 17 Dec, 00:00 to 00:00: you're free.");
    // More than one day still names both ends.
    expect(await ask('2026-12-19', '2026-12-20'), "Sat 19 Dec 00:00 to Mon 21 Dec 00:00: you're free.");
  });

  test('without calendar permission it says so and guesses nothing', () async {
    cal.state = CalendarAccess.denied;
    llm
      ..enqueueToolCalls([
        {'name': 'check_calendar', 'args': {'start': '2026-12-18', 'end': '2026-12-18'}},
      ])
      ..enqueueText('You are free all day.');
    final a = await service.ask('Am I free on Friday?').answer;
    expect(toolResult()['calendar'], 'not_allowed');
    expect(a.text, contains("can't read your calendar"));
    expect(a.text, isNot(contains('free all day')));
  });

  test('bad ranges are tool errors', () async {
    llm
      ..enqueueToolCalls([
        {'name': 'check_calendar', 'args': {'start': '2026-12-18T17:00', 'end': '2026-12-18T12:00'}},
      ])
      ..enqueueText('Sorry.');
    await service.ask('free?').answer;
    expect(toolResult()['error'], contains('end must be after start'));
  });

  test('add_event reports free or busy at that time, without titles', () async {
    final p = mdb.db;
    p.execute("INSERT INTO person(display_name, name_source, updated_at) VALUES ('Sharma', 'user', 0)");
    final person = p.lastInsertRowId;
    p.execute(
        "INSERT INTO call(person_id, source_key, e164, direction, started_at, trust_level) VALUES (?, 'k1', '+919800000000', 'in', ?, 'unchecked')",
        [person, istMs(2026, 12, 15, 12)]);
    final call = p.lastInsertRowId;
    p.execute(
        "INSERT INTO promise(call_id, person_id, owed_by, what, status, confidence, extraction_key) VALUES (?, ?, 'user', 'Deliver bags', 'open', 0.9, 'x1')",
        [call, person]);
    p.execute("INSERT INTO task(promise_id, title, state) VALUES (?, 'Deliver bags', 'draft')", [p.lastInsertRowId]);
    final task = p.lastInsertRowId;
    final convo = AskConversation();
    llm
      ..enqueueToolCalls([
        {'name': 'add_event', 'args': {'task_id': task, 'start_at': '2026-12-18T14:30:00+05:30'}},
      ])
      ..enqueueText('Drafted.')
      ..enqueueText('Nothing.');
    final a = await service.ask('put the bags on Friday 2:30', conversation: convo).answer;
    final r = toolResult();
    expect(r['slot'], {'free': false, 'busy_events': 1});
    expect(llm.requests[1].messages.last['content'], isNot(contains('Mehta')));
    expect(a.drafts.single, isA<EventDraft>());

    // The User reads which event is in the way; a follow-up gets its times.
    expect(a.text, 'Fri 18 Dec, 14:30 to 15:00: busy 14:30 to 15:00 (Site visit at Mehta ji). No free time in it.');
    await service.ask('What did Ramesh quote?', conversation: convo).answer;
    expect(llm.requests.last.messages[2]['content'], 'Fri 18 Dec, 14:30 to 15:00: busy 14:30 to 15:00. No free time in it.');
  });
}
