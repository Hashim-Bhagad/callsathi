// With both voices on separate sides, the Trust check judges only the Other
// party. Memory and the live text keep the whole call.
import 'dart:typed_data';

import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/trust.dart' show VoiceSource;
import 'package:test/test.dart';
import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  Future<void> feed(Uint8List mix,Uint8List? caller,{VoiceSource source=VoiceSource.other}) async {
    for(var i=0;i<4;i++) {
      h.brain.onPcm(mix,caller:caller,token:h.brain.token!,audioEpoch:h.brain.audioEpoch!,capturedAtMs:h.now,
          source:source);
      await flush();
      await h.advance(2000);
    }
  }

  test('VoiceGuard hears the caller; the file and the live text get the mix',() async {
    await h.active();
    h.sockets.single.setConnected(true);
    await flush();
    // The User talks, the Other party is silent: nothing to judge.
    await feed(speechPcm,Uint8List(speechPcm.length));
    expect(h.voice.windows,isEmpty);
    expect(h.files.paths.values.single,4*speechPcm.length);
    expect(h.sockets.single.audioBytes,4*speechPcm.length);
    // The Other party talks.
    await feed(Uint8List(speechPcm.length),speechPcm);
    expect(h.voice.windows,isNotEmpty);
    expect(h.files.paths.values.single,8*speechPcm.length);
  });

  test('no caller side: VoiceGuard hears the mix, as with the mic',() async {
    await h.active();
    await feed(speechPcm,null);
    expect(h.voice.windows,isNotEmpty);
  });

  test('who spoke when is kept with the recording, at its own times',() async {
    await h.active();
    final ms=speechPcm.length~/32;
    await feed(speechPcm,Uint8List(speechPcm.length)); // the User
    await feed(speechPcm,null); // the mic: nobody can tell
    await feed(speechPcm,speechPcm); // the Other party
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

  test('each voice row keeps where its sound came from',() async {
    await h.active();
    await feed(speechPcm,speechPcm,source:VoiceSource.callAudio);
    final rows=h.store.trustEvents.forCall(1).where((e)=>e.kind=='voice').toList();
    expect(rows,isNotEmpty);
    expect(rows.map((e)=>e.detail?['source']).toSet(),{'call_audio'});
  });

  test('without a source the rows say other',() async {
    await h.active();
    await feed(speechPcm,null);
    final rows=h.store.trustEvents.forCall(1).where((e)=>e.kind=='voice').toList();
    expect(rows.map((e)=>e.detail?['source']).toSet(),{'other'});
  });
}
