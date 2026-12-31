part of 'brain.dart';

extension _Live on CallBrain {
  void _activate(Attempt a) {
    if(!_allowed(a)) return;
    final live=a.live!, ref=a.live!.ref;
    if(!live.voiceOnly) live.store.checkpoint(ref,offHook:a.offHook);
    _phase=BrainPhase.active;
    final clock=ElapsedClock(scheduler,_wall);
    live.speakerInterval(_elapsed,a.speaker);
    final runner=VoiceGuardRunner(engine:_model.engine,clock:clock,log:log,fullWindowsOnly:true);
    live.runner=runner;
    final trust=TrustSession(
      party:live.party,userName:_settings.userName,savedName:live.contact?.displayName,
      otherPartyNumber:a.number,direction:a.direction,clock:clock,speakerOn:a.speaker,
      // A Private person's call never texts anyone: nothing of it is kept,
      // so not even a claim row can stop a second text.
      emergencyContactE164:live.voiceOnly ? null : _settings.emergencyContactE164,
      sms:ClaimedGateway(live,a.replay ? replay!.sms : sms,
          (to)=>!live.voiceOnly && to==_settings.emergencyContactE164 && _active(a)),
      llm:a.replay ? replay!.llm : llm,voiceGuard:runner,policy:_settings.policy,
      periodicConfirm:_settings.periodicConfirm,alertRequiresAttribution:_settings.alertRequiresAttribution,
      language:_settings.livenessLanguage,log:log,
    );
    live.trust=trust;
    // The User's standing yes (this Person's, or "Check words on every
    // call") opts a Saved contact's call in at once, the same as a tap on
    // "Check what they're saying".
    if(_wantsHelp(a)) {
      live.optedIn=live.helped=true;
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
      if(!live.voiceOnly) unawaited(_openFile(a,live));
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

  /// A Saved contact's real call the User said yes to in advance (ADR-0007).
  bool _wantsHelp(Attempt a) {
    final live=a.live!;
    if(!_settings.allowSavedOptIn || live.unsaved || live.voiceOnly || a.replay) return false;
    return _settings.liveCheckAllCalls || _helpOn(live);
  }

  bool _helpOn(LiveSession live) {
    try {
      final call=live.store.memory.calls.byId(live.ref.call.id);
      return call!=null && LiveHelp(live.store.m).isOn(call.personId);
    } catch (e) {
      // Unreadable is not a yes, and never ends the Trust check.
      log.log('Guard',LogLevel.warn,'help on calls unavailable: ${e.runtimeType}');
      return false;
    }
  }

  /// The User changed a standing yes during the call. Off ends the live text
  /// now; what was already heard still counts for the Trust check. A tap on
  /// this call is its own yes and stays.
  void _syncHelp(Attempt a) {
    final live=a.live!, wants=_wantsHelp(a);
    if(wants && !live.optedIn) {
      live.optedIn=live.helped=true;
      live.trust!.enableSavedStreaming();
    } else if(!wants && live.helped) {
      live.optedIn=live.helped=false;
    } else {
      return;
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
    if(declined) {
      live.liveText.clear();
      live.liveLines.clear();
      live.latestText.clear();
    }
    // Nothing heard: no file. Else the part up to here is worth keeping.
    if(declined || live.bytes==0) _discard(live);
    _captureFailed(a,live);
  }

  void _record(LiveSession live,TrustEvent e) {
    if(e.kind!=TrustEventKind.alert && !live.voiceOnly) live.store.record(live.ref,e,live.trust!.state);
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

  void _pcm(Uint8List pcm,String key,int epoch,int at,Uint8List? caller,bool? sidesKnown) {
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
    final known=sidesKnown==true;
    if(caller!=null && !known && !live.sidesUncertain) {
      live.sidesUncertain=true;
      live.sides.spans.clear();
    }
    try {
      if(live.sink case final sink?) {
        sink.add(pcm);
        if(caller!=null && known!=live.sidesUncertain) live.sides.add(live.bytes~/32,pcm,caller);
        live.bytes+=pcm.length;
      }
    } catch (_) {
      _discard(live);
    }
    if(!a.speaker) return;
    // Evidence from another source or side does not carry over.
    if(live.lastSidesKnown!=sidesKnown) {
      live.lastSidesKnown=sidesKnown;
      _model.engine.invalidate();
      live.trust!.interruptAudio(canReassure:sidesKnown!=false);
      live.trust!.tick();
    }
    // Two voices and nobody knows whose is whose: the User's own must not
    // count against the Other party.
    if(known || caller==null) live.trust!.addPcm(caller??pcm);
    if(live.connected && connectivity.isOnline) {
      final before=live.sentBytes;
      try {
        live.socket!.addPcm(pcm);
        live.streamed=true;
        live.sentBytes+=pcm.length;
        live.heard.add(pcm,caller,known:known);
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
    if(_settings.pitchMode && !a.replay && !live.voiceOnly) {
      pitch=live.pitch??=PitchMatcher(live.store.m,clock:ElapsedClock(scheduler,_wall),
          personId:live.store.memory.calls.byId(live.ref.call.id)!.personId,
          embeddings:afterCall?.embeddings,log:log);
    }
    // A voice-only call never streams: its words stay on the phone.
    if(!online || !a.speaker || live.captureFailed || live.voiceOnly ||
        !(live.unsaved || live.optedIn || pitch?.hasPitch==true)) {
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
        live.heard.reset();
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
          live.latestText.add(e.text.trim());
          if (live.latestText.length > 2) live.latestText.removeAt(0);
          // Only what still fits: a long segment is cut to the room left.
          final kept = fitLiveText(e.text.trim(), maxLiveTranscriptChars - live.liveLineChars);
          if (kept.isNotEmpty) {
            live.liveLines.add(LiveLine(startMs:((live.offset+e.startS)*1000).round(),
                endMs:((live.offset+e.endS)*1000).round(),text:kept));
            live.liveLineChars += kept.length;
          }
        }
        live.finals.removeWhere((x)=>x.$2<e.endS-90);
        final who=live.heard.who(e.startS,e.endS);
        live.said[who]=(live.said[who]??0)+1;
        trust.addTranscript(TranscriptEvent(text:e.text,isFinal:true,startS:live.offset+e.startS,
            endS:live.offset+e.endS,receivedAtMs:e.receivedAtMs),
            fromUser:live.heard.onlyUser(e.startS,e.endS));
        // The User's own counter-offer is not a changed rate.
        if(who!=LiveSpeaker.user) _matchQuote(a,e);
        final matcher=live.pitch;
        if(_settings.pitchMode && matcher!=null && matcher.hasPitch) {
          _matchPitch(a,matcher,epoch,e.text);
        }
        _guardAssist(()=>_assistFinal(a,epoch,e.text,who));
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
      final earlier=[
        for(final (start,end,text) in live.finals)
          if(end>=e.endS-QuoteMatcher.topicSeconds && (start,end,text)!=(e.startS,e.endS,e.text)) text,
      ];
      final check=matcher.onFinalSegment(e.text,earlier:earlier);
      if(!check.priced) return;
      // Another grade or size ("Fe550" against "Fe500") is another thing.
      var quote=check.quote;
      var change=quote==null ? null : quoteChange(quote,e.text,earlier:earlier);
      // The User's own offer is not a rate that can have changed.
      if(check.byUser && change==QuoteChangeKind.changed) change=QuoteChangeKind.priorOnly;
      if(change==QuoteChangeKind.otherGrade) quote=null;
      if(change==QuoteChangeKind.changed) _tipsFor(a)?.rateWas(quote!);
      final changed=change==QuoteChangeKind.changed ? quote : null;
      if(quote!=live.lastQuote) {
        // A price for something else takes the old comparison down.
        live.lastQuote=quote;
        _present(a);
      } else if(changed==null) {
        // Already on screen. Only the unit said now ("65 rupaye", then
        // "65 rupaye kilo") can still make it a verified difference.
        return;
      }
      // The verified difference: same Person, item, unit and grade, another
      // rate. Words only, and the Trust level never moves for it.
      if(changed!=live.changedQuote) {
        live.changedQuote=changed;
        _emitAssist(a,LiveAssistKind.quote,changedQuote:changed);
      }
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
    _dropAssist(live);
    for(final sub in live.socketSubs) {
      unawaited(_safe(sub.cancel));
    }
    live.socketSubs.clear();
    final socket=live.socket;
    live.socket=null;
    if(socket!=null) unawaited(_safe(socket.stop));
  }

  /// A final segment for the Quick answer slot and research suggestions.
  /// Never a lookup here: it runs [CallBrain.assistDebounceMs] later, once
  /// the turn has settled, inside the reducer.
  void _assistFinal(Attempt a,int epoch,String text,LiveSpeaker who) {
    final live=a.live!, said=text.trim();
    if(said.isEmpty) return;
    final now=_elapsed;
    live.assistFinals.removeWhere((f)=>now-f.atMs>CallBrain.assistWindowMs);
    // The same words again (a repeated final) change nothing.
    if(live.assistFinals.lastOrNull?.text==said) return;
    live.assistFinals.add((atMs:now,text:said,who:who));
    _tipsFor(a)?.hear(said,who:who,atMs:now,nowMs:_wall.nowMs());
    while(live.assistFinals.length>2) {
      live.assistFinals.removeAt(0);
    }
    final turn=++live.assistTurn;
    live.assistTimer?.call();
    live.assistTimer=scheduler.schedule(const Duration(milliseconds:CallBrain.assistDebounceMs),()=>_dispatch((){
      if(a!=_current || live.streamEpoch!=epoch || turn!=live.assistTurn || !live.connected) return;
      live.assistTimer=null;
      if(!_active(a)) return;
      _guardAssist(()=>_runAssist(a));
    }));
  }

  /// In-call assist is extra: a throw in it (research detection, the slot)
  /// never ends the Trust check. The type only, never words or amounts.
  void _guardAssist(void Function() run) {
    try {
      run();
    } catch (e) {
      log.log('Guard',LogLevel.warn,'in-call assist unavailable: ${e.runtimeType}');
    }
  }

  void _runAssist(Attempt a) {
    final live=a.live!, sequence=live.assistSequence;
    final finals=live.assistFinals;
    if(finals.isEmpty) return;
    // Research first: a lookup offer is rarely a question too.
    final research=detectResearch(finals.last.text,earlier:finals.length>1 ? finals.first.text : null,
        names:_assistNames(a));
    if(research!=null) _suggestResearch(a,research);
    final question=_assistQuestion(live);
    final answer=question==null ? null : _assistLookup(a,question);
    // A research offer just took the slot.
    if(!_active(a) || sequence!=live.assistSequence) return;
    if(answer!=null) {
      if(live.assistShown!=answer.key) _showAssist(a,answer.key,LiveAssistKind.answer,answer:answer);
      return;
    }
    // This Person never said: someone else may have. Else something useful
    // about the words themselves. Nothing local: stay quiet, a tap still asks.
    final tip=(question==null ? null : _askOthers(a,question)) ??
        live.tips?.next(finals.last.text,earlier:[for(final f in finals.take(finals.length-1)) f.text],
            nowMs:_wall.nowMs(),slotEmpty:_slotFree(live),who:finals.last.who);
    if(tip==null || live.assistShown==tip.key) return;
    live.tips?.given(tip);
    _showAssist(a,tip.key,LiveAssistKind.tip,answer:tip);
  }

  InCallTips? _tipsFor(Attempt a) {
    final live=a.live!;
    final call=live.store.memory.calls.byId(live.ref.call.id);
    if(call==null) return null;
    final current=live.tips;
    if(current!=null && current.personId==call.personId) return current;
    return live.tips=InCallTips(live.store.m,personId:call.personId,callId:call.id);
  }

  AssistAnswer? _askOthers(Attempt a,String question) {
    final live=a.live!, tips=live.tips;
    if(tips==null) return null;
    return (live.othersLookup??=AssistLookup.others(live.store.m,personId:tips.personId,callId:tips.callId)).answer(question);
  }

  /// The question in the last two finals of the window, at most
  /// [CallBrain.quickAnswerMaxChars] of its latest words. With
  /// [requireQuestion] false (the manual tap), whatever was said last.
  String? _assistQuestion(LiveSession live,{bool requireQuestion=true}) {
    final now=_elapsed;
    final recent=[for(final f in live.assistFinals) if(now-f.atMs<=CallBrain.assistWindowMs) f.text];
    if(recent.isEmpty) return null;
    if(requireQuestion && !isAssistQuestion(recent.last)) return null;
    var question=recent.join(' ').trim();
    if(question.length>CallBrain.quickAnswerMaxChars) {
      question=question.substring(question.length-CallBrain.quickAnswerMaxChars);
    }
    return question.isEmpty ? null : question;
  }

  List<String> _assistNames(Attempt a) {
    final live=a.live!;
    try {
      return _lookupFor(a)?.nameWords ?? const [];
    } catch (_) {
      return [?live.contact?.displayName];
    }
  }

  AssistLookup? _lookupFor(Attempt a) {
    final live=a.live!;
    final call=live.store.memory.calls.byId(live.ref.call.id);
    if(call==null) return null;
    // Approved Pitch Note sections only with pitch mode on; never turned on
    // just for this.
    final pitch=_settings.pitchMode && !a.replay ? live.pitch?.sections ?? const <PitchSection>[] : const <PitchSection>[];
    final current=live.assistLookup;
    if(current!=null && current.personId==call.personId && identical(current.pitch,pitch) &&
        live.assistLookupRevision==_memoryRevision) {
      return current;
    }
    live.assistLookupRevision=_memoryRevision;
    live.othersLookup=null;
    live.tips?.refresh();
    return live.assistLookup=AssistLookup(live.store.m,personId:call.personId,callId:call.id,pitch:pitch);
  }

  /// The same Person's Memory, by question and Memory revision, for
  /// [CallBrain.assistCacheMs]. One synchronous read: never two at once.
  AssistAnswer? _assistLookup(Attempt a,String question) {
    final live=a.live!;
    try {
      final lookup=_lookupFor(a);
      if(lookup==null) return null;
      final key='${lookup.personId}|$_memoryRevision|${question.toLowerCase().replaceAll(RegExp(r'\s+'),' ')}';
      final now=_elapsed;
      live.assistCache.removeWhere((_,v)=>now-v.atMs>CallBrain.assistCacheMs);
      final cached=live.assistCache[key];
      if(cached!=null) return cached.answer;
      final answer=lookup.answer(question);
      live.assistCache[key]=(atMs:now,answer:answer);
      return answer;
    } catch (e) {
      // The type only: never the question or a row.
      log.log('Guard',LogLevel.warn,'quick answer lookup unavailable: ${e.runtimeType}');
      return null;
    }
  }

  void _suggestResearch(Attempt a,ResearchDraft d) {
    final live=a.live!;
    final key=[d.item,d.grade,d.location,d.unit].join('|').toLowerCase();
    if(live.researchKeys.contains(key) || live.researchKeys.length>=CallBrain.maxResearchPerCall) return;
    live.researchKeys.add(key);
    final s=ResearchSuggestion(id:newAssistId(),sequence:++_researchSequence,callToken:live.ref.token,kind:d.kind,
        detectedAtMs:_wall.nowMs(),offer:d.offer,item:d.item,grade:d.grade,location:d.location,unit:d.unit,
        replay:a.replay);
    log.log('Guard',LogLevel.debug,'research suggestion ${s.sequence}');
    _research.add(s);
    // The slot asks "Look this up?" unless an answer just went up.
    if(_slotFree(live)) _showAssist(a,s.id,LiveAssistKind.research,research:s);
  }

  /// Nothing in the slot, or something the User has had time to read.
  bool _slotFree(LiveSession live)=>
      live.assistShown==null || _elapsed-live.assistShownAtMs>=CallBrain.assistHoldMs;

  /// Puts one thing in the slot and hides it after [CallBrain.assistShowMs].
  void _showAssist(Attempt a,String key,LiveAssistKind kind,{AssistAnswer? answer,ResearchSuggestion? research}) {
    final live=a.live!;
    live.assistShown=key;
    live.assistShownAtMs=_elapsed;
    live.assistExpiry?.call();
    _emitAssist(a,kind,answer:answer,research:research);
    final token=live.ref.token;
    live.assistExpiry=scheduler.schedule(const Duration(milliseconds:CallBrain.assistShowMs),()=>_dispatch((){
      if(a!=_current || live.ref.token!=token || live.assistShown!=key) return;
      live.assistExpiry=null;
      live.assistShown=null;
      if(_allowed(a)) _emitAssist(a,LiveAssistKind.clear);
    }));
  }

  void _emitAssist(Attempt a,LiveAssistKind kind,{AssistAnswer? answer,ResearchSuggestion? research,LastQuote? changedQuote}) {
    if(_disposed) return;
    final live=a.live!;
    _assists.add(LiveAssist(token:live.ref.token,sequence:++live.assistSequence,kind:kind,answer:answer,
        research:research,changedQuote:changedQuote,replay:a.replay));
  }

  /// Privacy change: forget cached answers and empty the slot.
  void _clearAssist(Attempt a,LiveSession live) {
    live.assistCache.clear();
    live.assistLookup=null;
    live.othersLookup=null;
    live.tips?.refresh();
    // The past call behind a changed quote may be the one just deleted.
    if(live.changedQuote!=null) {
      live.changedQuote=null;
      if(!live.stopped) _emitAssist(a,LiveAssistKind.quote);
    }
    if(live.assistShown==null) return;
    live.assistShown=null;
    live.assistExpiry?.call();
    live.assistExpiry=null;
    if(!live.stopped) _emitAssist(a,LiveAssistKind.clear);
  }

  /// Speaker loss, offline, privacy, call switch or end: pending work stops
  /// and the slot empties. The cached answers stay with the session only.
  void _dropAssist(LiveSession live) {
    live.assistTimer?.call();
    live.assistTimer=null;
    live.assistExpiry?.call();
    live.assistExpiry=null;
    live.assistFinals.clear();
    live.assistTurn++;
    final shown=live.assistShown!=null, changed=live.changedQuote!=null;
    live.assistShown=null;
    live.changedQuote=null;
    if(_disposed) return;
    if(shown) _assists.add(LiveAssist(token:live.ref.token,sequence:++live.assistSequence,kind:LiveAssistKind.clear));
    if(changed) _assists.add(LiveAssist(token:live.ref.token,sequence:++live.assistSequence,kind:LiveAssistKind.quote));
  }

  void _present(Attempt a) {
    final live=a.live!;
    final section=live.highlight?.section;
    final trust=live.trust?.state??TrustState.initial;
    // A Private person's call stays out of sight until the voice check warns
    // or a live check runs. Once up, the overlay follows the call to its end.
    if(live.voiceOnly && !_overlay.isOpen && trust.level.rank<TrustLevel.beCareful.rank &&
        live.trust?.liveness==null) {
      return;
    }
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
    if(live.said.isNotEmpty) {
      log.log('Guard',LogLevel.info,'live lines: ${[for(final w in LiveSpeaker.values) '${w.name} ${live.said[w]??0}'].join(', ')}');
    }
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
    } else if(a!=null && (!_allowed(a) || a.live!.voiceOnly)) {
      // A Private person's call: no OTP shield, during or after (nothing of
      // the call is kept to hang a window on).
      return;
    }
    if(!windows.firstSighting(signal.eventId)) return;
    bool show(BrainStore store,CallRef ref,OtpShieldDecision d,{ShieldWindow? window}) =>
        _fireShield(store,ref,signal,d,simulated,window:window);
    if(a!=null && _phase==BrainPhase.active) {
      final live=a.live!;
      final decision=OtpShield.decideSignal(sms:signal,callStartedAtMs:a.offHook,callEndedAtMs:null,
          level:live.trust!.state.level,party:live.party);
      if(show(live.store,live.ref.call,decision)) return;
    }
    if(simulated) return;
    windows.prune(_elapsed);
    for(final w in windows.windows.reversed) {
      if(signal.receivedAtMs>=w.endedAtMs && show(_store,w.call,w.decide(signal),window:w)) return;
    }
    // An earpiece outgoing call gets its window only from the late call-log
    // read. Keep the signal until then, or a code sent just after hang-up
    // is lost (N2).
    windows.hold(signal,_elapsed);
  }

  bool _fireShield(BrainStore store,CallRef ref,SmsSignal signal,OtpShieldDecision d,bool simulated,{ShieldWindow? window}) {
    if(!d.fire) return false;
    final event=store.otp(ref,TrustEventInput(kind:'otp',tMs:signal.receivedAtMs,value:'fired',detail:d.toJson()),window:window);
    if(event==null) return false;
    if(simulated) {
      replay!.shields++;
    } else {
      _overlay.showOtpShield(onFailed:()=>store.otpNotShown(ref,event,window:window));
    }
    return true;
  }
}
