// The overlay's small facts: what ran the voice check, how long it took, and
// how much of the call's audio was really sent out.
import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:test/test.dart';

import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  LiveStats stats()=>h.views.last.stats!;

  test('the last voice check is the measured one, with the provider that ran it',() async {
    await h.active();
    expect((stats().provider,stats().windowMs),(null,null),reason:'nothing measured yet');
    final gate=h.voice.gate=Completer<void>();
    await h.audio(2);
    h.pcm();
    await flush();
    expect(h.voice.windows,hasLength(1));
    expect(stats().windowMs,isNull,reason:'still running');
    await h.advance(69);
    gate.complete();
    await h.advance(0);
    expect((stats().provider,stats().windowMs),('CPU',69));
  });

  test('audio sent counts what the open stream got, from its first chunk',() async {
    await h.active();
    expect(stats().audioSentMs,0);
    h.pcm(speechPcm.sublist(0,3200));
    await flush();
    expect(stats().audioSentMs,100,reason:'never "none" while audio goes out');
    await h.audio(2);
    final sent=h.sockets.last.audioBytes;
    expect(stats().audioSentMs,sent~/32);
  });

  test('nothing is sent for a Saved contact until the tap, or on the earpiece',() async {
    h.contacts.contacts.add(saved);
    await h.active();
    await h.audio(3);
    expect(h.sockets,isEmpty);
    expect(stats().audioSentMs,0);
    expect(stats().windowMs,isNotNull,reason:'the voice check still runs on the phone');
  });

  test('the next call starts from zero',() async {
    await h.active();
    await h.audio(2);
    expect(stats().audioSentMs,greaterThan(0));
    h.hang();
    await flush();
    await h.advance(5000);
    await h.active(number:second);
    expect((stats().audioSentMs,stats().windowMs),(0,null));
  });

  test('a view with the facts round trips, and old frames still parse',() {
    const v=LiveCallView(trust:TrustState.initial,stats:LiveStats(provider:'QNN_HTP',windowMs:69,audioSentMs:0));
    final back=LiveCallView.fromJson(v.toJson()).stats!;
    expect((back.provider,back.windowMs,back.audioSentMs),('QNN_HTP',69,0));
    expect(LiveCallView.fromJson(const LiveCallView(trust:TrustState.initial).toJson()).stats,isNull);
  });
}
