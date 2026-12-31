// With both voices on separate sides, the Trust check judges only the Other
// party once the sides are known. Memory and the live text keep the whole call.
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:test/test.dart';
import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  Future<void> feed(Uint8List mix,Uint8List? caller,{bool? sidesKnown,int chunks=4}) async {
    for(var i=0;i<chunks;i++) {
      h.brain.onPcm(mix,caller:caller,sidesKnown:sidesKnown ?? (caller==null ? null : true),
          token:h.brain.token!,audioEpoch:h.brain.audioEpoch!,capturedAtMs:h.now);
      await flush();
      await h.advance(2000);
    }
  }

  test('VoiceGuard hears the caller; the file and the live text get the mix',() async {
    await h.active();
    h.sockets.single.setConnected(true);
    await flush();
    // The User talks, the Other party is silent: nothing to judge.
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:true);
    expect(h.voice.windows,isEmpty);
    expect(h.files.paths.values.single,4*speechPcm.length);
    expect(h.sockets.single.audioBytes,4*speechPcm.length);
    // The Other party talks.
    await feed(Uint8List(speechPcm.length),speechPcm,sidesKnown:true);
    expect(h.voice.windows,isNotEmpty);
    expect(h.files.paths.values.single,8*speechPcm.length);
  });

  test('no caller side: VoiceGuard hears the mix, as with the mic',() async {
    await h.active();
    await feed(speechPcm,null);
    expect(h.voice.windows,isNotEmpty);
  });

  test('unknown sides: no voice is judged, and the raw sides wait for the question',() async {
    await h.active();
    h.voice.defaultLogit=3.0;
    // This voice could be the User's own: it must not warn about the caller.
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:false,chunks:6);
    expect(h.voice.windows,isEmpty);
    expect(h.states.last.level,TrustLevel.checking);
    await h.advance(4000);
    h.hang();
    await flush();
    final id=h.ended.single.callId;
    expect(h.store.m.getMeta(callSidesKey(id)),isNull);
    expect(CallSides.decode(h.store.m.getMeta(unsureSidesKey(id))!).spans.single.user,isTrue);
  });

  test('after a guessed side, fresh checks on the known side can reassure',() async {
    await h.active();
    h.voice.defaultLogit=-3.0;
    await feed(speechPcm,null,sidesKnown:false,chunks:6);
    expect(h.states.last.level,TrustLevel.checking);
    await feed(speechPcm,speechPcm,sidesKnown:true,chunks:6);
    expect(h.states.last.level,TrustLevel.looksReal);
  });

  test('sides unknown for part of the call: recording spans are dropped',() async {
    await h.active();
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:true);
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:false,chunks:1);
    await feed(speechPcm,speechPcm,sidesKnown:true);
    h.hang();
    await flush();
    expect(h.store.m.getMeta(callSidesKey(h.ended.single.callId)),isNull);
  });

  test('the sides stop being known: voice windows, Looks real and spans go',() async {
    await h.active();
    h.voice.defaultLogit=-3.0;
    await feed(speechPcm,speechPcm,sidesKnown:true,chunks:6);
    expect(h.states.last.level,TrustLevel.looksReal);
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:false,chunks:1);
    expect(h.states.last.level,TrustLevel.checking);
    h.hang();
    await flush();
    expect(h.ended.single.finalTrust.level,TrustLevel.notChecked);
    expect(h.store.m.getMeta(callSidesKey(h.ended.single.callId)),isNull);
  });

  test('the sides stop being known: an established warning stays',() async {
    await h.active();
    h.voice.defaultLogit=3.0;
    await feed(speechPcm,speechPcm,sidesKnown:true,chunks:6);
    expect(h.states.last.level,TrustLevel.beCareful);
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:false,chunks:1);
    expect(h.states.last.level,TrustLevel.beCareful);
  });

  test('who spoke when is kept with the recording, at its own times',() async {
    await h.active();
    final ms=speechPcm.length~/32;
    await feed(speechPcm,Uint8List(speechPcm.length),sidesKnown:true); // the User
    await feed(speechPcm,null); // the mic: nobody can tell
    await feed(speechPcm,speechPcm,sidesKnown:true); // the Other party
    h.hang();
    await flush();
    final id=h.ended.single.callId;
    expect(CallSides.decode(h.store.m.getMeta(callSidesKey(id))!).spans,[
      (startMs:0,endMs:4*ms,user:true),
      (startMs:8*ms,endMs:12*ms,user:false),
    ]);
  });

  test('the mic alone keeps nothing',() async {
    await h.active();
    await feed(speechPcm,null);
    await h.advance(10000);
    h.hang();
    await flush();
    expect(h.store.m.getMeta(callSidesKey(h.ended.single.callId)),isNull);
  });
}
