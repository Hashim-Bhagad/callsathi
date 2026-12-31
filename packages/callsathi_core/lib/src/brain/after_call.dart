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
      if(a.live==null) _recentSuppressed.add((start:a.start,end:at));
    }
    _stop(a,discard:ambiguous);
    _current=null;
    _phase=BrainPhase.idle;
    if(_recoverOnIdle) {
      _store.recover(at,phoneActive:true);
      _recoverOnIdle=false;
    }
    final live=a.live;
    // A voice-only call keeps nothing: no Call, no shield window, no file.
    if(live!=null && !live.voiceOnly) {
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
        _shield.add(ShieldWindow(call:live.ref.call,callStartedAtMs:a.start,startedAtMs:a.offHook!,endedAtMs:at,
            endedElapsed:_elapsed,unsaved:live.unsaved,risky:risk));
      }
      final events=<TrustEventInput>[
        for(final e in live.trust?.eventLog.skip(live.persisted)??const <TrustEvent>[])
          if(e.kind!=TrustEventKind.alert && e.detail?['final']!=true) BrainStore.input(e),
        if(live.trust!=null || ambiguous) TrustEventInput(kind:'level',tMs:at,value:state.level.dbValue,detail:{
          'final':true,'ambiguous':ambiguous,'shield':shield,
          // Call audio off: reconciliation must not look for a recording (M8).
          if(live.audioDeclined) 'audioOff':true,
          if(shield)...{'unsaved':live.unsaved,'risky':risk,'offHook':a.offHook},
        }),
      ];
      _track(_safe(()=>_finalize(a,live,at,seconds,state,events,ambiguous,answered)));
      if(!answered && !ambiguous && !a.replay && a.offHook!=null && a.direction==CallDirection.outgoing) {
        _lateCheck(live.ref.call,a.start,a.offHook!,at,_elapsed,live.unsaved,risk);
      } else if(ambiguous && !a.replay) {
        _scheduleLateReconcile();
      }
    } else if(!a.replay && live==null) {
      _scheduleLateReconcile();
    }
    if(!a.replay) unawaited(_safe(reconcileCallLog));
  }

  /// Reads the call log again once Android has had time to write this call's row.
  void _scheduleLateReconcile() {
    for(final delay in CallBrain.lateReconcileMs) {
      scheduler.schedule(Duration(milliseconds:delay),(){
        if(!_disposed) unawaited(_safe(reconcileCallLog));
      });
    }
  }

  /// An outgoing call on the earpiece hears nothing, so at hang-up it looks
  /// unanswered. Android writes its call-log row a moment later: read it
  /// again at 2 s and 8 s. Reconciliation then records the real talk time
  /// and looks for the recording, and an answered call still gets the rest
  /// of its 120 s OTP shield window (M5).
  void _lateCheck(CallRef call,int callStartedAt,int offHook,int endedAt,int endedElapsed,bool unsaved,bool risky) {
    for(final delay in CallBrain.lateReconcileMs) {
      scheduler.schedule(Duration(milliseconds:delay),(){
        if(_disposed) return;
        unawaited(_safe(() async {
          await reconcileCallLog();
          if(_disposed || !(unsaved || risky)) return;
          if(_shield.windows.any((w)=>w.call.id==call.id) || _elapsed-endedElapsed>=OtpShield.afterCallMs) return;
          final row=_store.memory.calls.byId(call.id);
          final w=ShieldWindow(call:call,callStartedAtMs:callStartedAt,startedAtMs:offHook,endedAtMs:endedAt,
              endedElapsed:endedElapsed,unsaved:unsaved,risky:risky);
          if(row==null || row.durationS<=0 || !_store.validWindow(w)) return;
          _shield.add(w);
          // An OTP that came before this window existed (N2).
          for(final s in _shield.held(_elapsed)) {
            if(s.receivedAtMs>=endedAt && _fireShield(_store,call,s,w.decide(s),false,window:w)) _shield.release(s);
          }
        }));
      });
    }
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
      committed=live.store.finish(live.ref,record,talk,path,sides:live.sides,sidesUnsure:live.sidesUncertain,
          ambiguous:ambiguous,audioDeclined:live.audioDeclined,liveLines:live.streamed ? live.liveLines : const []);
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
            // A failed lookup skips this entry and keeps the watermark, so it
            // is tried again; it no longer stops the whole catch-up (H7).
            SavedContactInfo? contact;
            try {
              contact=await contacts.lookupByNumber(n);
            } catch (e) {
              log.log('Guard',LogLevel.warn,'Contact lookup unavailable: ${e.runtimeType}');
              complete=false;
              continue;
            }
            if(_disposed || _current!=null) return;
            if(!_store.reconcile(normal,contact)) complete=false;
          }
        }
        watermark=e.startedAtMs;
      }
      if(!_disposed && complete && watermark!=null) {
        final target=min(watermark,_unloggedStart(_wall.nowMs())??watermark);
        _store.memory.tx(()=>ingestor.advanceWatermark(target));
      }
    } while(_rescan);
  }

  /// The start of the oldest call that ended within the overlap and whose
  /// log row was not seen yet. Android writes a row only once the call is
  /// over, so a ring during a long call is logged first: the watermark waits
  /// for the long call's row, and moves on once the overlap has passed.
  int? _unloggedStart(int now) {
    final cutoff=now-_settings.callLogOverlapMs;
    _recentSuppressed.removeWhere((r)=>r.end<cutoff);
    return [
      _store.m.db.select("SELECT min(started_at) AS t FROM call WHERE source_key LIKE 'live:%' AND ended_at>=?",
          [cutoff]).first['t'] as int?,
      for(final r in _recentSuppressed) r.start,
    ].nonNulls.fold<int?>(null,(a,b)=>a==null ? b : min(a,b));
  }

  Future<void> _drain() async {
    if(_disposed || _current!=null || afterCall==null) return;
    final skip=afterCall!.skipKindsNow?.call();
    if(_store.memory.jobs.due(skipKinds:skip).any((j)=>j.kind==JobKind.findRecording)) {
      await _safe(reconcileCallLog);
    }
    if(!_disposed && _current==null) {
      await afterCall!.drain();
      if(!_disposed) _queuedCaptures.retainAll(_store.queuedCaptures());
    }
  }
}
