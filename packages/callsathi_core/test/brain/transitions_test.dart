import 'dart:async';
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import '../trust/helpers.dart' show bytesOf, tone;
import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  test('15 only fresh contiguous speaker windows count after route changes',() async {
    await h.active(on:false);
    await h.audio(2);
    expect(h.voice.windows,isEmpty);
    h.speaker(true);
    await h.audio(4);
    final gate=Completer<void>();
    h.voice.gate=gate;
    h.voice.defaultLogit=3;
    await h.audio(1);
    h.speaker(false);
    await h.advance(2000);
    h.speaker(true);
    gate.complete();
    await flush();
    h.voice.defaultLogit=-3;
    await h.audio(4);
    expect(h.levels,[n,c,n,c]);
    await h.audio(1);
    expect(h.levels,[n,c,n,c,g]);
    h.hang();
    await flush();
    expect(h.store.calls.byId(1)!.speakerOnS,20);
    expect(h.store.calls.byId(1)!.voiceLivePMax,lessThan(.1));
  });

  test('15b a call that ends while Checking is stored as Not checked, with the reason',() async {
    await h.active();
    await h.audio(2);
    expect(h.levels,[c]);
    h.hang();
    await flush();
    final end=h.ended.single.finalTrust;
    expect(end.level,n);
    expect(end.reasons.map((x)=>x.code),['ended_undecided']);
    expect(h.store.calls.byId(1)!.trustLevel,n);
  });

  test('16 offline voice survives socket drop and new connection gets only fresh PCM',() async {
    await h.active();
    await h.audio(5);
    final old=h.sockets.single;
    final before=old.audioBytes;
    old.setConnected(false);
    h.network.online=false;
    await flush();
    h.voice.defaultLogit=3;
    await h.audio(2);
    expect(h.levels,[c,g,y]);
    expect(h.states.last.reasons.map((x)=>x.code),contains('offline'));
    expect(old.audioBytes,before);
    h.network.online=true;
    await flush();
    expect(h.sockets,hasLength(2));
    expect(h.sockets.last.audioBytes,0);
    old.emitFinal(request,startS:0);
    h.pcm();
    await h.confirm();
    h.sockets.last.emitFinal(request,startS:0);
    await h.advance(5000);
    expect(h.sockets.last.audioBytes,speechPcm.length);
    expect(h.llm.requests,hasLength(1));
    expect(h.levels,[c,g,y,r]);
    expect(h.sms.sent,hasLength(1));
    h.hang();
    await flush();
    expect(h.count('call'),1);
  });

  test('the overlay caps red on a socket drop and the timeline retains the warning', () async {
    await h.active();
    await h.confirm();
    await h.advance(400);
    expect(h.overlay.updates.last.trust.level, r);
    h.sockets.single.setConnected(false);
    await h.advance(400);
    final offline = h.overlay.updates.last.trust;
    expect(offline.level, y);
    expect(offline.reasons.map((reason) => reason.code), contains('offline'));
    h.sockets.single.setConnected(true);
    await h.advance(400);
    expect(h.overlay.updates.last.trust.level, r);
    final timeline = h.store.trustEvents.forCall(1).where((e) => e.kind == 'level');
    expect(timeline.map((e) => e.value), [r.wire, y.wire, r.wire]);
  });

  test('17 ringback and silence never score, log duration determines outgoing eligibility',() async {
    final at=h.now;
    const outgoing=CallDirection.outgoing;
    await h.active(direction:outgoing);
    await h.audio(4,frame:bytesOf(tone(32000,400)));
    await h.audio(3,frame:Uint8List(64000));
    h.logEntry(at,duration:0,direction:outgoing);
    h.hang();
    await h.brain.reconcileCallLog();
    await h.advance(3000);
    expect(h.levels,[c]);
    expect(h.voice.windows,isEmpty);
    expect(h.stt.uploads,isEmpty);
    expect(h.store.calls.byId(1)!.direction,outgoing);
    expect(h.store.calls.byId(1)!.ingestState,IngestState.metadataOnly);
    expect(h.store.jobs.hasActive(1),isFalse);
    final next=h.now;
    await h.active(direction:outgoing);
    await h.audio(7);
    h.logEntry(next,duration:11,direction:outgoing);
    h.hang();
    await h.brain.reconcileCallLog();
    expect(h.levels,[c,g]);
    expect(h.store.calls.byId(2)!.durationS,11);
    expect(h.store.jobs.recent().where((j)=>j.callId==2),hasLength(1));
    // Just ended: the recording search polls on its usual schedule, so the
    // file the dialer is still writing is read twice before it is used.
    for(var i=0;i<4 && h.stt.uploads.isEmpty;i++) {
      await h.advance(45000);
      await h.brain.drainDueJobs();
    }
    expect(h.stt.uploads,hasLength(1));
  });

  test('18 slow inference cannot score the next call or unload its model',() async {
    await h.active();
    final gate=Completer<void>();
    h.voice.gate=gate;
    h.voice.enqueue([3]);
    await h.audio(7);
    expect(h.voice.windows,hasLength(1));
    final old=h.mic.starts.single;
    h.hang();
    await h.advance(1);
    await h.active(number:second);
    h.brain.onPcm(speechPcm,token:old.token,audioEpoch:old.audioEpoch,capturedAtMs:h.now);
    expect(h.sockets.last.audioBytes,0);
    await h.audio(3);
    expect(h.voice.windows,hasLength(1));
    gate.complete();
    await flush();
    await h.audio(3);
    await h.advance(30000);
    expect(h.voice.loads,1);
    expect(h.voice.unloads,0);
    expect(h.states.last.level,g);
    expect(h.store.trustEvents.forCall(1).where((e)=>e.kind=='voice'),isEmpty);
    expect(h.store.trustEvents.forCall(2).where((e)=>e.kind=='voice'),hasLength(3));
    h.hang();
    await h.advance(30000);
    expect(h.voice.unloads,1);
    expect(h.ended,hasLength(2));
  });

  test('19 timeout fallback is display-only and pending liveness is inconclusive at hang-up',() async {
    final gate=Completer<ChatResult>();
    h.llm.responder=(_)=>gate.future;
    await h.active();
    final socket=h.sockets.single;
    socket.emitFinal(request,startS:0);
    await h.advance(4000);
    expect(h.levels,[c,y]);
    socket.emitFinal(request,startS:4);
    await h.advance(10000);
    expect(h.levels,[c,y,r]);
    expect(h.sms.sent,isEmpty);
    socket.emitFinal(request,startS:14);
    h.brain.onCommand(StartLiveCheck(h.brain.token!));
    await flush();
    expect(h.views.last.liveness?.status,LivenessStatus.pending);
    h.hang();
    gate.complete(response(answer()));
    await h.advance(31000);
    expect(h.ended.single.finalTrust.level,r);
    expect(h.store.trustEvents.forCall(1).where((e)=>e.kind=='liveness').map((e)=>e.value),
        ['started','inconclusive']);
    expect(h.alerts,isEmpty);
  });

  test('20 WAV replay uses isolated Memory, simulated actions and yields to a real ring',() async {
    final pcm=Uint8List(320000);
    final wav=Uint8List.fromList([...IoCaptureFiles.wavHeader(pcm.length),...pcm]);
    h.brain.replayWav(wav,e164:first);
    await flush();
    h.llm.enqueueJson(answer());
    h.simSockets.single.emitFinal(request,startS:0);
    await flush();
    h.otp('synthetic',replay:true);
    await h.advance(5500);
    expect(h.ended,isEmpty);
    expect(h.views.every((v)=>v.replay),isTrue);
    expect(h.overlay.shows.single.replay,isTrue);
    expect(h.overlay.updates.every((v)=>v.replay),isTrue);
    expect(h.simSockets.single.audioBytes,greaterThan(0));
    expect(h.sandbox.shields,1);
    expect(h.sandbox.sms.sends,1);
    expect(h.mic.starts,isEmpty);
    expect(h.sms.sent,isEmpty);
    expect(h.overlay.shields,0);
    expect(h.count('person'),0);
    h.ring(number:second);
    h.off();
    await h.advance(11000);
    expect(h.simSockets.single.stopped,isTrue);
    expect(h.ended.single.replay,isTrue);
    final row=h.sandbox.memory.calls.byId(1)!;
    expect(row.sourceKey,startsWith('replay:'));
    expect(row.isReplay,isTrue);
    expect(h.store.people.byNumber(first),isNull);
    expect(h.mic.starts,hasLength(1));
    expect(h.views.last.replay,isFalse);
    expect(h.recordings.queries,isEmpty);
    expect(h.sms.sent,isEmpty);
  });

  test('a lookup finishing after IDLE cannot create a Call or acquire the mic',() async {
    await h.brain.dispose();
    final source=_HeldContacts();
    await h.start(source:source);
    h.ring();
    h.off();
    h.hang();
    source.gate.complete(saved);
    await flush();
    expect(h.count('call'),0);
    expect(h.mic.starts,isEmpty);
    expect(h.overlay.shows,isEmpty);
  });

  test('a wall clock jump cannot accelerate a confirmed emergency hold',() async {
    await h.active();
    await h.confirm();
    h.wall.advance(const Duration(days:1));
    await h.advance(4800);
    expect(h.sms.sent,isEmpty);
    await h.advance(200);
    expect(h.sms.sent,hasLength(1));
  });

  test('a deleted Call cannot claim a late finished WAV or overwrite a reused id',() async {
    await h.active();
    await h.audio(6);
    final gate=Completer<void>();
    h.files.closeGate=gate;
    h.hang();
    await flush();
    await h.lifecycle.deletePerson(h.store.calls.byId(1)!.personId);
    await h.advance(1);
    await h.active(number:second);
    gate.complete();
    await flush();
    expect(h.ended,isEmpty);
    expect(h.files.paths.keys.single,endsWith('.part'));
    expect(h.store.calls.byId(1)!.endedAt,isNull);
    expect(h.count('job'),0);
  });

  test('previous OTP window resumes after restart, but never during a Private call',() async {
    await h.active();
    await h.advance(1000);
    h.hang();
    await flush();
    await h.brain.dispose();
    await h.start();
    await h.advance(1);
    h.store.gate.addNumbers([second]);
    h.ring(number:second);
    h.otp('private');
    h.hang();
    await flush();
    expect(h.overlay.shields,0);
    h.otp('fresh');
    await flush();
    expect(h.overlay.shields,1);
  });

  test('manual liveness results and Saved streaming opt-in are scoped to their call',() async {
    h.contacts.contacts.add(saved);
    await h.active();
    final key=h.brain.token!;
    h.brain.onCommand(StartLiveCheck(key));
    final old=h.brain.challengeId!;
    await h.advance(30000);
    h.brain.onCommand(StartLiveCheck(key));
    h.brain.onCommand(SubmitManualLiveness(key,challengeId:old,repeated:false));
    await flush();
    expect(h.views.last.liveness?.status,LivenessStatus.pending);
    h.brain.onCommand(CheckWhatTheyAreSaying(key));
    await h.confirm();
    expect(h.states.last.level,r);
    h.hang();
    await h.advance(1);
    await h.active();
    h.brain.onCommand(CheckWhatTheyAreSaying(key));
    expect(h.sockets,hasLength(1));
    expect(h.states.last.level,c);
  });

  test('Check words on every call streams a Saved contact without a tap',() async {
    h.contacts.contacts.add(saved);
    await h.active();
    expect(h.sockets,isEmpty);
    h.hang();
    await h.advance(1);
    h.brain.onCommand(const SettingsChanged(BrainSettings(userName:'Asha',emergencyContactE164:'+919800000001',
        allowSavedOptIn:true,liveCheckAllCalls:true)));
    await flush();
    await h.active();
    expect(h.sockets,hasLength(1));
    await h.confirm();
    expect(h.states.last.level,r);
  });
}

class _HeldContacts extends FakeContactsSource {
  final gate=Completer<SavedContactInfo?>();
  @override
  Future<SavedContactInfo?> lookupByNumber(String e164)=>gate.future;
}
