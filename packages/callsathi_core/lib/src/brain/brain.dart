/// Every live side effect requires a current, identified, non-Private session,
/// and every persistent asynchronous result requires a surviving Call with
/// the expected identity and revision. The one exception: a Private person's
/// call gets a voice-only session ([LiveSession.voiceOnly]) that runs the
/// on-phone voice check and nothing else, and keeps nothing.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' show Random, min, max;
import 'dart:typed_data';

import '../../callsathi_core.dart';
import '../../memory.dart';
import '../../trust.dart';
import '../ingest/live_draft.dart' show LiveDraftSummarizer;
import '../retrieval/pitch_matcher.dart';
import '../retrieval/quote_matcher.dart';
import 'assist.dart';
import 'live_sides.dart';
import 'tips.dart';
import 'model_lifecycle.dart';
import 'overlay_throttle.dart';
import 'ports.dart';
import 'replay.dart';
import 'session.dart';
import 'shield.dart';
import 'store.dart';

part 'live.dart';
part 'after_call.dart';

/// One Guard isolate owns one CallBrain. Await start before forwarding events.
/// The caller retains ownership of Memory, ReplaySandbox and the pipeline.
final class CallBrain {
  CallBrain({
    required MemoryStore memory,
    required this.scheduler,
    required this.contacts,
    required this.callLog,
    required this.capture,
    required this.files,
    required VoiceGuardEngine voiceGuard,
    required this.realtimeFactory,
    required this.llm,
    required this.sms,
    required OverlaySink overlay,
    required this.connectivity,
    required this._settings,
    this.afterCall,
    this.liveDraft,
    this.replay,
    this.log=const NullLog(),
  }): _store=BrainStore(memory),
      _model=ModelLifecycle(voiceGuard,scheduler,log:log),
      _overlay=OverlayThrottle(overlay,scheduler,log:log) {
    if(afterCall!=null && !identical(afterCall!.store,memory)) {
      throw ArgumentError('The pipeline must share Guard Memory');
    }
    // A drain still running when a call starts finishes its job in hand,
    // but starts no new one (an upload) until the call ends.
    afterCall?.holdNewJobs=()=>_current!=null;
  }

  final BrainScheduler scheduler;
  final ContactsSource contacts;
  final CallLogSource callLog;
  final CaptureControl capture;
  final CaptureFiles files;
  final RealtimeFactory realtimeFactory;
  final LlmClient llm;
  final SmsGateway sms;
  final Connectivity connectivity;
  final AfterCallPipeline? afterCall;

  /// Writes a draft summary from the live text at hang-up. Off when null.
  final LiveDraftSummarizer? liveDraft;
  final ReplaySandbox? replay;
  final Log log;
  final BrainStore _store;
  final ModelLifecycle _model;
  final OverlayThrottle _overlay;
  BrainSettings _settings;
  Clock get _wall=>_store.memory.clock;
  int get _elapsed=>scheduler.elapsedMs();

  final _states=StreamController<TrustState>.broadcast();
  final _views=StreamController<LiveCallView>.broadcast();
  final _ended=StreamController<CallEnded>.broadcast();
  Stream<TrustState> get trustStates=>_states.stream;
  Stream<LiveCallView> get liveViews=>_views.stream;
  Stream<CallEnded> get endedCalls=>_ended.stream;

  final _assists=StreamController<LiveAssist>.broadcast();
  final _research=StreamController<ResearchSuggestion>.broadcast();

  /// In-call assist for the overlay's Quick answer slot: local answers,
  /// research prompts, clears and verified quote differences. Each carries
  /// the call's token and a per-call sequence (see assist.dart).
  Stream<LiveAssist> get assists=>_assists.stream;

  /// Local research suggestions (the contract at the top of assist.dart).
  Stream<ResearchSuggestion> get researchSuggestions=>_research.stream;
  int _researchSequence=0;

  /// Bumped by every Memory commit: a cached local answer from before a
  /// commit is read again.
  int _memoryRevision=0;

  BrainPhase _phase=BrainPhase.idle;
  BrainPhase get phase=>_phase;
  Attempt? _current;
  String? get token=>_current?.live?.ref.token;
  int? get audioEpoch=>token==null ? null : _current!.epoch;
  int? get challengeId=>_current?.live?.challengeId;
  bool get voiceOnly=>_current?.live?.voiceOnly ?? false;

  int _generation=0;
  int? _lastEnd;
  String? _lastParty;
  /// Calls that ended without a Call row: when they started and ended.
  final _recentSuppressed=<({int start,int end})>[];
  bool _started=false, _disposed=false, _reducing=false;
  final _pending=Queue<void Function()>();
  final _shield=ShieldWindows();
  final _simulated=ShieldWindows();
  final _closing=<Future<void>>{};
  Future<void> _mic=Future.value();
  Future<void>? _scan, _draining;
  bool _recoverOnIdle=false;
  final _queuedCaptures=<String>{};
  bool _rescan=false;
  StreamSubscription<bool>? _network;
  StreamSubscription<void>? _commits;
  void Function()? _cancelTick;
  int _nextDrain=0;

  /// The loop ticks at 5 Hz while a call is on (the Trust check needs it) and
  /// at 1 Hz when idle, where it only drains due jobs and tidies OTP-shield
  /// windows (FINAL_PLAN hours 17-22: idle CPU near zero).
  static const callTickMs=200, idleTickMs=1000;

  /// The longest an idle Guard goes without reading the job queue.
  static const idleRecheckMs=30000;

  /// After the transcriber gives up, wait this long before a fresh socket.
  static const socketRetryMs=15000;

  /// PCM timing tolerance: a chunk later than this past where the stream
  /// should be is a gap; one earlier than this is a stale duplicate.
  static const pcmGapMs=750, pcmEarlyMs=1000;

  /// After an outgoing call that heard nothing, read the call log again.
  static const lateReconcileMs=[2000,8000];

  /// Without the Phone permission no hang-up is ever heard: a call with no
  /// phone state for this long is over.
  static const phoneSilentMs=75000;
  bool _tickIdle=false;

  Future<void> start({PhoneSnapshot? currentPhoneState}) async {
    if(_started || _disposed) throw StateError('Guard already started or disposed');
    final now=_wall.nowMs();
    final active=currentPhoneState?.active ?? (_store.m.getMeta(BrainStore.activeKey)!=null);
    _recoverOnIdle=active;
    if(!active) _store.recover(now,phoneActive:false);
    _store.memory.jobs.recoverRunning();
    for(final w in _store.windows(now,_elapsed)) {
      _shield.add(w);
    }
    if(active) {
      // Start at the reading, not now: Memory may take a while to open, and a
      // hang-up in that gap must still end this call (H1).
      final at=currentPhoneState?.atMs;
      _current=Attempt(at!=null && at<=now ? at : now,false,++_generation);
      _phase=BrainPhase.ambiguous;
      if(currentPhoneState==null) _endWhenSilent(_current!);
    }
    _queuedCaptures.addAll(_store.queuedCaptures());
    await _safe(() async {await files.sweep(keepPaths:_store.referencedCapturePaths());});
    if(_disposed) return;
    _started=true;
    _network=connectivity.changes.listen((online)=>_dispatch((){
      if(online) {
        _store.memory.jobs.unparkAll();
        _nextDrain=0;
      }
      final a=_current;
      if(a!=null && _active(a)) _syncSocket(a);
    }));
    // A write may have queued a job: look at the queue on the next tick.
    _commits=_store.m.db.commits.listen((_){ _nextDrain=0; _memoryRevision++; });
    _loop();
    await _safe(reconcileCallLog);
  }

  void _dispatch(void Function() reduce) {
    if(!_started || _disposed) return;
    _pending.add(reduce);
    if(_reducing) return;
    _reducing=true;
    try {
      while(_pending.isNotEmpty) {
        final action=_pending.removeFirst();
        try {
          action();
        } catch (e) {
          // A missing privacy key, unreadable row or failed gate is unsafe.
          // The type only: an error message could carry a number or quote.
          log.log('Guard',LogLevel.warn,'Guard input unavailable: ${e.runtimeType}');
          final a=_current;
          if(a!=null) _suppress(a,discard:false);
        }
      }
    } finally {
      _reducing=false;
    }
  }

  void _endWhenSilent(Attempt a) {
    scheduler.schedule(const Duration(milliseconds:phoneSilentMs),()=>_dispatch((){
      if(_current==a && !a.phoneHeard) _hangUp(a,_wall.nowMs());
    }));
  }

  Future<void> _safe(Future<void> Function() effect) async {
    try { await effect(); } catch (e) {
      log.log('Guard',LogLevel.warn,'Guard effect unavailable: ${e.runtimeType}');
    }
  }

  void _loop() {
    _tickIdle=_current==null;
    _cancelTick=scheduler.schedule(Duration(milliseconds:_tickIdle ? idleTickMs : callTickMs),(){
      if(_disposed) return;
      _loop();
      _dispatch((){
        _shield.prune(_elapsed);
        final a=_current;
        if(a!=null && _active(a)) {
          final trust=a.live!.trust!;
          if(_model.available==false) trust.setVoiceGuardAvailable(false);
          trust.tick();
        }
        // M9: no query every second. Read the queue's next due time once,
        // then again when it is due, after a commit, on reconnect, or after
        // idleRecheckMs at most (a wall clock step).
        if(a==null && afterCall!=null && _elapsed>=_nextDrain) {
          // Offline (or without keys) the drain skips remote jobs, and without
          // call audio it skips call-audio jobs: a skipped job must not wake
          // it every second (Jobs M4). Reconnecting or settings resets _nextDrain.
          final skip=<String>{
            if(!connectivity.isOnline || !afterCall!.connectivity.isOnline) ...JobKind.remote,
            ...?afterCall!.skipKindsNow?.call(),
          };
          final next=_store.memory.jobs.nextRunAt(skipKinds:skip.isEmpty ? null : skip);
          final now=_wall.nowMs();
          if(next!=null && next<=now) {
            _nextDrain=_elapsed+idleTickMs;
            unawaited(_safe(drainDueJobs));
          } else {
            _nextDrain=_elapsed+(next==null ? idleRecheckMs : min(idleRecheckMs,next-now));
          }
        }
      });
    });
  }

  /// A call began while the loop idled: tick at call speed from now on.
  void _wakeLoop() {
    if(!_started || _disposed || !_tickIdle) return;
    _cancelTick?.call();
    _loop();
  }

  bool _allowed(Attempt a) {
    if(_disposed || a!=_current || a.live==null || a.live!.stopped) return false;
    final live=a.live!;
    // Private from the start: only the voice check runs, and it keeps
    // nothing. A call made Private mid-call still stops completely below.
    if(live.voiceOnly) return true;
    if(_store.isPrivate(a.number!,live.contact) || !live.store.owns(live.ref)) {
      _suppress(a);
      return false;
    }
    return true;
  }

  bool _active(Attempt a)=>_phase==BrainPhase.active && _allowed(a);

  /// Pitch mode "Quick answer" (FINAL_PLAN 2.2): the caller's latest words
  /// and their Person, for the active, non-Private, live-streamed call that
  /// [token] names. Null for any other call, a replay, pitch mode off, or no
  /// words yet. The words stay in memory; the caller decides where they go.
  ({int personId,String question})? quickAnswerQuery(String token) {
    final a=_current;
    if(a==null || a.replay || !_settings.pitchMode || a.live?.ref.token!=token || a.live!.voiceOnly || !_active(a)) return null;
    final live=a.live!;
    var question=live.latestText.join(' ');
    if(question.isEmpty) return null;
    if(question.length>quickAnswerMaxChars) question=question.substring(question.length-quickAnswerMaxChars);
    final person=_store.memory.calls.byId(live.ref.call.id)?.personId;
    if(person==null) return null;
    return (personId:person,question:question);
  }

  /// Whether [token] names the active, non-replayed call (including a Private
  /// person's voice-only session).
  bool isLiveCall(String token) {
    final a=_current;
    return a!=null && !a.replay && a.live?.ref.token==token && _active(a);
  }

  /// The real (not replayed) call behind [token] and its Person: where a
  /// detail chip the User saves from the overlay goes.
  ({int callId,int personId})? liveCallFor(String token) {
    final a=_current;
    if(a==null || a.replay || a.live?.ref.token!=token || a.live!.voiceOnly) return null;
    final id=a.live!.ref.call.id;
    final person=_store.memory.calls.byId(id)?.personId;
    return person==null ? null : (callId:id,personId:person);
  }

  /// Whether the card may offer "Do this on every call with ...": the User
  /// tapped for live text on this Saved contact's call, and has no standing
  /// yes for them.
  bool canOfferHelp(String token) {
    final a=_current, live=a?.live;
    return a!=null && live!=null && this.token==token && !a.replay && _active(a) &&
        live.optedIn && !live.helped && !live.unsaved && !live.voiceOnly && !_helpOn(live);
  }

  /// The most of the latest words a Quick answer sends.
  static const quickAnswerMaxChars=300;

  /// In-call assist timing (design 19 Dec): wait this long after a final
  /// for a split turn, read the finals of this window, hide an answer
  /// after this long, and reuse a local answer for this long. After
  /// [assistHoldMs] on screen, a new offer or tip may take its place.
  static const assistDebounceMs=350, assistWindowMs=8000, assistHoldMs=12000, assistShowMs=20000, assistCacheMs=30000;

  /// At most this many research suggestions per call.
  static const maxResearchPerCall=3;

  /// The local Memory answer for the latest question on the live call
  /// [token] names, for the manual Quick answer when Ask is offline, slow or
  /// finds nothing. Null for another call, a replay, a Private or suppressed
  /// call, or nothing found.
  AssistAnswer? localAnswerFor(String token) {
    final a=_current;
    if(a==null || a.replay || a.live?.ref.token!=token || a.live!.voiceOnly || !_active(a)) return null;
    final question=_assistQuestion(a.live!,requireQuestion:false);
    return question==null ? null : _assistLookup(a,question);
  }

  void onCallEvent(CallEvent event)=>_dispatch(()=>_phone(event));

  void _phone(CallEvent e) {
    final simulated=e.source==CallEventSource.replay;
    var a=_current;
    if(simulated && (replay==null || (a!=null && !a.replay))) return;
    if(!simulated && a!=null && a.replay) {
      if(e.kind!=CallEventKind.detected && e.kind!=CallEventKind.offHook) return;
      _hangUp(a,_wall.nowMs());
      a=null;
    }
    if(a==null) {
      if(e.kind!=CallEventKind.detected && e.kind!=CallEventKind.offHook) return;
      final end=_lastEnd;
      if(!simulated && end!=null) {
        if(e.tsMs<end) return;
        if(e.source==CallEventSource.screening && e.tsMs==end &&
            (_lastParty==null || _store.memory.gate.hmacOf(e.e164??'')==_lastParty)) {
          return;
        }
      }
      a=Attempt(e.tsMs,simulated,++_generation);
      _current=a;
      _phase=BrainPhase.identifying;
      _wakeLoop();
      if(e.source==CallEventSource.screening) _endWhenSilent(a);
    }
    final attempt=a;
    a.phoneHeard|=e.source==CallEventSource.phoneState && e.kind!=CallEventKind.speaker;
    // A delayed screening callback may precede a numberless OFFHOOK.
    if(e.tsMs<a.start && !(e.kind==CallEventKind.detected && a.number==null &&
        a.start-e.tsMs<=_settings.correlationMs && e.tsMs>(_lastEnd??-1))) { return; }
    if(e.kind==CallEventKind.hungUp) {
      if(e.tsMs >= (a.offHook??a.start)) _hangUp(a,e.tsMs);
      return;
    }
    if(_phase==BrainPhase.ambiguous || _phase==BrainPhase.suppressed) return;
    switch(e.kind) {
      case CallEventKind.detected:
        final n=normaliseE164(e.e164??'');
        final changed=a.number!=null && n!=null && n!=a.number;
        final conflict=a.number!=null && e.direction!=null && a.direction!=e.direction;
        final freshRing=a.offHook!=null && a.number!=null && e.tsMs>a.offHook! &&
            (e.source==CallEventSource.phoneState || e.tsMs-a.start>_settings.correlationMs);
        if(changed || conflict || freshRing) {
          _ambiguous(a);
          return;
        }
        if(n==null || a.number!=null) return;
        final private=_store.isPrivate(n);
        if(!private && !simulated && _store.erased(n,a.start)) {
          _suppress(a);
          return;
        }
        a.number=n;
        a.direction=e.direction??CallDirection.incoming;
        if(private) {
          // No contacts lookup: a voice-only session needs no name.
          _voiceOnly(a,null);
        } else if(simulated) {
          _identified(a,null);
        } else {
          unawaited(_lookup(a,n));
        }
      case CallEventKind.offHook:
        if(a.offHook!=null) return;
        a.offHook=e.tsMs;
        a.offElapsed=_elapsed;
        if(a.live!=null) {
          _activate(a);
        } else {
          a.identityTimeout=scheduler.schedule(Duration(milliseconds:_settings.identityWaitMs),()=>_dispatch((){
            if(_current==attempt && _phase==BrainPhase.identifying) _suppress(attempt);
          }));
        }
      case CallEventKind.speaker:
        if(e.speakerOn==null || e.tsMs<(a.lastRoute??a.start)) return;
        a.lastRoute=e.tsMs;
        if(a.speaker==e.speakerOn) return;
        a.speaker=e.speakerOn!;
        if(_active(a)) _route(a);
      case CallEventKind.hungUp: break;
    }
  }

  Future<void> _lookup(Attempt a,String n) async {
    try {
      final contact=await contacts.lookupByNumber(n);
      _dispatch(()=>_identified(a,contact));
    } catch (e) {
      // The adapter treats missing Contacts access as not saved (H7), so
      // this is a real failure: fail closed, and say so (type only).
      log.log('Guard',LogLevel.warn,'Contact lookup failed: ${e.runtimeType}');
      _dispatch((){
        if(a==_current && _phase==BrainPhase.identifying) _suppress(a);
      });
    }
  }

  void _identified(Attempt a,SavedContactInfo? contact) {
    if(a!=_current || _phase!=BrainPhase.identifying) return;
    final n=a.number!;
    if(_store.isPrivate(n,contact)) {
      _voiceOnly(a,contact);
      return;
    }
    final store=a.replay ? BrainStore(replay!.memory) : _store;
    final brief=briefForNumber(store.m,n,contact:contact);
    final token=_newToken();
    final ref=store.open(token,n,a.direction,a.start,contact,a.replay);
    if(ref==null) {
      _suppress(a);
      return;
    }
    a.identityTimeout?.call();
    _prepare(a,LiveSession(store,ref,brief,contact));
  }

  static String _newToken() {
    final random=Random.secure();
    return base64UrlEncode(List.generate(16,(_)=>random.nextInt(256))).replaceAll('=','');
  }

  /// A Private person's call: the voice check only, with no Call row and no
  /// Memory read (not even their brief). See [LiveSession.voiceOnly].
  void _voiceOnly(Attempt a,SavedContactInfo? contact) {
    if(a!=_current || _phase!=BrainPhase.identifying) return;
    a.identityTimeout?.call();
    final brief=CallerBrief(kind:BriefKind.known,title:contact?.displayName??'Private',isSavedContact:true);
    final ref=(call:LiveSession.voiceOnlyCall,token:_newToken(),replay:a.replay);
    _prepare(a,LiveSession(_store,ref,brief,contact,voiceOnly:true));
  }

  void _prepare(Attempt a,LiveSession live) {
    a.live=live;
    _phase=BrainPhase.prepared;
    _model.acquire();
    if(a.offHook!=null) {
      _activate(a);
    } else {
      _present(a);
    }
  }

  void _suppress(Attempt a,{bool discard=true}) {
    _phase=BrainPhase.suppressed;
    _stop(a,discard:true);
    final live=a.live;
    a.live=null;
    a.number=null;
    if(discard && live!=null) live.store.discard(live.ref);
  }

  void _ambiguous(Attempt a) {
    _phase=BrainPhase.ambiguous;
    _stop(a,discard:true);
    final live=a.live;
    if(live!=null) live.store.checkpoint(live.ref,ambiguous:true);
    if(live==null) a.number=null;
  }

  void onCommand(BrainCommand command)=>_dispatch((){
    final a=_current;
    switch(command) {
      case SettingsChanged():
        final pitchChanged=_settings.pitchMode!=command.settings.pitchMode;
        _settings=command.settings;
        _nextDrain=0;
        if(pitchChanged && a!=null && !a.replay && _active(a)) {
          final live=a.live!;
          live.pitchApplied=live.pitchSequence;
          live.highlight=null;
          _syncSocket(a);
          if(live.socket!=null) _present(a);
        }
        if(a!=null && !a.replay && _active(a)) _syncHelp(a);
        return;
      case PrivacyChanged():
        // Cascading deletion removes a discovery job before its temporary
        // file has become call.audio_path. Keep track of that short gap.
        final kept=_store.referencedCapturePaths();
        for(final path in _queuedCaptures.difference(kept)) {
          _track(_removeCapture(path));
          _queuedCaptures.remove(path);
        }
        _shield.removeWhere((w)=>!_store.validWindow(w));
        // The past call a quote came from may be the one just deleted.
        final live=a?.live, shown=live?.lastQuote!=null;
        live?..quotes=null..lastQuote=null;
        // A local answer may come from the call just deleted.
        if(a!=null && live!=null) _clearAssist(a,live);
        if(a!=null && live!=null && _allowed(a) && shown) _present(a);
        if(a!=null && _phase==BrainPhase.identifying && a.number!=null &&
            (_store.isPrivate(a.number!) || _store.erased(a.number!,a.start))) { _suppress(a); }
        return;
      case AppOpened():
        unawaited(_safe(reconcileCallLog));
        return;
      default: break;
    }
    if(a==null || !_active(a)) return;
    final live=a.live!, trust=live.trust!;
    if(command is StartLiveCheck && command.token==token && a.speaker && !live.captureFailed &&
        trust.liveness?.status!=LivenessStatus.pending) {
      live.challengeId++;
      trust.startLiveness(manual:!live.connected);
    } else if(command is SubmitManualLiveness && command.token==token &&
        command.challengeId==live.challengeId && trust.liveness?.manual==true) {
      trust.reportManualLiveness(repeated:command.repeated);
    } else if(command is CheckWhatTheyAreSaying && command.token==token && _settings.allowSavedOptIn && !live.unsaved &&
        !live.voiceOnly) {
      live.optedIn=true;
      trust.enableSavedStreaming();
      _syncSocket(a);
    } else if(command is HelpOnEveryCall && canOfferHelp(command.token)) {
      final call=live.store.memory.calls.byId(live.ref.call.id);
      if(call!=null && LiveHelp(live.store.m).set(call.personId,on:true)) {
        live.helped=true;
        _present(a);
      }
    }
  });

  /// Feed a WAV at 100 ms cadence through the same tagged PCM entry point.
  /// A real telephone edge cancels the next chunk and owns the mic.
  void replayWav(Uint8List wav,{required String e164,CallDirection direction=CallDirection.incoming}) {
    if(!_started || _disposed || replay==null || _current!=null) throw StateError('Replay unavailable');
    final pcm=replayPcm(wav);
    const source=CallEventSource.replay;
    final start=_wall.nowMs();
    onCallEvent(CallEvent.detected(e164:e164,direction:direction,tsMs:start,source:source));
    onCallEvent(CallEvent.speaker(on:true,tsMs:start,source:source));
    onCallEvent(CallEvent.offHook(tsMs:start,source:source));
    final a=_current!;
    if(a.live==null) {
      onCallEvent(CallEvent.hungUp(tsMs:start,source:source));
      return;
    }
    final key=a.live!.ref.token;
    var pos=0;
    void step() {
      if(_disposed || a!=_current) return;
      if(pos==pcm.length || a.live==null) {
        onCallEvent(CallEvent.hungUp(tsMs:_wall.nowMs(),source:source));
        return;
      }
      final end=min(pos+3200,pcm.length);
      onPcm(Uint8List.sublistView(pcm,pos,end),token:key,audioEpoch:a.epoch,capturedAtMs:start+pos~/32);
      final delay=Duration(milliseconds:((end-pos)/32).ceil());
      pos=end;
      a.replayTimer=scheduler.schedule(delay,step);
    }
    step();
  }

  /// Service destruction is not evidence of hang-up. Leave the durable
  /// checkpoint for recovery, but revoke every live resource immediately.
  /// [closeCall]: the User turned protection off, so no later start recovers
  /// the open Call. Close it now.
  Future<void> dispose({bool closeCall=false}) async {
    if(_disposed) return;
    _disposed=true;
    _cancelTick?.call();
    final a=_current;
    if(a!=null) _stop(a,discard:true);
    _current=null;
    _pending.clear();
    await _network?.cancel();
    await _commits?.cancel();
    await Future.wait([_mic,_overlay.idle,_model.dispose(),..._closing]);
    if(closeCall) _store.recover(_wall.nowMs(),phoneActive:false);
    await _states.close();
    await _views.close();
    await _assists.close();
    await _research.close();
    await _ended.close();
  }

  /// Queues a window effect behind the overlay's own (see
  /// [OverlayThrottle.runInOrder]), e.g. the User's Dismiss on an OTP shield.
  void overlayEffect(Future<void> Function() op)=>_overlay.runInOrder(op);

  /// Wall time minus monotonic time at the current call's OFFHOOK, or null
  /// before it. Stamp PCM and speaker edges as `audioClockBase +
  /// scheduler.elapsedMs()`: one monotonic clock, lined up with `offHook`, so
  /// a wall clock step (NITZ, NTP) mid-call drops no audio (L-N1).
  int? get audioClockBase {
    final a=_current, off=a?.offHook, elapsed=a?.offElapsed;
    return off==null || elapsed==null ? null : off-elapsed;
  }

  /// [caller] is the Other party's voice alone when [sidesKnown] is true.
  /// When it is false, [caller] is the first side of the call audio, whoever
  /// that is: no voice is judged, since it could be the User's own, and no
  /// speaker is labelled. The mic omits [sidesKnown].
  void onPcm(Uint8List pcm16le,{required String token,required int audioEpoch,required int capturedAtMs,
      Uint8List? caller,bool? sidesKnown}) =>
      _dispatch(()=>_pcm(pcm16le,token,audioEpoch,capturedAtMs,caller,sidesKnown));
  /// The sound ended during the call and nothing can replace it. [declined]:
  /// the User turned call audio off, so the part heard so far goes too.
  void onCaptureLost({required String token,required int audioEpoch,bool declined=false}) =>
      _dispatch(()=>_captureLost(token,audioEpoch,declined));
  void onSms(SmsSignal signal,{bool replay=false})=>_dispatch(()=>_sms(signal,replay));
  Future<void> reconcileCallLog()=>_reconcile();
  Future<void> drainDueJobs()=>_draining??=_drain().whenComplete(()=>_draining=null);
}
