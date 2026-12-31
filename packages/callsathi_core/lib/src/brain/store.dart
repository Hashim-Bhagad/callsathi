/// Guard transactions layered over Memory's repositories. No awaited work
/// belongs in these transactions, especially not the SMS gateway invocation.
library;

import 'dart:convert';

import '../../callsathi_core.dart';
import '../../memory.dart';
import '../../trust.dart' show TrustEvent, TrustEventKind;
import '../ingest/live_draft.dart' show writeDraftSummary;
import 'shield.dart';

typedef CallRef = ({int id, int rev});
typedef LiveRef = ({CallRef call, String token, bool replay});

class BrainStore {
  BrainStore(this.memory);
  final MemoryStore memory;
  MemoryDatabase get m => memory.m;
  static const activeKey = 'guard.active.v1';

  bool isPrivate(String number, [SavedContactInfo? contact]) {
    final gate = memory.gate;
    return gate.isPrivate(number) || (contact != null && gate.isMaybePrivate(contact));
  }

  bool erased(String number, int start) {
    final cutoff = m.getMeta(deletionCutoffKey(memory.gate.hmacOf(number)));
    return cutoff != null && start <= int.parse(cutoff);
  }

  LiveRef? open(String token, String number, CallDirection direction, int start,
      SavedContactInfo? contact, bool replay) => memory.tx(() {
    if (isPrivate(number, contact) || erased(number, start)) return null;
    final id = memory.calls.insertProvisionalCall(e164:number, direction:direction, startedAtMs:start,
        sessionToken:token, contact:contact, isReplay:replay);
    if (id == null) return null;
    final rev = memory.calls.byId(id)!.ingestRev;
    m.setMetaJson(activeKey, {...?m.getMetaJson(activeKey), token: {'callId':id, 'rev':rev, 'startedAt':start}});
    return (call:(id:id, rev:rev), token:token, replay:replay);
  });

  void checkpoint(LiveRef ref, {int? offHook, bool ambiguous = false}) => memory.tx(() {
    final active = m.getMetaJson(activeKey);
    final cp = active?[ref.token];
    if (cp is! Map) return;
    if (offHook != null) cp['offHookAt'] = offHook;
    if (ambiguous) cp['ambiguous'] = true;
    m.setMetaJson(activeKey, active!);
  });

  void _clear(String token) {
    final active = m.getMetaJson(activeKey);
    if(active == null || active.remove(token) == null) return;
    m.setMeta(activeKey, active.isEmpty ? null : jsonEncode(active));
  }

  bool valid(CallRef ref) {
    final rows = m.db.select('SELECT e164 FROM call WHERE id=? AND ingest_rev=?', [ref.id,ref.rev]);
    return rows.isNotEmpty && !isPrivate(rows.single['e164'] as String);
  }

  /// An after-call shield window survives a recording pick (which moves
  /// `ingest_rev` on), but never an erase, Private mark, or reused id.
  bool validWindow(ShieldWindow w) {
    final rows = m.db.select(
      'SELECT e164 FROM call WHERE id=? AND started_at=? AND is_replay=0',
      [w.call.id, w.callStartedAtMs],
    );
    return rows.isNotEmpty && !isPrivate(rows.single['e164'] as String);
  }

  /// The live-text draft summary (SPEC story 63), only for the surviving,
  /// non-Private call at the same revision, and never over a real summary.
  bool draftSummary(CallRef ref, List<String> lines) => memory.tx(() => valid(ref) && writeDraftSummary(m, ref.id, lines));

  bool owns(LiveRef ref) => m.db.select(
    'SELECT 1 FROM call WHERE id=? AND ingest_rev=? AND source_key=? AND ended_at IS NULL',
    [ref.call.id,ref.call.rev,"${ref.replay ? 'replay' : 'live'}:${ref.token}"]).isNotEmpty;

  void discard(LiveRef ref) => memory.tx(() {
    if (owns(ref)) {
      m.db.execute('DELETE FROM call WHERE id=?',[ref.call.id]);
      // A question running in the app may have read this call.
      if (m.db.updatedRows > 0) AskHistory(m).noteErase();
    }
    _clear(ref.token);
  });

  int? claim(LiveRef ref, int at) => m.transaction(() {
    if (!owns(ref) || !valid(ref.call)) return null;
    final id = ref.call.id;
    if(m.db.select("SELECT 1 FROM trust_event WHERE call_id=? AND kind='alert'",[id]).isNotEmpty) return null;
    m.db.execute("INSERT INTO trust_event(call_id,t_ms,kind,value,detail_json) VALUES (?,?,'alert','unknown',?)",
        [id,at,jsonEncode({'claimed':true})]);
    return m.db.lastInsertRowId;
  });

  void completeClaim(CallRef ref, int eventId, SmsSendResult result) => memory.tx(() {
    // Either SQLite id may have been reused while the gateway was in flight.
    if(!valid(ref)) return;
    m.db.execute("UPDATE trust_event SET value=? WHERE id=? AND call_id=? AND kind='alert' AND value='unknown'",
        [result.name,eventId,ref.id]);
  });

  /// The id of the stored event, or null when the Call is gone.
  int? otp(CallRef ref, TrustEventInput event, {ShieldWindow? window}) => memory.tx(() {
    if(!(window != null ? validWindow(window) : valid(ref))) return null;
    memory.trustEvents.insertAll(ref.id,[event]);
    return m.db.lastInsertRowId;
  });

  void otpNotShown(CallRef ref, int eventId, {ShieldWindow? window}) => memory.tx(() {
    if(!(window != null ? validWindow(window) : valid(ref))) return;
    m.db.execute("UPDATE trust_event SET value='not_shown' WHERE id=? AND call_id=?",[eventId,ref.id]);
  });

  /// Persist evidence as it arrives. An alert always has its own claim row.
  void record(LiveRef ref, TrustEvent event, TrustState state) => memory.tx(() {
    if(!owns(ref) || !valid(ref.call)) return;
    memory.trustEvents.insertAll(ref.call.id,[input(event)]);
    if(event.kind == TrustEventKind.level) {
      m.db.execute('UPDATE call SET trust_level=?,trust_reasons_json=? WHERE id=?',
          [state.level.dbValue,jsonEncode(state.reasons.map((r)=>r.toJson()).toList()),ref.call.id]);
    }
  });

  static TrustEventInput input(TrustEvent e) =>
      TrustEventInput(kind:e.kind.name,tMs:e.atMs,value:e.value,detail:e.detail);

  /// [audioDeclined]: the User has call audio off, so no recording is looked
  /// for and the Call reads "No recording" at once. [sides]: who spoke when
  /// in the file at [path]; [sidesUnsure] when nobody knows whose side is
  /// whose yet. [liveLines]: the live text of a streamed call,
  /// shown until the batch transcript replaces it; kept only for a call that
  /// is turned into text at all.
  bool finish(LiveRef ref, LiveCallRecord record, int talk, String? path,
      {required CallSides sides, bool sidesUnsure = false, required bool ambiguous, bool audioDeclined = false,
      List<LiveLine> liveLines = const []}) => memory.tx(() {
    if(!owns(ref) || isPrivate(record.e164, record.contact)) {
      discard(ref);
      return false;
    }
    final id = ref.call.id;
    final eligible = !ref.replay && !ambiguous && !audioDeclined && record.answered && talk >= minTalkSeconds;
    memory.calls.finalizeLiveCall(id, record);
    // Memory's generic elapsed duration includes ringing. OFFHOOK is the
    // provisional start of talk until a canonical call-log match arrives.
    m.db.execute('UPDATE call SET duration_s=?, ingest_state=? WHERE id=?',
        [talk,(eligible ? IngestState.awaitingRecording : IngestState.metadataOnly).wire,id]);
    if (eligible) {
      enqueueRecordingSearch(memory.jobs,callId:id,rev:ref.call.rev,endedAtMs:record.endedAtMs,
          tempWavPath:path,speakerOnSeconds:record.speakerOnSeconds);
      if(path != null && sides.spans.isNotEmpty) {
        m.setMeta(sidesUnsure ? unsureSidesKey(id) : callSidesKey(id),sides.encode());
      }
      if(liveLines.isNotEmpty) writeLiveTranscript(m,id,liveLines);
    }
    _clear(ref.token);
    return true;
  });

  /// No reliable native call id is available. Never resume a previous mic,
  /// opt-in, challenge or alert hold. A later log supplies true talk time.
  void recover(int now, {required bool phoneActive}) => memory.tx(() {
    final active = m.getMetaJson(activeKey);
    for(final row in m.db.select("SELECT id,source_key FROM call WHERE ended_at IS NULL AND source_key LIKE 'live:%'")) {
      final id = row['id'] as int;
      final cp = active?[(row['source_key'] as String).substring(5)];
      final call = memory.calls.byId(id)!;
      if(isPrivate(call.e164)) {
        m.db.execute('DELETE FROM call WHERE id=?',[id]);
        if (m.db.updatedRows > 0) AskHistory(m).noteErase();
        continue;
      }
      final off = cp is Map ? cp['offHookAt'] as int? : null;
      final ambiguous = phoneActive || (cp is Map && cp['ambiguous']==true);
      final direction = off==null && call.direction==CallDirection.incoming ? CallDirection.missed : call.direction;
      m.db.execute("UPDATE call SET ended_at=?, direction=?, ingest_state='metadata_only' WHERE id=?",
          [now < call.startedAt ? call.startedAt : now,direction.wire,id]);
      memory.trustEvents.insertAll(id,[TrustEventInput(kind:'level',tMs:now,value:call.trustLevel.dbValue,
          detail:{'final':true,'interrupted':true,'ambiguous':ambiguous})]);
      memory.refresher.refresh(call.personId);
    }
    if(active != null) m.setMeta(activeKey,null);
  });

  Iterable<ShieldWindow> windows(int now, int elapsed) sync* {
    for(final row in m.db.select(
        "SELECT c.id,c.ingest_rev,c.started_at,c.ended_at,t.detail_json FROM call c JOIN trust_event t ON t.call_id=c.id "
        "WHERE c.ended_at>? AND c.ended_at<=? AND c.is_replay=0 AND t.kind='level' AND json_extract(t.detail_json,'\$.shield')=1",
        [now-120000,now])) {
      final d = jsonDecode(row['detail_json'] as String) as Map;
      final end = row['ended_at'] as int;
      yield ShieldWindow(call:(id:row['id'] as int,rev:row['ingest_rev'] as int),callStartedAtMs:row['started_at'] as int,
          startedAtMs:d['offHook'] as int,endedAtMs:end,endedElapsed:elapsed-(now-end),unsaved:d['unsaved']==true,risky:d['risky']==true);
    }
  }

  Set<String> queuedCaptures() => {
    for (final r in m.db.select(
        "SELECT json_extract(payload_json,'\$.temp_wav') AS p FROM job WHERE state IN ('queued','running')"))
      if (r['p'] != null) r['p'] as String,
  };

  Set<String> referencedCapturePaths() => {
    ...queuedCaptures(),
    for(final r in m.db.select('SELECT audio_path FROM call WHERE audio_path IS NOT NULL')) r['audio_path'] as String,
  };

  /// Unlike the generic catch-up path, an open live row must never lose
  /// its token. Commit the job, exclusion checks and match together.
  bool reconcile(CallLogEntry e, SavedContactInfo? contact) => memory.tx(() {
    final n=e.e164, start=e.startedAtMs;
    if(isPrivate(n,contact) || erased(n,start) || memory.calls.bySourceKey(e.sourceKey)!=null) return true;
    final answered=e.durationS>0 && e.direction!=CallDirection.missed;
    final talk=answered ? e.durationS : 0;
    final dir=answered || e.direction==CallDirection.outgoing ? e.direction : CallDirection.missed;
    final end=start+talk*1000;
    final matches=m.db.select(
        "SELECT id,ended_at FROM call WHERE e164=? AND source_key LIKE 'live:%' AND (direction='out')=? "
        "AND started_at<=? AND (ended_at IS NULL OR ended_at>=?)",
        [n,dir==CallDirection.outgoing ? 1:0,end+3000,start-3000]);
    if(matches.length>1 || (matches.isNotEmpty && matches.single['ended_at']==null)) return false;
    final int id;
    if(matches.isEmpty) {
      final person=memory.people.ensureForNumber(n,contact:contact);
      id=memory.calls.insertCall(personId:person,sourceKey:e.sourceKey,e164:n,direction:dir,
          startedAtMs:start,endedAtMs:end,durationS:talk,ingestState:IngestState.metadataOnly);
    } else {
      id=matches.single['id'] as int;
      final interrupted = m.db.select(
          "SELECT 1 FROM trust_event WHERE call_id=? AND kind='level' "
          "AND json_extract(detail_json,'\$.interrupted')=1", [id]).isNotEmpty;
      m.db.execute('UPDATE call SET source_key=?, duration_s=?, direction=?, ended_at=COALESCE(?,ended_at) WHERE id=?',
          [e.sourceKey, talk, dir.wire, interrupted ? end : null, id]);
    }
    final call=memory.calls.byId(id)!;
    final ambiguous=m.db.select("SELECT 1 FROM trust_event WHERE call_id=? AND kind='level' "
        "AND json_extract(detail_json,'\$.ambiguous')=1",[id]).isNotEmpty;
    // Call audio was off for this call: there is no recording to find (M8).
    final audioOff=m.db.select("SELECT 1 FROM trust_event WHERE call_id=? AND kind='level' "
        "AND json_extract(detail_json,'\$.audioOff')=1",[id]).isNotEmpty;
    if(audioOff) {
      // Leave it as it is.
    } else if(talk<minTalkSeconds || ambiguous) {
      if(call.ingestState==IngestState.awaitingRecording) {
        for(final job in m.db.select("SELECT payload_json FROM job WHERE call_id=? AND kind=? AND state IN ('queued','running')",
            [id,JobKind.findRecording])) {
          final path=(jsonDecode(job['payload_json'] as String) as Map)['temp_wav'];
          if(path!=null) memory.jobs.enqueue(JobKind.cleanup,payload:{'paths':[path]});
        }
        memory.jobs.cancelForCall(id);
        memory.calls.setIngestState(id,IngestState.metadataOnly);
      }
    } else if(call.ingestState==IngestState.metadataOnly && !call.hasAudio &&
        m.db.select('SELECT 1 FROM job WHERE call_id=?',[id]).isEmpty) {
      memory.calls.setIngestState(id,IngestState.awaitingRecording);
      // Just ended (an outgoing call heard on the earpiece): the dialer may
      // still be writing its file, so poll on the usual schedule.
      final ended=call.endedAt??end;
      if(memory.clock.nowMs()-ended<recordingPollOffsets.last.inMilliseconds) {
        enqueueRecordingSearch(memory.jobs,callId:id,rev:call.ingestRev,endedAtMs:ended);
      } else {
        memory.jobs.enqueue(JobKind.findRecording,callId:id,payload:{'rev':call.ingestRev,'poll':0,'catch_up':true});
      }
    }
    memory.refresher.refresh(call.personId);
    return true;
  });
}
