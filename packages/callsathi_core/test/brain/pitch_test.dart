import 'dart:async';
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart';
import 'package:test/test.dart';

import 'script.dart';

class _DelayedEmbedding extends FakeEmbeddingApi {
  _DelayedEmbedding():super(dimensions:64);
  final gate=Completer<void>();

  @override
  Future<List<Float32List>> embed(List<String> texts,{Duration? timeout}) async {
    final result=super.embed(texts,timeout:timeout);
    await gate.future;
    return result;
  }
}

void main() {
  late Script h;
  late _DelayedEmbedding embeddings;
  const settings=BrainSettings(userName:'Asha',pitchMode:true);
  void enable()=>h.brain.onCommand(const SettingsChanged(settings));
  int note({String number=first,String body='# Pricing\nBulk discount available'}) {
    final person=h.store.people.ensureForNumber(number);
    final id=h.store.notes.create(kind:'pitch',personId:person,body:body);
    return h.store.notes.sections(id).single.id;
  }

  setUp(() async {
    embeddings=_DelayedEmbedding();
    h=Script(embeddings:embeddings);
    await h.init();
  });
  tearDown(() async {
    if(!embeddings.gate.isCompleted) embeddings.gate.complete();
    await h.close();
  });

  test('pitch mode defaults off even with pitch Notes for a saved contact',() async {
    h.contacts.contacts.add(saved);
    note();
    await h.active();
    expect(h.sockets,isEmpty);
    expect(h.views.last.pitchSectionId,isNull);
  });

  test('another Person’s pitch and this Person’s general Note do not open a saved stream',() async {
    h.contacts.contacts.add(saved);
    note(number:second);
    h.store.notes.create(kind:'general',personId:h.store.people.ensureForNumber(first),body:'Bulk discount');
    enable();
    await h.active();
    expect(h.sockets,isEmpty);
  });

  test('saved pitch requires speaker and network, matches finals and throttles the overlay',() async {
    h.contacts.contacts.add(saved);
    final id=note(body:'# Pricing\nBulk discount ${'x'*260}');
    enable();
    await h.active(on:false);
    expect(h.sockets,isEmpty);
    h.network.online=false;
    h.speaker(true);
    await flush();
    expect(h.sockets,isEmpty);
    h.network.online=true;
    await flush();
    final socket=h.sockets.single;
    socket.emitPartial('bulk discount',startS:0);
    await flush();
    expect(h.views.last.pitchSectionId,isNull);
    socket.emitFinal('bulk discount',startS:0);
    await h.advance(199);
    expect(h.overlay.updates,isEmpty);
    await h.advance(1);
    final json=h.overlay.updates.single.toJson();
    expect(json['pitchSectionId'],id);
    final view=LiveCallView.fromJson(json);
    expect(view.streaming,isTrue);
    expect(view.pitchSectionId,id);
    expect(view.pitchHeading,'Pricing');
    expect(view.pitchBody,startsWith('Bulk discount'));
    expect(view.pitchBody,hasLength(240));
    expect(view.pitchVia,'keywords');
    expect(embeddings.calls,0);

    h.brain.onCommand(SettingsChanged(settings.copyWith(pitchMode:false)));
    await h.advance(200);
    expect(socket.stopped,isTrue);
    expect(h.overlay.updates.last.toJson().keys.where((k)=>k.startsWith('pitch')),isEmpty);
  });

  test('pitch can follow an already streaming Unsaved person',() async {
    final id=note();
    await h.active();
    final socket=h.sockets.single;
    socket.emitFinal('bulk discount',startS:0);
    await flush();
    expect(h.views.last.pitchSectionId,isNull);
    enable();
    socket.emitFinal('bulk discount',startS:3);
    await flush();
    expect(h.views.last.pitchSectionId,id);
    expect(h.sockets.single,same(socket));
  });

  test('Private gate precedes pitch: the voice check only',() async {
    note();
    h.store.gate.addNumbers([first]);
    enable();
    await h.active();
    expect(h.brain.phase,BrainPhase.active);
    expect(h.sockets,isEmpty);
    expect(h.mic.starts,hasLength(1));
    expect(h.files.opened,isEmpty);
    expect(h.views,isEmpty);
  });

  test('even a replay with matching sandbox Notes never invokes pitch',() async {
    h.sandbox.memory.notes.create(kind:'pitch',body:'Bulk discount');
    enable();
    h.brain.replayWav(Uint8List.fromList([...IoCaptureFiles.wavHeader(3200),...Uint8List(3200)]),e164:first);
    h.simSockets.single.emitFinal('bulk discount',startS:0);
    await flush();
    expect(h.views.last.replay,isTrue);
    expect(h.views.last.pitchSectionId,isNull);
    expect(h.sockets,isEmpty);
  });

  Future<int> pendingMatch() async {
    final id=note();
    const text='wholesale rates';
    final vector=embeddings.vectorFor(text);
    h.db.db.execute('UPDATE note_section SET embedding=? WHERE id=?',[vector.buffer.asUint8List(),id]);
    enable();
    await h.active();
    h.sockets.single.emitFinal(text,startS:0);
    await flush();
    expect(embeddings.calls,1);
    expect(h.views.last.pitchSectionId,isNull);
    return id;
  }

  test('a current vector match reaches the overlay',() async {
    final id=await pendingMatch();
    embeddings.gate.complete();
    await h.advance(200);
    expect(h.overlay.updates.last.pitchSectionId,id);
    expect(h.overlay.updates.last.pitchVia,'meaning');
  });

  test('hang-up invalidates a pending match even during a new call',() async {
    await pendingMatch();
    h.hang();
    await h.advance(1);
    await h.active(number:second);
    embeddings.gate.complete();
    await h.advance(200);
    expect(h.views.every((v)=>v.pitchSectionId==null),isTrue);
  });

  test('old epoch results cannot surface on reconnect or a later miss',() async {
    await pendingMatch();
    h.speaker(false);
    h.speaker(true);
    await flush();
    expect(h.sockets,hasLength(2));
    embeddings.gate.complete();
    await flush();
    h.sockets.last.emitFinal('unrelated words',startS:0);
    await h.advance(200);
    expect(h.views.every((v)=>v.pitchSectionId==null),isTrue);
    expect(h.overlay.updates.last.pitchSectionId,isNull);
    expect(embeddings.calls,1);
  });

  group('Quick answer', () {
    test('the latest two segments of the current call, bound to its Person', () async {
      enable();
      await h.active();
      final socket=h.sockets.single;
      socket.emitFinal('Namaste ji',startS:0);
      socket.emitFinal('aapke tiles ka rate kya hai',startS:2);
      socket.emitFinal('bulk mein discount milega?',startS:4);
      await flush();
      final q=h.brain.quickAnswerQuery(h.brain.token!)!;
      expect(q.question,'aapke tiles ka rate kya hai bulk mein discount milega?');
      expect(q.personId,h.store.people.byNumber(first)!.id);
    });

    test('still the latest words late in a long call', () async {
      enable();
      await h.active();
      final socket=h.sockets.single;
      for(var i=0;i<80;i++) {
        socket.emitFinal('line $i ${'baat ' * 20}',startS:i*3.0);
      }
      socket.emitFinal('aapke tiles ka rate kya hai',startS:300);
      socket.emitFinal('bulk mein discount milega?',startS:303);
      await flush();
      expect(h.brain.quickAnswerQuery(h.brain.token!)!.question,'aapke tiles ka rate kya hai bulk mein discount milega?');
    });

    test('nothing for another token, pitch mode off, no words or a Private caller', () async {
      await h.active();
      h.sockets.single.emitFinal('rate kya hai',startS:0);
      await flush();
      final token=h.brain.token!;
      expect(h.brain.quickAnswerQuery(token),isNull,reason:'pitch mode is off');
      enable();
      await flush();
      expect(h.brain.quickAnswerQuery('other-call'),isNull);
      expect(h.brain.quickAnswerQuery(token),isNotNull);
      await h.lifecycle.markPrivate(h.store.people.byNumber(first)!.id);
      h.brain.onCommand(const PrivacyChanged());
      await flush();
      expect(h.brain.quickAnswerQuery(token),isNull);
    });

    test('no words yet means no question', () async {
      enable();
      await h.active();
      expect(h.brain.quickAnswerQuery(h.brain.token!),isNull);
    });
  });
}
