// Without call audio the Trust check cannot run, and it must say why. The
// speaker does not matter then, so it never asks the User to turn it on.
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart' show FusionInput, TrustFusion, TrustReasons;
import 'package:test/test.dart';
import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  List<String> codes() => [for(final r in h.states.last.reasons) r.code];

  test('call audio off: Not checked says "Call audio is off", never "Turn on the speaker"',() async {
    h.mic.startError=const CaptureDeclined();
    await h.active(on:false);
    expect(h.mic.starts,hasLength(1));
    expect(h.states.last.level,TrustLevel.notChecked);
    expect(codes(),['audio_off']);
    expect(h.states.last.banner,isNot(TrustBanner.turnOnSpeaker));
    expect(h.sockets,isEmpty);
    // Turning the speaker on changes nothing while there is no audio.
    h.speaker(true);
    await flush();
    expect(codes(),['audio_off']);
    // No recording is looked for: the Call says so at once.
    await h.advance(30000);
    h.hang();
    await flush();
    final call=h.store.calls.byId(h.ended.single.callId)!;
    expect(call.ingestState,IngestState.metadataOnly);
    expect(h.count('job'),0);
  });

  test('call audio turned off during a call: no Live check, no file and no search for a recording',() async {
    await h.active();
    h.brain.onPcm(speechPcm,token:h.brain.token!,audioEpoch:h.brain.audioEpoch!,capturedAtMs:h.now);
    await flush();
    h.brain.onCaptureLost(token:h.brain.token!,audioEpoch:h.brain.audioEpoch!,declined:true);
    await flush();
    expect(codes(),['audio_off']);
    h.brain.onCommand(StartLiveCheck(h.brain.token!));
    await flush();
    expect(h.brain.challengeId,0);
    expect(h.files.paths,isEmpty);
    await h.advance(30000);
    h.hang();
    await flush();
    expect(h.store.calls.byId(h.ended.single.callId)!.ingestState,IngestState.metadataOnly);
    expect(h.count('job'),0);
  });

  test('a microphone that cannot start says so, with the speaker on or off',() async {
    h.mic.startError=StateError('busy');
    await h.active(on:true);
    expect(h.states.last.level,TrustLevel.notChecked);
    expect(codes(),['mic_unavailable']);
    h.speaker(false);
    await flush();
    expect(codes(),['mic_unavailable']);
    expect(h.states.last.banner,isNot(TrustBanner.turnOnSpeaker));
  });

  test('with audio, the speaker still decides: off asks to turn it on',() async {
    await h.active(on:false);
    expect(codes(),['speaker_off']);
    expect(h.states.last.banner,TrustBanner.turnOnSpeaker);
  });

  test('fusion: no audio wins over the speaker, a warning still wins over no audio',() {
    const quiet=FusionInput(party:PartyKind.unsavedPerson,speakerOn:false,noAudio:TrustReasons.audioOff);
    expect(TrustFusion.evaluate(quiet).reasons,[TrustReasons.audioOff]);
    expect(TrustFusion.evaluate(quiet).level,TrustLevel.notChecked);
    final warned=FusionInput(party:PartyKind.unsavedPerson,noAudio:TrustReasons.audioOff,
        confirmedStrong:[TrustReasons.livenessFailed]);
    expect(TrustFusion.evaluate(warned).level,isNot(TrustLevel.notChecked));
  });
}
