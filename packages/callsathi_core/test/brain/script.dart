import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import '../trust/helpers.dart' show Harness, bytesOf, speech;
import '../ingest/harness.dart' show standardTurns;

const first='+919812345678', second='+919800000002';
const request='OTP bata dijiye';
const saved=SavedContactInfo(lookupKey:'saved',displayName:'Raju',numbersE164:[first]);
const c=TrustLevel.checking,n=TrustLevel.notChecked,g=TrustLevel.looksReal,y=TrustLevel.beCareful,r=TrustLevel.likelyScam;
final speechPcm=bytesOf(speech(32000));
Map<String,dynamic> answer({String quote=request,bool other=true}) =>
    Harness.answer(signals:[Harness.signal('credential_request',quote,byOther:other)]);
ChatResult response(Map<String,dynamic> data)=>ChatResult(message:const {},toolCalls:const [],content:jsonEncode(data));
Future<void> flush() async {
  for(var i=0;i<60;i++) { await Future<void>.value(); }
}

class Script {
  Script({EmbeddingApi? embeddings,FakeScheduler Function(FakeClock)? scheduler}):
      embeddings=embeddings??FakeEmbeddingApi(dimensions:64),_scheduler=scheduler??FakeScheduler.new;
  final EmbeddingApi embeddings;
  final FakeScheduler Function(FakeClock) _scheduler;
  final db=MemoryDatabase.inMemory();
  final wall=FakeClock();
  late final FakeScheduler scheduler=_scheduler(wall);
  final contacts=FakeContactsSource();
  final callLog=FakeCallLogSource();
  final mic=FakeCaptureControl();
  final files=FakeCaptureFiles();
  final voice=FakeVoiceGuardEngine();
  final sockets=<FakeRealtimeTranscriber>[];
  final llm=FakeLlmClient();
  final sms=FakeSmsGateway();
  final overlay=RecordingOverlay();
  final network=FakeConnectivity();
  final notifier=RecordingNotifier();
  final vectors=RecordingVectorIndex();
  final stt=FakeSttBatch(turns:standardTurns);
  final recordings=FakeRecordingSource();
  late final MemoryStore store;
  late final lifecycle=PersonLifecycle(store:store,files:files,vectors:vectors);
  late final pipeline=AfterCallPipeline(store:store,recordings:recordings,stt:stt,llm:llm,
      embeddings:embeddings,vectors:vectors,connectivity:network,
      notifier:notifier,widget:RecordingWidgetRefresher(),files:files);
  final states=<TrustState>[],views=<LiveCallView>[],ended=<CallEnded>[];
  late CallBrain brain;
  /// Set before [init] to turn on the live-text draft summary.
  LiveDraftSummarizer? liveDraft;
  /// Set before [init] to read what the brain logs.
  Log brainLog=const NullLog();
  final simSockets=<FakeRealtimeTranscriber>[];
  late final sandbox=ReplaySandbox(clock:wall,llm:llm,realtimeFactory:(){
    final s=FakeRealtimeTranscriber(clock:wall);
    simSockets.add(s);
    return s;
  });
  int get now=>wall.nowMs();
  List<TrustLevel> get levels {
    final out=<TrustLevel>[];
    for(final s in states) {
      if(out.lastOrNull!=s.level) out.add(s.level);
    }
    return out;
  }
  int count(String table)=>db.db.select('SELECT count(*) AS n FROM $table').single['n'] as int;
  List<String> get alerts=>db.db.select("SELECT value FROM trust_event WHERE kind='alert'").map((e)=>e['value'] as String).toList();

  Future<void> init() async {
    store=MemoryStore(db,gate:await PrivateGate.open(db,FakeSecretStore()),clock:wall);
    await start();
  }

  /// For the next [start]: no Phone permission, and a window of the test's own.
  bool phoneStateUnknown=false;
  OverlaySink? otherOverlay;

  Future<void> start({PhoneSnapshot snapshot=PhoneSnapshot.idle,ContactsSource? source,SmsGateway? gateway}) async {
    brain=CallBrain(memory:store,scheduler:scheduler,contacts:source??contacts,callLog:callLog,
        capture:mic,files:files,voiceGuard:voice,realtimeFactory:(){
          final s=FakeRealtimeTranscriber(clock:wall);
          sockets.add(s);
          return s;
        },llm:llm,sms:gateway??sms,overlay:otherOverlay??overlay,connectivity:network,
        settings:const BrainSettings(userName:'Asha',emergencyContactE164:'+919800000001',allowSavedOptIn:true),
        replay:sandbox,afterCall:pipeline,liveDraft:liveDraft,log:brainLog);
    brain.trustStates.listen(states.add);
    brain.liveViews.listen(views.add);
    brain.endedCalls.listen(ended.add);
    await brain.start(currentPhoneState:phoneStateUnknown ? null : snapshot);
  }
  Future<void> close() async {
    await brain.dispose();
    sandbox.close();
    db.close();
  }
  void ring({String number=first,CallDirection direction=CallDirection.incoming,int? at,
      CallEventSource source=CallEventSource.screening}) =>
      brain.onCallEvent(CallEvent.detected(e164:number,direction:direction,tsMs:at??now,source:source));
  void off()=>brain.onCallEvent(CallEvent.offHook(tsMs:now));
  void speaker(bool on)=>brain.onCallEvent(CallEvent.speaker(on:on,tsMs:now));
  void hang()=>brain.onCallEvent(CallEvent.hungUp(tsMs:now));
  Future<void> active({String number=first,bool on=true,CallDirection direction=CallDirection.incoming}) async {
    ring(number:number,direction:direction);
    speaker(on);
    off();
    await flush();
  }
  void logEntry(int start,{String number=first,int duration=15,CallDirection direction=CallDirection.incoming}) =>
      callLog.entries.add(CallLogEntry(e164:number,direction:direction,startedAtMs:start,durationS:duration));
  Future<void> advance(int ms) async {
    await flush();
    scheduler.advance(Duration(milliseconds:ms));
    await flush();
  }
  void otp(String id,{bool financial=true,bool delivery=false,bool replay=false,int? at})=>
      brain.onSms(SmsSignal(eventId:id,receivedAtMs:at??now,isOtp:true,isFinancial:financial,isDelivery:delivery),replay:replay);
  void pcm([Uint8List? frame])=>brain.onPcm(frame??speechPcm,token:brain.token??'stale',audioEpoch:brain.audioEpoch??0,capturedAtMs:now);
  Future<void> audio(int chunks,{Uint8List? frame}) async {
    for(var i=0;i<chunks;i++) {
      pcm(frame);
      await flush();
      await advance(2000);
    }
  }
  Future<void> confirm({double at=0}) async {
    llm.enqueueJson(answer());
    sockets.last.emitFinal(request,startS:at);
    await flush();
  }
}
