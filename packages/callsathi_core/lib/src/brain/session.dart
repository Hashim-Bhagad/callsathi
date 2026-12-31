import 'dart:async';

import '../../callsathi_core.dart';
import '../../trust.dart';
import '../ingest/call_sides.dart';
import '../ingest/live_transcript.dart';
import '../retrieval/pitch_matcher.dart';
import '../retrieval/quote_matcher.dart';
import 'assist.dart';
import 'live_sides.dart';
import 'tips.dart';
import 'ports.dart';
import 'store.dart';

enum BrainPhase { idle, identifying, prepared, active, suppressed, ambiguous, closing }

/// A fresh object is the generation guard even before a token may be issued.
class Attempt {
  Attempt(this.start, this.replay, this.epoch);
  final int start;
  final bool replay;
  final int epoch;
  int? offHook;
  int? offElapsed;
  int? lastRoute;
  bool speaker = false;
  String? number;
  CallDirection direction=CallDirection.incoming;
  void Function()? identityTimeout;

  /// The phone state was heard on this call, so its hang-up will be too.
  bool phoneHeard=false;
  void Function()? replayTimer;
  LiveSession? live;
}

class LiveSession {
  LiveSession(this.store,this.ref,this.brief,this.contact,{this.voiceOnly=false});
  final BrainStore store;
  final LiveRef ref;
  final CallerBrief brief;
  final SavedContactInfo? contact;

  /// A Private person's call: only the voice check runs, on the phone. No
  /// Call row, recording, transcript, Memory read or write, OTP shield or
  /// alert text, and [ref] names no Call ([voiceOnlyCall]). The overlay
  /// appears only for a warning or a live check.
  final bool voiceOnly;

  /// The Call a [voiceOnly] session's ref names: none. Every store method
  /// refuses it, as it owns no row.
  static const voiceOnlyCall=(id:-1,rev:-1);

  /// A [voiceOnly] call is judged like a Saved contact's: by the voice alone.
  bool get unsaved=>!voiceOnly && contact==null && !brief.isSavedContact;
  PartyKind get party=>unsaved ? PartyKind.unsavedPerson : PartyKind.savedContact;
  TrustSession? trust;
  VoiceGuardRunner? runner;
  bool stopped=false;
  bool capturing=false;
  bool captureFailed=false;
  /// The User has call audio off ([CaptureDeclined]): no recording either.
  bool audioDeclined=false;
  CaptureSink? sink;
  int bytes=0;
  /// Who spoke when in [sink]'s file, while the two voices come apart.
  final sides=CallSides();

  /// True once call audio split the voices with the sides not known: [sides]
  /// then starts again and only says which side spoke, for the question after
  /// the call. The digest works out the speakers.
  bool sidesUncertain=false;

  /// Whether the last chunk fed to the Trust check had known call-audio
  /// sides. Null is the microphone.
  bool? lastSidesKnown;

  /// Who spoke when on the open live text connection, and how many lines got
  /// each answer (for the log).
  final heard=LiveSides();
  final said=<LiveSpeaker,int>{};
  int? nextPcm;
  int? speakerSince;
  int speakerMs=0;
  int challengeId=0;
  int persisted=0;
  bool optedIn=false;

  /// [optedIn] came from the User's standing yes (this Person's, or "Check
  /// words on every call"), not from a tap on this call: turning that off
  /// ends it at once.
  bool helped=false;
  bool streamed=false;
  /// PCM bytes handed to the open speech-to-text stream.
  int sentBytes=0;
  bool heardSpeech=false;
  bool connected=false;
  int streamEpoch=0;
  PitchMatcher? pitch;
  PitchMatch? highlight;
  int pitchSequence=0;
  int pitchApplied=0;

  /// This Person's past prices, read once, and the one that fits the price
  /// just said.
  QuoteMatcher? quotes;
  LastQuote? lastQuote;
  double offset=0;
  final finals = <(double,double,String)>{};

  /// Every final segment of this call in arrival order, for the draft
  /// summary at hang-up. Memory only; capped at the summarizer's input size.
  final liveText = <String>[];
  int liveTextChars = 0;

  /// The last two final segments, for the manual Quick answer: [liveText]
  /// stops growing at its cap.
  final latestText = <String>[];

  /// Every final segment with its time from the start of talk, kept at
  /// hang-up as the Call's live text until the batch transcript replaces it.
  /// Capped at [maxLiveTranscriptChars].
  final liveLines = <LiveLine>[];
  int liveLineChars = 0;
  /// In-call assist: the last two finals and when they arrived (monotonic
  /// ms), kept apart from [liveText]. Memory only; cleared on disconnect.
  final assistFinals = <({int atMs, String text, LiveSpeaker who})>[];

  /// Bumped by every final and every drop: a debounced lookup for an older
  /// one does nothing.
  int assistTurn = 0;

  /// Numbers every [LiveAssist] of this call. A lookup that finds it moved
  /// (a research offer just took the slot) shows nothing.
  int assistSequence = 0;
  void Function()? assistTimer;
  void Function()? assistExpiry;

  /// What the Quick answer slot shows now, by [AssistAnswer.key] or research id.
  String? assistShown;

  /// When [assistShown] went up.
  int assistShownAtMs = 0;
  AssistLookup? assistLookup;

  /// The Memory revision [assistLookup] read.
  int assistLookupRevision=-1;

  /// What nobody asked for but helps now (tips.dart), and the same question
  /// put to everyone else's calls.
  InCallTips? tips;
  AssistLookup? othersLookup;

  /// Local answers by Person, question and Memory revision, with when they
  /// were found (monotonic ms).
  final assistCache = <String, ({int atMs, AssistAnswer? answer})>{};

  /// Research suggestions already made on this call, by their fields.
  final researchKeys = <String>{};

  /// The prior quote shown as a verified difference, if any.
  LastQuote? changedQuote;
  RealtimeTranscriber? socket;

  /// The transcriber stopped for good (bad key, fatal error): no new socket
  /// for the rest of this call (L-N3).
  bool socketFatal=false;
  final socketSubs=<StreamSubscription<Object?>>[];
  final subs=<StreamSubscription<Object?>>[];

  void speakerInterval(int elapsed, bool on) {
    final since=speakerSince;
    if(since!=null) speakerMs+=elapsed-since;
    speakerSince=on ? elapsed : null;
  }
}

/// Project elapsed time onto epoch milliseconds once, so a wall clock
/// correction cannot shorten deadlines inside TrustSession.
class ElapsedClock implements Clock {
  ElapsedClock(this.scheduler,Clock wall): base=wall.nowMs()-scheduler.elapsedMs();
  final BrainScheduler scheduler;
  final int base;
  @override
  int nowMs()=>base+scheduler.elapsedMs();
}

class ClaimedGateway implements SmsGateway {
  ClaimedGateway(this.live,this.gateway,this.allowed);
  final LiveSession live;
  final SmsGateway gateway;
  final bool Function(String) allowed;

  @override
  Future<SmsSendResult> send(String toE164,String body) async {
    if(!allowed(toE164)) return SmsSendResult.failed;
    final claim=live.store.claim(live.ref,live.store.memory.clock.nowMs());
    if(claim==null) return SmsSendResult.unknown;
    // claim() has COMMITted. No await between authorization and dispatch.
    SmsSendResult result;
    try {
      result=await gateway.send(toE164,body);
    } catch (_) {
      result=SmsSendResult.unknown;
    }
    live.store.completeClaim(live.ref.call,claim,result);
    return result;
  }
}
