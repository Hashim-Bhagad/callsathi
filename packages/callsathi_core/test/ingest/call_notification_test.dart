// Call notifications carry their kind and whether they are late, so the app
// can keep recaps off the lock screen, keep the scam warning on it, and post
// a night-time backlog without a sound per call (Jobs H1, M1, L6).
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'harness.dart';

void main() {
  Future<int> ingestAfter(Harness h, Duration delay, {List<Map<String, dynamic>> scamSignals = const []}) async {
    final started = h.now - 60000;
    final id = h.store.calls.insertLiveCall(
      LiveCallRecord(
        e164: ramesh,
        direction: CallDirection.outgoing,
        startedAtMs: started,
        endedAtMs: h.now,
        answered: true,
        trust: const TrustState(level: TrustLevel.looksReal),
        speakerOnSeconds: 0,
        contact: rameshContact,
      ),
    )!;
    h.clock.now = h.now + delay.inMilliseconds;
    h.llm.enqueueJson(standardDigest(scamSignals: scamSignals));
    await h.pipeline.processTranscript(id, standardTurns);
    await h.runUntilIdle();
    return id;
  }

  CallNotificationSpec posted(Harness h, int id) =>
      h.notifier.shown.whereType<CallNotificationSpec>().singleWhere((n) => n.id == id);

  test('Jobs L6: a recap exactly 30 minutes after hang-up is not late', () async {
    final h = Harness();
    addTearDown(h.m.close);
    final id = await ingestAfter(h, const Duration(minutes: 30));
    final recap = posted(h, id * 10 + 1);
    expect(recap.kind, CallNotificationKind.recap);
    expect(recap.late, isFalse);
  });

  test('Jobs L6: a recap more than 30 minutes after hang-up is late', () async {
    final h = Harness();
    addTearDown(h.m.close);
    final id = await ingestAfter(h, const Duration(minutes: 30, seconds: 1));
    expect(posted(h, id * 10 + 1).late, isTrue);
  });

  test('Jobs H1: the scam warning is its own kind and names no one and quotes nothing', () async {
    final h = Harness();
    addTearDown(h.m.close);
    final id = await ingestAfter(
      h,
      Duration.zero,
      scamSignals: [
        {'category': 'credential_request', 'turn_idx': 1},
      ],
    );
    final recap = posted(h, id * 10 + 1);
    final warning = posted(h, id * 10 + 2);
    expect(warning.kind, CallNotificationKind.scamWarning);
    expect(warning.late, isFalse, reason: 'a safety alert always makes its sound');
    final text = '${warning.title} ${warning.body}';
    expect(recap.title, contains('Ramesh'), reason: 'the recap does name the Person');
    for (final private in ['Ramesh', '9820011111', '12,000', '5,000', 'tiles', 'barah']) {
      expect(text.contains(private), isFalse, reason: 'lock-screen text holds "$private"');
    }
    expect(warning.title, 'Scam signs on a call');
    expect(warning.body, scamAfterCallWarning);
  });

  test('a failure notice: its own id, REPLAY on a replay, and Try again only when there is something to try from', () {
    final plain = CallNotificationSpec.failed(callId: 42);
    expect(plain.id, 423);
    expect(plain.callId, 42);
    expect(CallNotificationSpec.idsFor(42), [421, 422, 423]);
    expect(plain.title, "A call summary didn't finish");
    expect(plain.body, 'Open the call and tap Try again.');
    final replay = CallNotificationSpec.failed(callId: 42, replay: true, canTryAgain: false);
    expect(replay.title, startsWith('REPLAY · '));
    expect(replay.body, isNot(contains('Try again')));
    for (final s in [plain.title, plain.body, replay.title, replay.body]) {
      expect(s, isNot(contains('\u2014')));
    }
  });

  test('a replayed Call that fails for good posts a REPLAY failure notice that says to tap Try again', () async {
    final h = Harness();
    addTearDown(h.m.close);
    final id = h.store.calls.insertLiveCall(LiveCallRecord(
      e164: ramesh,
      direction: CallDirection.outgoing,
      startedAtMs: h.now - 60000,
      endedAtMs: h.now,
      answered: true,
      trust: const TrustState(level: TrustLevel.looksReal),
      isReplay: true,
    ))!;
    h.m.db.execute("UPDATE call SET audio_path = 'calls/x.m4a' WHERE id = ?", [id]);
    h.store.jobs.enqueue(JobKind.sttSubmit, callId: id, payload: {'rev': h.call(id).ingestRev});
    h.stt.failNext('create', ApiError(400, 'bad', retryable: false), times: 1);
    await h.runUntilIdle();
    expect(h.call(id).ingestState, IngestState.failed);
    final notice = posted(h, id * 10 + 3);
    expect(notice.kind, CallNotificationKind.failed);
    expect(notice.title, startsWith('REPLAY · '));
    expect(notice.body, 'Open the call and tap Try again.');
  });
}
