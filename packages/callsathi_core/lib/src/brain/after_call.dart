part of 'brain.dart';

extension _AfterCall on CallBrain {
  void _track(Future<void> task) {
    _closing.add(task);
    unawaited(task.whenComplete(()=>_closing.remove(task)));
  }

  void _hangUp(Attempt a,int at) {
    final ambiguous=_phase==BrainPhase.ambiguous;
    _phase=BrainPhase.closing;
    if(!a.replay) {
      _lastEnd=at;
      _lastParty=a.live==null ? null : _store.memory.gate.hmacOf(a.number!);
    }
    _stop(a,discard:ambiguous);
    _current=null;
    _phase=BrainPhase.idle;
    if(_recoverOnIdle) {
      _store.recover(at,phoneActive:true);
      _recoverOnIdle=false;
    }
    final live=a.live;
    if(live!=null) {
      // Outgoing OFFHOOK includes dialing. In particular a long ringback
      // or silence must not promote a WAV or open an after-call OTP window.
      // A later positive call-log duration can still enqueue discovery.
      final answered = live.trust != null &&
          (a.direction != CallDirection.outgoing || live.trust!.voiceHistory.isNotEmpty || live.heardSpeech);
      final seconds = answered ? max(0, (at - a.offHook!) ~/ 1000) : 0;
      final state=live.trust?.state??const TrustState(level:TrustLevel.notChecked);
      final risk=state.level.rank>=TrustLevel.beCareful.rank;
      final shield=answered && !ambiguous && !a.replay && (live.unsaved || risk);
      if(shield) {
        _shield.add(ShieldWindow(call:live.ref.call,startedAtMs:a.offHook!,endedAtMs:at,
            endedElapsed:_elapsed,unsaved:live.unsaved,risky:risk));
      }
      final events=<TrustEventInput>[
        for(final e in live.trust?.eventLog.skip(live.persisted)??const <TrustEvent>[])
          if(e.kind!=TrustEventKind.alert && e.detail?['final']!=true) BrainStore.input(e),
        if(live.trust!=null || ambiguous) TrustEventInput(kind:'level',tMs:at,value:state.level.dbValue,detail:{
          'final':true,'ambiguous':ambiguous,'shield':shield,
          if(shield)...{'unsaved':live.unsaved,'risky':risk,'offHook':a.offHook},
        }),
      ];
      _track(_safe(()=>_finalize(a,live,at,seconds,state,events,ambiguous,answered)));
    }
    if(!a.replay) unawaited(_safe(reconcileCallLog));
  }

  /// Checking is a display state only: a call that ends in it is stored as
  /// Not checked, with the reason why (FINAL_PLAN 6.3).
  static TrustState _closed(TrustState s)=>s.level!=TrustLevel.checking ? s : TrustState(
      level:TrustLevel.notChecked,reasons:const [TrustReasons.endedUndecided],
      meter:s.meter,chips:s.chips,banner:s.banner);

  Future<void> _finalize(Attempt a,LiveSession live,int at,int talk,TrustState state,
      List<TrustEventInput> events,bool ambiguous,bool answered) async {
    final speaker=live.speakerMs~/1000;
    final sink=live.sink;
    final trust=live.trust;
    String? path;
    if(sink!=null) {
      if(ambiguous || speaker==0 || live.bytes==0 || talk<minTalkSeconds) {
        await _safe(sink.discard);
      } else {
        try {
          path=await sink.close();
        } catch (_) {
          await _safe(sink.discard);
        }
      }
    }
    final direction=trust==null && a.direction==CallDirection.incoming ? CallDirection.missed : a.direction;
    final result=CallEnded(callId:live.ref.call.id,e164:a.number!,direction:direction,startedAtMs:a.start,
        endedAtMs:at,answered:answered,speakerOnSeconds:speaker,liveStreamed:live.streamed,
        finalTrust:_closed(state),replay:a.replay,tempWavPath:path);
    final scored=trust!=null && trust.voiceHistory.isNotEmpty;
    final record=LiveCallRecord.fromCallEnded(result,contact:live.contact,trustEvents:events,
        voiceLiveState:scored ? trust.voiceState.wire : null,voiceLivePMax:scored ? trust.maxP : null,
        modelId:scored ? trust.voiceHistory.last.score.modelId : null);
    var committed=false;
    try {
      committed=live.store.finish(live.ref,record,talk,path,ambiguous:ambiguous,audioDeclined:live.audioDeclined);
      if(committed && !_disposed) {
        if(path!=null) _queuedCaptures.add(path);
        _ended.add(result);
      }
    } finally {
      if(!committed && path!=null) {
        await _removeCapture(path);
      }
    }
    final drafter=liveDraft;
    if(committed && drafter!=null && !a.replay && !ambiguous && answered && live.streamed &&
        live.liveText.isNotEmpty && connectivity.isOnline) {
      await _safe(()=>_draftSummary(drafter,live,direction));
    }
  }

  /// SPEC story 63: a draft from the live text within 10 s of hang-up.
  Future<void> _draftSummary(LiveDraftSummarizer drafter,LiveSession live,CallDirection direction) async {
    final lines=await drafter.run(segments:List.of(live.liveText),direction:direction,
        personName:live.contact?.displayName,userName:_settings.userName);
    if(lines==null || _disposed) return;
    live.store.draftSummary(live.ref.call,lines);
  }

  Future<void> _removeCapture(String path) async {
    try {
      await files.delete(path);
    } catch (_) {
      _store.memory.jobs.enqueue(JobKind.cleanup,payload:{'paths':[path]});
    }
  }

  Future<void> _reconcile() {
    if(_disposed || !_started || _current!=null) return Future.value();
    final running=_scan;
    if(running!=null) {
      _rescan=true;
      return running;
    }
    return _scan=_scanLoop().whenComplete(()=>_scan=null);
  }

  Future<void> _scanLoop() async {
    do {
      _rescan=false;
      await Future.wait(_closing.toList());
      if(_disposed || _current!=null) return;
      final ingestor=MissedCallIngestor(store:_store.memory,callLog:callLog,contacts:contacts);
      final since=max(0,ingestor.watermark-_settings.callLogOverlapMs);
      final entries=(await callLog.entriesSince(since)).toList()..sort((a,b)=>a.startedAtMs.compareTo(b.startedAtMs));
      int? watermark;
      var complete=true;
      for(final e in entries) {
        if(_disposed || _current!=null) return;
        final n=normaliseE164(e.e164);
        if(n!=null && !_store.isPrivate(n) && !_store.erased(n,e.startedAtMs)) {
          final normal=CallLogEntry(e164:n,direction:e.direction,startedAtMs:e.startedAtMs,durationS:e.durationS);
          if(_store.memory.calls.bySourceKey(normal.sourceKey)==null) {
            final contact=await contacts.lookupByNumber(n);
            if(_disposed || _current!=null) return;
            if(!_store.reconcile(normal,contact)) complete=false;
          }
        }
        watermark=e.startedAtMs;
      }
      if(!_disposed && complete && watermark!=null) { _store.memory.tx(()=>ingestor.advanceWatermark(watermark!)); }
    } while(_rescan);
  }

  Future<void> _drain() async {
    if(_disposed || _current!=null || afterCall==null) return;
    if(_store.memory.jobs.due().any((j)=>j.kind==JobKind.findRecording)) {
      await _safe(reconcileCallLog);
    }
    if(!_disposed && _current==null) {
      await afterCall!.drain();
      if(!_disposed) _queuedCaptures.retainAll(_store.queuedCaptures());
    }
  }
}
