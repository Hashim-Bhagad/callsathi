// Live call path review fixes (H1, H4, H5, H7, M1, M3, M5, M8, M9, N2, L-N3). Fake
// clocks, schedulers and streams only.
import 'dart:async';
import 'dart:io' show WebSocketException;
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:callsathi_core/trust.dart' show SarvamRealtimeTranscriber;
import 'package:sqlite3/sqlite3.dart' show SqliteTraceCallback, SqliteTraceStatement;
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart' show WebSocketChannelException;

import 'script.dart';

/// A transcriber whose connection the test drives: no automatic "connected"
/// on start, and an end of [connected] when it gives up its reconnects.
class _Socket implements RealtimeTranscriber {
  _Socket({this.connectOnStart = true});
  final bool connectOnStart;
  final _events = StreamController<TranscriptEvent>.broadcast(sync: true);
  final _connected = StreamController<bool>.broadcast(sync: true);
  bool stopped = false;

  @override
  Stream<TranscriptEvent> get events => _events.stream;
  @override
  Stream<bool> get connected => _connected.stream;
  @override
  Future<void> start({required String languageCode, required List<String> keyterms}) async {
    _connected.add(connectOnStart);
  }

  @override
  void addPcm(Uint8List pcm16le) {}
  @override
  Future<void> stop() async {
    stopped = true;
  }

  void drop() => _connected.add(false);
  Future<void> giveUp() => _connected.close();
}

class _SocketScript extends Script {
  _SocketScript({this.connectOnStart = true});
  final bool connectOnStart;
  final made = <_Socket>[];

  @override
  Future<void> start({
    PhoneSnapshot snapshot = PhoneSnapshot.idle,
    ContactsSource? source,
    SmsGateway? gateway,
  }) async {
    brain = CallBrain(
      memory: store,
      scheduler: scheduler,
      contacts: source ?? contacts,
      callLog: callLog,
      capture: mic,
      files: files,
      voiceGuard: voice,
      realtimeFactory: () {
        final s = _Socket(connectOnStart: connectOnStart);
        made.add(s);
        return s;
      },
      llm: llm,
      sms: gateway ?? sms,
      overlay: overlay,
      connectivity: network,
      settings: const BrainSettings(userName: 'Asha', emergencyContactE164: '+919800000001'),
      replay: sandbox,
      afterCall: pipeline,
    );
    brain.trustStates.listen(states.add);
    brain.liveViews.listen(views.add);
    brain.endedCalls.listen(ended.add);
    await brain.start(currentPhoneState: snapshot);
  }
}

/// Every socket is a real Sarvam client whose handshake the server refuses.
class _RefusedKeyScript extends Script {
  int made = 0;
  final log = MemoryLog();

  @override
  Future<void> start({
    PhoneSnapshot snapshot = PhoneSnapshot.idle,
    ContactsSource? source,
    SmsGateway? gateway,
  }) async {
    brain = CallBrain(
      memory: store,
      scheduler: scheduler,
      contacts: source ?? contacts,
      callLog: callLog,
      capture: mic,
      files: files,
      voiceGuard: voice,
      realtimeFactory: () {
        made++;
        return SarvamRealtimeTranscriber(
          apiKey: 'sk_secret_key',
          clock: wall,
          log: log,
          connector: (uri, headers) async =>
              throw WebSocketChannelException.from(const WebSocketException('not upgraded', 403)),
        );
      },
      llm: llm,
      sms: gateway ?? sms,
      overlay: overlay,
      connectivity: network,
      settings: const BrainSettings(userName: 'Asha', emergencyContactE164: '+919800000001'),
      replay: sandbox,
      afterCall: pipeline,
    );
    brain.trustStates.listen(states.add);
    brain.liveViews.listen(views.add);
    brain.endedCalls.listen(ended.add);
    await brain.start(currentPhoneState: snapshot);
  }
}

/// Lookups wait for the test.
class _SlowContacts implements ContactsSource {
  final pending = <Completer<SavedContactInfo?>>[];
  @override
  Future<List<SavedContactInfo>> all() async => const [];
  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) {
    final c = Completer<SavedContactInfo?>();
    pending.add(c);
    return c.future;
  }
}

class _FailingContacts implements ContactsSource {
  @override
  Future<List<SavedContactInfo>> all() async => const [];
  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) async => throw StateError('lookup');
}

/// 100 ms of speech.
final _frame = Uint8List.sublistView(speechPcm, 0, 3200);

void main() {
  group('H1 Guard restart while a call is on', () {
    test('a hang-up buffered while Memory opened still ends the restored call', () async {
      final h = Script();
      addTearDown(h.close);
      h.store = MemoryStore(h.db, gate: await PrivateGate.open(h.db, FakeSecretStore()), clock: h.wall);
      final snapshotAt = h.now;
      // Opening Memory took a while; the call hung up during it.
      h.wall.advance(const Duration(milliseconds: 300));
      await h.start(snapshot: PhoneSnapshot(offHook: true, atMs: snapshotAt));
      expect(h.brain.phase, BrainPhase.ambiguous);
      h.brain.onCallEvent(CallEvent.hungUp(tsMs: snapshotAt + 50));
      await flush();
      expect(h.brain.phase, BrainPhase.idle, reason: 'the hang-up is not older than the restored call');

      // The next call is checked as usual.
      await h.advance(1000);
      await h.active();
      expect(h.brain.phase, BrainPhase.active);
      expect(h.mic.starts, hasLength(1));
    });

    test('a reading time in the future is ignored', () async {
      final h = Script();
      addTearDown(h.close);
      h.store = MemoryStore(h.db, gate: await PrivateGate.open(h.db, FakeSecretStore()), clock: h.wall);
      await h.start(snapshot: PhoneSnapshot(offHook: true, atMs: h.now + 60000));
      h.hang();
      await flush();
      expect(h.brain.phase, BrainPhase.idle);
    });
  });

  group('H4 Sarvam connection', () {
    test('a first connect that fails shows the offline reason and banner', () async {
      final h = _SocketScript(connectOnStart: false);
      addTearDown(h.close);
      await h.init();
      await h.active(number: second);
      await h.audio(6);
      // Offline, only the voice rows apply (FINAL_PLAN 6.3), and the User is
      // told: "Voice check only (offline)".
      final state = h.views.last.trust;
      expect(state.reasons.map((r) => r.code), contains('offline'));
      expect(state.banner, TrustBanner.offline);
      expect(h.views.last.streaming, isFalse);
    });

    test('when Sarvam gives up, the socket is dropped and a fresh one opens later', () async {
      final h = _SocketScript();
      addTearDown(h.close);
      await h.init();
      await h.active(number: second);
      expect(h.made, hasLength(1));
      expect(h.views.last.streaming, isTrue);
      h.made.single.drop();
      await h.made.single.giveUp();
      await flush();
      expect(h.views.last.streaming, isFalse);
      expect(h.views.last.trust.reasons.map((r) => r.code), contains('offline'));
      await h.advance(CallBrain.socketRetryMs - 1000);
      expect(h.made, hasLength(1));
      await h.advance(1500);
      expect(h.made, hasLength(2), reason: 'one more try after the pause');
      expect(h.views.last.streaming, isTrue);
      expect(h.views.last.trust.reasons.map((r) => r.code), isNot(contains('offline')));
    });

    test('no retry after the call ends', () async {
      final h = _SocketScript();
      addTearDown(h.close);
      await h.init();
      await h.active(number: second);
      await h.made.single.giveUp();
      await flush();
      h.hang();
      await h.advance(CallBrain.socketRetryMs + 1000);
      expect(h.made, hasLength(1));
    });
  });

  group('L-N3 a refused Sarvam key', () {
    test('no new socket for the rest of the call, one warn line, no key', () async {
      final h = _RefusedKeyScript();
      addTearDown(h.close);
      await h.init();
      await h.active(number: second);
      await flush();
      expect(h.made, 1);
      expect(h.views.last.trust.reasons.map((r) => r.code), contains('offline'));
      await h.advance(CallBrain.socketRetryMs * 3);
      h.speaker(false);
      h.speaker(true);
      await flush();
      await h.advance(CallBrain.socketRetryMs * 3);
      expect(h.made, 1, reason: 'a refused key is not retried');
      final warns = h.log.lines.where((l) => l.contains('warn:')).toList();
      expect(warns, hasLength(1));
      expect(h.log.lines.join('\n'), isNot(contains('sk_secret_key')));
    });
  });

  group('H5 OTP shield and dismiss share one queue', () {
    test('a shield queued after a slow show waits for it', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final gate = h.overlay.showGate = Completer<void>();
      await h.active(number: second);
      h.otp('during');
      await flush();
      expect(h.overlay.shields, 0, reason: 'behind the window that is still opening');
      gate.complete();
      await flush();
      expect(h.overlay.shields, 1);
    });

    test('N3 a Dismiss from the overlay runs after the shield that is opening', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final gate = h.overlay.showGate = Completer<void>();
      await h.active(number: second);
      h.otp('during');
      int? shieldsWhenDismissed;
      h.brain.overlayEffect(() async => shieldsWhenDismissed = h.overlay.shields);
      await flush();
      expect(shieldsWhenDismissed, isNull, reason: 'queued behind the open');
      gate.complete();
      await flush();
      expect(shieldsWhenDismissed, 1, reason: 'the shield went up first');
    });
  });

  group('H7 contacts lookups', () {
    test('a failed call-log lookup skips the entry and keeps the rest of the catch-up', () async {
      final h = Script();
      addTearDown(h.close);
      h.store = MemoryStore(h.db, gate: await PrivateGate.open(h.db, FakeSecretStore()), clock: h.wall);
      final at = h.now;
      h.logEntry(at - 60000, number: second);
      await h.start(source: _FailingContacts());
      expect(h.count('call'), 0, reason: 'skipped, retried next time');
      expect(h.db.getMeta(callLogWatermarkKey), isNull, reason: 'the watermark waits for it');
    });
  });

  group('M1 PCM timing', () {
    Future<Script> liveCheck() async {
      final h = Script();
      await h.init();
      await h.active(number: second);
      h.brain.onCommand(StartLiveCheck(h.brain.token!));
      await flush();
      expect(h.views.last.liveness?.status, LivenessStatus.pending);
      return h;
    }

    void chunk(Script h) =>
        h.brain.onPcm(_frame, token: h.brain.token!, audioEpoch: h.brain.audioEpoch!, capturedAtMs: h.now);

    test('300 ms of delivery jitter is not a gap', () async {
      final h = await liveCheck();
      addTearDown(h.close);
      chunk(h);
      await h.advance(400); // due at +100, arrives at +400
      chunk(h);
      chunk(h); // a burst right behind it
      chunk(h);
      await flush();
      expect(h.views.last.liveness?.status, LivenessStatus.pending, reason: 'jitter keeps the evidence');
    });

    test('a real gap still resets the audio evidence', () async {
      final h = await liveCheck();
      addTearDown(h.close);
      chunk(h);
      await h.advance(2000);
      chunk(h);
      await flush();
      expect(h.views.last.liveness?.status, LivenessStatus.inconclusive);
    });
  });

  group('M3 OTP while the next call is being identified', () {
    test('a code for the previous risky call still raises the shield', () async {
      final h = Script();
      addTearDown(h.close);
      h.store = MemoryStore(h.db, gate: await PrivateGate.open(h.db, FakeSecretStore()), clock: h.wall);
      final slow = _SlowContacts();
      await h.start(source: slow);
      // The previous call: an Unsaved person, answered, then hung up.
      h.ring(number: second);
      slow.pending.single.complete(null);
      h.speaker(true);
      h.off();
      await flush();
      await h.audio(2);
      h.hang();
      await flush();
      // The next call rings; its contacts lookup has not answered yet.
      await h.advance(1000);
      h.ring(number: first);
      await flush();
      expect(h.brain.phase, BrainPhase.identifying);
      h.otp('bank');
      await flush();
      expect(h.overlay.shields, 1);
    });

    test('a Private number being identified still blocks it', () async {
      final h = Script();
      addTearDown(h.close);
      h.store = MemoryStore(h.db, gate: await PrivateGate.open(h.db, FakeSecretStore()), clock: h.wall);
      final slow = _SlowContacts();
      await h.start(source: slow);
      h.ring(number: second);
      slow.pending.single.complete(null);
      h.speaker(true);
      h.off();
      await flush();
      await h.audio(2);
      h.hang();
      await flush();
      await h.advance(1000);
      h.ring(number: first);
      await flush();
      h.store.gate.addNumbers([first]);
      h.otp('bank');
      await flush();
      expect(h.overlay.shields, 0);
    });
  });

  group('M5 outgoing call on the earpiece', () {
    test('the call log is read again, and an answered call gets its OTP window', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final start = h.now;
      h.ring(number: second, direction: CallDirection.outgoing);
      h.off();
      await flush();
      await h.advance(30000);
      h.hang();
      await flush();
      // Android writes the row a moment after hang-up.
      h.logEntry(start, number: second, duration: 28, direction: CallDirection.outgoing);
      h.otp('early', at: h.now);
      await flush();
      expect(h.overlay.shields, 0, reason: 'not known to be answered yet');
      await h.advance(2100);
      final call = h.store.calls.byId(1)!;
      expect(call.durationS, 28);
      expect(h.db.db.select("SELECT 1 FROM job WHERE kind='find_recording'"), isNotEmpty);
      expect(h.overlay.shields, 1, reason: 'the early code is shown once the window exists (N2)');
      h.otp('bank');
      await flush();
      expect(h.overlay.shields, 2);
    });

    test('N2 a code 1 s after hang-up is shown when the row lands at 2 s', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final start = h.now;
      h.ring(number: second, direction: CallDirection.outgoing);
      h.off();
      await flush();
      await h.advance(30000);
      h.hang();
      await flush();
      await h.advance(1000);
      h.otp('bank', at: h.now);
      await flush();
      expect(h.overlay.shields, 0, reason: 'no window yet');
      h.logEntry(start, number: second, duration: 28, direction: CallDirection.outgoing);
      await h.advance(1100);
      expect(h.overlay.shields, 1);
      expect(h.db.db.select("SELECT 1 FROM trust_event WHERE kind='otp' AND value='fired'"), hasLength(1));
      await h.advance(7000); // the 8 s read finds the window already there
      expect(h.overlay.shields, 1, reason: 'shown once');
    });

    test('N2 a held code is not shown for a call that was never answered', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final start = h.now;
      h.ring(number: second, direction: CallDirection.outgoing);
      h.off();
      await flush();
      await h.advance(30000);
      h.hang();
      await flush();
      await h.advance(1000);
      h.otp('bank', at: h.now);
      h.logEntry(start, number: second, duration: 0, direction: CallDirection.outgoing);
      await h.advance(9000);
      expect(h.overlay.shields, 0);
    });
  });

  group('M8 call audio off', () {
    test('reconciling the call does not look for a recording', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      h.mic.startError = const CaptureDeclined();
      final start = h.now;
      await h.active(number: second);
      await h.advance(20000);
      h.hang();
      await flush();
      h.logEntry(start, number: second, duration: 20);
      await h.brain.reconcileCallLog();
      expect(h.store.calls.byId(1)!.ingestState, IngestState.metadataOnly);
      expect(h.count('job'), 0);
    });
  });

  group('M9 idle Guard', () {
    test('reads the job queue only when something can be due', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      await h.advance(5000);
      final reads = <String>[];
      h.db.db.trace = SqliteTraceCallback((t) {
        if (t is SqliteTraceStatement && (t.sql ?? '').contains('FROM job')) reads.add(t.sql!);
        return 0;
      }, row: false, profile: false);
      addTearDown(() => h.db.db.trace = null);
      await h.advance(60000);
      expect(reads.length, lessThanOrEqualTo(3), reason: 'once per 30 s, not 60 times');

      // A job due in 5 s is still drained on time.
      h.store.jobs.enqueue(JobKind.cleanup, payload: {'paths': <String>[]}, runAtMs: h.now + 5000);
      await h.advance(4000);
      reads.clear();
      await h.advance(2000);
      expect(reads.where((q) => q.contains('next_run_at <=')), isNotEmpty, reason: 'the drain ran when due');
    });
  });

  group('call-log watermark and late checks', () {
    test('an ambiguous long outgoing call keeps the watermark behind it and reconciles on the late check', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final start = h.now;
      h.ring(number: first, direction: CallDirection.outgoing);
      await flush();
      h.off();
      await flush();
      // 30 minutes later a second caller rings (missed) -> call becomes ambiguous.
      await h.advance(30 * 60 * 1000);
      final missedAt = h.now;
      h.ring(number: second);
      await flush();
      expect(h.brain.phase, BrainPhase.ambiguous);
      h.logEntry(missedAt, number: second, duration: 0, direction: CallDirection.missed);

      // Hang up after an hour: Android has not written the 10:00 row yet.
      await h.advance(30 * 60 * 1000);
      h.hang();
      await flush();
      final longId = h.store.calls.byId(1)!.id;
      expect(h.store.calls.byId(longId)!.durationS, 0);
      expect(h.store.calls.byId(longId)!.sourceKey, startsWith('live:'));
      final wm = int.tryParse(h.db.getMeta(callLogWatermarkKey) ?? '');
      expect(wm == null || wm <= start, isTrue, reason: 'watermark must not pass the unmatched live call');

      // Android writes the 10:00 call row 1 s later; the 2 s late check picks it up.
      await h.advance(1000);
      h.logEntry(start, number: first, duration: 3600, direction: CallDirection.outgoing);
      await h.advance(2000);
      final reconciled = h.store.calls.byId(longId)!;
      expect(reconciled.durationS, 3600);
      expect(reconciled.sourceKey, startsWith('log:'));
      expect(h.count('call'), 2, reason: 'the long call once and the missed one once');
      // More scans add nothing, and with its row seen the watermark moves on.
      await h.brain.reconcileCallLog();
      expect(h.count('call'), 2);
      expect(int.parse(h.db.getMeta(callLogWatermarkKey)!), missedAt);
      // Ambiguous call still gets no OTP shield window.
      h.otp('after_ambiguous');
      await flush();
      expect(h.overlay.shields, 0);
    });

    test('a call whose log row never comes holds the watermark for the overlap only', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final start = h.now;
      h.ring(number: first, direction: CallDirection.outgoing);
      await flush();
      h.off();
      await flush();
      await h.advance(30 * 60 * 1000);
      final missedAt = h.now;
      h.ring(number: second);
      await flush();
      h.logEntry(missedAt, number: second, duration: 0, direction: CallDirection.missed);
      h.hang();
      await flush();
      await h.advance(10000);
      expect(int.parse(h.db.getMeta(callLogWatermarkKey)!), lessThanOrEqualTo(start));

      await h.advance(const BrainSettings(userName: '').callLogOverlapMs);
      await h.brain.reconcileCallLog();
      expect(int.parse(h.db.getMeta(callLogWatermarkKey)!), missedAt);
      expect(h.count('call'), 2);
    });

    test('a suppressed long call keeps the watermark behind it until the late check reads its log row', () async {
      final h = Script();
      addTearDown(h.close);
      h.store = MemoryStore(h.db, gate: await PrivateGate.open(h.db, FakeSecretStore()), clock: h.wall);
      var failLookup = true;
      final flaky = _ToggleContacts(() => failLookup);
      await h.start(source: flaky);

      final start = h.now;
      h.ring(number: first, direction: CallDirection.outgoing);
      await flush();
      h.off();
      await flush();
      expect(h.brain.phase, BrainPhase.suppressed);
      await h.advance(30 * 60 * 1000);
      final missedAt = h.now;
      h.logEntry(missedAt, number: second, duration: 0, direction: CallDirection.missed);

      // Contacts work again before hang-up, but the 10:00 log row arrives 2 s late.
      failLookup = false;
      await h.advance(30 * 60 * 1000);
      h.hang();
      await flush();
      final wm = int.tryParse(h.db.getMeta(callLogWatermarkKey) ?? '');
      expect(wm == null || wm <= start, isTrue);

      await h.advance(1000);
      h.logEntry(start, number: first, duration: 3600, direction: CallDirection.outgoing);
      await h.advance(2000);
      final found = h.db.db.select('SELECT duration_s FROM call WHERE e164 = ? AND started_at = ?', [first, start]);
      expect(found, hasLength(1));
      expect(found.single['duration_s'], 3600);
    });
  });

  group('live text when cut to details only', () {
    test('reconciling a streamed call down to under 10 s clears its live text', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      final start = h.now;
      await h.active(number: second);
      await h.audio(6); // >= 10 s since offHook so finish() keeps live text
      h.sockets.single.emitFinal('hello there', startS: 1);
      await h.advance(1000);
      h.hang();
      await flush();
      final id = h.db.db.select('SELECT id FROM call ORDER BY id DESC LIMIT 1').single['id'] as int;
      expect(h.store.calls.byId(id)!.ingestState, IngestState.awaitingRecording);
      expect(readLiveTranscript(h.db, id), isNotEmpty);

      // Call log reports only 4 s of actual talk.
      h.logEntry(start, number: second, duration: 4);
      await h.brain.reconcileCallLog();
      expect(h.store.calls.byId(id)!.ingestState, IngestState.metadataOnly);
      expect(readLiveTranscript(h.db, id), isEmpty);
    });
  });

  group('after-call OTP shield after recording pick', () {
    test('picking a recording within 2 minutes of hang-up keeps the OTP shield active', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      await h.active(number: second);
      await h.audio(6);
      h.hang();
      await flush();
      final call = h.store.calls.byId(1)!;
      final oldRev = call.ingestRev;
      final file = RecordingCandidate(
        uri: 'file:/tmp/picked.m4a',
        displayName: 'Call_picked.m4a',
        durationMs: 30000,
        sizeBytes: 120000,
        createdAtMs: h.now,
      );
      h.recordings.files.add(file);

      // Manual pick advances ingest_rev within the 2-minute window.
      await h.advance(10000);
      expect(await h.pipeline.pickRecording(call.id, file, waitForQueue: false), isTrue);
      expect(h.store.calls.byId(call.id)!.ingestRev, greaterThan(oldRev));

      // An OTP SMS arrives in the rest of the 2-minute window: shield must still fire.
      await h.advance(5000);
      h.otp('after_pick');
      await flush();
      expect(h.overlay.shields, 1);
      expect(h.db.db.select("SELECT value FROM trust_event WHERE call_id = ? AND kind = 'otp'", [call.id]), hasLength(1));
    });

    test('erasing or marking the Person Private within 2 minutes still turns off the OTP shield', () async {
      final h = Script();
      addTearDown(h.close);
      await h.init();
      await h.active(number: second);
      await h.audio(6);
      h.hang();
      await flush();
      final call = h.store.calls.byId(1)!;

      await h.advance(10000);
      await h.lifecycle.markPrivate(call.personId);
      h.brain.onCommand(const PrivacyChanged());
      await h.advance(5000);
      h.otp('after_private');
      await flush();
      expect(h.overlay.shields, 0);
    });
  });
}

class _ToggleContacts implements ContactsSource {
  _ToggleContacts(this.shouldFail);
  final bool Function() shouldFail;
  @override
  Future<SavedContactInfo?> lookupByNumber(String e164) async {
    if (shouldFail()) throw StateError('contacts unavailable');
    return null;
  }

  @override
  Future<List<SavedContactInfo>> all() async => const [];
}
