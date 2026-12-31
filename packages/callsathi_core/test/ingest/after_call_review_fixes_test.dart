// Review fixes on the after-call speed work: digest parts and their merge,
// the lanes' hold, retries against polling, the processing record, and the
// live text.
import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'after_call_speed_test.dart' show digestAnswer, inputFor, longCall;
import 'harness.dart';

bool _isMerge(LlmRequest r) => (r.jsonSchema?['properties'] as Map?)?.containsKey('passages') == false;

Set<int> _turnIdx(LlmRequest r) => {
      for (final t in (jsonDecode(r.messages.last['content'] as String) as Map)['turns'] as List) t['idx'] as int,
    };

/// [digestAnswer] with its JSON changed by [edit].
ChatResult _edited(LlmRequest r, void Function(Map<String, dynamic> j) edit, {String speaker = '0', double confidence = 0.9}) {
  final j = jsonDecode(digestAnswer(r, speaker: speaker, confidence: confidence).content!) as Map<String, dynamic>;
  edit(j);
  final s = jsonEncode(j);
  return ChatResult(message: {'role': 'assistant', 'content': s}, toolCalls: const [], content: s);
}

DigestPromise _p(String what, {int? amount, String? due, double c = 0.9, int turn = 1}) =>
    DigestPromise(owedBy: OwedBy.user, what: what, amountPaise: amount, dueDate: due, turnIdx: turn, confidence: c);

AfterCallPipeline _pipeline(Harness h, {Set<String>? Function()? skipKindsNow}) => AfterCallPipeline(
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
      skipKindsNow: skipKindsNow,
    );

int _liveCall(Harness h) => h.store.calls.insertLiveCall(LiveCallRecord(
      e164: ramesh,
      direction: CallDirection.outgoing,
      startedAtMs: h.now - 60000,
      endedAtMs: h.now,
      answered: true,
      trust: const TrustState(level: TrustLevel.looksReal),
    ))!;

void main() {
  group('digest parts', () {
    test('with the User id known, a part where only the Other party talks passes the checks', () async {
      // The User talks in the first two minutes only.
      final turns = [
        for (final (i, t) in longCall().indexed)
          SttTurn(speakerId: i < 12 && i.isEven ? '0' : '1', startMs: t.startMs, endMs: t.endMs, text: t.text),
      ];
      final plain = inputFor(turns);
      final input = DigestInput(
        callStartMs: plain.callStartMs,
        direction: plain.direction,
        turns: plain.turns,
        chunks: plain.chunks,
        userSpeakerId: '0',
      );
      final llm = FakeLlmClient(responder: (r) => digestAnswer(r, speaker: '0', confidence: 1));
      final runner = DigestRunner(llm);
      final parts = DigestRunner.split(input, runner.planFor(0));
      final last = DigestRunner.partOf(input, parts.last);
      expect({for (final t in last.turns) t.speakerId}, {'1'});
      // The schema and the checks offer the same ids: the whole Call's.
      expect(last.speakerIds, ['0', '1']);
      expect((digestJsonSchema(last.speakerIds, userSpeakerId: '0')['properties'] as Map)['user_speaker_id']['enum'], ['0']);

      final r = await runner.run(input);
      expect(r, isA<DigestOk>());
      // No part needed a second answer.
      expect(llm.requests.where((q) => !_isMerge(q)), hasLength(parts.length));
      expect((r as DigestOk).output.userSpeakerId, '0');
    });

    test('a Promise from a part that did not know the sides stays a Possible Promise after the merge', () async {
      final input = inputFor(longCall(promiseAt: {60}));
      final llm = FakeLlmClient(responder: (r) {
        if (_isMerge(r)) return digestAnswer(r);
        // The part with the Promise cannot tell the sides; it guesses "user".
        return _turnIdx(r).contains(60) ? digestAnswer(r, speaker: 'unknown', confidence: 0) : digestAnswer(r);
      });
      final out = ((await DigestRunner(llm).run(input)) as DigestOk).output;
      expect(out.userSpeakerId, '0');
      expect(out.speakerConfidence, 0.9);
      expect(out.promises.single.owedBy, OwedBy.user);
      expect(out.promises.single.confidence, lessThanOrEqualTo(unsupportedPromiseConfidence));
      expect(out.promises.single.confidence, lessThan(firmPromiseConfidence), reason: 'no Task from a guess');
    });

    test('separate commitments in different parts are all kept; the same one said again is kept once', () {
      const start = 1765000000000;
      // Two Rs 5,000 payments for different items, no due date.
      expect(promisesSaidOnce([_p('Pay for the tiles', amount: 500000), _p('Pay for the cement', amount: 500000)], start),
          hasLength(2));
      // The same words with another amount or another day.
      expect(promisesSaidOnce([_p('Pay the advance', amount: 500000), _p('Pay the advance', amount: 300000)], start),
          hasLength(2));
      expect(promisesSaidOnce([_p('Pay the advance', due: '2025-12-08'), _p('Pay the advance', due: '2025-12-09')], start),
          hasLength(2));
      // Said again: one, the surest copy, even when it came later.
      final kept = promisesSaidOnce([_p('Send the quote', c: 0.4), _p('Send the quote.', c: 0.9, turn: 5)], start);
      expect(kept.single.confidence, 0.9);
      expect(kept.single.turnIdx, 5);
    });

    test('when the merge request fails, the summary is joined from the parts and there is no recap', () async {
      final input = inputFor(longCall());
      final llm = FakeLlmClient(responder: (r) {
        if (_isMerge(r)) throw ApiError(503, 'busy', retryable: true);
        return _edited(r, (j) => j['recap_draft'] = 'As discussed: samples to be sent');
      });
      final out = ((await DigestRunner(llm).run(input)) as DigestOk).output;
      expect(out.summary, hasLength(3));
      expect(out.recapDraft, isNull);
    });

    test('every other try uses the other model, however many timeouts', () {
      final runner = DigestRunner(FakeLlmClient());
      expect(runner.planFor(4).model, FireworksModels.deepseekFlash);
      expect(runner.planFor(5).model, FireworksModels.glmFlash);
      expect(runner.planFor(6).model, FireworksModels.deepseekFlash);
      expect(runner.planFor(5).partChars, runner.planFor(4).partChars);
    });

    test('a flipped part does not donate the User as other_party over an agreeing part', () async {
      final input = inputFor(longCall());
      final parts = DigestRunner.split(input, DigestRunner(FakeLlmClient()).planFor(0));
      final lastPartIds = parts.last.map((c) => c.idx).toSet();
      final llm = FakeLlmClient(responder: (r) {
        if (_isMerge(r)) return digestAnswer(r);
        final ids = {for (final p in (jsonDecode(r.messages.last['content'] as String) as Map)['passages'] as List) p['id'] as int};
        if (ids.containsAll(lastPartIds) && ids.isNotEmpty) {
          // Flipped sides with low speaker confidence, but high other_party confidence (actually the User).
          return _edited(
            r,
            (j) => j['other_party'] = {
              'name_said': 'Rohan',
              'role': 'tile dealer',
              'org': 'Rohan Tiles',
              'evidence_turn_idx': (jsonDecode(r.messages.last['content'] as String) as Map)['turns'][0]['idx'],
              'confidence': 0.9,
            },
            speaker: '1',
            confidence: 0.4,
          );
        }
        return _edited(
          r,
          (j) => j['other_party'] = {
            'name_said': 'Suresh',
            'role': 'contractor',
            'org': null,
            'evidence_turn_idx': (jsonDecode(r.messages.last['content'] as String) as Map)['turns'][0]['idx'],
            'confidence': 0.7,
          },
          speaker: '0',
          confidence: 0.9,
        );
      });
      final out = ((await DigestRunner(llm).run(input)) as DigestOk).output;
      expect(out.userSpeakerId, '0');
      expect(out.otherParty?.nameSaid, 'Suresh');
      expect(out.otherParty?.role, 'contractor');

      // Nearest case that must not change: when all parts agree on the User, the surer other_party wins.
      final llmAgree = FakeLlmClient(responder: (r) {
        if (_isMerge(r)) return digestAnswer(r);
        final ids = {for (final p in (jsonDecode(r.messages.last['content'] as String) as Map)['passages'] as List) p['id'] as int};
        final sure = ids.containsAll(lastPartIds) && ids.isNotEmpty;
        return _edited(
          r,
          (j) => j['other_party'] = {
            'name_said': sure ? 'Suresh Verma' : 'Suresh',
            'role': sure ? 'plumber' : 'contractor',
            'org': null,
            'evidence_turn_idx': (jsonDecode(r.messages.last['content'] as String) as Map)['turns'][0]['idx'],
            'confidence': sure ? 0.9 : 0.7,
          },
          speaker: '0',
          confidence: 0.9,
        );
      });
      final agreed = ((await DigestRunner(llmAgree).run(input)) as DigestOk).output;
      expect(agreed.otherParty?.nameSaid, 'Suresh Verma');
      expect(agreed.otherParty?.role, 'plumber');
    });
  });

  group('the processing record', () {
    test('a digest made on the other model says so, keeps it through the embedding, and queues no rebuild', () async {
      final h = Harness();
      h.llm.enqueueError(ApiTimeout('chat'));
      h.llm.responder = digestAnswer;
      final id = await h.ingest(digests: const [], turns: standardTurns);
      expect(h.call(id).ingestState, IngestState.indexed);
      final pv = h.call(id).procVersion;
      expect(pv, '${h.pipeline.procVersion}|made:${FireworksModels.short(FireworksModels.glmFlash)}');
      expect(AfterCallPipeline.policyOf(pv), h.pipeline.procVersion);
      expect(h.pipeline.queueReprocessForVersionChange(), 0);
    });

    test('a digest on the main model alone keeps the plain version', () async {
      final h = Harness();
      final id = await h.ingest();
      expect(h.call(id).procVersion, h.pipeline.procVersion);
    });

    test('a part tried again on the other model lists both models', () async {
      final input = inputFor(longCall());
      final second = DigestRunner.split(input, DigestRunner(FakeLlmClient()).planFor(0))[1].map((c) => c.idx).toSet();
      var failed = false;
      final llm = FakeLlmClient(responder: (r) {
        final ids = _isMerge(r)
            ? const <int>{}
            : {for (final p in (jsonDecode(r.messages.last['content'] as String) as Map)['passages'] as List) p['id'] as int};
        if (!failed && ids.containsAll(second) && ids.isNotEmpty) {
          failed = true;
          throw ApiTimeout('chat');
        }
        return digestAnswer(r);
      });
      final r = await DigestRunner(llm).run(input) as DigestOk;
      expect(r.models, {FireworksModels.deepseekFlash, FireworksModels.glmFlash});
    });
  });

  group('the hold while a call is on', () {
    test('is checked before every claim: a call that starts mid-run stops the next job', () async {
      final h = Harness();
      for (var i = 0; i < 3; i++) {
        h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]});
      }
      h.pipeline.holdNewJobs = () => h.store.jobs.recent().any((j) => j.state != 'queued');
      expect(await h.pipeline.drain(), 1);
      expect(h.store.jobs.recent().where((j) => j.state == 'queued'), hasLength(2));
    });

    test('a held lane stops at once instead of waiting on the busy lane', () async {
      final h = Harness();
      final pipeline = _pipeline(h);
      var onCall = false, checks = 0;
      pipeline.holdNewJobs = () {
        checks++;
        return onCall;
      };
      final gate = Completer<void>();
      h.llm.responder = (r) async {
        await gate.future;
        return digestAnswer(r);
      };
      final run = pipeline.processTranscript(_liveCall(h), standardTurns);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(h.llm.requests, hasLength(1), reason: 'the digest is running');
      // A call starts; the audio lane has work that is overdue.
      onCall = true;
      h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]}, runAtMs: h.now - 1000);
      checks = 0;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(checks, lessThan(5), reason: 'no lane spins while held');
      expect(h.store.jobs.recent().firstWhere((j) => j.kind == JobKind.cleanup).state, 'queued');
      gate.complete();
      await run;
    });
  });

  group('retry or poll', () {
    test('a step that failed once and then polled fine is not "Trying again", and Try again now leaves its poll time', () async {
      final h = Harness();
      final id = _liveCall(h);
      final jobs = h.store.jobs;
      final jobId = jobs.enqueue(JobKind.findRecording, callId: id, payload: {'rev': h.call(id).ingestRev, 'poll': 0});
      jobs.fail(jobs.claim(jobId)!, 'StateError');
      expect(jobs.retrying(id)?.id, jobId);

      h.clock.now = jobs.byId(jobId)!.nextRunAt;
      final again = jobs.claim(jobId)!;
      jobs.reschedule(again, h.now + 2000, payload: {...again.payload, 'poll': 1});
      expect(jobs.retrying(id), isNull);
      expect(jobs.runNow(id), 0);
      expect(await h.pipeline.retryNow(id), isFalse);
      expect(jobs.byId(jobId)!.nextRunAt, h.now + 2000);
    });

    test('a step waiting after a failure still runs at once on Try again now', () {
      final h = Harness();
      final id = _liveCall(h);
      final jobs = h.store.jobs;
      final jobId = jobs.enqueue(JobKind.findRecording, callId: id, payload: {'rev': h.call(id).ingestRev, 'poll': 0});
      jobs.fail(jobs.claim(jobId)!, 'StateError');
      expect(jobs.runNow(id), 1);
      expect(jobs.byId(jobId)!.nextRunAt, h.now);
    });

    test('a failed step whose time has passed with nothing running it still runs on Try again now', () async {
      final h = Harness();
      final id = _liveCall(h);
      final jobs = h.store.jobs;
      final jobId = jobs.enqueue(JobKind.findRecording, callId: id, payload: {'rev': h.call(id).ingestRev, 'poll': 0});
      jobs.fail(jobs.claim(jobId)!, 'StateError');
      final due = jobs.byId(jobId)!.nextRunAt;
      h.clock.now = due + 60000;
      expect(await h.pipeline.retryNow(id, waitForQueue: true), isTrue);
      expect(jobs.retrying(id), isNull);
    });
  });

  test('with call audio off, a drain started by the app runs nothing made from call audio', () async {
    final h = Harness();
    final pipeline = _pipeline(h, skipKindsNow: () => JobKind.fromCallAudio);
    h.llm.enqueueJson(standardDigest());
    final id = _liveCall(h);
    expect(await pipeline.processTranscript(id, standardTurns), isTrue);
    expect(h.llm.requests, isEmpty);
    expect(h.store.jobs.hasActive(id, kind: JobKind.digest), isTrue);
  });

  test('back online, a Call left "Queued offline" goes back to its step and runs it now', () async {
    final h = Harness();
    final id = _liveCall(h);
    // Offline when it failed: the digest waits its back-off and the Call
    // reads "Queued offline".
    h.llm.responder = (r) {
      h.connectivity.online = false;
      throw ApiTimeout('chat');
    };
    await h.pipeline.processTranscript(id, standardTurns);
    expect(h.call(id).ingestState, IngestState.queuedOffline);
    final waiting = h.store.jobs.retrying(id)!;
    expect(waiting.nextRunAt, greaterThan(h.now));

    h.connectivity.online = true;
    expect(h.pipeline.resumeOffline(), 1);
    expect(h.call(id).ingestState, IngestState.digesting);
    expect(h.store.jobs.byId(waiting.id)!.nextRunAt, h.now);
  });

  group('live text', () {
    test('is cut to the budget when stored, however long the segments', () {
      final h = Harness();
      final id = _liveCall(h);
      final big = 'a' * 50000;
      h.store.tx(() => writeLiveTranscript(h.m, id, [
            for (var i = 0; i < 4; i++) LiveLine(startMs: i * 1000, endMs: i * 1000 + 900, text: big),
          ]));
      final kept = readLiveTranscript(h.m, id);
      expect(kept.fold(0, (n, l) => n + l.text.length), maxLiveTranscriptChars);
      expect(kept, hasLength(3));
      expect(fitLiveText('ab\u{1F600}', 3), 'ab', reason: 'never half a character');
      expect(fitLiveText('abc', 0), '');
    });

    test('goes when the batch transcript comes back empty, so the screen matches "only call details"', () async {
      final h = Harness();
      final id = (await h.hangUp(durationS: 60))!;
      h.store.tx(() => writeLiveTranscript(h.m, id, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]));
      h.stt.turns = [];
      h.dialerFile();
      await h.runUntilIdle();
      expect(h.call(id).ingestState, IngestState.metadataOnly);
      expect(h.m.getMeta(liveTranscriptKey(id)), isNull);
    });

    test('goes on skipPick, no recording found, and short sttSubmit', () async {
      // 1. No recording found in _findRecording
      final h1 = Harness();
      final id1 = (await h1.hangUp(durationS: 60))!;
      h1.store.tx(() => writeLiveTranscript(h1.m, id1, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]));
      await h1.runUntilIdle();
      expect(h1.call(id1).ingestState, IngestState.metadataOnly);
      expect(h1.m.getMeta(liveTranscriptKey(id1)), isNull);

      // 2. skipPick with no live capture
      final h2 = Harness();
      final id2 = (await h2.hangUp(durationS: 60))!;
      h2.store.jobs.cancelForCall(id2);
      h2.m.db.execute("UPDATE call SET ingest_state = 'needs_pick' WHERE id = ?", [id2]);
      h2.store.tx(() => writeLiveTranscript(h2.m, id2, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]));
      expect(await h2.pipeline.skipPick(id2), SkipPickResult.detailsOnly);
      expect(h2.call(id2).ingestState, IngestState.metadataOnly);
      expect(h2.m.getMeta(liveTranscriptKey(id2)), isNull);

      // 3. _sttSubmit on a call whose duration is under minTalkSeconds
      final h3 = Harness();
      final id3 = (await h3.hangUp(durationS: 60))!;
      h3.store.jobs.cancelForCall(id3);
      h3.m.db.execute("UPDATE call SET duration_s = 5, audio_path = '/a.m4a', audio_source = 'dialer' WHERE id = ?", [id3]);
      h3.store.tx(() => writeLiveTranscript(h3.m, id3, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]));
      h3.store.jobs.enqueue(JobKind.sttSubmit, callId: id3, payload: {'rev': h3.call(id3).ingestRev});
      await h3.pipeline.drain();
      expect(h3.call(id3).ingestState, IngestState.metadataOnly);
      expect(h3.m.getMeta(liveTranscriptKey(id3)), isNull);

      // Nearest case that must not change: a Call moving to transcribing keeps its live text until batch turns land.
      final h4 = Harness();
      final id4 = (await h4.hangUp(durationS: 60))!;
      h4.store.jobs.cancelForCall(id4);
      h4.m.db.execute(
        "UPDATE call SET ingest_state = 'needs_pick', audio_path = '/a.wav', audio_source = 'live_capture' WHERE id = ?",
        [id4],
      );
      h4.store.tx(() => writeLiveTranscript(h4.m, id4, const [LiveLine(startMs: 0, endMs: 1000, text: 'hello')]));
      expect(await h4.pipeline.skipPick(id4, waitForQueue: false), SkipPickResult.usingLiveCapture);
      expect(h4.call(id4).ingestState, IngestState.transcribing);
      expect(h4.m.getMeta(liveTranscriptKey(id4)), isNotNull);
    });
  });
}
