// After-call speed: lanes, the long-call digest in parts, smarter retries and
// the live text kept at hang-up.
import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'harness.dart';

/// A long call: [minutes] of 8-second turns with 2-second gaps, two
/// speakers, about 150 characters a turn. Turns in [promiseAt] hold the
/// same Promise, said again.
List<SttTurn> longCall({int minutes = 12, Set<int> promiseAt = const {}}) => [
      for (var i = 0; i < minutes * 6; i++)
        SttTurn(
          speakerId: i.isEven ? '0' : '1',
          startMs: i * 10000,
          endMs: i * 10000 + 8000,
          text: promiseAt.contains(i)
              ? 'Main kal tak samples bhej dunga, pakka. Aap dekh lena aur bata dena kaisa laga, phir order ki baat karenge.'
              : 'Haan ji, maal ki baat chal rahi thi, quality achhi honi chahiye aur packing bhi theek se karna, '
                  'warna dikkat hogi.',
        ),
    ];

bool _isMerge(LlmRequest r) => (r.jsonSchema?['properties'] as Map?)?.containsKey('passages') == false;

ChatResult _answer(Map<String, dynamic> j) =>
    ChatResult(message: {'role': 'assistant', 'content': jsonEncode(j)}, toolCalls: const [], content: jsonEncode(j));

/// A valid digest answer for whatever turns and Passages [r] carries.
ChatResult digestAnswer(LlmRequest r, {String speaker = '0', double confidence = 0.9}) {
  if (_isMerge(r)) {
    return _answer({
      'summary_en': ['Whole call: line one.', 'Whole call: line two.', 'Whole call: line three.'],
      'recap_draft': null,
    });
  }
  final body = jsonDecode(r.messages.last['content'] as String) as Map<String, dynamic>;
  final turns = [for (final t in body['turns'] as List) t as Map<String, dynamic>];
  final text = {for (final t in turns) t['idx'] as int: t['text'] as String};
  return _answer({
    'user_speaker_id': speaker,
    'speaker_confidence': confidence,
    'summary_en': ['Part line one.', 'Part line two.', 'Part line three.'],
    'passages': [
      for (final p in body['passages'] as List)
        {
          'id': p['id'],
          'rewrite_en': [for (var i = p['turn_from'] as int; i <= (p['turn_to'] as int); i++) text[i]].join(' '),
          'keywords_en': ['goods'],
        },
    ],
    'entities': <Object>[],
    'promises': [
      for (final t in turns)
        if ((t['text'] as String).contains('samples'))
          {
            'owed_by': 'user',
            'what': 'Send the samples',
            'amount_paise': null,
            'due_date': null,
            'due_phrase': null,
            'turn_idx': t['idx'],
            'confidence': 0.9,
          },
    ],
    'other_party': {'name_said': null, 'role': 'trader', 'org': null, 'evidence_turn_idx': null, 'confidence': 0.6},
    'recap_draft': null,
    'scam_signals': <Object>[],
  });
}

DigestInput inputFor(List<SttTurn> turns) {
  final chunks = chunkTurns([
    for (final (i, t) in turns.indexed) ChunkTurn(idx: i, startMs: t.startMs, endMs: t.endMs, text: t.text, speakerId: t.speakerId),
  ]);
  return DigestInput(
    callStartMs: 1765000000000,
    direction: CallDirection.outgoing,
    turns: [
      for (final (i, t) in turns.indexed)
        DigestTurn(idx: i, speakerId: t.speakerId, startMs: t.startMs, endMs: t.endMs, text: t.text),
    ],
    chunks: chunks,
  );
}

Set<int> passageIds(LlmRequest r) => {
      for (final p in (jsonDecode(r.messages.last['content'] as String) as Map)['passages'] as List) p['id'] as int,
    };

void main() {
  group('long-call digest in parts', () {
    test('a short call is still one request, on the main model', () async {
      final llm = FakeLlmClient(responder: digestAnswer);
      final input = inputFor(longCall(minutes: 1));
      final r = await DigestRunner(llm).run(input);
      expect(r, isA<DigestOk>());
      expect(llm.requests, hasLength(1));
      expect(llm.requests.single.model, FireworksModels.deepseekFlash);
      expect(llm.requests.single.messages.first['content'], isNot(contains('part 1 of')));
    });

    test('a 12-minute call is digested in parts, at most 3 at a time, and merged into one valid digest', () async {
      var inFlight = 0, most = 0;
      final llm = FakeLlmClient(responder: (r) async {
        inFlight++;
        most = inFlight > most ? inFlight : most;
        await Future<void>.delayed(const Duration(milliseconds: 5));
        inFlight--;
        return digestAnswer(r);
      });
      final input = inputFor(longCall(promiseAt: {3, 60}));
      final runner = DigestRunner(llm);
      final parts = DigestRunner.split(input, runner.planFor(0));
      expect(parts.length, greaterThan(3));

      final r = await runner.run(input);
      expect(r, isA<DigestOk>());
      final out = (r as DigestOk).output;
      // One request per part, then one small merge request.
      expect(llm.requests.where((q) => !_isMerge(q)), hasLength(parts.length));
      expect(llm.requests.where(_isMerge), hasLength(1));
      expect(most, inInclusiveRange(2, 3));
      // Each part says where it sits in the call.
      expect(llm.requests.first.messages.first['content'], contains('part 1 of ${parts.length}'));
      // Every Passage exactly once, in order; turn idx all real.
      expect([for (final p in out.passages) p.id], [for (final c in input.chunks) c.idx]);
      // The Promise said in two parts is kept once, at its first turn.
      expect(out.promises, hasLength(1));
      expect(out.promises.single.turnIdx, 3);
      expect(out.summary, ['Whole call: line one.', 'Whole call: line two.', 'Whole call: line three.']);
      expect(out.userSpeakerId, '0');
      // Each request stays small: well under the part budget plus one Passage.
      for (final q in llm.requests.where((q) => !_isMerge(q))) {
        final chars = [
          for (final t in (jsonDecode(q.messages.last['content'] as String) as Map)['turns'] as List) (t['text'] as String).length,
        ].fold(0, (a, b) => a + b);
        expect(chars, lessThan(runner.partChars + 1000));
      }
    });

    test('a merge answer with a wrongly typed summary keeps the parts, joined', () async {
      final llm = FakeLlmClient(
        responder: (r) => _isMerge(r) ? _answer({'summary_en': 'One line.', 'recap_draft': null}) : digestAnswer(r),
      );
      final r = await DigestRunner(llm).run(inputFor(longCall()));
      expect(llm.requests.where(_isMerge), hasLength(1));
      final out = (r as DigestOk).output;
      expect(out.summary.first, 'Part line one.');
      expect(out.summary.last, 'Part line three.');
      expect(out.recapDraft, isNull);
    });

    test('a part that times out is tried again at once, in halves, on the other model', () async {
      final input = inputFor(longCall());
      final runner = DigestRunner(FakeLlmClient());
      final second = DigestRunner.split(input, runner.planFor(0))[1].map((c) => c.idx).toSet();
      var failed = false;
      final llm = FakeLlmClient(responder: (r) {
        if (!failed && !_isMerge(r) && passageIds(r).containsAll(second)) {
          failed = true;
          throw ApiTimeout('chat');
        }
        return digestAnswer(r);
      });
      final r = await DigestRunner(llm).run(input);
      expect(r, isA<DigestOk>());
      final retried = llm.requests.where((q) => q.model == FireworksModels.glmFlash).toList();
      expect(retried, hasLength(2));
      expect({for (final q in retried) ...passageIds(q)}, second);
      expect([for (final p in (r as DigestOk).output.passages) p.id], [for (final c in input.chunks) c.idx]);
    });

    test('a part that fails twice stops the digest with the error, for the job queue to retry', () async {
      final llm = FakeLlmClient(responder: (r) => _isMerge(r) ? digestAnswer(r) : throw ApiTimeout('chat'));
      await expectLater(DigestRunner(llm).run(inputFor(longCall())), throwsA(isA<ApiTimeout>()));
    });

    test('after a timeout the next try uses smaller parts and the other model; then the main one again', () {
      final runner = DigestRunner(FakeLlmClient());
      final first = runner.planFor(0), second = runner.planFor(1), third = runner.planFor(2);
      expect(first.model, FireworksModels.deepseekFlash);
      expect(second.model, FireworksModels.glmFlash);
      expect(third.model, FireworksModels.deepseekFlash);
      expect(second.partChars, first.partChars ~/ 2);
      expect(third.partChars, lessThan(second.partChars));
      expect(third.partChars, greaterThanOrEqualTo(DigestRunner.minPartChars));
      expect(runner.planFor(20).partChars, DigestRunner.minPartChars);
      // A smaller part gets a shorter timeout.
      expect(runner.timeoutFor(700), lessThan(runner.timeoutFor(2500)));
      expect(runner.timeoutFor(100000), const Duration(minutes: 2));
    });

    test('parts that name different speakers as the User give "unknown"; a weak dissent is outvoted', () {
      DigestOutput out(String spk, double c) => DigestOutput(
            userSpeakerId: spk,
            speakerConfidence: c,
            summary: const ['a', 'b', 'c'],
            passages: const [],
            entities: const [],
            promises: const [],
            otherParty: null,
            recapDraft: null,
            scamSignals: const [],
          );
      final input = inputFor(longCall(minutes: 1));
      expect(DigestRunner.mergeSpeaker(input, [out('0', 0.9), out('1', 0.8)]), ('unknown', 0.0));
      expect(DigestRunner.mergeSpeaker(input, [out('0', 0.9), out('1', 0.3), out('unknown', 0)]), ('0', 0.9));
      expect(DigestRunner.mergeSpeaker(input, [out('unknown', 0), out('unknown', 0)]), ('unknown', 0.0));
    });

    test('a long call goes through the pipeline in parts and is indexed with every Passage', () async {
      final h = Harness();
      h.llm.responder = digestAnswer;
      final turns = longCall(promiseAt: {3, 60});
      final id = await h.ingest(turns: turns, digests: const [], durationS: 12 * 60);
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(h.count('passage', 'call_id = $id'), inputFor(turns).chunks.length);
      expect(h.count('promise'), 1);
      expect(h.call(id).summary, ['Whole call: line one.', 'Whole call: line two.', 'Whole call: line three.']);
      // Timing lines carry durations and sizes, never words from the call.
      final lines = h.log.withTag('CallSathiDigest').toList();
      expect(lines, isNotEmpty);
      expect(lines.join('\n'), isNot(contains('samples')));
      expect(lines.join('\n'), isNot(contains('maal')));
    });
  });

  group('smarter retries', () {
    test('a digest timeout retries in 10 s on the other model, and the Call never reads "Queued offline"', () async {
      final h = Harness();
      h.llm.enqueueError(ApiTimeout('chat'));
      h.llm.responder = digestAnswer;
      final id = await h.ingest(digests: const [], turns: standardTurns);
      // runUntilIdle ran the retry: the second try answered on the other model.
      final models = [for (final r in h.llm.requests) r.model];
      expect(models, [FireworksModels.deepseekFlash, FireworksModels.glmFlash]);
      expect(h.call(id).ingestState, IngestState.indexed);
    });

    test('the waiting state shows as retrying, with the time it runs again', () async {
      final h = Harness();
      final id = h.store.calls.insertLiveCall(LiveCallRecord(
        e164: ramesh,
        direction: CallDirection.outgoing,
        startedAtMs: h.now - 60000,
        endedAtMs: h.now,
        answered: true,
        trust: const TrustState(level: TrustLevel.looksReal),
      ))!;
      h.llm.enqueueError(ApiError(503, 'busy', retryable: true));
      final processed = h.pipeline.processTranscript(id, standardTurns);
      await processed;
      expect(h.call(id).ingestState, IngestState.digesting);
      final waiting = h.store.jobs.retrying(id)!;
      expect(waiting.kind, JobKind.digest);
      expect(waiting.attempts, 1);
      expect(waiting.nextRunAt, h.now + 10000);
      // Offline at the moment of failure: then it is "Queued offline".
      h.clock.now = waiting.nextRunAt;
      h.llm.responder = (r) {
        h.connectivity.online = false;
        throw ApiTimeout('chat');
      };
      await h.pipeline.drain();
      expect(h.call(id).ingestState, IngestState.queuedOffline);
    });
  });

  group('lanes', () {
    test('a slow digest never holds up another Call\'s speech-to-text', () async {
      final h = Harness();
      final pipeline = AfterCallPipeline(
        store: h.store,
        recordings: h.recordings,
        stt: h.stt,
        llm: h.llm,
        embeddings: h.embeddings,
        vectors: h.vectors,
        connectivity: h.connectivity,
        notifier: h.notifier,
        widget: h.widget,
        files: h.files,
        log: h.log,
        laneRecheck: const Duration(milliseconds: 5),
      );
      // Call A: its digest hangs until the gate opens.
      final gate = Completer<void>();
      h.llm.responder = (r) async {
        await gate.future;
        return digestAnswer(r);
      };
      final a = h.store.calls.insertLiveCall(LiveCallRecord(
        e164: raju,
        direction: CallDirection.incoming,
        startedAtMs: h.now - 60000,
        endedAtMs: h.now - 30000,
        answered: true,
        trust: const TrustState(level: TrustLevel.looksReal),
      ))!;
      final digestA = pipeline.processTranscript(a, standardTurns);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(h.llm.requests, hasLength(1), reason: 'A is digesting');

      // Call B ends while A's digest runs; its recording turns up.
      final b = (await h.hangUp(durationS: 60))!;
      h.dialerFile();
      h.stt.statuses.addAll([SttJobState.running, SttJobState.completed]);
      final ended = h.call(b).endedAt!;
      h.clock.now = ended + 2000;
      Future<void> until(bool Function() done) async {
        for (var i = 0; i < 400 && !done(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        expect(done(), isTrue);
      }

      // The drain that is running picks B up as its jobs fall due.
      await until(() => h.store.jobs.recent().any((j) => j.callId == b && j.kind == JobKind.findRecording && j.payload['poll'] == 1));
      h.clock.now = ended + 5000;
      await until(() => h.stt.created.isNotEmpty);
      expect(h.stt.started, hasLength(1));
      // B's status polls run every 5 s while A still waits on its model.
      for (var i = 1; i <= 2; i++) {
        h.clock.advance(const Duration(seconds: 5));
        await until(() => h.stt.polled.length >= i);
      }
      expect(gate.isCompleted, isFalse);
      expect(h.call(b).ingestState, isNot(IngestState.queuedOffline));
      // B's own digest waits in the model lane behind A's: one at a time.
      expect(h.store.jobs.recent().where((j) => j.callId == b && j.kind == JobKind.digest), hasLength(1));

      gate.complete();
      await digestA;
      await h.runUntilIdle(on: pipeline);
      expect(h.call(a).ingestState, IngestState.indexed);
      expect(h.call(b).ingestState, IngestState.indexed);
    });
  });

  test('while a call is on, a drain starts no new job; after it, the jobs run', () async {
    final h = Harness();
    var onCall = true;
    h.pipeline.holdNewJobs = () => onCall;
    final id = (await h.hangUp(durationS: 60))!;
    h.dialerFile();
    h.clock.now = h.call(id).endedAt! + 5000;
    expect(await h.pipeline.drain(), 0);
    expect(h.recordings.copied, isEmpty);
    onCall = false;
    h.llm.enqueueJson(standardDigest());
    await h.runUntilIdle();
    expect(h.call(id).ingestState, IngestState.indexed);
  });

  group('live text at hang-up', () {
    test('is shown until the batch transcript is stored, then replaced', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.store.tx(() => writeLiveTranscript(h.m, id, const [
            LiveLine(startMs: 1000, endMs: 3000, text: 'Ramesh bol raha hoon'),
            LiveLine(startMs: 4000, endMs: 6000, text: '  '),
            LiveLine(startMs: 7000, endMs: 9000, text: 'kal tak bhej dunga'),
          ]));
      expect([for (final l in readLiveTranscript(h.m, id)) l.text], ['Ramesh bol raha hoon', 'kal tak bhej dunga']);
      expect(readLiveTranscript(h.m, id).first.startMs, 1000);

      h.dialerFile();
      h.llm.enqueueJson(standardDigest());
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.indexed);
      expect(readLiveTranscript(h.m, id), isEmpty);
      expect(h.m.getMeta(liveTranscriptKey(id)), isNull);
    });

    test('goes with the Call when its Person is deleted', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.store.tx(() => writeLiveTranscript(h.m, id, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]));
      await h.lifecycle.deletePerson(h.call(id).personId);
      expect(h.m.getMeta(liveTranscriptKey(id)), isNull);
    });
  });
}
