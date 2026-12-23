import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:callsathi_core/src/brain/store.dart' show BrainStore;
import 'package:callsathi_core/src/memory/tx.dart' show readSnapshot;

import '../agent/agent_test.dart' show Harness;

/// Ask history (schema v5): stored turns, the 500 cap, privacy deletion,
/// stale evidence on display, and restoring a session after a restart.
void main() {
  group('schema v5', () {
    test('a fresh Memory has the ask_turn table at the latest version', () {
      final m = MemoryDatabase.inMemory();
      addTearDown(m.close);
      expect(m.schemaVersion, latestSchemaVersion);
      expect(latestSchemaVersion, greaterThanOrEqualTo(5));
      final cols = {for (final r in m.db.select('PRAGMA table_info(ask_turn)')) r['name'] as String};
      expect(
        cols,
        containsAll([
          'conversation_id', 'question', 'by_voice', 'person_id', 'created_at', 'status', 'error_code', //
          'answer_text', 'passage_ids_json', 'note_ids_json', 'fingerprints_json', 'steps_json', 'is_sample',
        ]),
      );
      expect(() => m.db.execute(
            "INSERT INTO ask_turn(conversation_id, question, created_at, status) VALUES ('c', 'q', 1, 'oops')",
          ), throwsA(isA<SqliteException>()), reason: 'status is checked');
    });

    test('a populated v4 file upgrades to v5, keeps its rows and can store a turn', () {
      final dir = Directory.systemTemp.createTempSync('cs_v5');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/v4.db';
      final raw = sqlite3.open(path);
      raw.execute('PRAGMA foreign_keys = ON');
      for (var v = 0; v < 4; v++) {
        raw.execute('BEGIN IMMEDIATE');
        for (final stmt in migrations[v]) {
          raw.execute(stmt);
        }
        raw.execute('PRAGMA user_version = ${v + 1}');
        raw.execute('COMMIT');
      }
      // A name the User gave: an inferred one with no evidence is never shown.
      raw.execute("INSERT INTO person(id, display_name, name_source, updated_at) VALUES (1, 'Raju', 'user', 0)");
      raw.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+919800000002', 'in', 1000)");
      raw.execute('INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
          "VALUES (5, 1, 1, 0, 0, 1, 0, 1000, 'dakiya aaya')");
      raw.close();

      final m = MemoryDatabase.open(path, requireCipher: false);
      addTearDown(m.close);
      expect(m.schemaVersion, latestSchemaVersion);
      expect(m.db.select('SELECT text_original FROM passage WHERE id = 5').single['text_original'], 'dakiya aaya');
      final h = AskHistory(m);
      expect(h.count(), 0);
      h.add(AskTurnRecord(
        conversationId: 'c1',
        question: 'dakiya?',
        createdAt: 2000,
        answer: AskTurnAnswer(
          status: AskTurnStatus.answered,
          answerText: 'The postman came [[p:5]].',
          passageIds: const [5],
          fingerprints: {'p:5': AskHistory.fingerprint('dakiya aaya')},
        ),
      ));
      final r = h.resolve(h.conversation('c1').single);
      expect(r.text, 'The postman came.');
      expect(r.passages.single.personName, 'Raju');
    });
  });

  group('repository', () {
    late MemoryDatabase m;
    late AskHistory h;
    setUp(() {
      m = MemoryDatabase.inMemory();
      h = AskHistory(m);
    });
    tearDown(() => m.close());

    AskTurnRecord turn(String convo, String q, int at, {AskTurnStatus status = AskTurnStatus.noAnswer}) => AskTurnRecord(
          conversationId: convo,
          question: q,
          createdAt: at,
          byVoice: q.contains('voice'),
          answer: AskTurnAnswer(
            status: status,
            answerText: "I couldn't find that in your calls",
            steps: const [AskStepRecord(kind: 'planning', label: 'Reading your question', elapsedMs: 3)],
          ),
        );

    test('add, list newest first, load, delete one, count and clear', () {
      h.add(turn('a', 'first in a', 100));
      h.add(turn('a', 'second in a by voice', 200));
      h.add(turn('b', 'only in b', 300));
      expect(h.count(), 3);
      final list = h.conversations();
      expect(list.map((c) => c.id), ['b', 'a']);
      expect(list.last.firstQuestion, 'first in a');
      expect(list.last.count, 2);
      expect(list.last.startedAt, 100);
      expect(list.last.lastAt, 200);

      final a = h.conversation('a');
      expect(a.map((t) => t.question), ['first in a', 'second in a by voice']);
      expect(a.last.byVoice, isTrue);
      expect(a.last.answer.steps.single.label, 'Reading your question');
      expect(a.last.answer.status, AskTurnStatus.noAnswer);

      expect(h.deleteConversation('a'), 2);
      expect(h.conversations().map((c) => c.id), ['b']);
      expect(h.clear(), 1);
      expect(h.count(), 0);
    });

    test('only the newest 500 turns are kept', () {
      final small = AskHistory(m, maxTurns: 500);
      m.transaction(() {
        for (var i = 0; i < 503; i++) {
          small.add(turn('c${i ~/ 10}', 'q$i', 1000 + i));
        }
      });
      expect(small.count(), 500);
      final oldest = m.db.select('SELECT min(created_at) AS t FROM ask_turn').single['t'];
      expect(oldest, 1003, reason: 'the 3 oldest went');
    });

    test('an error is stored as a code, never as text, and Retry updates the row in place', () {
      final id = h.add(AskTurnRecord(
        conversationId: 'c',
        question: 'q',
        createdAt: 1,
        answer: const AskTurnAnswer.error(AskErrorCode.memory),
      ));
      final row = m.db.select('SELECT status, error_code, answer_text FROM ask_turn').single;
      expect([row['status'], row['error_code'], row['answer_text']], ['error', 'memory', null]);
      expect(h.updateAnswer(id!, const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'x'), personId: null, isSample: false),
          AskUpdate.updated);
      expect(h.conversation('c').single.answer.status, AskTurnStatus.noAnswer);
      expect(h.count(), 1);
    });

    test('resumable: only while the last turn is within the idle reset', () {
      h.add(turn('old', 'q1', 1000));
      h.add(turn('new', 'q2', 5000));
      expect(h.resumable(nowMs: 5000 + 60000)!.single.question, 'q2');
      expect(h.resumable(nowMs: 5000 + const Duration(minutes: 11).inMilliseconds), isNull);
    });
  });

  group('with the Ask agent', () {
    late Harness h;
    late AskHistory history;
    setUp(() {
      h = Harness();
      history = AskHistory(h.mdb);
    });
    tearDown(() => h.close());

    /// One agent turn that may cite [cite] (read with get_clip) and the Notes
    /// found for [notes], saved as the app saves it.
    Future<AskTurnRecord> askAndSave(String q, String answer,
        {String convo = 'c1', int? personId, List<int> cite = const [], String? notes}) async {
      final calls = [
        for (final id in cite) {'name': 'get_clip', 'args': {'passage_id': id}},
        if (notes != null) {'name': 'search_notes', 'args': {'query': notes}},
      ];
      if (calls.isNotEmpty) h.llm.enqueueToolCalls(calls);
      h.llm.enqueueText(answer);
      final a = await h.service.ask(q, personId: personId).answer;
      final id = history.add(AskTurnRecord(
        conversationId: convo,
        question: q,
        createdAt: h.clock.nowMs(),
        personId: personId,
        answer: askTurnAnswerOf(a).withSteps([
          for (final s in a.steps) AskStepRecord(kind: s.kind.name, label: s.label, elapsedMs: s.elapsedMs),
        ]),
      ));
      return history.conversation(convo).firstWhere((t) => t.id == id);
    }

    test('an answered turn keeps its markers, hashed fingerprints and steps, and shows its sources again', () async {
      final d = h.demo;
      final t = await askAndSave('What did the tile guy quote?', 'Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].',
          cite: [d.pTileQuote]);
      expect(t.answer.status, AskTurnStatus.answered);
      expect(t.answer.answerText, 'Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].');
      expect(t.answer.passageIds, [d.pTileQuote]);
      final quote = h.mdb.db.select('SELECT text_original FROM passage WHERE id = ?', [d.pTileQuote]).single['text_original'] as String;
      expect(t.answer.fingerprints['p:${d.pTileQuote}'], AskHistory.fingerprint(quote));
      expect(t.answer.fingerprints.values.single, isNot(contains(quote)), reason: 'the words are not copied');
      expect(t.answer.steps.map((s) => s.label), contains('Reading your question'));

      final r = history.resolve(t);
      expect(r.text, 'Ramesh quoted ₹12,000 for 20 boxes.');
      expect(r.passages.single.callId, d.rameshCall1);
      expect(r.passages.single.textOriginal, quote);
      expect(r.dropped, 0);
    });

    test('a reprocessed or deleted Passage is dropped on display, with the claim it backed', () async {
      final d = h.demo;
      final t = await askAndSave(
        'tile quote and delivery?',
        'Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]]. He will deliver on Friday [[p:${d.pTileDelivery}]].',
        cite: [d.pTileQuote, d.pTileDelivery],
      );
      expect(t.answer.passageIds, [d.pTileQuote, d.pTileDelivery]);

      // Same id, new words (a reprocess reused it): not the cited evidence.
      h.mdb.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal milte hain.', d.pTileQuote]);
      final r = history.resolve(t);
      expect(r.text, 'He will deliver on Friday.');
      expect(r.text, isNot(contains('12,000')));
      expect(r.passages.map((p) => p.passageId), [d.pTileDelivery]);
      expect(r.dropped, 1);

      // Every source gone: the answer is not shown.
      h.mdb.db.execute('DELETE FROM passage WHERE id = ?', [d.pTileDelivery]);
      final gone = history.resolve(t);
      expect(gone.text, ResolvedAskTurn.goneText);
      expect(gone.passages, isEmpty);
    });

    test('deleting a Person deletes the turns that cite them, show them or were scoped to them', () async {
      final d = h.demo;
      await askAndSave('tile quote?', 'Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].', cite: [d.pTileQuote]);
      final note = await askAndSave('pitch notes?', 'Your pitch says this [[n:${d.noteSections.first}]].', notes: 'bulk discount');
      expect(note.answer.noteSectionIds, [d.noteSections.first]);
      await askAndSave('anything?', "I couldn't find that.", personId: d.ramesh);
      history.add(AskTurnRecord(
        conversationId: 'c1',
        question: 'Ramesh',
        createdAt: h.clock.nowMs(),
        answer: AskTurnAnswer(status: AskTurnStatus.people, peopleIds: [d.ramesh]),
      ));
      await askAndSave('what did the dakiya say?', 'Raju is bringing the parcel [[p:${d.pDakiya}]].', cite: [d.pDakiya]);
      expect(history.count(), 5);

      final log = MemoryLog();
      final lifecycle = PersonLifecycle(
        store: MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))),
        files: FakeAudioFiles(),
        vectors: h.index,
        log: log,
      );
      await lifecycle.deletePerson(d.ramesh);
      expect(history.conversation('c1').map((t) => t.question), ['what did the dakiya say?']);
      for (final line in log.lines) {
        expect(line, isNot(contains('tile')), reason: 'no question text in logs');
      }

      await lifecycle.markPrivate(d.dakiya);
      expect(history.count(), 0);
    });

    test('removing the Sample removes turns asked of it or citing it', () async {
      final d = h.demo;
      h.mdb.db.execute('UPDATE person SET is_sample = 1 WHERE id = ?', [d.dakiya]);
      h.mdb.db.execute('UPDATE call SET is_sample = 1 WHERE person_id = ?', [d.dakiya]);
      await askAndSave('what did the dakiya say?', 'Raju is bringing the parcel [[p:${d.pDakiya}]].', cite: [d.pDakiya]);
      history.add(AskTurnRecord(
        conversationId: 'c2',
        question: 'sample question',
        createdAt: 1,
        isSample: true,
        answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'x'),
      ));
      await askAndSave('tile quote?', 'Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].', cite: [d.pTileQuote]);
      clearSampleMemory(MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))), vectors: h.index);
      expect(history.conversations().expand((c) => history.conversation(c.id)).map((t) => t.question), ['tile quote?']);
    });

    test('a session survives a restart: the stored turns become follow-up context', () async {
      final d = h.demo;
      await askAndSave('What did the tile guy quote?', 'Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].',
          cite: [d.pTileQuote]);
      h.clock.advance(const Duration(minutes: 2));

      // "Restart": a fresh conversation rebuilt from the file.
      final turns = history.resumable(nowMs: h.clock.nowMs())!;
      final convo = restoreAskConversation(history, turns);
      expect(convo.exchanges.single.answerForModel, 'Ramesh quoted ₹12,000 for 20 boxes [[p:${d.pTileQuote}]].');
      expect(h.service.isFollowUp(convo), isTrue);

      h.llm.enqueueText('Yes, 20 boxes [[p:${d.pTileQuote}]].');
      final second = await h.service.ask('Was that for 20 boxes?', conversation: convo).answer;
      final msgs = h.llm.requests.last.messages;
      expect(msgs[1], {'role': 'user', 'content': 'What did the tile guy quote?'});
      expect(msgs[2]['content'], contains('[[p:${d.pTileQuote}]]'));
      expect(second.outcome, AskOutcome.answered, reason: 'the restored citation is carried');
    });

    test('a restored session leaves out stale evidence and is not resumed after the idle reset', () async {
      final d = h.demo;
      await askAndSave('tile quote?', 'Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].', cite: [d.pTileQuote]);
      h.mdb.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal milte hain.', d.pTileQuote]);
      final convo = restoreAskConversation(history, history.resumable(nowMs: h.clock.nowMs())!);
      expect(convo.exchanges, isEmpty);

      h.clock.advance(const Duration(minutes: 11));
      expect(history.resumable(nowMs: h.clock.nowMs()), isNull);
    });

    test('slow, offline and failed turns are stored with a code and their source cards', () async {
      h.net.online = false;
      final a = await h.service.ask('tile quote').answer;
      final rec = askTurnAnswerOf(a);
      expect(rec.status, AskTurnStatus.sources);
      expect(rec.errorCode, AskErrorCode.offline);
      expect(rec.offline, isTrue);
      expect(rec.passageIds.length, lessThanOrEqualTo(3));
      expect(rec.fingerprints.keys, [for (final id in rec.passageIds) 'p:$id']);
    });
  });

  // Review fixes: each test fails without its fix.
  group('review fixes', () {
    late Harness h;
    late AskHistory history;
    setUp(() {
      h = Harness();
      history = AskHistory(h.mdb);
    });
    tearDown(() => h.close());

    String textOf(int passageId) =>
        h.mdb.db.select('SELECT text_original FROM passage WHERE id = ?', [passageId]).single['text_original'] as String;

    AskTurnRecord answered(String marked, List<int> passages, {int? personId, List<int> people = const [], String convo = 'c'}) =>
        AskTurnRecord(
          conversationId: convo,
          question: 'q',
          createdAt: h.clock.nowMs(),
          personId: personId,
          answer: AskTurnAnswer(
            status: AskTurnStatus.answered,
            answerText: marked,
            passageIds: passages,
            evidencePeople: people,
            fingerprints: {for (final id in passages) 'p:$id': AskHistory.fingerprint(textOf(id))},
          ),
        );

    PersonLifecycle lifecycle() => PersonLifecycle(
          store: MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))),
          files: FakeAudioFiles(),
          vectors: h.index,
        );

    test('finding 1: a turn whose scope or evidence Person was erased is not saved', () async {
      final d = h.demo;
      final late = answered('Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].', [d.pTileQuote], people: [d.ramesh]);
      final scoped = answered("I couldn't find that.", const [], personId: d.ramesh);
      expect(history.check(late), AskEvidence.live);
      // The erase lands after the agent read the call, before the save.
      await lifecycle().markPrivate(d.ramesh);
      expect(history.check(late), AskEvidence.erased);
      expect(history.add(late), isNull);
      expect(history.add(scoped), isNull);
      expect(history.count(), 0);
    });

    test('finding 1: a Retry whose row was erased is never inserted again', () {
      final id = history.add(answered('x [[p:${h.demo.pDakiya}]].', [h.demo.pDakiya]))!;
      history.delete(id);
      expect(
          history.updateAnswer(id, const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'y'), personId: null, isSample: false),
          AskUpdate.missing);
      expect(history.count(), 0);
    });

    test('finding 1: a Person erase still finds a turn after its cited call was deleted first', () async {
      final d = h.demo;
      h.llm.enqueueToolCalls([
        {'name': 'get_clip', 'args': {'passage_id': d.pTileQuote}},
      ]);
      h.llm.enqueueText('Ramesh quoted ₹12,000 [[p:${d.pTileQuote}]].');
      final ans = await h.service.ask('What did the tile guy quote?').answer;
      final rec = askTurnAnswerOf(ans);
      expect(rec.evidencePeople, contains(d.ramesh), reason: 'captured with the evidence');
      history.add(AskTurnRecord(conversationId: 'c', question: 'q', createdAt: 1, answer: rec));
      h.mdb.db.execute('DELETE FROM call WHERE id = ?', [d.rameshCall1]);
      expect(history.count(), 1);
      await lifecycle().deletePerson(d.ramesh);
      expect(history.count(), 0);
    });

    test('finding 3: an edited Note body with the same id, title and heading is not live', () async {
      final d = h.demo;
      h.llm.enqueueToolCalls([
        {'name': 'search_notes', 'args': {'query': 'bulk discount'}},
      ]);
      final section = d.noteSections.first;
      h.llm.enqueueText('Your pitch says this [[n:$section]].');
      final a = await h.service.ask('pitch notes?').answer;
      final rec = askTurnAnswerOf(a);
      expect(rec.noteSectionIds, [section]);
      final id = history.add(AskTurnRecord(conversationId: 'c', question: 'pitch notes?', createdAt: h.clock.nowMs(), answer: rec))!;
      final stored = history.conversation('c').single;
      expect(stored.id, id);
      expect(history.check(stored), AskEvidence.live);

      h.mdb.db.execute('UPDATE note_section SET body = ? WHERE id = ?', ['Prices go up next month.', section]);
      expect(history.check(stored), AskEvidence.stale);
      final r = history.resolve(stored);
      expect(r.notes, isEmpty);
      expect(r.text, ResolvedAskTurn.goneText);
      expect(restoreAskConversation(history, [stored]).exchanges, isEmpty);

      // The in-memory session drops it too before the next question.
      final convo = AskConversation()..record('pitch notes?', a, atMs: h.clock.nowMs());
      h.llm.enqueueText("I couldn't find that.");
      await h.service.ask('and the rate?', conversation: convo).answer;
      expect(convo.exchanges.where((e) => e.noteSectionIds.contains(section)), isEmpty);
    });

    test('finding 3: a cited id with no stored fingerprint is not live', () {
      final d = h.demo;
      final r = AskTurnRecord(
        conversationId: 'c',
        question: 'q',
        createdAt: 1,
        answer: AskTurnAnswer(
          status: AskTurnStatus.answered,
          answerText: 'Raju is bringing the parcel [[p:${d.pDakiya}]].',
          passageIds: [d.pDakiya],
        ),
      );
      expect(history.check(r), AskEvidence.stale);
      expect(history.resolve(r).text, ResolvedAskTurn.goneText);
      expect(history.resolve(r).passages, isEmpty);
    });

    test('finding 4: partial loss keeps only the sentences whose every citation still matches', () {
      final d = h.demo;
      final p1 = d.pTileDelivery, p2 = d.pTileQuote;
      final r = answered(
        'The delivery is Friday [[p:$p1]]. The price is ₹12,000 [[p:$p2]]. The Friday slot is confirmed.',
        [p1, p2],
      );
      expect(history.resolve(r).text, 'The delivery is Friday. The price is ₹12,000. The Friday slot is confirmed.');
      h.mdb.db.execute('DELETE FROM passage WHERE id = ?', [p1]);
      final left = history.resolve(r);
      expect(left.text, 'The price is ₹12,000.');
      expect(left.text, isNot(contains('Friday')));
    });

    test('finding 4: a claim citing two sources goes when either one is gone', () {
      final d = h.demo;
      final p1 = d.pTileDelivery, p2 = d.pTileQuote;
      final r = answered('Friday works for both [[p:$p1]][[p:$p2]]. The price is ₹12,000 [[p:$p2]].', [p1, p2]);
      h.mdb.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal milte hain.', p1]);
      expect(history.resolve(r).text, 'The price is ₹12,000.');
      h.mdb.db.execute('DELETE FROM passage WHERE id = ?', [p2]);
      expect(history.resolve(r).text, ResolvedAskTurn.goneText);
    });

    test('finding 5: a "not found" turn whose source cards changed is not restored', () {
      final d = h.demo;
      final t = AskTurnRecord(
        conversationId: 'c',
        question: 'q',
        createdAt: h.clock.nowMs(),
        answer: AskTurnAnswer(
          status: AskTurnStatus.noAnswer,
          answerText: "I couldn't find that in your calls.",
          passageIds: [d.pDakiya],
          fingerprints: {'p:${d.pDakiya}': AskHistory.fingerprint(textOf(d.pDakiya))},
        ),
      );
      expect(restoreAskConversation(history, [t]).exchanges, hasLength(1));
      h.mdb.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal milte hain.', d.pDakiya]);
      expect(restoreAskConversation(history, [t]).exchanges, isEmpty);
    });

    test('finding 6: Retry stores its scope with its answer', () {
      final d = h.demo;
      final id = history.add(answered("I couldn't find that.", const [], personId: d.ramesh))!;
      expect(
          history.updateAnswer(id, const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'y'), personId: null, isSample: false),
          AskUpdate.updated);
      expect(history.conversation('c').single.personId, isNull);
      expect(
          history.updateAnswer(id, const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'z'),
              personId: d.dakiya, isSample: false),
          AskUpdate.updated);
      expect(history.conversation('c').single.personId, d.dakiya);
    });

    test('finding 8: damaged rows never block a read or a privacy erase', () async {
      final d = h.demo;
      history.add(answered('Raju is bringing the parcel [[p:${d.pDakiya}]].', [d.pDakiya]));
      expect(
        () => h.mdb.db.execute("INSERT INTO ask_turn(conversation_id, question, created_at, status, passage_ids_json) "
            "VALUES ('c', 'bad', 2, 'no_answer', 'not json')"),
        throwsA(isA<SqliteException>()),
        reason: 'the write boundary checks the JSON shape',
      );
      h.mdb.db.execute('PRAGMA ignore_check_constraints = ON');
      for (final (col, value) in [
        ('passage_ids_json', 'not json'),
        ('people_ids_json', '{"a": 1}'),
        ('passage_ids_json', '[1.5]'),
        ('fingerprints_json', '[]'),
      ]) {
        h.mdb.db.execute(
          "INSERT INTO ask_turn(conversation_id, question, created_at, status, $col) VALUES ('c', 'damaged', 3, 'no_answer', ?)",
          [value],
        );
      }
      h.mdb.db.execute('PRAGMA ignore_check_constraints = OFF');
      expect(history.count(), 5);
      expect(history.conversation('c').map((t) => t.question), ['q'], reason: 'damaged rows are skipped');
      expect(history.resumable(nowMs: h.clock.nowMs())?.map((t) => t.question), ['q']);

      await lifecycle().markPrivate(d.ramesh);
      expect(history.conversation('c').map((t) => t.question), ['q'], reason: 'unrelated turn stays');
      expect(history.count(), 1, reason: 'damaged rows go with the erase');
      await lifecycle().deletePerson(d.dakiya);
      expect(history.count(), 0);
    });
  });

  // Second review: each test fails without its fix.
  group('second review fixes', () {
    late Harness h;
    late AskHistory history;
    setUp(() {
      h = Harness();
      history = AskHistory(h.mdb);
    });
    tearDown(() => h.close());

    String textOf(int passageId) =>
        h.mdb.db.select('SELECT text_original FROM passage WHERE id = ?', [passageId]).single['text_original'] as String;

    PersonLifecycle lifecycle() => PersonLifecycle(
          store: MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))),
          files: FakeAudioFiles(),
          vectors: h.index,
        );

    AskTurnRecord answered(String marked, List<int> passages, {List<int> people = const []}) => AskTurnRecord(
          conversationId: 'c',
          question: 'q',
          createdAt: h.clock.nowMs(),
          answer: AskTurnAnswer(
            status: AskTurnStatus.answered,
            answerText: marked,
            passageIds: passages,
            evidencePeople: people,
            fingerprints: {for (final id in passages) 'p:$id': AskHistory.fingerprint(textOf(id))},
          ),
        );

    /// Round 1 runs [tools]; before round 2 answers [reply], [during] runs
    /// (the User erases someone while the agent is still working).
    Future<AskAnswer> askWhile(String q, List<Map<String, dynamic>> tools, String reply, Future<void> Function() during) {
      h.llm.enqueueToolCalls(tools);
      h.llm.responder = (_) async {
        await during();
        return parseChatResponse(FakeLlmClient.textResponse(reply));
      };
      return h.service.ask(q).answer;
    }

    test('finding 1: a Person erased while the agent ran is not named, and the turn is not saved', () async {
      final d = h.demo;
      final epoch = history.eraseEpoch();
      final a = await askWhile(
        'What is owed?',
        [
          {'name': 'get_promises', 'args': {'status': 'any'}},
        ],
        'Ramesh will deliver 20 boxes [[p:${d.pTileDelivery}]]. You owe Sunil 800 rupees [[p:${d.pPlumberPay}]].',
        () async => lifecycle().markPrivate(d.ramesh),
      );
      expect(a.outcome, AskOutcome.answered);
      expect(a.text, isNot(contains('Ramesh')), reason: 'the sentence around the gone chip goes too');
      expect(a.text, contains('Sunil'));
      final rec = askTurnAnswerOf(a);
      expect(rec.evidencePeople, containsAll([d.ramesh, d.sunil]), reason: 'get_promises returned both');
      final t = AskTurnRecord(conversationId: 'c', question: 'What is owed?', createdAt: h.clock.nowMs(), answer: rec);
      expect(history.check(t), AskEvidence.erased);
      expect(history.add(t), isNull);
      expect(history.eraseEpoch(), epoch + 1);
      expect(history.count(), 0);
    });

    test('finding 1: a "not found" built from an erased Person is not saved either', () async {
      final d = h.demo;
      final a = await askWhile(
        'Ramesh quote?',
        [
          {'name': 'get_contact', 'args': {'name_or_role': 'Ramesh'}},
          {'name': 'get_call', 'args': {'call_id': d.rameshCall1}},
        ],
        'Ramesh quoted 12,000 [[p:${d.pTileQuote}]].',
        () async => lifecycle().deletePerson(d.ramesh),
      );
      expect(a.outcome, AskOutcome.notFound);
      final rec = askTurnAnswerOf(a);
      expect(rec.evidencePeople, contains(d.ramesh));
      expect(history.add(AskTurnRecord(conversationId: 'c', question: 'Ramesh quote?', createdAt: 1, answer: rec)), isNull);
    });

    test('finding 1: every tool records the Persons it returned', () async {
      final d = h.demo;
      final tools = AskTools(db: h.mdb, search: h.service.search, clock: h.clock);
      Future<Set<int>> run(String name, Map<String, Object?> args) async {
        final ctx = TurnContext(question: 'q');
        ctx.passageIds.add(d.pTileQuote);
        final out = await tools.run(name, jsonEncode(args), ctx);
        expect(out.isError, isFalse, reason: name);
        return ctx.personIds;
      }

      expect(await run('get_contact', {'name_or_role': 'Ramesh'}), {d.ramesh});
      expect(await run('get_promises', {'owed_by': 'user'}), {d.sunil});
      expect(await run('get_call', {'call_id': d.dakiyaCall}), {d.dakiya});
      expect(await run('get_last_calls', {'person_id': d.dakiya}), {d.dakiya});
      expect(await run('get_clip', {'passage_id': d.pPlumber}), {d.sunil});
      expect(await run('search_notes', {'query': 'bulk discount'}), contains(d.ramesh));
      expect(await run('create_task', {'promise_id': d.promiseUserOwes}), {d.sunil});
      expect(await run('add_event', {'task_id': d.taskUserOwes, 'start_at': '2026-12-13T10:00:00'}), {d.sunil});
      expect(await run('draft_message', {'person_id': d.ramesh, 'channel': 'sms', 'body_en': 'ok'}), {d.ramesh});
    });

    test('finding 1: an erase bumps the epoch, and a turn started before it is never saved', () async {
      final d = h.demo;
      final before = history.eraseEpoch();
      final t = answered('Raju is bringing the parcel [[p:${d.pDakiya}]].', [d.pDakiya]);
      await lifecycle().deletePerson(d.sunil); // Someone else entirely.
      expect(history.eraseEpoch(), before + 1);
      expect(history.check(t), AskEvidence.live);
      expect(history.add(t, startedAt: before), isNull);
      final id = history.add(t, startedAt: history.eraseEpoch())!;
      expect(
          history.updateAnswer(id, t.answer, personId: null, isSample: false, startedAt: before), AskUpdate.refused);
      expect(history.count(), 1, reason: 'the saved row is left as it was');
      h.mdb.db.execute('UPDATE person SET is_sample = 1 WHERE id = ?', [d.dakiya]);
      clearSampleMemory(MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))));
      expect(history.eraseEpoch(), before + 2, reason: 'removing the Sample counts too');
    });

    test('finding 2: a stale answer is not saved, even after its Person id was reused', () async {
      final d = h.demo;
      final t = answered('Ramesh quoted 12,000 [[p:${d.pTileQuote}]].', [d.pTileQuote], people: [d.ramesh]);
      final row = history.add(answered('Raju is bringing the parcel [[p:${d.pDakiya}]].', [d.pDakiya]))!;
      await lifecycle().deletePerson(d.ramesh);
      // SQLite reuses the id for a new caller.
      h.mdb.db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (?, 'Asha', 0)", [d.ramesh]);
      expect(history.check(t), AskEvidence.stale);
      expect(history.add(t), isNull);
      expect(history.updateAnswer(row, t.answer, personId: null, isSample: false), AskUpdate.refused);
      final kept = history.conversation('c').single;
      expect(kept.answer.passageIds, [d.pDakiya], reason: 'nothing was written');
      // A card-only answer has no row to go stale: the epoch catches it.
      final cards = AskTurnRecord(
          conversationId: 'c', question: 'Ramesh', createdAt: 1, answer: AskTurnAnswer(status: AskTurnStatus.people, peopleIds: [d.ramesh]));
      expect(history.add(cards, startedAt: history.eraseEpoch() - 1), isNull);
    });

    test('finding 4: a damaged value inside the JSON is skipped on every read and erased', () async {
      final d = h.demo;
      history.add(AskTurnRecord(
          conversationId: 'old', question: 'older', createdAt: h.clock.nowMs() - 1000, answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer)));
      for (final (col, value) in [
        ('fingerprints_json', '{"p:${d.pDakiya}": 123}'),
        ('unverified_json', '[123]'),
        ('cite_ms_json', '{"p:1": "x"}'),
        ('steps_json', '[1]'),
      ]) {
        h.mdb.db.execute(
          "INSERT INTO ask_turn(conversation_id, question, created_at, status, answer_text, passage_ids_json, $col) "
          "VALUES ('bad', 'damaged', ?, 'answered', 'x [[p:${d.pDakiya}]]', '[${d.pDakiya}]', ?)",
          [h.clock.nowMs(), value],
        );
      }
      expect(history.conversation('bad'), isEmpty);
      expect(history.conversations().map((c) => c.id), ['old'], reason: 'a conversation of damaged rows is not listed');
      expect(history.resumable(nowMs: h.clock.nowMs())?.map((t) => t.question), ['older'],
          reason: 'a damaged newest row does not hide an earlier session');
      await lifecycle().deletePerson(d.sunil);
      expect(history.count(), 1, reason: 'damaged rows go with any erase');
    });

    test('finding 5: abbreviations, tight markers, quotes and the danda split correctly', () {
      String keep(String s, Set<String> live) => AskHistory.keepLiveClaims(s, citedKeys(s).toSet(), live);
      expect(keep('Ramesh did not quote Rs. 12,000 [[p:1]]. Delivery is Friday [[p:2]].', {'p:1'}),
          'Ramesh did not quote Rs. 12,000.');
      expect(keep('He cannot come before 3 p.m. on Friday [[p:1]]. Mr. Mehta pays [[p:2]].', {'p:1'}),
          'He cannot come before 3 p.m. on Friday.');
      expect(keep('He cannot come before 3 p.m. on Friday [[p:1]]. Mr. Mehta pays [[p:2]].', {'p:2'}), 'Mr. Mehta pays.');
      expect(keep('Delivery is Friday.[[p:1]] Price is ₹12,000 [[p:2]].', {'p:2'}), 'Price is ₹12,000.');
      expect(keep('Price is ₹12,000.[[p:2]] Delivery is Friday. Other [[p:1]].', {'p:2'}), 'Price is ₹12,000.');
      expect(keep('He said "Delivery is Friday." [[p:1]] Price is fixed [[p:2]].', {'p:2'}), 'Price is fixed.');
      expect(keep('डिलीवरी शुक्रवार को है [[p:1]]। कीमत बारह हज़ार है [[p:2]]।', {'p:2'}), 'कीमत बारह हज़ार है।');
    });

    test('finding 5: no chip is left under a dropped claim', () {
      final d = h.demo;
      final r = answered('Both agree [[p:${d.pTileQuote}]][[p:${d.pTileDelivery}]].', [d.pTileQuote, d.pTileDelivery]);
      h.mdb.db.execute('DELETE FROM passage WHERE id = ?', [d.pTileQuote]);
      final shown = history.resolve(r);
      expect(shown.text, ResolvedAskTurn.goneText);
      expect(shown.passages, isEmpty);
    });

    test('finding 11: duplicate ids neither hide an owner nor count as dropped; a Note has both its Persons', () {
      final d = h.demo;
      final id = history.add(AskTurnRecord(
        conversationId: 'c',
        question: 'q',
        createdAt: 1,
        answer: AskTurnAnswer(
          status: AskTurnStatus.answered,
          answerText: 'Sunil charged 800 [[p:${d.pPlumber}]].',
          passageIds: [d.pPlumber, d.pPlumber],
          evidencePeople: [d.ramesh, d.ramesh],
          fingerprints: {'p:${d.pPlumber}': AskHistory.fingerprint(textOf(d.pPlumber))},
        ),
      ))!;
      final stored = history.conversation('c').single;
      expect(stored.id, id);
      expect(stored.answer.evidencePeople.toSet(), {d.ramesh, d.sunil});
      expect(history.resolve(stored).dropped, 0);

      h.mdb.db.execute('UPDATE note SET call_id = ? WHERE id = (SELECT note_id FROM note_section WHERE id = ?)',
          [d.sunilCall, d.noteSections.first]);
      expect(noteEvidence(h.mdb, [d.noteSections.first]).values.single.people, {d.ramesh, d.sunil});
    });

    test('finding 13: a row deleted between the check and the read leaves only that turn out', () {
      final d = h.demo;
      final racy = _RacyHistory(h.mdb);
      final t = answered('Raju is bringing the parcel [[p:${d.pDakiya}]].', [d.pDakiya]);
      expect(restoreAskConversation(racy, [t]).exchanges, isEmpty);
    });

    test('finding 13: after "Ask about everyone" a follow-up is not scoped to the earlier Person', () {
      final c = AskConversation();
      const a = AskAnswer(outcome: AskOutcome.notFound, text: 'x');
      c.record('q1', a, atMs: 1, personId: 5);
      expect(c.personId, 5);
      c.unbind();
      expect(c.personId, isNull);
      c.record('q2', a, atMs: 2);
      expect(c.personId, isNull);
      c.record('q3', a, atMs: 3, personId: 7);
      expect(c.personId, 7);
    });

    test('finding 13: fast-path cards keep the Persons left off the screen', () {
      final r = askTurnAnswerOfPeople([1], const [], alsoFrom: [1, 2]);
      expect(r.peopleIds, [1]);
      expect(r.evidencePeople.toSet(), {1, 2});
    });
  });

  // Third review: each test fails without its fix.
  group('third review fixes', () {
    late Harness h;
    late AskHistory history;
    setUp(() {
      h = Harness();
      history = AskHistory(h.mdb);
    });
    tearDown(() => h.close());

    PersonLifecycle lifecycle() => PersonLifecycle(
          store: MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))),
          files: FakeAudioFiles(),
          vectors: h.index,
        );

    String textOf(int passageId) =>
        h.mdb.db.select('SELECT text_original FROM passage WHERE id = ?', [passageId]).single['text_original'] as String;

    /// Round 1 runs [tools]; before round 2 answers [reply], [during] runs.
    Future<AskAnswer> askWhile(String q, List<Map<String, dynamic>> tools, String reply, Future<void> Function() during,
        {AskConversation? conversation}) {
      h.llm.enqueueToolCalls(tools);
      h.llm.responder = (_) async {
        await during();
        return parseChatResponse(FakeLlmClient.textResponse(reply));
      };
      return h.service.ask(q, conversation: conversation).answer;
    }

    test('finding 3: when a cited row is gone, uncited sentences go too', () async {
      final d = h.demo;
      final a = await askWhile(
        'What is owed?',
        [
          {'name': 'get_promises', 'args': {'status': 'any'}},
        ],
        'Ramesh will deliver 20 boxes [[p:${d.pTileDelivery}]]. Ramesh also offered free loading. '
            'You owe Sunil 800 rupees [[p:${d.pPlumberPay}]].',
        () async => lifecycle().markPrivate(d.ramesh),
      );
      expect(a.text, isNot(contains('loading')));
      expect(a.text, isNot(contains('Ramesh')));
      expect(a.text, contains('Sunil'));
    });

    test('finding 3: a draft built from a row erased while the agent ran is not offered', () async {
      final d = h.demo;
      final a = await askWhile(
        'Draft messages',
        [
          {'name': 'get_promises', 'args': {'status': 'any'}},
          {'name': 'draft_message', 'args': {'person_id': d.ramesh, 'channel': 'sms', 'body_en': 'Send the tiles', 'passage_ids': [d.pTileDelivery]}},
          {'name': 'create_task', 'args': {'promise_id': d.promiseUserOwes}},
        ],
        'You owe Sunil 800 rupees [[p:${d.pPlumberPay}]].',
        () async => lifecycle().deletePerson(d.ramesh),
      );
      expect(a.outcome, AskOutcome.answered);
      expect(a.drafts.whereType<MessageDraft>(), isEmpty, reason: 'Ramesh is gone');
      expect(a.drafts, isEmpty, reason: 'after any erase an id may name a new row: no draft is offered');
    });

    test('finding 3: a turn that ran across an erase is not kept as follow-up context', () async {
      final d = h.demo;
      final convo = AskConversation();
      await askWhile(
        'What is owed?',
        [
          {'name': 'get_promises', 'args': {'status': 'any'}},
        ],
        'You owe Sunil 800 rupees [[p:${d.pPlumberPay}]].',
        () async => lifecycle().deletePerson(d.ramesh),
        conversation: convo,
      );
      expect(convo.exchanges, isEmpty);
    });

    test('finding 3: an exchange built from a Person who is gone is pruned, and carries its Persons', () async {
      final d = h.demo;
      final convo = AskConversation()
        ..record('Ramesh?', AskAnswer(outcome: AskOutcome.notFound, text: 'x', evidencePeople: [d.ramesh]), atMs: h.clock.nowMs());
      expect(convo.exchanges.single.evidencePeople, {d.ramesh});
      expect(convo.carriedIds(h.clock.nowMs()).people, {d.ramesh});
      await lifecycle().deletePerson(d.ramesh);
      h.llm.enqueueText("I couldn't find that.");
      await h.service.ask('and the rate?', conversation: convo).answer;
      expect(convo.exchanges.where((e) => e.question == 'Ramesh?'), isEmpty);
    });

    test('finding 3: a stored turn restores with its evidence Persons', () {
      final d = h.demo;
      final t = AskTurnRecord(
        conversationId: 'c',
        question: 'q',
        createdAt: h.clock.nowMs(),
        answer: AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'x', evidencePeople: [d.sunil]),
      );
      expect(restoreAskConversation(history, [t]).exchanges.single.evidencePeople, {d.sunil});
    });

    test('finding 5: updateAnswer says why it did not write, and an erase wins over a moved epoch', () {
      final d = h.demo;
      AskTurnAnswer cites(int p, {List<int> people = const []}) => AskTurnAnswer(
            status: AskTurnStatus.answered,
            answerText: 'x [[p:$p]].',
            passageIds: [p],
            evidencePeople: people,
            fingerprints: {'p:$p': AskHistory.fingerprint(textOf(p))},
          );
      final id = history.add(AskTurnRecord(conversationId: 'c', question: 'q', createdAt: 1, answer: cites(d.pDakiya)))!;
      final before = history.eraseEpoch();
      h.mdb.db.execute('UPDATE passage SET text_original = ? WHERE id = ?', ['Kal milte hain.', d.pPlumber]);
      final stale = AskTurnAnswer(
          status: AskTurnStatus.answered,
          answerText: 'y [[p:${d.pPlumber}]].',
          passageIds: [d.pPlumber],
          fingerprints: {'p:${d.pPlumber}': AskHistory.fingerprint('Sunil: Pipe leak theek kar diya, 800 rupaye.')});
      expect(history.updateAnswer(id, stale, personId: null, isSample: false), AskUpdate.refused);
      expect(history.count(), 1, reason: 'a refused update keeps the row');
      history.forgetPerson(999999); // An erase of nobody still counts.
      expect(history.updateAnswer(id, cites(d.pDakiya), personId: null, isSample: false, startedAt: before), AskUpdate.refused);
      h.mdb.db.execute('DELETE FROM person WHERE id = ?', [d.sunil]);
      expect(history.updateAnswer(id, cites(d.pDakiya, people: [d.sunil]), personId: null, isSample: false, startedAt: before),
          AskUpdate.erased);
      expect(history.count(), 0);
      expect(history.updateAnswer(id, cites(d.pDakiya), personId: null, isSample: false), AskUpdate.missing);
    });

    test('finding 7: markers after abbreviations, digits after markers, emphasis and ellipses', () {
      String keep(String s, Set<String> live) => AskHistory.keepLiveClaims(s, citedKeys(s).toSet(), live);
      expect(keep('Call is at 3 p.m. [[p:1]] Delivery is Friday. Other [[p:2]].', {'p:1'}), 'Call is at 3 p.m.');
      expect(keep('Call is at 3 p.m. [[p:1]] Price is ₹12,000 [[p:2]].', {'p:2'}), 'Price is ₹12,000.');
      expect(keep('He cannot come before 3 p.m. [[p:1]] on Friday [[p:2]].', {'p:2'}), '',
          reason: 'a lowercase word continues the sentence');
      expect(keep('Total is 10 kg. [[p:1]] Price is fixed [[p:2]].', {'p:2'}), 'Price is fixed.');
      expect(keep('Delivery is Friday [[p:1]]. 20 boxes are included [[p:2]].', {'p:2'}), '20 boxes are included.');
      expect(keep('**Friday.** [[p:1]] Next is Monday [[p:2]].', {'p:2'}), 'Next is Monday.');
      expect(keep('He did not... actually agree [[p:1]]. Other [[p:2]].', {'p:1'}), 'He did not... actually agree.');
      expect(keep('कीमत तय है [[p:1]] ॥ अगला [[p:2]]॥', {'p:1'}), 'कीमत तय है॥');
    });

    test('finding 8: History lists and resumes with damaged rows left out in SQL', () {
      history.add(const AskTurnRecord(
          conversationId: 'ok', question: 'first', createdAt: 100, answer: AskTurnAnswer(status: AskTurnStatus.noAnswer)));
      h.mdb.db.execute('PRAGMA ignore_check_constraints = ON');
      h.mdb.db.execute("INSERT INTO ask_turn(conversation_id, question, created_at, status, steps_json) "
          "VALUES ('ok', 'damaged first', 50, 'no_answer', '[{\"k\": 123}]')");
      for (var i = 0; i < 3; i++) {
        h.mdb.db.execute("INSERT INTO ask_turn(conversation_id, question, created_at, status, unverified_json) "
            "VALUES ('bad', 'newest', ?, 'no_answer', '[1]')", [200 + i]);
      }
      h.mdb.db.execute('PRAGMA ignore_check_constraints = OFF');
      final list = history.conversations();
      expect(list.map((c) => (c.id, c.firstQuestion, c.count)), [('ok', 'first', 1)]);
      expect(history.resumable(nowMs: 300)?.map((t) => t.question), ['first']);
    });

    test('finding 11: Clear counts as an erase', () {
      final before = history.eraseEpoch();
      history.clear();
      expect(history.eraseEpoch(), before + 1);
      expect(
          history.add(const AskTurnRecord(
                  conversationId: 'c', question: 'q', createdAt: 1, answer: AskTurnAnswer(status: AskTurnStatus.noAnswer)),
              startedAt: before),
          isNull);
    });

    test('finding 12: a row changed between the check and the read leaves only that turn out', () {
      final d = h.demo;
      final t = AskTurnRecord(
        conversationId: 'c',
        question: 'q',
        createdAt: h.clock.nowMs(),
        answer: AskTurnAnswer(
          status: AskTurnStatus.answered,
          answerText: 'x [[p:${d.pDakiya}]].',
          passageIds: [d.pDakiya],
          fingerprints: {'p:${d.pDakiya}': AskHistory.fingerprint(textOf(d.pDakiya))},
        ),
      );
      expect(restoreAskConversation(_EditedHistory(h.mdb), [t]).exchanges, isEmpty);
      expect(restoreAskConversation(history, [t]).exchanges, hasLength(1));
    });

    test('finding 12: a restored session that ended about everyone stays unbound', () {
      const a = AskAnswer(outcome: AskOutcome.notFound, text: 'x');
      final c = AskConversation()
        ..restore([
          const AskExchange(question: 'q1', answerForModel: 'x', passageIds: {}, noteSectionIds: {}, atMs: 1, personId: 5),
          const AskExchange(question: 'q2', answerForModel: 'x', passageIds: {}, noteSectionIds: {}, atMs: 2),
        ]);
      expect(c.personId, isNull);
      c.record('q3', a, atMs: 3, personId: 7);
      expect(c.personId, 7);
    });

    test('finding 13: a step with a field of the wrong type is damage, erased with any erase', () async {
      h.mdb.db.execute('PRAGMA ignore_check_constraints = ON');
      for (final steps in ['[{"k": 123}]', '[{"l": []}]', '[{"ms": "x"}]']) {
        h.mdb.db.execute("INSERT INTO ask_turn(conversation_id, question, created_at, status, steps_json) "
            "VALUES ('bad', 'q', 1, 'no_answer', ?)", [steps]);
      }
      h.mdb.db.execute('PRAGMA ignore_check_constraints = OFF');
      history.add(const AskTurnRecord(
          conversationId: 'ok',
          question: 'q',
          createdAt: 2,
          answer: AskTurnAnswer(
              status: AskTurnStatus.noAnswer, steps: [AskStepRecord(kind: 'planning', label: 'Reading', elapsedMs: 3)])));
      await lifecycle().deletePerson(h.demo.sunil);
      expect(history.count(), 1);
      expect(history.conversation('ok').single.answer.steps.single.label, 'Reading');
    });
  });

  // Fourth review: each test fails without its fix.
  group('fourth review fixes', () {
    late Harness h;
    late AskHistory history;
    setUp(() {
      h = Harness();
      history = AskHistory(h.mdb);
    });
    tearDown(() => h.close());

    PersonLifecycle lifecycle() => PersonLifecycle(
          store: MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32))),
          files: FakeAudioFiles(),
          vectors: h.index,
        );

    Future<AskAnswer> askWhile(String q, List<Map<String, dynamic>> tools, String reply, Future<void> Function() during) {
      h.llm.enqueueToolCalls(tools);
      h.llm.responder = (_) async {
        await during();
        return parseChatResponse(FakeLlmClient.textResponse(reply));
      };
      return h.service.ask(q).answer;
    }

    AskTurnRecord plain(String q, {int? personId}) => AskTurnRecord(
        conversationId: 'c', question: q, createdAt: 1, personId: personId, answer: const AskTurnAnswer(status: AskTurnStatus.noAnswer));

    test('finding 2: a deleted turn id is never given to a new turn, so a late Retry cannot touch it', () {
      final d = h.demo;
      final old = history.add(plain('Ramesh?', personId: d.ramesh))!;
      history.delete(old);
      final fresh = history.add(plain('Sunil?', personId: d.sunil))!;
      expect(fresh, isNot(old));
      h.mdb.db.execute('DELETE FROM person WHERE id = ?', [d.ramesh]);
      expect(history.updateAnswer(old, const AskTurnAnswer(status: AskTurnStatus.noAnswer), personId: d.ramesh, isSample: false),
          AskUpdate.missing);
      expect(history.conversation('c').map((t) => t.question), ['Sunil?']);
    });

    test('finding 4: a sentence citing only a made-up id goes when a cited row is gone', () async {
      final d = h.demo;
      final a = await askWhile(
        'What is owed?',
        [
          {'name': 'get_promises', 'args': {'status': 'any'}},
        ],
        'Ramesh will deliver 20 boxes [[p:${d.pTileDelivery}]]. Ramesh offered free loading [[p:999999]]. '
            'You owe Sunil 800 rupees [[p:${d.pPlumberPay}]].',
        () async => lifecycle().markPrivate(d.ramesh),
      );
      expect(a.text, isNot(contains('loading')));
      expect(a.text, contains('Sunil'));
    });

    test('finding 4: a message whose number changed while the agent ran is not offered', () async {
      final d = h.demo;
      final a = await askWhile(
        'Text Sunil',
        [
          {'name': 'get_promises', 'args': {'owed_by': 'user'}},
          {'name': 'draft_message', 'args': {'person_id': d.sunil, 'channel': 'sms', 'body_en': 'Paying today'}},
        ],
        'You owe Sunil 800 rupees [[p:${d.pPlumberPay}]].',
        () async => h.mdb.db.execute("UPDATE person_phone SET e164 = '+919800000099' WHERE person_id = ?", [d.sunil]),
      );
      expect(a.outcome, AskOutcome.answered);
      expect(a.drafts, isEmpty);
    });

    test('finding 4: source cards found before an erase are not shown after it', () async {
      final d = h.demo;
      final a = await askWhile(
        'tile quote?',
        [
          {'name': 'search_calls', 'args': {'query': 'tiles quote price'}},
        ],
        'Nothing to cite.',
        () async => lifecycle().deletePerson(d.ramesh),
      );
      expect(a.outcome, AskOutcome.notFound);
      expect(a.sources.where((s) => s.personId == d.ramesh), isEmpty);
    });

    test('finding 4: reads in one snapshot do not see another engine\'s delete', () {
      final dir = Directory.systemTemp.createTempSync('cs_snap');
      addTearDown(() => dir.deleteSync(recursive: true));
      final a = MemoryDatabase.open('${dir.path}/m.db', requireCipher: false);
      final b = MemoryDatabase.open('${dir.path}/m.db', requireCipher: false);
      addTearDown(a.close);
      addTearDown(b.close);
      a.db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
      int count() => a.db.select('SELECT count(*) AS n FROM person').first['n'] as int;
      final seen = readSnapshot(a, () {
        final first = count();
        b.db.execute('DELETE FROM person WHERE id = 1');
        return (first, count());
      });
      expect(seen, (1, 1));
      expect(count(), 0);
    });

    test('finding 5: rows a read cannot decode are damage, and never block resuming', () async {
      history.add(const AskTurnRecord(
          conversationId: 'ok', question: 'older', createdAt: 100, answer: AskTurnAnswer(status: AskTurnStatus.noAnswer)));
      h.mdb.db.execute('PRAGMA ignore_check_constraints = ON');
      h.mdb.db.execute("INSERT INTO ask_turn(conversation_id, question, created_at, status, steps_json) "
          "VALUES ('bad', 'inf', 200, 'no_answer', '[{\"ms\": 1e309}]')");
      h.mdb.db.execute("INSERT INTO ask_turn(conversation_id, question, created_at, status) VALUES ('bad', 'odd', 201, 'oops')");
      h.mdb.db.execute('PRAGMA ignore_check_constraints = OFF');
      expect(history.conversations().map((c) => c.id), ['ok']);
      expect(history.resumable(nowMs: 300)?.map((t) => t.question), ['older']);
      expect(history.resumable(nowMs: 100 + const Duration(minutes: 11).inMilliseconds), isNull);
      await lifecycle().deletePerson(h.demo.sunil);
      expect(history.count(), 1);
    });

    test('finding 8: markers past brackets, digits after a period, and an abbreviation before a number', () {
      String keep(String s, Set<String> live) => AskHistory.keepLiveClaims(s, citedKeys(s).toSet(), live);
      expect(keep('(Friday [[p:1]]). 20 boxes are included [[p:2]].', {'p:2'}), '20 boxes are included.');
      expect(keep('See [No]. 4 for details [[p:1]]. Other [[p:2]].', {'p:1'}), 'See [No]. 4 for details.');
      expect(keep('He quoted Rs. [[p:1]] 500. Other [[p:2]].', {'p:1'}), 'He quoted Rs. 500.');
      expect(keep('Ramesh called [[p:1]] on Friday. 20 boxes are included. Other [[p:2]].', {'p:1'}),
          'Ramesh called on Friday.');
      expect(keep('It came on 3 Dec. 2026 [[p:1]]. Other [[p:2]].', {'p:1'}), 'It came on 3 Dec. 2026.');
    });

    test('finding 10: the Guard deleting a Private live call counts as an erase', () {
      final store = MemoryStore(h.mdb, gate: PrivateGate.withKey(h.mdb, Uint8List(32)));
      final brain = BrainStore(store);
      final epoch = history.eraseEpoch();
      final one = brain.open('t1', '+919800000071', CallDirection.incoming, 1000, null, false)!;
      brain.discard(one);
      expect(history.eraseEpoch(), epoch + 1);
      brain.discard(one);
      expect(history.eraseEpoch(), epoch + 1, reason: 'nothing deleted the second time');
      brain.open('t2', '+919800000072', CallDirection.incoming, 2000, null, false)!;
      store.gate.addNumbers(['+919800000072']);
      brain.recover(3000, phoneActive: false);
      expect(history.eraseEpoch(), epoch + 2);
    });
  });
}

/// Memory changes between [check] and [liveText]: the row is gone by the
/// second read.
class _RacyHistory extends AskHistory {
  _RacyHistory(super.m);
  @override
  AskEvidence check(AskTurnRecord r) => AskEvidence.live;
  @override
  Map<String, String> liveText({Iterable<int> passages = const [], Iterable<int> notes = const []}) => const {};
}

/// Memory changes between [check] and [liveText]: the row says other words
/// by the second read.
class _EditedHistory extends AskHistory {
  _EditedHistory(super.m);
  @override
  Map<String, String> liveText({Iterable<int> passages = const [], Iterable<int> notes = const []}) =>
      {for (final id in passages) 'p:$id': 'Kal milte hain.'};
}
