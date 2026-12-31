import 'dart:async';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';

import 'script.dart';

void main() {
  late Script h;
  setUp(() async {
    h = Script();
    await h.init();
  });
  tearDown(() => h.close());

  test('a slow engine accepts only the newest eligible pending window', () async {
    await h.active();
    final gate = Completer<void>();
    h.voice.gate = gate;
    final start = h.now;
    await h.audio(7);
    expect(h.voice.windows, hasLength(1));
    gate.complete();
    await flush();
    expect(h.voice.windows, hasLength(2));
    final scores = h.store.trustEvents.forCall(1).where((e) => e.kind == 'voice');
    expect(scores.map((e) => e.detail?['t']), [start + 4000, start + 12000]);
  });

  test('a slow microphone stop gates the next start and stale PCM is dropped', () async {
    await h.active();
    final gate = Completer<void>();
    h.mic.stopGate = gate;
    final firstMic = h.mic.starts.single;
    h.hang();
    await h.active(number: second);
    expect(h.mic.starts, hasLength(1));
    expect(h.mic.stops, [firstMic]);
    h.brain.onPcm(speechPcm, token: firstMic.token, audioEpoch: firstMic.audioEpoch, capturedAtMs: h.now);
    gate.complete();
    await flush();
    expect(h.mic.starts, hasLength(2));
    expect(h.sockets.last.audioBytes, 0);
  });

  test('a queued WAV is removed on privacy revocation before recording discovery', () async {
    await h.active();
    await h.audio(6);
    h.hang();
    await flush();
    expect(h.files.paths.keys.single, endsWith('.wav'));
    await h.lifecycle.markPrivate(h.store.people.byNumber(first)!.id);
    h.brain.onCommand(const PrivacyChanged());
    await flush();
    expect(h.files.paths, isEmpty);
    // Only finished file cleanup may remain, with its paths already cleared.
    expect(h.store.m.db.select("SELECT 1 FROM job WHERE NOT (kind = 'cleanup' AND state = 'done' AND payload_json IS NULL)"), isEmpty);
    expect(h.count('call'), 0);
  });

  test('an interrupted WAV write still hands recording discovery to Memory', () async {
    await h.active();
    h.files.failClose = true;
    await h.audio(6);
    h.hang();
    await flush();
    expect(h.files.paths, isEmpty);
    expect(h.ended.single.tempWavPath, isNull);
    expect(h.store.jobs.recent().single.kind, JobKind.findRecording);
    expect(h.db.getMeta('guard.active.v1'), isNull);
  });

  test('missed and unresolved attempts never open a microphone or shield window', () async {
    h.ring();
    await h.advance(10000);
    h.hang();
    await h.advance(1);
    h.otp('missed');
    h.off();
    await h.advance(5000);
    h.ring(number: second);
    h.otp('unresolved');
    h.hang();
    await flush();
    expect(h.store.calls.byId(1)!.direction, CallDirection.missed);
    expect(h.count('call'), 1);
    expect(h.count('job'), 0);
    expect(h.mic.starts, isEmpty);
    expect(h.overlay.shields, 0);
  });

  test('a fresh same-number RINGING edge is call waiting even within three seconds', () async {
    await h.active();
    await h.advance(1000);
    h.ring(source: CallEventSource.phoneState);
    h.off();
    await flush();
    expect(h.mic.stops, [h.mic.starts.single]);
    expect(h.overlay.dismissals, 1);
    expect(h.files.paths, isEmpty);
    h.hang();
    await flush();
    expect(h.store.calls.byId(1)!.ingestState, IngestState.metadataOnly);
  });

  test('a screened ring with no phone state times out so later calls still work', () async {
    h.ring(number: first, source: CallEventSource.screening);
    await flush();
    expect(h.brain.phase, BrainPhase.prepared);
    expect(h.overlay.shows, hasLength(1));
    await h.advance(75000);
    expect(h.brain.phase, BrainPhase.idle);
    expect(h.overlay.dismissals, 1);
    expect(h.store.calls.byId(1)!.direction, CallDirection.missed);
    expect(h.db.getMeta('guard.active.v1'), isNull);
    // A second screened call gets its brief too.
    h.ring(number: second, source: CallEventSource.screening);
    await flush();
    expect(h.brain.phase, BrainPhase.prepared);
    expect(h.overlay.shows, hasLength(2));
  });

  test('a call whose phone state is heard does not time out, ringing or answered', () async {
    h.ring(number: first, source: CallEventSource.screening);
    h.ring(number: first, source: CallEventSource.phoneState);
    await h.advance(90000);
    expect(h.brain.phase, BrainPhase.prepared);
    h.off();
    await h.advance(90000);
    expect(h.brain.phase, BrainPhase.active);
  });

  test('an open call left from before an unreadable phone state is closed, and later calls work', () async {
    h.ring(number: first, source: CallEventSource.screening);
    await flush();
    await h.brain.dispose();
    h.phoneStateUnknown = true;
    await h.start();
    await h.advance(75000);
    expect(h.brain.phase, BrainPhase.idle);
    expect(h.store.calls.byId(1)!.endedAt, isNotNull);
    expect(h.db.getMeta('guard.active.v1'), isNull);
    await h.advance(1000);
    h.ring(number: second, source: CallEventSource.screening);
    await flush();
    expect(h.brain.phase, BrainPhase.prepared);
  });

  test('turning protection off closes the open call, a plain service stop does not', () async {
    await h.active();
    await h.brain.dispose();
    expect(h.store.calls.byId(1)!.endedAt, isNull);
    await h.start(snapshot: const PhoneSnapshot(offHook: true));
    await h.brain.dispose(closeCall: true);
    final call = h.store.calls.byId(1)!;
    expect(call.endedAt, isNotNull);
    expect(call.ingestState, IngestState.metadataOnly);
    expect(h.db.getMeta('guard.active.v1'), isNull);
  });

  test('an OTP shield that cannot open is stored as not shown', () async {
    await h.brain.dispose();
    final blocked = _BlockedOverlay();
    h.otherOverlay = blocked;
    await h.start();
    await h.active();
    h.otp('blocked-1');
    await flush();
    await h.brain.dispose();
    expect(blocked.attempts, 1);
    final row = h.db.db.select("SELECT value FROM trust_event WHERE kind = 'otp'").single;
    expect(row['value'], 'not_shown');
  });
}

class _BlockedOverlay implements OverlaySink {
  int attempts = 0;
  @override
  Future<void> show(LiveCallView view) async {}
  @override
  Future<void> update(LiveCallView view) async {}
  @override
  Future<void> dismiss() async {}
  @override
  Future<void> showOtpShield() async {
    attempts++;
    throw StateError('no window');
  }
}
