/// One call's Trust check: the public API the brain drives. It composes the
/// voice state, the lexicon, tier-2 confirmation, fusion, the liveness
/// challenge, the OTP shield, detail chips and the Emergency-contact alert.
///
/// Time comes only from the [Clock]. Timeouts (tier 2 at 4 s, liveness at
/// 30 s, the 5 s alert hold, the 20 s periodic check) are evaluated in
/// [TrustSession.tick], which every input also runs; the brain calls it from
/// its 5 Hz overlay loop.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../dto/live.dart';
import '../ports/ports.dart';
import 'audio.dart' show VoiceAudio;
import 'chips.dart';
import 'confirm.dart';
import 'emergency.dart';
import 'fusion.dart';
import 'lexicon.dart';
import 'liveness.dart';
import 'otp_shield.dart';
import 'policy.dart';
import 'scenario.dart';
import 'voice_state.dart';
import 'voiceguard_runner.dart';

/// `trust_event.kind` values.
enum TrustEventKind { voice, lexicon, llm, liveness, otp, alert, level }

/// One row for `trust_event` (kind, value, detail_json). Never holds an OTP code.
@immutable
class TrustEvent {
  const TrustEvent({required this.kind, required this.atMs, this.value, this.detail});

  final TrustEventKind kind;
  final int atMs;
  final String? value;
  final Map<String, Object?>? detail;

  String? get detailJson => detail == null ? null : jsonEncode(detail);

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    't': atMs,
    if (value != null) 'value': value,
    if (detail != null) 'detail': detail,
  };

  @override
  String toString() => 'TrustEvent(${kind.name}, $value)';
}

enum _HitStatus { pending, confirmed, unconfirmed, cancelled }

class _Hit {
  _Hit(this.hit, this.segment, this.atMs, {this.fromUser = false});
  final LexiconHit hit;

  /// The exact final segment that produced [hit].
  final TranscriptEvent segment;

  /// Heard on the User's side of the call with the Other party silent. Tier 2
  /// is still asked, and its word wins. Without it, this counts less.
  final bool fromUser;

  /// When the hit was heard: it has had its 4 s once this much has passed.
  final int atMs;
  _HitStatus status = _HitStatus.pending;

  /// Confirmed only by the tier-2 timeout fallback (two strong hits in
  /// separate segments), not by an answer that the Other party said it.
  bool viaFallback = false;

  /// Tier 2 answered a request that held this hit (confirmed or declined
  /// it). The timeout and offline fallback never take it again: the
  /// two-segment rule is only for hits whose check got no answer (N1).
  bool answered = false;
}

class _Request {
  _Request(this.id, this.startedAtMs, this.hits, this.segments);
  final int id;
  final int startedAtMs;
  final List<_Hit> hits;
  final List<TranscriptEvent> segments;
}

class TrustSession {
  TrustSession({
    required this.party,
    required this.userName,
    required this.clock,
    this.savedName,
    this.otherPartyNumber,
    this.direction = CallDirection.incoming,
    this.emergencyContactE164,
    LlmClient? llm,
    SmsGateway? sms,
    Connectivity? connectivity,
    VoiceGuardRunner? voiceGuard,
    TrustPolicy policy = TrustPolicy.seed,
    bool speakerOn = false,
    this.periodicConfirm = false,
    this.alertRequiresAttribution = true,
    this.language = 'hi',
    this._random,
    this.log = const NullLog(),
  }) : _confirmer = llm == null ? null : ScamConfirmer(llm: llm),
       _tracker = VoiceStateTracker(policy: policy),
       _runner = voiceGuard,
       _speakerOn = speakerOn,
       _online = connectivity?.isOnline ?? true,
       _voiceGuardAvailable = voiceGuard?.available ?? true {
    if (party == PartyKind.privatePerson) {
      throw ArgumentError.value(party, 'party', 'The brain stops completely for Private people');
    }
    _callStartedAtMs = clock.nowMs();
    _lastPeriodicMs = _callStartedAtMs;
    _tracker.speakerOn = speakerOn;
    _alerter = EmergencyAlerter(
      clock: clock,
      userName: userName,
      contactE164: emergencyContactE164,
      otherPartyNumber: otherPartyNumber,
      gateway: sms,
      log: log,
    );
    _alertSub = _alerter.alerts.listen(_onAlert);
    if (connectivity != null) _subs.add(connectivity.changes.listen(setOnline));
    final runner = _runner;
    if (runner != null) {
      runner.policy = policy;
      runner.startCall(outgoing: direction == CallDirection.outgoing);
      runner.setSpeakerOn(speakerOn);
      _subs.add(runner.scores.listen(addVoiceScore));
    }
    _recompute();
  }

  static const _tag = 'trust';
  static const periodicMs = 20000;
  static const bufferS = 90.0;
  static final _windowMs = (VoiceAudio.windowSamples * 1000 / VoiceAudio.sampleRate).ceil();

  final PartyKind party;
  final String userName;
  final String? savedName;
  final String? otherPartyNumber;
  final CallDirection direction;
  final String? emergencyContactE164;
  final Clock clock;
  final Log log;

  /// Final only: also run tier 2 every 20 s on a call with an Unsaved person.
  final bool periodicConfirm;

  /// The Emergency-contact SMS needs a Likely scam that rests on evidence
  /// tier 2 attributed to the Other party. A Likely scam reached only by the
  /// timeout fallback still shows on screen, but sends no SMS (the stream has
  /// no sure speaker labels, so two strong segments could be the User's own words).
  final bool alertRequiresAttribution;

  /// The User's language for the liveness colour word.
  final String language;

  final ScamConfirmer? _confirmer;
  final VoiceStateTracker _tracker;
  final VoiceGuardRunner? _runner;
  final math.Random? _random;
  late final EmergencyAlerter _alerter;
  late final StreamSubscription<EmergencyAlert> _alertSub;
  final List<StreamSubscription<Object?>> _subs = [];

  final _states = StreamController<TrustState>.broadcast();
  final _events = StreamController<TrustEvent>.broadcast();
  final _alerts = StreamController<EmergencyAlert>.broadcast();
  final _otp = StreamController<OtpShieldDecision>.broadcast();
  final _livenessCtl = StreamController<LivenessView>.broadcast();
  final List<TrustEvent> _eventLog = [];

  bool _speakerOn;
  bool _online;
  bool _voiceGuardAvailable;
  bool _voiceCanReassure = true;
  late final int _callStartedAtMs;
  int? _endedAtMs;
  bool _closed = false;

  // Voice evidence (sticky until a passed liveness challenge).
  bool _aiSeen = false;
  bool _aiSeenStrong = false;
  bool _unsureSeen = false;
  VoiceState _lastVoiceState = VoiceState.unknown;

  // Talk evidence.
  final List<TranscriptEvent> _finals = [];
  int _segments = 0;
  final List<_Hit> _hits = [];
  final List<TrustReason> _confirmedSignals = [];
  final Map<ScamCategory, TrustReason> _weak = {};
  final Map<ScamCategory, TrustReason> _confirmedWeak = {};
  TrustReason? _confirmedMoney;
  TrustReason? _confirmedCredential;

  /// Tier 2's asks (Other party only, best report per ask), the tactics it
  /// attributed to the Other party, and the latest known story.
  final Map<ScamAsk, AskEvidence> _asks = {};
  final Map<ScamTactic, TrustReason> _tactics = {};
  ScamScenario _scenario = ScamScenario.unknown;
  bool _comboTriggered = false;
  bool _comboQueued = false;

  /// Second signs (urgency, secrecy, a new number) already sent to tier 2
  /// after a payment-detail change, so each is asked about once.
  final Set<ScamCategory> _secondSignAsked = {};

  // Tier 2.
  _Request? _request;
  int _requestIds = 0;
  bool _requeue = false;
  late int _lastPeriodicMs;
  int _finalsAtLastPeriodic = 0;

  // Liveness.
  LivenessChallenge? _challenge;
  int _challengeWindowIndex = 0;
  bool _livenessFailed = false;
  bool _livenessPassed = false;

  // Output.
  final List<DetailChip> _chips = [];
  final Set<String> _chipKeys = {};
  final Set<String> _chipWords = {};
  FusionResult? _floor;
  bool _wayDown = false;
  TrustState _state = TrustState.initial;
  String _stateJson = '';
  bool _attributed = false;

  // ---------------------------------------------------------------------
  // Outputs
  // ---------------------------------------------------------------------

  /// Every distinct TrustState (the overlay throttles to 5 Hz).
  Stream<TrustState> get states => _states.stream;
  TrustState get state => _state;

  /// Rows for `trust_event`, as they happen.
  Stream<TrustEvent> get events => _events.stream;
  List<TrustEvent> get eventLog => List.unmodifiable(_eventLog);

  /// Emergency-contact alerts: the request, then its send result.
  Stream<EmergencyAlert> get alerts => _alerts.stream;

  /// OTP-shield decisions (each also returned by [onSms]).
  Stream<OtpShieldDecision> get otpDecisions => _otp.stream;

  Stream<LivenessView> get livenessChanges => _livenessCtl.stream;
  LivenessView? get liveness => _challenge?.view();

  VoiceState get voiceState => _tracker.state;

  /// Per-window history for the Debug histograms.
  List<VoiceWindow> get voiceHistory => _tracker.history;
  double get maxP => _tracker.maxP;

  /// Shown while a strong hit awaits tier 2.
  bool get checkingWhatWasSaid => _hits.any((h) => h.status == _HitStatus.pending);

  bool get callActive => _endedAtMs == null;

  /// The shown Likely scam rests on evidence tier 2 attributed to the Other
  /// party (not only on the timeout fallback). Sticky while the level stays
  /// Likely scam.
  bool get likelyScamAttributed => _attributed && _state.level == TrustLevel.likelyScam;

  /// The level to store in `call.trust_level`.
  String get storedLevel => _state.level.dbValue;

  // ---------------------------------------------------------------------
  // Inputs
  // ---------------------------------------------------------------------

  bool _optedIn = false;

  /// ADR-0007: only an explicit tap on this call enables full fusion.
  void enableSavedStreaming() {
    if (!_closed && callActive && party == PartyKind.savedContact) _optedIn = true;
  }

  /// Discard continuity-dependent evidence without clearing established risk.
  /// [canReassure] is false for call audio with an unverified caller side.
  void interruptAudio({bool? canReassure}) {
    if (_closed || !callActive) return;
    if (canReassure != null) _voiceCanReassure = canReassure;
    _runner?.resetAudio();
    _tracker.rebase();
    if (_floor?.level == TrustLevel.looksReal) _floor = null;
    _livenessPassed = false;
    _cancelChallenge();
  }

  void _cancelChallenge() {
    final ch = _challenge;
    if (ch == null || !ch.isPending) return;
    ch.cancel();
    _afterLiveness(ch);
  }

  void setSpeakerOn(bool on) {
    if (_closed || on == _speakerOn) return;
    _speakerOn = on;
    _tracker.speakerOn = on;
    _runner?.setSpeakerOn(on);
    tick();
  }

  void setOnline(bool online) {
    if (_closed || online == _online) return;
    _online = online;
    tick();
  }

  /// Why there is no call audio, or null once it can flow. While set, the
  /// speaker does not matter: no "Turn on the speaker" banner or reason.
  void setNoAudio(TrustReason? reason) {
    if (_closed || reason == _noAudio) return;
    _noAudio = reason;
    tick();
  }

  TrustReason? _noAudio;

  /// false when VoiceGuard could not load or run.
  void setVoiceGuardAvailable(bool available) {
    if (_closed || available == _voiceGuardAvailable) return;
    _voiceGuardAvailable = available;
    tick();
  }

  /// PCM16 LE for the composed [VoiceGuardRunner] (no-op without one).
  void addPcm(Uint8List pcm16le) {
    if (_closed || !callActive) return;
    _runner?.addPcm(pcm16le);
  }

  void addVoiceScore(VoiceScore s) {
    if (_closed || !callActive) return;
    final w = _tracker.add(s);
    final st = _tracker.state;
    if (st == VoiceState.ai) {
      _aiSeen = true;
      if (_tracker.aiIsStrong) _aiSeenStrong = true;
    } else if (st == VoiceState.unsure) {
      _unsureSeen = true;
    }
    if (st != _lastVoiceState) log.log(_tag, LogLevel.debug, 'voice ${_lastVoiceState.wire} -> ${st.wire}');
    _lastVoiceState = st;
    _event(TrustEventKind.voice, st.wire, {...w.toJson(), 't_lo': w.tLo, 't_hi': w.tHi});
    tick();
  }

  /// [fromUser]: only the User's side of the call had sound. The words still
  /// go to tier 2, so one wrong label cannot hide a scam; they only stop
  /// counting against the Other party when tier 2 does not say they did.
  void addTranscript(TranscriptEvent e, {bool fromUser = false}) {
    if (_closed || !callActive || !e.isFinal || e.text.trim().isEmpty) return;
    final index = _segments++;
    _finals.add(e);
    while (_finals.isNotEmpty && _finals.first.endS < e.endS - bufferS) {
      _finals.removeAt(0);
    }

    final ch = _challenge;
    // The User reading it out again is not the Other party's answer.
    if (ch != null && ch.isPending && !ch.manual && !(fromUser && ch.userReadIt)) {
      ch.hear(e.text, nowMs: clock.nowMs(), aiVoice: _responseAi());
      _afterLiveness(ch);
    }

    for (final c in ChipExtractor.extract(e.text, nowMs: e.receivedAtMs)) {
      _addChip(c);
    }

    if (party == PartyKind.unsavedPerson || _optedIn) {
      final hits = ScamLexicon.scan(e.text, segmentIndex: index, segmentStartS: e.startS);
      var strong = false;
      for (final h in hits) {
        _event(TrustEventKind.lexicon, h.category.code, h.toJson());
        if (h.strong) {
          if (_hits.any((x) => x.hit.category == h.category && x.hit.segmentIndex == index)) continue;
          _hits.add(_Hit(h, e, clock.nowMs(), fromUser: fromUser));
          strong = true;
        } else if (!fromUser) {
          _weak.putIfAbsent(h.category, () => TrustReasons.fromHit(h));
        }
      }
      // An earlier money confirmation cannot attribute later pressure.
      final combo =
          _weak.containsKey(ScamCategory.urgency) &&
          _weak.containsKey(ScamCategory.secrecy) &&
          (_weak.containsKey(ScamCategory.moneyRequest) || _confirmedMoney != null) &&
          (_confirmedMoney == null ||
              !_confirmedWeak.containsKey(ScamCategory.urgency) ||
              !_confirmedWeak.containsKey(ScamCategory.secrecy));
      // A payment-detail change is Likely scam only with a second sign the
      // Other party gave. When one is heard after the change, ask tier 2
      // who said it (each kind once): the change's own request may be over.
      final followUp =
          !strong &&
          !fromUser &&
          _hits.any((h) => ScamTaxonomy.secondSignCodes.contains(h.hit.category.code)) &&
          hits.any(
            (h) =>
                ScamTaxonomy.secondSigns.contains(h.category) &&
                !_confirmedWeak.containsKey(h.category) &&
                _secondSignAsked.add(h.category),
          );
      if (strong) {
        _requestConfirmation();
      } else if (followUp) {
        if (_request != null) _comboQueued = true;
        _requestConfirmation();
      } else if (combo && !_comboTriggered) {
        _comboTriggered = true;
        // A weak-only combo has no pending hit, so mark it for the queue (L1).
        if (_request != null) _comboQueued = true;
        _requestConfirmation();
      }
    }
    tick();
  }

  /// The User taps "Live check". Manual (tap a result) for Saved contacts,
  /// whose calls are not streamed.
  LivenessView startLiveness({bool? manual}) {
    final current = _challenge;
    if (current != null && current.isPending) return current.view();
    final ch = LivenessChallenge.create(
      nowMs: clock.nowMs(),
      random: _random,
      language: language,
      manual: manual ?? party == PartyKind.savedContact,
    );
    _challenge = ch;
    _challengeWindowIndex = _tracker.nextIndex;
    _runner?.setLivenessActive(true);
    _event(TrustEventKind.liveness, 'started', {'challenge': ch.view().display, 'manual': ch.manual});
    _livenessCtl.add(ch.view());
    tick();
    return ch.view();
  }

  /// "They repeated it" / "They didn't".
  void reportManualLiveness({required bool repeated}) {
    final ch = _challenge;
    if (ch == null || !ch.isPending) return;
    ch.manualResult(repeated: repeated, aiVoice: _responseAi());
    _afterLiveness(ch);
    tick();
  }

  /// An incoming SMS. The text is read once and never stored.
  OtpShieldDecision onSms(String body) {
    final d = OtpShield.decide(
      sms: body,
      nowMs: clock.nowMs(),
      callStartedAtMs: _callStartedAtMs,
      callEndedAtMs: _endedAtMs,
      level: _state.level,
      party: party,
    );
    if (d.isOtp) _event(TrustEventKind.otp, d.fire ? 'fired' : 'not_fired', d.toJson());
    if (!_otp.isClosed) _otp.add(d);
    return d;
  }

  /// Re-evaluates timeouts and the level. Safe to call often.
  void tick() {
    if (_closed) return;
    final now = clock.nowMs();
    final runner = _runner;
    if (runner != null && !runner.available && _voiceGuardAvailable) _voiceGuardAvailable = false;

    final ch = _challenge;
    if (ch != null && ch.isPending && now >= ch.expiresAtMs) {
      ch.timeout(nowMs: now, aiVoice: _responseAi());
      _afterLiveness(ch);
    }

    final req = _request;
    if (req != null && now - req.startedAtMs >= ScamConfirmer.defaultTimeout.inMilliseconds) {
      _request = null;
      _event(TrustEventKind.llm, 'timeout', {'request': req.id});
      _fallback(req.hits);
      _drainQueue();
    }

    if (periodicConfirm &&
        callActive &&
        (party == PartyKind.unsavedPerson || _optedIn) &&
        _request == null &&
        now - _lastPeriodicMs >= periodicMs &&
        _segments > _finalsAtLastPeriodic) {
      _lastPeriodicMs = now;
      _finalsAtLastPeriodic = _segments;
      _requestConfirmation(periodic: true);
    }

    _recompute();
    _alerter.update(_alertLevel(), _state.reasons.isEmpty ? null : _state.reasons.first.text);
  }

  /// The level the Emergency alerter sees: an unattributed Likely scam does
  /// not start (and resets) the 5 s hold when [alertRequiresAttribution].
  TrustLevel _alertLevel() {
    final level = _state.level;
    if (level != TrustLevel.likelyScam) {
      _attributed = false;
      return level;
    }
    if (!_attributed && TrustFusion.evaluate(_input(attributedOnly: true)).level == TrustLevel.likelyScam) {
      _attributed = true;
    }
    if (alertRequiresAttribution && !_attributed) return TrustLevel.beCareful;
    return level;
  }

  /// At hang-up. The OTP shield keeps working for 120 s after this.
  void endCall({bool freeze = false}) {
    if (_closed || !callActive) return;
    // The Guard has already accepted a terminal edge. Do not evaluate
    // another deadline, start a request or send an alert on that edge.
    if (!freeze) tick();
    _request = null;
    _requeue = false;
    _endedAtMs = clock.nowMs();
    _cancelChallenge();
    for (final h in _hits) {
      if (h.status == _HitStatus.pending) {
        h.status = h.fromUser ? _HitStatus.cancelled : _HitStatus.unconfirmed;
      }
    }
    _recompute();
    _alerter.endCall();
    _runner?.endCall();
    _event(TrustEventKind.level, _state.level.dbValue, {'final': true});
  }

  Future<void> close() async {
    if (_closed) return;
    if (callActive) endCall();
    _closed = true;
    for (final s in _subs) {
      await s.cancel();
    }
    await _alertSub.cancel();
    await _alerter.close();
    await _states.close();
    await _events.close();
    await _alerts.close();
    await _otp.close();
    await _livenessCtl.close();
  }

  // ---------------------------------------------------------------------
  // Tier 2
  // ---------------------------------------------------------------------

  void _requestConfirmation({bool periodic = false}) {
    final confirmer = _confirmer;
    if (_request != null) {
      _requeue = true;
      return;
    }
    final pending = _hits.where((h) => h.status == _HitStatus.pending).toList();
    // Call audio turned off: the words heard before it stay on the phone.
    if (confirmer == null || !_online || _noAudio == TrustReasons.audioOff) {
      if (pending.isNotEmpty) {
        _event(TrustEventKind.llm, 'skipped', {'online': _online});
        _fallback();
      }
      return;
    }
    final segments = ScamConfirmer.lastWindow(_finals);
    final req = _Request(++_requestIds, clock.nowMs(), pending, segments);
    _request = req;
    final hits = [for (final h in pending) h.hit];
    _event(TrustEventKind.llm, 'requested', {
      'request': req.id,
      'periodic': periodic,
      if (hits.isNotEmpty) 'hit': hits.last.category.code,
      if (hits.length > 1) 'hits': [for (final h in hits) h.category.code],
      'segments': segments.length,
    });
    unawaited(
      confirmer
          .confirm(userName: userName, segments: segments, hits: hits)
          .then((c) => _onConfirmation(req, c), onError: (Object e) => _onConfirmationError(req, e)),
    );
  }

  void _onConfirmation(_Request req, ScamConfirmation c) {
    if (_closed) return;
    if (identical(_request, req) && clock.nowMs() - req.startedAtMs >= ScamConfirmer.defaultTimeout.inMilliseconds) {
      tick();
    }
    if (!identical(_request, req)) {
      _event(TrustEventKind.llm, 'late', {'request': req.id});
      return;
    }
    _request = null;
    _event(TrustEventKind.llm, 'answered', {'request': req.id, ...c.toJson()});

    // The model gives a quote without a timestamp. Only cancel if the hit
    // was in this request and no other segment could be the quoted one.
    bool saidByUser(_Hit h) =>
        req.segments.contains(h.segment) &&
        c.saidByUser(
          h.hit,
          segmentText: h.segment.text,
          otherSegments: req.segments.where((s) => s != h.segment).map((s) => s.text),
        );

    var cancelled = false;
    for (final h in _hits) {
      final inRequest = req.hits.contains(h);
      if (inRequest && h.status == _HitStatus.pending) {
        h.answered = true;
        // FINAL_PLAN 6.3: only "the User said it" cancels a hit. An omitted
        // hit or a quote we could not find stays a strong hit that was not
        // confirmed (Be careful), never a cancel (H6).
        if (c.confirms(h.hit, segmentText: h.segment.text)) {
          h.status = _HitStatus.confirmed;
        } else if (saidByUser(h)) {
          h.status = _HitStatus.cancelled;
          cancelled = true;
        } else if (h.fromUser) {
          // Not named by tier 2, and heard on the User's side.
          h.status = _HitStatus.cancelled;
        } else {
          h.status = _HitStatus.unconfirmed;
        }
      } else if ((h.status == _HitStatus.unconfirmed || (h.status == _HitStatus.confirmed && h.viaFallback)) &&
          c.confirms(h.hit, segmentText: h.segment.text)) {
        h.status = _HitStatus.confirmed;
        h.viaFallback = false;
      } else if ((h.status == _HitStatus.unconfirmed || (h.status == _HitStatus.confirmed && h.viaFallback)) &&
          saidByUser(h)) {
        // "The User said it" cancels an earlier unconfirmed or fallback hit too.
        h.status = _HitStatus.cancelled;
        h.viaFallback = false;
        cancelled = true;
      }
    }
    // Weak words the User said ("I won't tell anyone") are not pressure from
    // the Other party. Drop them, so a later real combo triggers again (L1).
    // This is not a way down: FINAL_PLAN 6.3 lists only two (a passed Live
    // check, and "the User said it" on a pending strong hit), so the level
    // already shown stays (L-N2).
    for (final s in c.signals) {
      final cat = s.category;
      if (cat == null || cat.strong || s.saidByOtherParty || _confirmedWeak.containsKey(cat)) continue;
      if (_weak.remove(cat) != null) _comboTriggered = false;
    }
    if (cancelled) {
      // Timeout fallback needs two strong hits in separate segments; if
      // cancelling a User hit leaves fewer, demote the rest back to unconfirmed.
      final fb = _hits.where((h) => h.status == _HitStatus.confirmed && h.viaFallback).toList();
      if (fb.map((h) => h.hit.segmentIndex).toSet().length < 2) {
        for (final h in fb) {
          h.status = _HitStatus.unconfirmed;
          h.viaFallback = false;
        }
      }
      _wayDown = true;
    }

    for (final s in c.byOtherParty) {
      final cat = s.category;
      if (cat == null) continue;
      if (cat.strong) {
        final covered = _hits.any((h) => h.status == _HitStatus.confirmed && h.hit.category == cat);
        final reason = TrustReasons.ofCategory(cat, quote: s.quote);
        if (!covered && !_confirmedSignals.contains(reason)) _confirmedSignals.add(reason);
      } else {
        final reason = _confirmedWeak.putIfAbsent(cat, () => TrustReasons.ofCategory(cat, quote: s.quote));
        _weak[cat] = reason;
        if (cat == ScamCategory.moneyRequest) _confirmedMoney = reason;
      }
    }
    if (c.moneyRequest) {
      _confirmedMoney ??= _weak[ScamCategory.moneyRequest] ?? TrustReasons.ofCategory(ScamCategory.moneyRequest);
    }
    _takeAsk(c);
    if (c.credentialRequest) {
      final hit = _hits.where(
        (h) => h.status == _HitStatus.confirmed && h.hit.category == ScamCategory.credentialRequest,
      );
      _confirmedCredential ??= hit.isNotEmpty
          ? TrustReasons.fromHit(hit.first.hit)
          : TrustReasons.ofCategory(ScamCategory.credentialRequest);
    }
    for (final chip in c.chips) {
      // Read the model's words like a local chip ("450 rupaye" -> 45000
      // paise), so a value already on the card is not shown twice.
      final now = clock.nowMs();
      final parsed = ChipExtractor.extract(chip.rawText, nowMs: now).where((x) => x.kind == chip.kind).firstOrNull;
      _addChip(parsed ?? DetailChip(kind: chip.kind, rawText: chip.rawText, tsMs: now));
    }
    _drainQueue();
    tick();
  }

  /// Keeps the story, the ask and the tactics of one answer. Only the
  /// Other party's words count as the ask: one the User made is dropped.
  void _takeAsk(ScamConfirmation c) {
    if (c.scenario != ScamScenario.unknown) _scenario = c.scenario;
    for (final t in c.tacticsByOtherParty) {
      _tactics.putIfAbsent(t.tactic, t.toReason);
    }
    var a = c.ask;
    if (a == null || !a.saidByOtherParty) return;
    // The story told earlier in the call still frames a later ask.
    if (a.scenario == ScamScenario.unknown && _scenario != ScamScenario.unknown) a = a.withScenario(_scenario);
    final prev = _asks[a.ask];
    if (prev == null || a.rank > prev.rank) _asks[a.ask] = a;
  }

  /// A money or credential ask tier 2 attributed to the Other party, for
  /// the "AI voice + ask" row. [highOnly]: the Emergency-alert check, where
  /// a medium-confidence ask is not enough.
  TrustReason? _askOf(bool Function(ScamAsk) kind, {required bool highOnly}) {
    for (final e in _asks.values) {
      if (!kind(e.ask) || !e.attributed) continue;
      if (highOnly ? e.confidence == ScamConfidence.high : e.confidence.atLeastMedium) return e.toReason(strong: false);
    }
    return null;
  }

  void _onConfirmationError(_Request req, Object e) {
    if (_closed || !identical(_request, req)) return;
    _request = null;
    log.log(_tag, LogLevel.warn, 'confirmation failed: ${e.runtimeType}');
    _event(TrustEventKind.llm, 'error', {'request': req.id, 'error': e.runtimeType.toString()});
    _fallback(req.hits);
    _drainQueue();
    tick();
  }

  /// Tier 2 did not answer: two strong hits in separate segments count as
  /// confirmed; a single hit gives Be careful.
  ///
  /// [only]: the hits of the request that failed. A hit that arrived while
  /// it was in flight, less than the 4 s timeout ago, was never sent: it
  /// stays pending for the next request (H3). One that has waited 4 s falls
  /// back too. Null when no request can run at all (offline).
  ///
  /// A hit Tier 2 already answered is never taken, even while unconfirmed:
  /// only a single hit left unconfirmed by an earlier fallback joins (N1).
  ///
  /// Only narrow lexicon codes ([ScamTaxonomy.fallbackCodes]) can be
  /// promoted: broad story words (a job fee, a power cut) stay unconfirmed.
  void _fallback([List<_Hit>? only]) {
    final waited = clock.nowMs() - ScamConfirmer.defaultTimeout.inMilliseconds;
    final open = _hits
        .where(
          (h) =>
              (h.status == _HitStatus.unconfirmed && !h.answered) ||
              (h.status == _HitStatus.pending && (only == null || only.contains(h) || h.atMs <= waited)),
        )
        .toList();
    if (open.isEmpty) return;
    // The User's own words never make up the two.
    final eligible = open.where((h) => !h.fromUser && ScamTaxonomy.fallbackCodes.contains(h.hit.category.code)).toList();
    final segments = eligible.map((h) => h.hit.segmentIndex).toSet();
    final status = segments.length >= 2 ? _HitStatus.confirmed : _HitStatus.unconfirmed;
    for (final h in open) {
      h.status = eligible.contains(h) ? status : _HitStatus.unconfirmed;
      h.viaFallback = h.status == _HitStatus.confirmed;
    }
    _event(TrustEventKind.llm, 'fallback', {
      'hits': open.length,
      'segments': segments.length,
      'confirmed': status == _HitStatus.confirmed,
    });
  }

  void _drainQueue() {
    if (!_requeue) return;
    _requeue = false;
    final combo = _comboQueued;
    _comboQueued = false;
    if (combo || _hits.any((h) => h.status == _HitStatus.pending)) _requestConfirmation();
  }

  // ---------------------------------------------------------------------
  // Liveness
  // ---------------------------------------------------------------------

  /// The windows recorded during the response read as `ai`: two or more at
  /// or above T_hi (k of n, never one window).
  ///
  /// A window is 4.04 s of audio ending at its `atMs`. Only windows that
  /// start after the tap count: a window captured (or still in flight) when
  /// the User tapped holds talk from before the challenge (M6).
  bool _responseAi() {
    final startedAt = _challenge?.startedAtMs;
    final ws = _tracker.history
        .skip(_challengeWindowIndex)
        .where((w) => startedAt == null || w.score.atMs - _windowMs >= startedAt);
    return ws.where((w) => w.atOrAboveHi).length >= 2;
  }

  void _afterLiveness(LivenessChallenge ch) {
    if (ch.isPending) return;
    switch (ch.status) {
      case LivenessStatus.passed:
        _livenessPassed = true;
        _livenessFailed = false;
        // Clears a Be careful that came only from the voice.
        _aiSeen = false;
        _aiSeenStrong = false;
        _unsureSeen = false;
        _tracker.rebase(_challengeWindowIndex);
        _wayDown = true;
      case LivenessStatus.failed:
        _livenessFailed = true;
        _livenessPassed = false;
      case LivenessStatus.inconclusive:
      case LivenessStatus.pending:
        break;
    }
    _runner?.setLivenessActive(false);
    _event(TrustEventKind.liveness, ch.status.name, {
      if (ch.detail != null) 'detail': ch.detail,
      if (ch.responseDelayMs != null) 'delayMs': ch.responseDelayMs,
    });
    _livenessCtl.add(ch.view());
  }

  // ---------------------------------------------------------------------
  // Fusion, latch and banner
  // ---------------------------------------------------------------------

  /// [attributedOnly]: hits confirmed only by the timeout fallback count as
  /// unconfirmed (for the Emergency-alert attribution check).
  FusionInput _input({bool attributedOnly = false}) => FusionInput(
    party: _optedIn ? PartyKind.unsavedPerson : party,
    savedName: savedName,
    speakerOn: _speakerOn,
    noAudio: _noAudio,
    online: _online,
    voiceGuardAvailable: _voiceGuardAvailable,
    voiceState: !_voiceCanReassure && _tracker.state == VoiceState.human ? VoiceState.unknown : _tracker.state,
    aiSeen: _aiSeen,
    aiSeenStrong: _aiSeenStrong,
    unsureSeen: _unsureSeen,
    confirmedStrong: [
      for (final h in _hits)
        if (h.status == _HitStatus.confirmed && !(attributedOnly && h.viaFallback)) TrustReasons.fromHit(h.hit),
      ..._confirmedSignals,
    ],
    unconfirmedStrong: [
      for (final h in _hits)
        if (h.status == _HitStatus.unconfirmed || (attributedOnly && h.viaFallback && h.status == _HitStatus.confirmed))
          TrustReasons.fromHit(h.hit),
    ],
    // The alert check counts only weak words tier 2 attributed.
    weak: attributedOnly ? Map.of(_confirmedWeak) : Map.of(_weak),
    confirmedWeak: Map.of(_confirmedWeak),
    confirmedMoney: _confirmedMoney ?? _askOf((a) => a.isMoney, highOnly: attributedOnly),
    confirmedCredential: _confirmedCredential ?? _askOf((a) => a.isCredential, highOnly: attributedOnly),
    livenessFailed: _livenessFailed,
    livenessPassed: _livenessPassed,
    // The Emergency alert never rests on a medium-confidence model read: an
    // ask counts there only when quoted, attributed and high.
    asks: [
      for (final e in _asks.values)
        if (!attributedOnly || e.confidence == ScamConfidence.high) e,
    ],
    tactics: Map.of(_tactics),
  );

  void _recompute() {
    final computed = TrustFusion.evaluate(_input());
    if (_wayDown) {
      _wayDown = false;
      _floor = computed.level.rank >= 1 ? computed : null;
    }

    final pending = _online && checkingWhatWasSaid;
    TrustLevel level;
    List<TrustReason> reasons;
    if (pending &&
        callActive &&
        computed.level.rank < TrustLevel.beCareful.rank &&
        _floor?.level != TrustLevel.likelyScam &&
        (_state.level != TrustLevel.looksReal || _floor?.level == TrustLevel.looksReal)) {
      // Freeze pending checks, but show a warning from another check at once
      // and let an established red return on reconnect.
      level = _state.level;
      reasons = _state.reasons
          .where((r) => r != TrustReasons.checkingWhatWasSaid && r != TrustReasons.offline)
          .toList();
    } else {
      final floor = _floor;
      var shown = computed;
      if (floor != null && floor.level.rank > computed.level.rank) shown = floor;
      if (computed.level.rank >= 1 && (floor == null || computed.level.rank >= floor.level.rank)) _floor = computed;
      // Looks real is reassurance: never keep it while the check cannot run.
      if (shown.level == TrustLevel.looksReal && (!_speakerOn || !_voiceGuardAvailable || _noAudio != null)) {
        shown = computed;
      }
      level = shown.level;
      reasons = [...shown.reasons];
    }

    // FINAL_PLAN 6.3: offline is capped at Be careful. Cap the level only:
    // the reasons already confirmed, with their quotes, stay in view, since
    // every level carries its reasons (L4). The latch returns on reconnect.
    if (!_online && level == TrustLevel.likelyScam) {
      level = TrustLevel.beCareful;
      if (computed.level == TrustLevel.beCareful) {
        for (final r in computed.reasons) {
          if (!reasons.any((x) => x.code == r.code)) reasons.add(r);
        }
      }
    }

    final warning = level == TrustLevel.beCareful || level == TrustLevel.likelyScam;
    final noAudio = _noAudio;
    if (noAudio != null) {
      if (warning && !reasons.contains(noAudio)) reasons.add(noAudio);
    } else if (!_speakerOn && warning && !reasons.contains(TrustReasons.speakerOff)) {
      reasons.add(TrustReasons.speakerOff);
    }
    if (!_online && !reasons.contains(TrustReasons.offline)) reasons.add(TrustReasons.offline);
    if (pending && warning) reasons.add(TrustReasons.checkingWhatWasSaid);

    // The soft voice level carries its own advice (SoftVoice.advice), not
    // "Hang up and call back on the official number".
    final soft = warning && WarningStrength.of(TrustState(level: level, reasons: reasons)) == WarningStrength.soft;
    TrustBanner? banner;
    if (warning && !soft) {
      banner = TrustBanner.callBack;
    } else if (party == PartyKind.unsavedPerson && !_speakerOn && _noAudio == null) {
      banner = TrustBanner.turnOnSpeaker;
    } else if (pending) {
      banner = TrustBanner.checkingWhatWasSaid;
    } else if (!_online) {
      banner = TrustBanner.offline;
    }

    final next = TrustState(
      level: level,
      reasons: List.unmodifiable(reasons),
      meter: _tracker.meter,
      chips: List.unmodifiable(_chips),
      banner: banner,
    );
    final json = jsonEncode(next.toJson());
    if (json == _stateJson) return;
    final previous = _state.level;
    _state = next;
    _stateJson = json;
    if (previous != level) {
      _event(TrustEventKind.level, level.wire, {
        'reasons': [for (final r in reasons) r.code],
      });
    }
    if (!_states.isClosed) _states.add(next);
  }

  // ---------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------

  void _addChip(DetailChip c) {
    // The same words of the same kind are one chip, whatever their value.
    final words = '${c.kind.wire}|${c.rawText.trim().toLowerCase()}';
    if (_chipWords.contains(words)) return;
    if (_chipKeys.add(ChipExtractor.key(c))) {
      _chipWords.add(words);
      _chips.add(c);
    }
  }

  void _onAlert(EmergencyAlert a) {
    if (_closed) return;
    final r = a.result;
    _event(TrustEventKind.alert, r == null ? 'requested' : r.name, {
      if (r == SmsSendResult.unknown) 'note': 'Delivery unknown',
    });
    _alerts.add(a);
  }

  void _event(TrustEventKind kind, String? value, [Map<String, Object?>? detail]) {
    final e = TrustEvent(kind: kind, atMs: clock.nowMs(), value: value, detail: detail);
    _eventLog.add(e);
    if (!_events.isClosed) _events.add(e);
  }
}
