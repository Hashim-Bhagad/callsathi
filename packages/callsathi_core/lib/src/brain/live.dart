part of 'brain.dart';

extension _Live on CallBrain {
  void _activate(Attempt a) {
    if(!_allowed(a)) return;
    final live=a.live!, ref=a.live!.ref;
    live.store.checkpoint(ref,offHook:a.offHook);
    _phase=BrainPhase.active;
    final clock=ElapsedClock(scheduler,_wall);
    live.speakerInterval(_elapsed,a.speaker);
    final runner=VoiceGuardRunner(engine:_model.engine,clock:clock,log:log,fullWindowsOnly:true);
    live.runner=runner;
    final trust=TrustSession(
      party:live.party,userName:_settings.userName,savedName:live.contact?.displayName,
      otherPartyNumber:a.number,direction:a.direction,clock:clock,speakerOn:a.speaker,
      emergencyContactE164:_settings.emergencyContactE164,
      sms:ClaimedGateway(live,a.replay ? replay!.sms : sms,
          (to)=>to==_settings.emergencyContactE164 && _active(a)),
      llm:a.replay ? replay!.llm : llm,voiceGuard:runner,policy:_settings.policy,
      periodicConfirm:_settings.periodicConfirm,alertRequiresAttribution:_settings.alertRequiresAttribution,
      language:_settings.livenessLanguage,log:log,
    );
    live.trust=trust;
    // "Check words on every call": a Saved contact's call opts in at once,
    // the same as the User tapping "Check what they're saying".
    if(_settings.liveCheckAllCalls && _settings.allowSavedOptIn && !live.unsaved && !a.replay) {
      live.optedIn=true;
      trust.enableSavedStreaming();
    }
    trust.setOnline(connectivity.isOnline);
    if(_model.available==false) trust.setVoiceGuardAvailable(false);
    _states.add(trust.state);
    live.subs.add(trust.states.listen((s)=>_dispatch((){
      if(!_active(a)) return;
      _states.add(s);
      _present(a);
    })));
    live.subs.add(trust.livenessChanges.listen((_)=>_dispatch((){
      if(_active(a)) _present(a);
    })));
    // The constructor and initial availability changes predate subscription.
    for(final e in trust.eventLog) {
      _record(live,e);
    }
    live.subs.add(trust.events.listen((e)=>_dispatch((){
      if(_active(a)) _record(live,e);
    })));
    _present(a);
    if(!a.replay) {
      unawaited(_openFile(a,live));
      _mic=_mic.then((_) => _safe(() async {
        if(!_active(a)) return;
        live.capturing=true;
        try {
          await capture.start(token:ref.token,audioEpoch:a.epoch);
        } catch (e) {
          _dispatch((){
            if(!_active(a)) return;
            live.audioDeclined=e is CaptureDeclined;
            _discard(live);
            _captureFailed(a,live);
          });
        }
      }));
    }
    _syncSocket(a);
  }

  void _captureFailed(Attempt a,LiveSession live) {
    live.captureFailed=true;
    live.trust!.setNoAudio(live.audioDeclined ? TrustReasons.audioOff : TrustReasons.micUnavailable);
    live.trust!.setVoiceGuardAvailable(false);
    _disconnect(live);
    _present(a);
  }

  void _captureLost(String key,int epoch,bool declined) {
    final a=_current,live=a?.live;
    if(a==null || live==null || token!=key || epoch!=a.epoch || !_active(a) || live.captureFailed) return;
    live.audioDeclined=declined;
    // Nothing heard: no file. Else the part up to here is worth keeping.
    if(declined || live.bytes==0) _discard(live);
    _captureFailed(a,live);
  }

  void _record(LiveSession live,TrustEvent e) {
    if(e.kind!=TrustEventKind.alert) live.store.record(live.ref,e,live.trust!.state);
    live.persisted++;
  }

  Future<void> _openFile(Attempt a,LiveSession live) async {
    await _safe(() async {
      final sink=await files.open(live.ref.token);
      if(a!=_current || live.stopped || live.captureFailed || _disposed) {
        await sink.discard();
      } else {
        live.sink=sink;
      }
    });
  }

  void _discard(LiveSession live) {
    final sink=live.sink;
    live.sink=null;
    if(sink!=null) _track(_safe(sink.discard));
  }

  void _route(Attempt a) {
    final live=a.live!,trust=a.live!.trust!;
    live.speakerInterval(_elapsed,a.speaker);
    live.nextPcm=null;
    if(!a.speaker) {
      _model.engine.invalidate();
      trust.interruptAudio();
    }
    trust.setSpeakerOn(a.speaker);
    _syncSocket(a);
    _present(a);
  }

  void _pcm(Uint8List pcm,String key,int epoch,int at,Uint8List? caller) {
    final a=_current;
    if(a==null || token!=key || epoch!=a.epoch || pcm.isEmpty || !_active(a)) return;
    final live=a.live!;
    if((!a.replay && !live.capturing) || live.captureFailed || at<a.offHook! || at<(a.lastRoute??0)) return;
    // Chunks arrive with platform jitter and in bursts after a stall (M1).
    // A late chunk within pcmGapMs, or an early one within pcmEarlyMs, is
    // the same stream; only a real gap resets the audio evidence.
    final expected=live.nextPcm;
    if(expected!=null && at<expected-CallBrain.pcmEarlyMs) return;
    if(expected!=null && at>expected+CallBrain.pcmGapMs && a.speaker) {
      _model.engine.invalidate();
      live.trust!.interruptAudio();
      live.trust!.tick();
    }
    // A burst continues from where the stream was, not from its arrival.
    final base=expected!=null && at<expected && at>=expected-CallBrain.pcmEarlyMs ? expected : at;
    live.nextPcm=base+(pcm.length/32).round();
    try {
      if(live.sink case final sink?) {
        sink.add(pcm);
        if(caller!=null) live.sides.add(live.bytes~/32,pcm,caller);
        live.bytes+=pcm.length;
      }
    } catch (_) {
      _discard(live);
    }
    if(!a.speaker) return;
    live.trust!.addPcm(caller??pcm);
    if(live.connected && connectivity.isOnline) {
      final before=live.sentBytes;
      try {
        live.socket!.addPcm(pcm);
        live.streamed=true;
        live.sentBytes+=pcm.length;
      } catch (_) {
        _disconnect(live);
        live.trust!.setOnline(false);
        _present(a);
      }
      // Once a second, and at the first chunk: the overlay must not say
      // "none" while audio goes out.
      if(live.sentBytes>before && (before==0 || live.sentBytes~/32000!=before~/32000)) _present(a);
    }
  }

  void _syncSocket(Attempt a) {
    if(!_active(a)) return;
    final live=a.live!, trust=a.live!.trust!;
    final online=connectivity.isOnline;
    PitchMatcher? pitch;
    if(_settings.pitchMode && !a.replay) {
      pitch=live.pitch??=PitchMatcher(live.store.m,clock:ElapsedClock(scheduler,_wall),
          personId:live.store.memory.calls.byId(live.ref.call.id)!.personId,
          embeddings:afterCall?.embeddings,log:log);
    }
    if(!online || !a.speaker || live.captureFailed || !(live.unsaved || live.optedIn || pitch?.hasPitch==true)) {
      _disconnect(live);
      trust.setOnline(online);
      _present(a);
      return;
    }
    if(live.socket!=null) return;
    if(live.socketFatal) {
      trust.setOnline(false);
      _present(a);
      return;
    }
    final epoch=++live.streamEpoch;
    bool valid()=>epoch==live.streamEpoch && _active(a);
    void status(bool up)=>_dispatch((){
      if(!valid() || (up && !connectivity.isOnline)) return;
      if(up && !live.connected) {
        live.offset=(_elapsed-a.offElapsed!)/1000;
        live.finals.clear();
      }
      if(!up) live.pitchApplied=live.pitchSequence;
      live.connected=up;
      trust.setOnline(up);
      _present(a);
    });
    try {
      final socket=(a.replay ? replay!.realtimeFactory : realtimeFactory)();
      live.socket=socket;
      // Sarvam owns its 1/2/4 s reconnects. No competing timer here.
      live.socketSubs.add(socket.connected.listen(status,onError:(Object _)=>status(false),onDone:()=>_dispatch((){
        // The transcriber gave up its own reconnects. Drop it so a later
        // retry opens a fresh one, and try again ourselves after a pause (H4).
        if(!valid()) return;
        // A refused key or a fatal error cannot be fixed by retrying (L-N3).
        final fatal=socket is SarvamRealtimeTranscriber && socket.fatal;
        _disconnect(live);
        trust.setOnline(false);
        _present(a);
        if(fatal) {
          live.socketFatal=true;
          return;
        }
        _retrySocketLater(a,live);
      })));
      live.socketSubs.add(socket.events.listen((e)=>_dispatch((){
        if(!valid() || !live.connected || !connectivity.isOnline || !e.isFinal) return;
        if(!live.finals.add((e.startS,e.endS,e.text))) return;
        if (e.text.trim().isNotEmpty) {
          live.heardSpeech = true;
          if (live.liveTextChars < LiveDraftSummarizer.maxInputChars) {
            live.liveText.add(e.text.trim());
            live.liveTextChars += e.text.length + 1;
          }
          // Only what still fits: a long segment is cut to the room left.
          final kept = fitLiveText(e.text.trim(), maxLiveTranscriptChars - live.liveLineChars);
          if (kept.isNotEmpty) {
            live.liveLines.add(LiveLine(startMs:((live.offset+e.startS)*1000).round(),
                endMs:((live.offset+e.endS)*1000).round(),text:kept));
            live.liveLineChars += kept.length;
          }
        }
        live.finals.removeWhere((x)=>x.$2<e.endS-90);
        trust.addTranscript(TranscriptEvent(text:e.text,isFinal:true,startS:live.offset+e.startS,
            endS:live.offset+e.endS,receivedAtMs:e.receivedAtMs));
        _matchQuote(a,e);
        final matcher=live.pitch;
        if(_settings.pitchMode && matcher!=null && matcher.hasPitch) {
          _matchPitch(a,matcher,epoch,e.text);
        }
      }),onError:(Object _)=>status(false)));
      unawaited(socket.start(languageCode:_settings.languageCode,keyterms:_settings.keyterms)
          .catchError((Object _)=>status(false)));
    } catch (_) {
      status(false);
    }
  }

  /// Sarvam's own 1, 2 and 4 s reconnects are spent. One more attempt per
  /// [socketRetryMs] while the call stays streamed and the phone online.
  void _retrySocketLater(Attempt a,LiveSession live) {
    final epoch=live.streamEpoch;
    scheduler.schedule(const Duration(milliseconds:CallBrain.socketRetryMs),()=>_dispatch((){
      if(a!=_current || live.socket!=null || live.streamEpoch!=epoch || !_active(a)) return;
      _syncSocket(a);
    }));
  }

  /// "Last time: ₹62": what this Person last quoted for what was just priced.
  void _matchQuote(Attempt a,TranscriptEvent e) {
    final live=a.live!;
    try {
      final matcher=live.quotes??=QuoteMatcher(live.store.m,callId:live.ref.call.id,
          personId:live.store.memory.calls.byId(live.ref.call.id)!.personId);
      final check=matcher.onFinalSegment(e.text,earlier:[
        for(final (start,end,text) in live.finals)
          if(end>=e.endS-QuoteMatcher.topicSeconds && (start,end,text)!=(e.startS,e.endS,e.text)) text,
      ]);
      // A price for something else takes the old comparison down.
      if(!check.priced || check.quote==live.lastQuote) return;
      live.lastQuote=check.quote;
      _present(a);
    } catch (err) {
      // Never suppress the call for this. The type only: no amounts or words.
      log.log('Guard',LogLevel.warn,'last quote unavailable: ${err.runtimeType}');
    }
  }

  void _matchPitch(Attempt a,PitchMatcher matcher,int epoch,String text) {
    final live=a.live!, key=live.ref.token;
    final sequence=++live.pitchSequence;
    unawaited(_safe(() async {
      final hit=await matcher.onFinalSegment(text,remember:false);
      if(hit==null) return;
      _dispatch((){
        if(token!=key || live.streamEpoch!=epoch || !_active(a) || !_settings.pitchMode ||
            !live.connected || !connectivity.isOnline || sequence<=live.pitchApplied) {
          return;
        }
        // A slow vector match cannot replace a more recent keyword hit.
        live.pitchApplied=sequence;
        live.highlight=hit;
        _present(a);
      });
    }));
  }

  void _disconnect(LiveSession live) {
    live.streamEpoch++;
    live.connected=false;
    live.finals.clear();
    for(final sub in live.socketSubs) {
      unawaited(_safe(sub.cancel));
    }
    live.socketSubs.clear();
    final socket=live.socket;
    live.socket=null;
    if(socket!=null) unawaited(_safe(socket.stop));
  }

  void _present(Attempt a) {
    final live=a.live!;
    final section=live.highlight?.section;
    final trust=live.trust?.state??TrustState.initial;
    final windowMs=live.runner?.available==true ? live.runner!.lastLatencyMs : null;
    final view=LiveCallView(trust:trust,
        stats:LiveStats(windowMs:windowMs,provider:windowMs==null ? null : _model.engine.executionProvider,
            audioSentMs:a.replay ? null : live.sentBytes~/32),brief:live.brief,
        liveness:live.trust?.liveness,replay:a.replay,speakerOn:a.speaker,
        streaming:live.connected,otherPartyName:live.contact?.displayName,
        pitchSectionId:section?.id,pitchHeading:section?.heading??section?.title,
        pitchBody:section==null ? null : String.fromCharCodes(section.body.trim().runes.take(240)),
        pitchVia:live.highlight?.via.name,
        // Safety first: a price comparison never sits beside a warning.
        lastQuote:trust.level.rank<TrustLevel.beCareful.rank ? live.lastQuote : null);
    _views.add(view);
    if(_overlay.isOpen) {
      _overlay.update(view);
    } else {
      _overlay.show(view);
    }
  }

  void _stop(Attempt a,{required bool discard}) {
    a.identityTimeout?.call();
    a.replayTimer?.call();
    final live=a.live;
    if(live==null || live.stopped) return;
    live.stopped=true;
    live.speakerInterval(_elapsed,false);
    if(live.capturing) {
      _mic=_mic.then((_)=>_safe(()=>capture.stop(token:live.ref.token, audioEpoch:a.epoch)));
    }
    for(final sub in live.subs) {
      unawaited(_safe(sub.cancel));
    }
    final trust=live.trust;
    if(trust!=null) {
      trust.endCall(freeze:true);
      unawaited(_safe(trust.close));
      unawaited(_safe(()=>live.runner!.dispose(unload:false)));
    }
    _overlay.dismiss();
    _disconnect(live);
    if(discard) _discard(live);
    _model.release();
  }

  void _sms(SmsSignal signal,bool simulated) {
    final a=_current;
    if(simulated!=(a?.replay??false) || !signal.isOtp || signal.eventId.isEmpty) return;
    final windows=simulated ? _simulated : _shield;
    final age=_wall.nowMs()-signal.receivedAtMs;
    if(age<0 || age>=OtpShield.afterCallMs) return;
    // A new call still being identified (contacts lookup) must not drop an
    // OTP for a previous call's window, unless its number is Private (M3).
    // Private, suppressed and ambiguous calls still block it, as before.
    final identifying=a!=null && _phase==BrainPhase.identifying && a.live==null;
    if(identifying) {
      if(a.number==null || _store.isPrivate(a.number!)) return;
    } else if(a!=null && !_allowed(a)) {
      return;
    }
    if(!windows.firstSighting(signal.eventId)) return;
    bool show(BrainStore store,CallRef ref,OtpShieldDecision d)=>_fireShield(store,ref,signal,d,simulated);
    if(a!=null && _phase==BrainPhase.active) {
      final live=a.live!;
      final decision=OtpShield.decideSignal(sms:signal,callStartedAtMs:a.offHook,callEndedAtMs:null,
          level:live.trust!.state.level,party:live.party);
      if(show(live.store,live.ref.call,decision)) return;
    }
    if(simulated) return;
    windows.prune(_elapsed);
    for(final w in windows.windows.reversed) {
      if(signal.receivedAtMs>=w.endedAtMs && show(_store,w.call,w.decide(signal))) return;
    }
    // An earpiece outgoing call gets its window only from the late call-log
    // read. Keep the signal until then, or a code sent just after hang-up
    // is lost (N2).
    windows.hold(signal,_elapsed);
  }

  bool _fireShield(BrainStore store,CallRef ref,SmsSignal signal,OtpShieldDecision d,bool simulated) {
    if(!d.fire || !store.otp(ref,TrustEventInput(kind:'otp',tMs:signal.receivedAtMs,value:'fired',detail:d.toJson()))) return false;
    if(simulated) {
      replay!.shields++;
    } else {
      _overlay.showOtpShield();
    }
    return true;
  }
}
