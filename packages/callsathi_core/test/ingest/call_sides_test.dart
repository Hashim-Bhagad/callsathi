// Two voices on separate sides of a call name the speakers of its text.
import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// 50 ms with each side at a steady level: (mix, caller).
(Uint8List, Uint8List) frame({int user = 0, int other = 0}) => (
  Uint8List.sublistView(Int16List(800)..fillRange(0, 800, user + other)),
  Uint8List.sublistView(Int16List(800)..fillRange(0, 800, other)),
);

SttTurn turn(String? id, int start, int end) => SttTurn(speakerId: id, startMs: start, endMs: end, text: '$start');

/// [standardTurns] with the User first, then in turn.
final standardSides = CallSides([
  for (final (i, t) in standardTurns.indexed) (startMs: t.startMs + 100, endMs: t.endMs - 100, user: i.isEven),
]);

void main() {
  group('who is louder', () {
    List<SideSpan> spans(List<({int user, int other})> frames) {
      final sides = CallSides();
      for (final (i, f) in frames.indexed) {
        final (mix, caller) = frame(user: f.user, other: f.other);
        sides.add(i * 50, mix, caller);
      }
      return sides.spans;
    }

    test('one side clearly louder, and nothing while quiet or both talk', () {
      expect(
        spans([
          (user: 3000, other: 0),
          (user: 3000, other: 200),
          (user: 40, other: 100),
          (user: 2000, other: 2500),
          (user: 100, other: 4000),
        ]),
        [(startMs: 0, endMs: 100, user: true), (startMs: 200, endMs: 250, user: false)],
      );
    });

    test('a short pause joins, a long one does not', () {
      const talk = (user: 0, other: 3000), quiet = (user: 0, other: 0);
      expect(spans([talk, quiet, quiet, quiet, quiet, talk]), [(startMs: 0, endMs: 300, user: false)]);
      expect(spans([talk, quiet, quiet, quiet, quiet, quiet, talk]), hasLength(2));
    });

    test('survives being stored', () {
      expect(CallSides.decode(standardSides.encode()).spans, standardSides.spans);
      expect(CallSides.decode('[]').spans, isEmpty);
    });
  });

  group('naming', () {
    final sides = CallSides([
      (startMs: 0, endMs: 2000, user: true),
      (startMs: 2500, endMs: 5000, user: false),
      (startMs: 6000, endMs: 8000, user: true),
    ]);
    List<String?>? names(List<SttTurn> turns) => sides.name(turns)?.map((t) => t.speakerId).toList();

    test('each line goes to the side that spoke, whatever speech-to-text called it', () {
      expect(names([turn('1', 0, 2000), turn('2', 2500, 5000), turn('2', 6000, 8000)]), ['user', 'other', 'user']);
      expect(names([turn(null, 0, 2000), turn('3', 2600, 4000)]), ['user', 'other']);
    });

    test('a line too short or too mixed to tell follows its speaker', () {
      expect(names([turn('1', 0, 2000), turn('2', 2500, 5000), turn('2', 5100, 5300)]), ['user', 'other', 'other']);
      expect(names([turn('1', 0, 2000), turn('2', 2500, 5000), turn('1', 4000, 7000)]), ['user', 'other', 'user']);
    });

    test('one line that cannot be told: no names at all', () {
      expect(names([turn('1', 0, 2000), turn('2', 5100, 5900)]), isNull);
      expect(names([turn(null, 0, 0)]), isNull);
    });
  });

  group('after the call', () {
    Future<(Harness, int)> call({bool dialer = false, Map<String, dynamic>? digest, int digests = 1}) async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60, speakerOnS: 60, tempWav: '/tmp/live.wav'))!;
      if (dialer) h.dialerFile();
      h.m.setMeta(callSidesKey(id), standardSides.encode());
      for (var i = 0; i < digests; i++) {
        h.llm.enqueueJson(digest ?? standardDigest(userSpeakerId: 'user', speakerConfidence: 1));
      }
      await h.runUntilIdle();
      expect(h.m.getMeta(callSidesKey(id)), isNull);
      return (h, id);
    }

    List<String> speakers(Harness h, int id) => [for (final t in h.store.calls.turns(id)) t.speaker];

    test('the text says who is who, and the model is told instead of asked', () async {
      final (h, id) = await call();
      expect(speakers(h, id), ['user', 'other', 'user', 'other']);
      expect((h.call(id).userSpeakerId, h.call(id).speakerConfidence), ('user', 1.0));
      expect(h.store.calls.detail(id)!.offerSwapSpeakers, isFalse);
      final request = h.llm.requests.single;
      expect(request.messages.first['content'], contains('Speaker id "user" is the User'));
      expect(jsonEncode(request.jsonSchema), contains('"enum":["user"]'));
    });

    test('a model that is unsure, or says the opposite, changes nothing', () async {
      for (final (id, confidence) in [('unknown', 0.2), ('user', 0.2), ('other', 0.9)]) {
        final (h, callId) = await call(digest: standardDigest(userSpeakerId: id, speakerConfidence: confidence));
        expect(speakers(h, callId), ['user', 'other', 'user', 'other'], reason: id);
        expect(h.call(callId).speakerConfidence, 1.0);
      }
    });

    test('no digest at all: the names stay', () async {
      final (h, id) = await call(digest: {'wrong': true}, digests: 2);
      expect(h.call(id).ingestState, IngestState.needsReprocessing);
      expect(speakers(h, id), ['user', 'other', 'user', 'other']);
      expect(h.call(id).userSpeakerId, 'user');
    });

    test('Swap speakers still turns them round, and a reprocess keeps that', () async {
      final (h, id) = await call();
      h.store.promises.swapSpeakers(id);
      h.llm.enqueueJson(standardDigest(userSpeakerId: 'other', speakerConfidence: 1));
      h.pipeline.reprocess(id);
      await h.runUntilIdle();
      expect(speakers(h, id), ['other', 'user', 'other', 'user']);
    });

    test("a dialer recording does not use them: it starts at another moment", () async {
      final (h, id) = await call(dialer: true, digest: standardDigest(userSpeakerId: '1'));
      expect(h.call(id).audioSource, AudioSource.dialer);
      expect(h.call(id).userSpeakerId, '1');
      expect(speakers(h, id), ['other', 'user', 'other', 'user']);
    });
  });

  group('Did you say this?', () {
    /// A call whose sides nobody knows. [userSecond]: the User is really on
    /// the second side, as [standardSides] is written.
    Future<(Harness, int)> call({bool userSecond = true, String guess = '0', double confidence = 0.9, bool dialer = false}) async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60, speakerOnS: 60, tempWav: '/tmp/live.wav'))!;
      if (dialer) h.dialerFile();
      h.m.setMeta(unsureSidesKey(id), (userSecond ? standardSides : standardSides.turned()).encode());
      h.llm.enqueueJson(standardDigest(userSpeakerId: guess, speakerConfidence: confidence));
      expect(SideQuestions(h.store).forCall(id), isNull, reason: 'no text yet');
      await h.runUntilIdle();
      return (h, id);
    }

    List<String> speakers(Harness h, int id) => [for (final t in h.store.calls.turns(id)) t.speaker];
    List<OwedBy> owed(Harness h, int id) => [for (final p in h.store.promises.forCall(id)) p.owedBy];
    const right = ['user', 'other', 'user', 'other'];

    test('asks about a line the names say is probably the User', () async {
      final (h, id) = await call();
      final q = SideQuestions(h.store).forCall(id)!;
      expect((q.text, q.onSecond), (standardTurns[2].text, true));
    });

    test('the answer gives the side, whichever line and side it was', () async {
      for (final userSecond in [true, false]) {
        for (final guess in ['0', '1']) {
          final (h, id) = await call(userSecond: userSecond, guess: guess);
          final ask = SideQuestions(h.store), q = ask.forCall(id)!;
          // Speaker 0 is really the User; guess 1 asks about the other voice.
          final a = ask.answer(q, saidByUser: guess == '0');
          expect(a.otherIsFirst, userSecond);
          expect(speakers(h, id), right);
          expect(h.call(id).userSpeakerId, '0');
          expect(ask.forCall(id), isNull);
        }
      }
    });

    test('a wrong guess: Promises follow the answer, and Undo puts all back', () async {
      final (h, id) = await call(guess: '1');
      final before = [...speakers(h, id), ...owed(h, id)];
      final ask = SideQuestions(h.store), q = ask.forCall(id)!;
      final a = ask.answer(q, saidByUser: false);
      expect(owed(h, id), [for (final o in before.whereType<OwedBy>()) o == OwedBy.user ? OwedBy.other : OwedBy.user]);
      ask.undo(a);
      expect([...speakers(h, id), ...owed(h, id)], before);
      expect(ask.forCall(id), q);
    });

    test('an unsure guess that was right keeps who owes what', () async {
      final (h, id) = await call(confidence: 0.4);
      expect(speakers(h, id), everyElement('unknown'));
      final before = owed(h, id);
      final ask = SideQuestions(h.store), q = ask.forCall(id)!;
      ask.answer(q, saidByUser: standardTurns.indexWhere((t) => t.text == q.text).isEven);
      expect([...speakers(h, id), ...owed(h, id)], [...right, ...before]);
      expect(h.call(id).speakerConfidence, 1.0);
    });

    test('one answer settles a call whose text is still to come', () async {
      final (h, id) = await call();
      final later = (await h.hangUp(durationS: 60, speakerOnS: 60, tempWav: '/tmp/later.wav'))!;
      h.m.setMeta(unsureSidesKey(later), standardSides.encode());
      final ask = SideQuestions(h.store);
      ask.answer(ask.forCall(id)!, saidByUser: true);
      expect(CallSides.decode(h.m.getMeta(callSidesKey(later))!).spans, standardSides.spans);
      h.llm.enqueueJson(standardDigest(userSpeakerId: 'user', speakerConfidence: 1));
      await h.runUntilIdle();
      expect(speakers(h, later), right);
    });

    test('not asked: the text is from a dialer recording, both talked at once, or Not sure', () async {
      final (d, dialer) = await call(dialer: true);
      expect(SideQuestions(d.store).forCall(dialer), isNull);
      final (h, id) = await call();
      final ask = SideQuestions(h.store), stored = h.m.getMeta(unsureSidesKey(id));
      h.m.setMeta(
        unsureSidesKey(id),
        CallSides([
          for (final t in standardTurns) ...[
            (startMs: t.startMs, endMs: t.startMs + 1200, user: true),
            (startMs: t.startMs + 1200, endMs: t.endMs, user: false),
          ],
        ]).encode(),
      );
      expect(ask.forCall(id), isNull);
      h.m.setMeta(unsureSidesKey(id), stored);
      ask.skip(id);
      expect(ask.forCall(id), isNull);
    });
  });
}
