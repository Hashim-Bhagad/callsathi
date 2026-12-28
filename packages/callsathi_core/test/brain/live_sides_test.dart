// Who is speaking, live: the two sides of the call label each finished line,
// and a tip, a changed rate or a scam word follows the label. Not sure means
// exactly what the app did before.
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:test/test.dart';

import '../trust/helpers.dart' show Harness, bytesOf, speech;
import 'script.dart';

Uint8List _sum(Uint8List a, Uint8List b) {
  final out = ByteData(a.length), x = ByteData.sublistView(a), y = ByteData.sublistView(b);
  for (var i = 0; i < a.length; i += 2) {
    out.setInt16(i, (x.getInt16(i, Endian.little) + y.getInt16(i, Endian.little)).clamp(-32768, 32767), Endian.little);
  }
  return out.buffer.asUint8List();
}

void main() {
  // 100 ms chunks.
  final silent = Uint8List(3200), voice = bytesOf(speech(1600)), voice2 = bytesOf(speech(1600, seed: 9));
  final quiet = bytesOf(speech(1600, amp: 0.02));

  group('LiveSides', () {
    late LiveSides s;
    setUp(() => s = LiveSides());
    void run(double seconds, {Uint8List? user, Uint8List? them, bool known = true}) {
      for (var i = 0; i < seconds * 10; i++) {
        s.add(_sum(user ?? silent, them ?? silent), them ?? silent, known: known);
      }
    }

    test('voices taking turns', () {
      run(3, user: voice);
      run(1);
      run(3, them: voice);
      expect([s.who(0, 3), s.onlyUser(0, 2.5)], [LiveSpeaker.user, true]);
      expect([s.who(4, 7), s.onlyUser(4, 7)], [LiveSpeaker.them, false]);
      expect(s.who(3.1, 3.9), LiveSpeaker.unsure, reason: 'nobody spoke');
    });

    test('one line with both voices is not sure', () {
      run(2, user: voice);
      run(2, them: voice);
      expect(s.who(0, 4), LiveSpeaker.unsure);
    });

    test('three words of theirs inside the User\'s long line: never only the User', () {
      run(3, user: voice);
      run(.5, them: voice);
      run(3, user: voice);
      expect(s.who(0, 6.5), LiveSpeaker.user);
      expect(s.onlyUser(0, 6.5), isFalse);
    });

    test('them talking quietly under the User: never only the User', () {
      run(3, user: voice, them: quiet);
      expect(s.who(0, 3), LiveSpeaker.user);
      expect(s.onlyUser(0, 3), isFalse);
    });

    test('them just before or after the line counts, as its times can be off', () {
      run(1, them: voice);
      run(.2);
      run(3, user: voice);
      expect(s.who(1.2, 4), LiveSpeaker.user);
      expect(s.onlyUser(1.2, 4), isFalse);
    });

    test('the mic alone, or sides nobody has learned: not sure', () {
      for (var i = 0; i < 30; i++) {
        s.add(voice, null, known: true);
      }
      expect([s.who(0, 3), s.onlyUser(0, 3)], [LiveSpeaker.unsure, false]);
      run(3, user: voice, known: false);
      expect(s.who(3, 6), LiveSpeaker.unsure);
      run(3, user: voice);
      expect(s.who(6, 9), LiveSpeaker.user, reason: 'known from here on');
      expect(s.who(4, 9), LiveSpeaker.unsure);
    });

    test('a new connection starts its times at zero', () {
      run(5, user: voice);
      s.reset();
      run(2, them: voice);
      expect(s.who(0, 2), LiveSpeaker.them);
      expect(s.who(3, 5), LiveSpeaker.unsure);
    });

    test('a long call keeps only the last two minutes', () {
      for (var i = 0; i < 100; i++) {
        run(2, user: voice);
        run(2, them: voice2);
      }
      expect(s.who(396, 398), LiveSpeaker.user);
      expect(s.who(398, 400), LiveSpeaker.them);
      expect(s.who(4, 6), LiveSpeaker.unsure);
    });
  });

  group('in the call', () {
    late Script h;
    late MemoryLog log;
    final assists = <LiveAssist>[];
    setUp(() async {
      h = Script()..brainLog = log = MemoryLog();
      await h.init();
      assists.clear();
      h.brain.assists.listen(assists.add);
    });
    tearDown(() => h.close());

    var clock = 0.0;
    Future<void> start() async {
      await h.active();
      h.sockets.last.setConnected(true);
      await flush();
      clock = 0;
    }

    /// 2 s of one side, and the line that comes back for it.
    Future<void> say(String text, {bool user = false, bool known = true}) async {
      for (var i = 0; i < 20; i++) {
        h.brain.onPcm(voice,
            caller: user ? silent : voice, sidesKnown: known, token: h.brain.token!, audioEpoch: h.brain.audioEpoch!, capturedAtMs: h.now);
        await h.advance(100);
      }
      h.sockets.last.emitFinal(text, startS: clock, endS: clock + 2);
      clock += 2;
      // A breath, so the other voice is not next to this line.
      for (var i = 0; i < 10; i++) {
        h.brain.onPcm(silent, caller: silent, sidesKnown: known, token: h.brain.token!, audioEpoch: h.brain.audioEpoch!, capturedAtMs: h.now);
        await h.advance(100);
      }
      clock += 1;
      await h.advance(CallBrain.assistDebounceMs);
    }

    List<AssistSource> tips() => [
      for (final a in assists)
        if (a.kind == LiveAssistKind.tip) a.answer!.source,
    ];

    void slips() {
      final p = h.store.people.ensureForNumber(first);
      for (var i = 0; i < 4; i++) {
        final call = h.store.calls.insertCall(personId: p, sourceKey: 's$i', e164: first, direction: CallDirection.incoming,
            startedAtMs: h.now - 22 * 86400000, endedAtMs: h.now - 22 * 86400000 + 60000, durationS: 60, ingestState: IngestState.indexed);
        h.db.db.execute("INSERT INTO promise(call_id,person_id,owed_by,what,due_at,status,confidence,extraction_key) VALUES (?,?,'other','Send it',?,'done',0.9,?)",
            [call, p, h.now - 20 * 86400000, 'd$i']);
        recordOutcome(h.db, h.db.db.lastInsertRowId, late: 3, nowMs: h.now);
      }
    }

    void busyFriday() {
      final p = h.store.people.ensureForNumber(second);
      final call = h.store.calls.insertCall(personId: p, sourceKey: 'busy', e164: second, direction: CallDirection.incoming,
          startedAtMs: h.now - 86400000, endedAtMs: h.now - 86400000 + 60000, durationS: 60, ingestState: IngestState.indexed);
      h.db.db.execute("INSERT INTO promise(call_id,person_id,owed_by,what,due_at,confidence,extraction_key) VALUES (?,?,'user','Send the drawings',?,0.9,'u1')",
          [call, p, endOfIstDayMs(resolveDuePhrase('friday', h.now)!)]);
    }

    test('their day: their track record. My day: what I already promised', () async {
      slips();
      busyFriday();
      await start();
      await say('Friday tak bhej dunga', user: true);
      expect(tips(), [AssistSource.busy]);
      await h.advance(30000);
      await say('main Friday tak bhej dunga');
      expect(tips(), [AssistSource.busy, AssistSource.word]);
    });

    test('they promise a day the User is busy: not the User\'s problem', () async {
      busyFriday();
      await start();
      await say('Friday tak bhej dunga');
      expect(tips(), isEmpty);
    });

    test('sides not known: as before, whoever said it', () async {
      busyFriday();
      await start();
      await say('Friday tak bhej dunga', known: false);
      expect(tips(), [AssistSource.busy]);
    });

    test('a changed rate only when they say it', () async {
      final p = h.store.people.ensureForNumber(first);
      final call = h.store.calls.insertCall(personId: p, sourceKey: 'old', e164: first, direction: CallDirection.incoming,
          startedAtMs: h.now - 86400000, endedAtMs: h.now - 86400000 + 60000, durationS: 60, ingestState: IngestState.indexed);
      h.db.db.execute("INSERT INTO turn(call_id,idx,speaker,t_start_ms,t_end_ms,text_original) VALUES (?,0,'other',0,1500,'Steel ka rate 60 rupaye kilo hai')", [call]);
      h.db.db.execute('INSERT INTO passage(call_id,person_id,idx,turn_from,turn_to,t_start_ms,t_end_ms,text_original,rewrite_en,keywords_en) '
          "VALUES (?,?,0,0,0,0,1500,'Steel ka rate 60 rupaye kilo hai','Steel is ₹60 per kg.','steel rate')", [call, p]);
      final passage = h.db.db.lastInsertRowId;
      for (final (kind, raw, value, unit) in [('amount', '60 rupaye kilo', 6000, 'paise'), ('item', 'steel', null, null)]) {
        h.db.db.execute('INSERT INTO entity(passage_id,call_id,turn_idx,kind,raw_text,value_num,unit) VALUES (?,?,0,?,?,?,?)',
            [passage, call, kind, raw, value, unit]);
      }
      await start();
      List<int?> changed() => [
        for (final a in assists)
          if (a.kind == LiveAssistKind.quote) a.changedQuote?.amountPaise,
      ];
      await say('Steel ka rate 55 rupaye kilo kar do', user: true);
      expect(changed(), isEmpty);
      await say('Steel ka rate 65 rupaye kilo hai');
      expect(changed(), [6000]);
    });

    test('after a reconnect the label follows the new connection', () async {
      busyFriday();
      await start();
      await say('haan ji', user: true);
      await say('theek hai', user: true);
      h.sockets.last.setConnected(false);
      await flush();
      h.sockets.last.setConnected(true);
      await flush();
      clock = 0;
      await say('Friday tak bhej dunga');
      expect(tips(), isEmpty, reason: 'they said it, at 0 s of this connection');
    });

    test('the User\'s own words about an OTP do not warn when the check leaves them out', () async {
      await start();
      h.llm.enqueueJson(Harness.answer());
      await say(request, user: true);
      expect(h.llm.requests, isNotEmpty, reason: 'the check is still asked');
      expect(h.states.last.level.rank, lessThan(y.rank));
    });

    test('the same words from them, or from nobody known, still warn', () async {
      for (final known in [true, false]) {
        await start();
        h.llm.enqueueJson(Harness.answer());
        await say(request, known: known, user: !known);
        expect(h.states.last.level.rank, greaterThanOrEqualTo(y.rank), reason: 'known $known');
        h.hang();
        await h.advance(1000);
      }
    });

    test('a wrong label cannot hide a scam: the check says they said it', () async {
      await start();
      h.llm.enqueueJson(answer());
      await say(request, user: true);
      expect(h.states.last.level, r);
    });

    test('one line in the log says how sure it was', () async {
      await start();
      await say('haan ji', user: true);
      await say('theek hai');
      await say('achha', known: false);
      h.hang();
      await flush();
      expect(log.lines.where((l) => l.contains('live lines: them 1, user 1, unsure 1')), hasLength(1));
    });
  });
}
