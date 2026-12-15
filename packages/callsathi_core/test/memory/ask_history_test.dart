import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi_core/ask.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../agent/agent_test.dart' show Harness;

/// Ask history (schema v5): stored turns, the 500 cap, privacy deletion,
/// stale evidence on display, and restoring a session after a restart.
void main() {
  group('schema v5', () {
    test('a fresh Memory has the ask_turn table at the latest version', () {
      final m = MemoryDatabase.inMemory();
      addTearDown(m.close);
      expect(m.schemaVersion, latestSchemaVersion);
      expect(latestSchemaVersion, 5);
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
      raw.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
      raw.execute("INSERT INTO call(id, person_id, source_key, e164, direction, started_at) VALUES (1, 1, 'k', '+919800000002', 'in', 1000)");
      raw.execute('INSERT INTO passage(id, call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original) '
          "VALUES (5, 1, 1, 0, 0, 1, 0, 1000, 'dakiya aaya')");
      raw.close();

      final m = MemoryDatabase.open(path, requireCipher: false);
      addTearDown(m.close);
      expect(m.schemaVersion, 5);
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
      expect(h.updateAnswer(id, const AskTurnAnswer(status: AskTurnStatus.noAnswer, answerText: 'x')), isTrue);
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
}
