import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart' show RecordingWidgetRefresher;
import 'package:test/test.dart';
import '../ingest/harness.dart' show standardDigest;
import 'script.dart';

void main() {
  late Script h;
  setUp(() async {h=Script(); await h.init();});
  tearDown(()=>h.close());

  void absent() {
    for(final table in ['person','call','trust_event','turn','passage','passage_fts','person_fts','job']) {
      expect(h.count(table),0,reason:table);
    }
    expect(h.files.paths,isEmpty);
    expect(h.vectors.upserts,isEmpty);
  }

  // A Private person's call: the voice check may run on the phone, but
  // nothing is kept, streamed, shielded or texted.
  void keepsNothing() {
    expect(h.files.opened,isEmpty);
    expect(h.sockets,isEmpty);
    expect(h.overlay.shields,0);
    expect(h.sms.sent,isEmpty);
    expect(h.ended,isEmpty);
    absent();
  }

  test('01 Private screening, duplicate ring, OFFHOOK and log: voice check only, nothing kept',() async {
    h.store.gate.addNumbers([first]);
    h.logEntry(h.now);
    h.ring(number:'9812345678');
    h.ring(source:CallEventSource.phoneState);
    h.off();
    h.pcm();
    h.otp('a');
    h.hang();
    await h.brain.reconcileCallLog();
    expect(h.states,isNotEmpty,reason:'a voice-only session started');
    expect(h.overlay.shows,isEmpty,reason:'no warning, so nothing on screen');
    keepsNothing();
  });
  test('02 numberless OFFHOOK never records while waiting for Private identity',() async {
    h.store.gate.addNumbers([first]);
    h.off();
    h.pcm();
    await h.advance(2300);
    h.ring();
    h.pcm();
    h.hang();
    await flush();
    expect(h.voice.windows,isEmpty);
    expect(h.overlay.shows,isEmpty);
    keepsNothing();
  });
  test('02b a Private call with an AI voice warns on screen, and keeps nothing',() async {
    h.store.gate.addNumbers([first]);
    await h.active();
    await h.audio(5);
    expect(h.levels,[c,g]);
    expect(h.overlay.shows,isEmpty,reason:'Looks real stays out of sight');
    // Neither the tap nor "every call" may stream a Private person's words.
    h.brain.onCommand(CheckWhatTheyAreSaying(h.brain.token!));
    h.voice.defaultLogit=3;
    await h.audio(2);
    expect(h.levels,[c,g,y]);
    expect(h.overlay.shows,hasLength(1));
    expect(h.brain.voiceOnly,isTrue);
    expect(h.brain.isLiveCall(h.brain.token!),isTrue);
    expect(h.brain.isLiveCall('previous'),isFalse);
    expect(h.brain.quickAnswerQuery(h.brain.token!),isNull);
    expect(h.brain.liveCallFor(h.brain.token!),isNull);
    final privateToken=h.brain.token!;
    h.otp('high',financial:false);
    await flush();
    h.hang();
    await h.advance(60000);
    expect(h.brain.voiceOnly,isFalse);
    expect(h.brain.isLiveCall(privateToken),isFalse);
    h.otp('after');
    await h.brain.reconcileCallLog();
    expect(h.mic.starts,hasLength(1),reason:'the voice check listens');
    expect(h.mic.stops,hasLength(1));
    keepsNothing();
  });
  test('02c a Private Saved contact found by lookup gets the voice check only',() async {
    h.contacts.contacts.add(saved);
    h.db.db.execute('INSERT INTO private_contact(lookup_key) VALUES (?)',[saved.lookupKey]);
    await h.active();
    expect(h.brain.phase,BrainPhase.active);
    expect(h.brain.voiceOnly,isTrue);
    expect(h.brain.isLiveCall(h.brain.token!),isTrue);
    expect(h.brain.liveCallFor(h.brain.token!),isNull);
    h.voice.defaultLogit=3;
    await h.audio(7);
    expect(h.levels.last,y);
    expect(h.views.last.otherPartyName,'Raju');
    expect(h.views.last.brief?.personId,isNull,reason:'no Memory read');
    h.hang();
    await flush();
    keepsNothing();
  });
  test('03 Mark Private invalidates capture, inference and confirmation',() async {
    final start=h.now;
    await h.active();
    final inference=Completer<void>();
    h.voice.gate=inference;
    await h.audio(3);
    expect(h.voice.windows,hasLength(1));
    final pending=Completer<ChatResult>();
    h.llm.responder=(_)=>pending.future;
    h.sockets.single.emitFinal(request,startS:1);
    await flush();
    expect(h.llm.requests,hasLength(1));
    expect(h.files.paths.values.single,greaterThan(0));
    await h.lifecycle.markPrivate(h.store.people.byNumber(first)!.id);
    h.brain.onCommand(const PrivacyChanged());
    await flush();
    expect(h.overlay.dismissals,1);
    expect(h.mic.stops,hasLength(1));
    expect(h.sockets.single.stopped,isTrue);
    inference.complete();
    pending.complete(response(answer()));
    await h.advance(10000);
    h.logEntry(start);
    h.hang();
    await h.brain.reconcileCallLog();
    expect(h.levels,[c]);
    expect(h.sms.sent,isEmpty);
    expect(h.count('private_number'),1);
    absent();
  });
  test('04 Other party attribution, continuous hold and repeated requests send once',() async {
    await h.active();
    await h.confirm();
    expect(h.states.map((s)=>(s.level,s.banner)),[(c,null),(c,TrustBanner.checkingWhatWasSaid),(r,TrustBanner.callBack)]);
    await h.advance(4800);
    expect(h.sms.sent,isEmpty);
    await h.advance(200);
    expect(h.sms.sent,hasLength(1));
    await h.confirm(at:6);
    await h.advance(8100);
    h.hang();
    await flush();
    expect(h.sms.sent,hasLength(1));
    expect(h.alerts,['sent']);
    expect(h.count('call'),1);
    expect(h.ended.single.finalTrust.level,r);
  });
  test('05 hang up at 4.9 s freezes red without an alert',() async {
    await h.active();
    await h.confirm();
    await h.advance(4900);
    h.hang();
    await h.advance(60000);
    expect(h.levels,[c,r]);
    expect(h.overlay.dismissals,1);
    expect(h.sms.sent,isEmpty);
    expect(h.alerts,isEmpty);
    expect(h.store.calls.byId(1)!.trustLevel,r);
  });
  test('06 committed unknown survives death while the SMS is in flight',() async {
    await h.brain.dispose();
    final gateway=_HeldGateway(h);
    await h.start(gateway:gateway);
    final start=h.now;
    await h.active();
    await h.confirm();
    await h.advance(5000);
    expect(gateway.claimed,isTrue);
    expect(h.alerts,['unknown']);
    await h.brain.dispose();
    h.logEntry(start);
    await h.start();
    gateway.result.complete(SmsSendResult.unknown);
    await h.brain.reconcileCallLog();
    await h.advance(8000);
    expect(h.store.calls.byId(1)!.trustLevel,r);
    expect(h.count('call'),1);
    expect(gateway.sends,1);
    expect(h.sms.sent,isEmpty);
    expect(h.alerts,['unknown']);
  });
  test('07 User refusal does not become a credential reason',() async {
    await h.active();
    await h.audio(5);
    const refusal='I will never share my OTP';
    h.llm.enqueueJson(answer(quote:refusal,other:false));
    h.sockets.single.emitFinal(refusal,startS:10);
    await flush();
    await h.advance(6000);
    h.hang();
    await flush();
    expect(h.levels,[c,g]);
    expect(h.states.any((s)=>s.level==g && s.banner==TrustBanner.checkingWhatWasSaid),isTrue);
    expect(h.store.calls.byId(1)!.trustReasons.map((x)=>x.code),isNot(contains('credential_request')));
    expect(h.alerts,isEmpty);
  });
  test('08 sanitised and deduplicated OTPs, delivery exclusion, strict boundary',() async {
    await h.active();
    h.brain.onSms(SmsSignal.classify('Bank OTP 735291',eventId:'opaque',receivedAtMs:h.now));
    h.otp('opaque');
    h.otp('parcel',delivery:true);
    h.hang();
    await h.advance(119999);
    h.otp('last');
    await h.advance(1);
    h.otp('too-late');
    await flush();
    expect(h.overlay.shields,2);
    final rows=h.db.db.select("SELECT * FROM trust_event WHERE kind='otp'");
    expect(rows,hasLength(2));
    for(final row in rows) {
      expect(jsonDecode(row['detail_json'] as String),{'fire':true,'reason':'unsaved_financial','otp':true});
    }
    for(final table in ['trust_event','call','meta','job']) {
      expect(h.db.db.select('SELECT * FROM $table').toString(),isNot(contains('735291')));
    }
  });
  test('09 Saved contact gets voice only and risk-dependent OTP',() async {
    h.contacts.contacts.add(saved);
    await h.active();
    await h.audio(5);
    h.otp('low');
    await flush();
    expect(h.levels,[c,g]);
    expect(h.overlay.shields,0);
    h.voice.defaultLogit=3;
    await h.audio(2);
    h.otp('high',financial:false);
    h.hang();
    await flush();
    expect(h.levels,[c,g,y]);
    expect(h.overlay.shields,1);
    expect(h.sockets,isEmpty);
    expect(h.sms.sent,isEmpty);
    expect(h.store.calls.byId(1)!.trustLevel,y);
  });
  test('10 duplicate phone edges and stale screening have one lifecycle',() async {
    final at=h.now;
    h.ring();
    h.ring();
    h.brain.onCallEvent(CallEvent(kind:CallEventKind.detected,tsMs:at));
    h.ring(source:CallEventSource.phoneState);
    await flush();
    expect(h.store.calls.byId(1)!.endedAt,isNull);
    expect(h.db.getMeta('guard.active.v1'),isNot(contains(first)));
    h.off();
    h.off();
    await h.advance(12000);
    h.hang();
    h.hang();
    h.ring(at:at);
    await flush();
    expect(h.overlay.shows,hasLength(1));
    expect(h.mic.starts,hasLength(1));
    expect(h.mic.stops,[h.mic.starts.single]);
    expect(h.overlay.dismissals,1);
    expect(h.count('call'),1);
    expect(h.store.jobs.recent().single.kind,JobKind.findRecording);
    expect(h.db.getMeta('guard.active.v1'),isNull);
  });
  test('11 late equal-time logs reconcile across scans and restart',() async {
    final at=h.now;
    await h.active();
    await h.advance(20000);
    h.hang();
    await flush();
    h.logEntry(at+2000);
    await h.brain.reconcileCallLog();
    expect(h.store.calls.byId(1)!.durationS,15);
    expect(h.store.calls.byId(1)!.sourceKey,startsWith('log:'));
    h.logEntry(at+2000,number:second);
    await h.brain.reconcileCallLog();
    await h.brain.dispose();
    await h.start();
    await h.brain.reconcileCallLog();
    expect(h.db.getMeta(callLogWatermarkKey),'${at+2000}');
    expect(h.count('call'),2);
    expect(h.store.jobs.recent().map((j)=>j.callId),unorderedEquals([1,2]));
    expect(h.mic.starts,hasLength(1));
  });
  test('12 call waiting for Private B permanently revokes A live effects',() async {
    final at=h.now;
    h.store.gate.addNumbers([second]);
    await h.active();
    await h.audio(5);
    await h.confirm();
    h.ring(number:second);
    h.off();
    h.otp('waiting');
    await h.advance(7000);
    expect(h.mic.stops,hasLength(1));
    expect(h.sockets.single.stopped,isTrue);
    expect(h.overlay.dismissals,1);
    h.logEntry(at);
    h.logEntry(at+10000,number:second);
    h.hang();
    await h.brain.reconcileCallLog();
    h.otp('after');
    await flush();
    expect(h.overlay.shields,0);
    expect(h.sms.sent,isEmpty);
    expect(h.count('call'),1);
    expect(h.store.calls.byId(1)!.ingestState,IngestState.metadataOnly);
    expect(h.count('job'),0);
    expect(h.files.paths,isEmpty);
  });
  test('13 restart OFFHOOK with unknown identity sweeps orphan and never resumes',() async {
    final at=h.now;
    await h.active();
    h.pcm();
    await h.advance(6000);
    await h.brain.dispose();
    h.files.paths['capture/orphan.wav.part']=123;
    await h.start(snapshot:const PhoneSnapshot(offHook:true));
    expect(h.store.calls.byId(1)!.endedAt,isNull);
    h.off();
    h.ring();
    await h.advance(5000);
    h.logEntry(at);
    h.hang();
    await h.brain.reconcileCallLog();
    expect(h.mic.starts,hasLength(1));
    expect(h.files.paths,isEmpty);
    expect(h.count('call'),1);
    expect(h.store.calls.byId(1)!.durationS,15);
    expect(h.db.getMeta('guard.active.v1'),isNull);
    expect(h.alerts,isEmpty);
  });
  test('14 late digest and old log cannot resurrect a deleted Person after id reuse',() async {
    final start=h.now;
    await h.active();
    await h.audio(6);
    h.hang();
    await flush();
    h.logEntry(start,duration:12);
    // A just-ended Call polls on the usual schedule: two size reads apart.
    for(var i=0;i<4 && h.stt.uploads.isEmpty;i++) {
      await h.advance(i==0 ? 45000 : 2000);
      await h.brain.drainDueJobs();
    }
    expect(h.stt.uploads,hasLength(1));
    final digest=Completer<ChatResult>();
    h.llm.responder=(_)=>digest.future;
    await h.advance(6000);
    expect(h.llm.requests,hasLength(1));
    final old=h.store.calls.byId(1)!;
    await h.lifecycle.deletePerson(old.personId);
    h.brain.onCommand(const PrivacyChanged());
    await h.active(number:second);
    final fresh=h.store.calls.byId(old.id)!;
    expect(fresh.ingestRev,isNot(old.ingestRev));
    digest.complete(response(standardDigest()));
    await flush();
    h.hang();
    await h.brain.reconcileCallLog();
    expect(h.count('person'),1);
    expect(h.store.people.byNumber(first),isNull);
    expect(h.store.calls.byId(old.id)!.e164,second);
    for(final table in ['turn','passage','passage_fts']) {
      expect(h.count(table),0,reason:table);
    }
    // Only finished file cleanup may remain, with its paths already cleared.
    expect(h.store.m.db.select("SELECT 1 FROM job WHERE NOT (kind = 'cleanup' AND state = 'done' AND payload_json IS NULL)"),isEmpty);
    expect(h.notifier.shown,isEmpty);
    expect(h.files.paths,isEmpty);
    expect(h.vectors.upserts,isEmpty);
  });

  test('15 with call audio off, Person and Note embedding jobs run while call-audio jobs stay queued without 1s polling', () async {
    var callAudio = false;
    var skipChecks = 0;
    final p = AfterCallPipeline(
      store: h.store,
      recordings: h.recordings,
      stt: h.stt,
      llm: h.llm,
      embeddings: h.embeddings,
      vectors: h.vectors,
      connectivity: h.network,
      notifier: h.notifier,
      widget: RecordingWidgetRefresher(),
      files: h.files,
      skipKindsNow: () {
        skipChecks++;
        return callAudio ? null : JobKind.fromCallAudio;
      },
    );
    await h.brain.dispose();
    h.brain = CallBrain(
      memory: h.store,
      scheduler: h.scheduler,
      contacts: h.contacts,
      callLog: h.callLog,
      capture: h.mic,
      files: h.files,
      voiceGuard: h.voice,
      realtimeFactory: () => throw StateError('unused'),
      llm: h.llm,
      sms: h.sms,
      overlay: h.overlay,
      connectivity: h.network,
      settings: const BrainSettings(userName: 'Asha', emergencyContactE164: '+919800000001', allowSavedOptIn: true),
      afterCall: p,
    );
    await h.brain.start();

    // Seed a Person, a Call with a due digest job, a Person edit and a Note.
    final personId = h.store.people.ensureForNumber(first);
    final callId = h.store.calls.insertCall(
      personId: personId,
      sourceKey: 'call:1',
      e164: first,
      direction: CallDirection.incoming,
      startedAtMs: h.now - 60000,
      endedAtMs: h.now - 30000,
      durationS: 30,
    );
    h.store.jobs.enqueue(JobKind.digest, callId: callId, payload: {'rev': 1});
    h.store.people.editName(personId, 'Mehta ji');
    h.store.notes.create(kind: 'general', body: 'Quoted ₹8,000 for tiles', personId: personId);

    // One idle tick drains embed_person and embed_note while leaving digest queued.
    await h.advance(1000);
    expect(
      h.store.m.db.select("SELECT kind, state FROM job ORDER BY id").map((r) => '${r['kind']}:${r['state']}'),
      ['digest:queued', 'embed_person:done', 'embed_note:done'],
    );
    expect(h.vectors.upserts, isNotEmpty);

    // Over the next 10 idle seconds, the skipped digest job does not wake the queue every second.
    final checksBefore = skipChecks;
    for (var i = 0; i < 10; i++) {
      await h.advance(1000);
    }
    expect(skipChecks - checksBefore, lessThanOrEqualTo(2));

    // Turning call audio back on and sending SettingsChanged wakes the queue right away.
    callAudio = true;
    h.llm.responder = (_) => Future.value(response(standardDigest()));
    h.store.m.db.execute(
      "INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, 0, 'other', 0, 3000, 'Kal bhej dunga')",
      [callId],
    );
    h.brain.onCommand(
      const SettingsChanged(
        BrainSettings(userName: 'Asha', emergencyContactE164: '+919800000001', allowSavedOptIn: true),
      ),
    );
    await h.advance(1000);
    expect(
      h.store.m.db.select("SELECT state FROM job WHERE kind = 'digest'").single['state'],
      'done',
    );
  });

  test('a Saved contact sharing one number with a Private contact is still kept on their own number',() async {
    const momMobile='+919800000011';
    const shopLandline='+912226000022';
    const shopMobile='+919800000033';
    const momNew='+919800000044';
    const mom=SavedContactInfo(lookupKey:'lk:mom',displayName:'Mom',numbersE164:[momMobile,shopLandline,momNew]);
    const shop=SavedContactInfo(lookupKey:'lk:shop',displayName:'Shop',numbersE164:[shopLandline,shopMobile]);
    h.store.gate.addContact(const SavedContactInfo(lookupKey:'lk:mom',displayName:'Mom',numbersE164:[momMobile,shopLandline]));
    h.contacts.contacts.addAll([mom,shop]);
    h.store.people.ensureForNumber(shopMobile,contact:shop);

    // Shop calls on its own mobile: not Private, live call and reconcile both keep it.
    await h.active(number:shopMobile);
    expect(h.brain.voiceOnly,isFalse);
    h.hang();
    await flush();
    expect(h.count('call'),1);
    h.logEntry(h.now-60000,number:shopMobile,duration:45);
    await h.brain.reconcileCallLog();
    expect(h.store.calls.bySourceKey('log:$shopMobile:${h.now-60000}'),isNotNull);

    // Shared landline is still Private.
    await h.active(number:shopLandline);
    expect(h.brain.voiceOnly,isTrue);
    h.hang();
    await flush();

    // A new unhashed number on Mom's own Private contact is still Private.
    await h.active(number:momNew);
    expect(h.brain.voiceOnly,isTrue);
    h.hang();
    await flush();
    expect(h.store.people.byNumber(momNew),isNull);
  });

  test('a contact with a Private number who is not in Memory gets the voice check only, on every number',() async {
    h.store.gate.addNumbers([first]);
    h.store.gate.addContact(const SavedContactInfo(lookupKey:'lk:before',displayName:'Before',numbersE164:[second]));
    for(final contact in const [
      SavedContactInfo(lookupKey:'lk:saved-later',displayName:'Saved later',numbersE164:[first,'+919800000044']),
      SavedContactInfo(lookupKey:'lk:renamed',displayName:'Renamed',numbersE164:[second,'+919800000055']),
    ]) {
      final newNumber=contact.numbersE164.last;
      h.contacts.contacts.add(contact);
      await h.active(number:newNumber);
      expect(h.brain.voiceOnly,isTrue,reason:contact.displayName);
      h.hang();
      await flush();
      h.logEntry(h.now-60000,number:newNumber,duration:45);
      await h.brain.reconcileCallLog();
    }
    absent();
    expect(h.count('private_number'),2,reason:'only a guess, so nothing is added');
  });
}

class _HeldGateway implements SmsGateway {
  _HeldGateway(this.h);
  final Script h;
  final result=Completer<SmsSendResult>();
  int sends=0;
  bool claimed=false;
  @override
  Future<SmsSendResult> send(String toE164,String body) {
    sends++;
    claimed=h.db.db.autocommit && h.alerts.single=='unknown';
    return result.future;
  }
}
