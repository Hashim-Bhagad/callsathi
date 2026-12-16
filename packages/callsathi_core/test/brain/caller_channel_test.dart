// With both voices on separate sides, the Trust check judges only the Other
// party. Memory and the live text keep the whole call.
import 'dart:typed_data';

import 'package:test/test.dart';
import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  Future<void> feed(Uint8List mix,Uint8List? caller) async {
    for(var i=0;i<4;i++) {
      h.brain.onPcm(mix,caller:caller,token:h.brain.token!,audioEpoch:h.brain.audioEpoch!,capturedAtMs:h.now);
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
}
