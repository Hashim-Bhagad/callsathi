import 'dart:async';
import 'dart:io';

import 'package:callsathi_core/ask.dart' show AgentBudget, AskOutcome, AskService, offScope;
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show AfterCallPipeline, PersonLifecycle, RetentionResult;

import '../overlay/overlay_protocol.dart';
import '../platform/adapters/ear_voice.dart';
import '../platform/audio_vault.dart';
import 'call_audio.dart';
import 'call_back.dart';
import 'guard_protocol.dart';
import 'mic_capture.dart';
import 'speaker_watch.dart';

typedef GuardSettings = ({BrainSettings brain, bool recordingAllowed});

/// One instance per foreground engine. The core serialises mic commands,
/// owns the phone state machine, and presents live views through OverlaySink.
class GuardBrain implements CaptureControl {
  GuardBrain({
    required AfterCallPipeline pipeline,
    required BrainScheduler scheduler,
    required ContactsSource contacts,
    required CallLogSource callLog,
    required CaptureFiles files,
    required VoiceGuardEngine voiceGuard,
    required RealtimeFactory realtimeFactory,
    required LlmClient llm,
    required SmsGateway sms,
    required OverlaySink overlay,
    required Connectivity connectivity,
    required GuardSettings settings,
    required this.readSettings,
    required this.pcm,
    required this.speaker,
    required this.sendToApp,
    this.log = const NullLog(),
    this.closeResources,
    this.sendToOverlay,
    this.earVoice,
  }) : _settings = settings,
       _clock = pipeline.store.clock,
       _pipeline = pipeline,
       callBack = CallBackTrusted(contacts: contacts, log: log) {
    _replay = ReplaySandbox(clock: _clock, realtimeFactory: realtimeFactory, llm: llm);
    _brain = CallBrain(
      memory: pipeline.store,
      scheduler: scheduler,
      contacts: contacts,
      callLog: callLog,
      capture: this,
      files: files,
      voiceGuard: voiceGuard,
      realtimeFactory: () {
        if (!_settings.recordingAllowed) throw const CaptureDeclined();
        return realtimeFactory();
      },
      llm: llm,
      sms: sms,
      overlay: earVoice == null ? overlay : EarVoiceOverlayTap(overlay, earVoice!, () => _brain.token),
      connectivity: connectivity,
      settings: settings.brain,
      afterCall: pipeline,
      // SPEC story 63: a Draft summary from the live text, replaced by the full one.
      liveDraft: LiveDraftSummarizer(llm, log: log),
      replay: _replay,
      log: log,
    );
    // Covers provisional calls, reconciliation, trust events and every
    // ingestion commit. The replay database has no listener.
    _commits = pipeline.store.m.db.commits.listen((_) => _changed());
    // In-call assist: the slot goes to the overlay (only while it is shown),
    // research suggestions to the app's Research module (builder 3).
    _assistSub = _brain.assists.listen((a) {
      if (_disposed) return;
      // Spoken in the earbuds even when the overlay is out of sight.
      earVoice?.onAssist(a);
      sendToOverlay?.call({OverlayMsg.type: OverlayMsg.assist, 'token': a.token, 'assist': a.toJson()});
    });
    _researchSub = _brain.researchSuggestions.listen((r) {
      if (_disposed) return;
      _suggestions[r.id] = r;
      while (_suggestions.length > _maxSuggestions) {
        _suggestions.remove(_suggestions.keys.first);
      }
      _sendResearch(ResearchSuggestion.messageType, r);
    });
  }

  late final StreamSubscription<LiveAssist> _assistSub;
  late final StreamSubscription<ResearchSuggestion> _researchSub;

  /// This Guard's recent research suggestions, by id, for "Look this up".
  final _suggestions = <String, ResearchSuggestion>{};
  static const _maxSuggestions = 10;

  /// Local research suggestions (contract: callsathi_core brain/assist.dart).
  /// The same values reach the main isolate as
  /// `{type: ResearchSuggestion.messageType, suggestion: toJson()}`.
  Stream<ResearchSuggestion> get researchSuggestions => _brain.researchSuggestions;

  void _sendResearch(String type, ResearchSuggestion r) {
    try {
      sendToApp({GuardMsg.type: type, 'suggestion': r.toJson()});
    } catch (_) {
      // The app engine is gone: this one is not kept (in-memory slice).
    }
  }

  final Future<GuardSettings> Function() readSettings;

  /// "Call back on the saved number": opens the dialer or the contact
  /// picker after the User hangs up.
  final CallBackTrusted callBack;
  final PcmSource pcm;
  final SpeakerWatch speaker;
  final void Function(Map<String, Object?>) sendToApp;
  final Log log;
  final Future<void> Function()? closeResources;

  /// Extra Guard -> overlay messages (Quick answer). Sent only while shown.
  final void Function(Map<String, Object?>)? sendToOverlay;

  /// Tips spoken in the User's earbuds. Null: none (tests without a
  /// platform channel).
  final EarVoice? earVoice;
  final AfterCallPipeline _pipeline;
  AskService? _ask;
  String? _quickAnswering;

  /// Pitch mode is on, so the overlay offers Quick answer.
  bool get pitchMode => _settings.brain.pitchMode;

  /// The overlay may offer "Do this on every call with ..." on this call.
  bool get helpOffer {
    final token = _brain.token;
    return token != null && _brain.canOfferHelp(token);
  }

  /// This call is a Private person's voice-only session: never stream its words.
  bool get voiceOnly => _brain.voiceOnly;

  /// Ask over the Guard's own Memory connection, with the 5 s Quick answer
  /// budget. Built on first use.
  AskService get _quickAsk => _ask ??= AskService(
    db: _pipeline.store.m,
    index: _pipeline.vectors,
    embeddings: _pipeline.embeddings,
    llm: _brain.llm,
    connectivity: _brain.connectivity,
    clock: _clock,
    log: log,
    budget: const AgentBudget(fallbackAfter: Duration(seconds: 4), hardLimit: Duration(seconds: 5)),
  );
  final Clock _clock;
  late final ReplaySandbox _replay;
  late final CallBrain _brain;
  late final StreamSubscription<void> _commits;
  GuardSettings _settings;
  StreamSubscription<PcmFrame>? _frames;
  bool _outgoing = false;

  /// The brain was told the speaker is on because call audio was ready.
  bool _speakerClaimed = false;
  (String, int)? _capture;
  bool _disposed = false;
  Future<void> _settingsRead = Future.value();
  Future<void> _stopping = Future.value();
  int _phoneRevision = 0;
  int _lastNotice = -1000;
  void Function()? _cancelNotice;

  String? get token => _brain.token;
  int? get challengeId => _brain.challengeId;

  Future<void> startGuard(PhoneSnapshot? snapshot) async {
    await _brain.start(currentPhoneState: snapshot);
    // A sweep the app asked for while the Guard was still starting is lost,
    // so the Guard sweeps once at start too (still at most once an hour).
    unawaited(
      _sweep(throttled: false).then<void>(
        (_) {},
        onError: (Object e) => log.log('Retention', LogLevel.warn, 'retention sweep failed: ${e.runtimeType}'),
      ),
    );
  }

  void _changed() {
    if (_disposed || _cancelNotice != null) return;
    final now = _brain.scheduler.elapsedMs();
    final remaining = _lastNotice + 1000 - now;
    if (remaining > 0) {
      _cancelNotice = _brain.scheduler.schedule(Duration(milliseconds: remaining), () {
        _cancelNotice = null;
        _changed();
      });
      return;
    }
    _lastNotice = now;
    sendToApp({GuardMsg.type: GuardMsg.memoryChanged});
  }

  void onCallEvent(CallEvent event) {
    if (_disposed) return;
    if (event.source != CallEventSource.replay) callBack.onCallEvent(event);
    _phoneRevision++;
    switch (event.kind) {
      case CallEventKind.detected:
        _outgoing = event.direction == CallDirection.outgoing;
        _speakerClaimed = false;
        if (pcm case GuardPcmSource source) unawaited(source.checkCallAudio());
      case CallEventKind.offHook:
        // Call audio hears both voices, so the live view must not open on
        // "Turn on the speaker". [start] corrects this if the mic is used.
        if (pcm case GuardPcmSource(callAudioReady: true) when _settings.recordingAllowed) {
          _speakerClaimed = true;
          _brain.onCallEvent(CallEvent.speaker(on: true, tsMs: event.tsMs));
        }
      default:
    }
    _brain.onCallEvent(event);
  }

  /// How long call audio may give only zeros from its start before the mic
  /// takes over. Before an outgoing call is answered there may be nothing to
  /// hear, and Android does not tell apps when it is.
  Duration get _silenceLimit => Duration(seconds: _outgoing ? 60 : 6);

  /// The same while only the User is heard and the speaker is on. An outgoing
  /// call may ring that long.
  Duration get _speakerCheck => Duration(seconds: _outgoing ? 20 : 6);

  @override
  Future<void> start({required String token, required int audioEpoch}) async {
    final id = (token, audioEpoch);
    bool current() =>
        !_disposed && _brain.phase == BrainPhase.active && _brain.token == token && _brain.audioEpoch == audioEpoch;
    await _stopping;
    await _reload();
    if (!current()) return;
    // Profile I/O yielded. Revalidate the DB gate immediately before
    // requesting the hardware in case the app just erased this Person.
    _brain.onCommand(const PrivacyChanged());
    if (!current()) return;
    if (!_settings.recordingAllowed) {
      _unclaimSpeaker(_clock.nowMs());
      throw const CaptureDeclined();
    }
    try {
      // Do not publish the capture until the recorder finishes opening.
      // A revocation during start must stop it *after* it actually opens.
      late final void Function() watchSpeaker;
      final source = pcm;
      final stream = source is GuardPcmSource
          ? await source.startCall(
              silence: _silenceLimit,
              speakerCheck: _speakerCheck,
              speakerOn: speaker.isOn,
              onMic: () {
                if (_capture != id || !current()) return;
                log.log('Guard', LogLevel.warn, 'Call audio stopped, using the mic');
                watchSpeaker();
                _reportMic();
              },
              onSide: () {
                if (_capture == id && current()) _reportMic();
              },
            )
          : (await source.start()).map<PcmFrame>((bytes) => (mix: bytes, caller: null, sidesKnown: null));
      _capture = id;
      if (!_settings.recordingAllowed) throw const CaptureDeclined();
      if (!current()) {
        await stop(token: token, audioEpoch: audioEpoch);
        return;
      }
      // Stamp PCM and speaker edges on the monotonic scheduler clock,
      // anchored to wall time once at OFFHOOK: a wall clock step (NITZ, NTP)
      // must not read as a gap or drop audio (M1, L-N1).
      final scheduler = _brain.scheduler;
      final wallBase = _brain.audioClockBase ?? _clock.nowMs() - scheduler.elapsedMs();
      int stamp() => wallBase + scheduler.elapsedMs();
      void setSpeaker(bool on) {
        if (_capture == id && current()) {
          _brain.onCallEvent(CallEvent.speaker(on: on, tsMs: stamp()));
        }
      }

      watchSpeaker = () {
        // Until the first reading says otherwise.
        _unclaimSpeaker(stamp());
        speaker.start(setSpeaker);
      };
      if (source is GuardPcmSource && source.usesCallAudio) {
        _speakerClaimed = true;
        setSpeaker(true);
      } else {
        watchSpeaker();
      }
      void lost() {
        if (_capture != id) return;
        _brain.onCaptureLost(token: token, audioEpoch: audioEpoch);
        unawaited(stop(token: token, audioEpoch: audioEpoch));
      }

      _frames = stream.listen(
        (frame) {
          final at = stamp();
          if (!current() || _capture != id || !_settings.recordingAllowed) return;
          _brain.onPcm(
            frame.mix,
            caller: frame.caller,
            sidesKnown: frame.sidesKnown,
            token: token,
            audioEpoch: audioEpoch,
            capturedAtMs: at,
          );
        },
        onError: (Object e) {
          log.log('Guard', LogLevel.warn, 'Microphone stream failed');
          if (e is CaptureLost) lost();
        },
        onDone: lost,
      );
      _reportMic();
    } catch (_) {
      _unclaimSpeaker(_clock.nowMs());
      _capture = id;
      await stop(token: token, audioEpoch: audioEpoch);
      rethrow;
    }
  }

  void _unclaimSpeaker(int tsMs) {
    if (!_speakerClaimed) return;
    _speakerClaimed = false;
    _brain.onCallEvent(CallEvent.speaker(on: false, tsMs: tsMs));
  }

  @override
  Future<void> stop({required String token, required int audioEpoch}) {
    if (_capture != (token, audioEpoch)) return _stopping;
    _capture = null;
    return _stopping = _releaseMic();
  }

  void _reportMic() {
    if (pcm case GuardPcmSource source) {
      try {
        sendToApp({GuardMsg.type: GuardMsg.micStatus, 'source': _frames == null ? null : source.activeLabel});
      } catch (_) {
        // Closing Debug or the app must never interrupt capture or release.
      }
    }
  }

  Future<void> _releaseMic() async {
    speaker.stop();
    final frames = _frames;
    _frames = null;
    _reportMic();
    try {
      try {
        await frames?.cancel();
      } finally {
        await pcm.stop();
      }
    } catch (_) {
      log.log('Guard', LogLevel.warn, 'Microphone shutdown failed');
    }
  }

  // Preferences are cached per engine. Serialize reloads so an older
  // read never overwrites a more recent opt-out.
  Future<void> _reload() {
    final read = _settingsRead.then((_) => _applySettings());
    _settingsRead = read.catchError((Object _) {});
    return read;
  }

  Future<void> _applySettings() async {
    if (_disposed) return;
    final next = await readSettings();
    if (_disposed) return;
    _settings = next;
    _brain.onCommand(SettingsChanged(next.brain));
    if (pcm case GuardPcmSource(callAudioOn: false) && final source) source.dropCallAudio();
    final id = _capture;
    if (!next.recordingAllowed && id != null) {
      _brain.onCaptureLost(token: id.$1, audioEpoch: id.$2, declined: true);
      _unclaimSpeaker(_clock.nowMs());
      await stop(token: id.$1, audioEpoch: id.$2);
    }
  }

  void onSms(SmsSignal signal) => _brain.onSms(signal);

  /// A window effect queued behind the brain's overlay effects (N3).
  void overlayEffect(Future<void> Function() op) {
    if (_disposed) {
      unawaited(op());
    } else {
      _brain.overlayEffect(op);
    }
  }

  Future<void> onAppMessage(Map<String, Object?> msg) async {
    if (_disposed) return;
    try {
      switch (msg[GuardMsg.type]) {
        case GuardMsg.appOpened:
          _brain.onCommand(const AppOpened());
          _brain.onCommand(const PrivacyChanged());
          await _reload();
        case GuardMsg.privacyChanged:
          earVoice?.stop();
          _brain.onCommand(const PrivacyChanged());
          await _reload();
        case GuardMsg.micStatus:
          _reportMic();
        case GuardMsg.settingsChanged:
          await _reload();
        case GuardMsg.sweepRetention:
          await sweepRetention();
        case GuardMsg.replay:
          final path = msg[GuardMsg.replayPath];
          if (path is! String || path.isEmpty) return;
          try {
            final outcome = await _startReplay(path);
            if (!_disposed) {
              sendToApp({
                GuardMsg.type: GuardMsg.replayResult,
                GuardMsg.replayId: msg[GuardMsg.replayId],
                GuardMsg.replayOutcome: outcome.name,
              });
            }
          } finally {
            await AudioVault.device.releaseImport(path);
          }
        case GuardMsg.demo:
          final outcome = await _demo(GuardDemo.parse(msg[GuardMsg.demoAction]));
          if (!_disposed) {
            sendToApp({
              GuardMsg.type: GuardMsg.replayResult,
              GuardMsg.replayId: msg[GuardMsg.replayId],
              GuardMsg.replayOutcome: outcome.name,
            });
          }
        default:
          onAction(msg);
      }
    } catch (_) {
      log.log('Guard', LogLevel.warn, 'Guard request unavailable');
    }
  }

  Future<ReplayOutcome> _startReplay(String path) async {
    final revision = _phoneRevision;
    bool busy() => _disposed || revision != _phoneRevision || _brain.phase != BrainPhase.idle;
    if (busy()) return ReplayOutcome.busy;
    try {
      await _reload();
      if (busy()) return ReplayOutcome.busy;
      final wav = await File(path).readAsBytes();
      if (busy()) return ReplayOutcome.busy;
      // Fictional NANP 555 number. ReplaySandbox owns its own DB and SMS.
      _brain.replayWav(wav, e164: replayCallerE164);
      return _brain.token == null ? ReplayOutcome.failed : ReplayOutcome.started;
    } on FileSystemException {
      return ReplayOutcome.unreadable;
    } on FormatException {
      return ReplayOutcome.badFormat;
    } on Object catch (e) {
      log.log('Guard', LogLevel.warn, 'Replay failed: ${e.runtimeType}');
      return ReplayOutcome.failed;
    }
  }

  /// Debug demo tools. Each writes only to the replay sandbox's own
  /// in-memory database, which lives as long as this Guard.
  Future<ReplayOutcome> _demo(GuardDemo? action) async {
    if (_disposed || _brain.phase != BrainPhase.idle) return ReplayOutcome.busy;
    try {
      switch (action) {
        case GuardDemo.supplier:
          seedReplaySupplierHistory(_replay.memory, nowMs: _clock.nowMs());
          return ReplayOutcome.started;
        case GuardDemo.scriptLookup || GuardDemo.scriptPayment || null:
          return ReplayOutcome.failed;
      }
    } on Object catch (e) {
      log.log('Guard', LogLevel.warn, 'Demo request failed: ${e.runtimeType}');
      return ReplayOutcome.failed;
    }
  }

  /// "Look this up" on the overlay: sends `researchOpen` to the app and
  /// returns the suggestion, or null when it is not one this Guard made for
  /// the live call it was tapped on. Never a Private call: the brain stops
  /// streaming those before a suggestion exists.
  ResearchSuggestion? openResearch(Map<String, Object?> msg) {
    final token = msg['token'];
    final data = msg['data'];
    final id = data is Map ? data['id'] : null;
    final s = id is String ? _suggestions[id] : null;
    if (s == null || token is! String || s.callToken != token || _brain.token != token) return null;
    _sendResearch(ResearchSuggestion.openMessageType, s);
    return s;
  }

  void onAction(Map<String, Object?> msg) {
    final token = msg['token'];
    if (token is! String || token.isEmpty) return;
    switch (msg['action'] ?? msg[GuardMsg.type]) {
      case OverlayActions.startLiveCheck || OverlayActions.startLiveness:
        _brain.onCommand(StartLiveCheck(token));
      case OverlayActions.checkWhatTheyAreSaying:
        _brain.onCommand(CheckWhatTheyAreSaying(token));
      case OverlayActions.helpEveryCall:
        _brain.onCommand(HelpOnEveryCall(token));
      case OverlayActions.callBackTrusted:
        // Only for the live call it was tapped on, never a replay.
        if (_brain.isLiveCall(token)) unawaited(callBack.request());
      case OverlayActions.quickAnswer:
        unawaited(quickAnswer(token));
      case OverlayActions.research:
        openResearch(msg);
      case OverlayActions.saveChip:
        final data = msg['data'];
        if (data is Map) saveChip(token, data.cast<String, Object?>());
      case OverlayActions.livenessResult || 'submitManualLiveness':
        final challenge = msg['challengeId'];
        final data = msg['data'];
        final repeated = data is Map ? data['passed'] : msg['repeated'];
        if (challenge is int && repeated is bool) {
          _brain.onCommand(SubmitManualLiveness(token, challengeId: challenge, repeated: repeated));
        }
    }
  }

  /// When [sweepRetention] last ran (monotonic scheduler ms).
  int? _lastSweepMs;

  /// App open asks for this: deletes audio past its 30 days unless pinned,
  /// and unpinned Proof clips of expired calls, on the Guard's own Memory
  /// connection (the brain writes call data; the app engine only writes User
  /// actions). At most once an hour, and never during a call. The commit
  /// listener tells the app to re-read. Null when skipped.
  Future<RetentionResult?> sweepRetention() => _sweep(throttled: true);

  /// [throttled] false: the one sweep at Guard start, which does not use up
  /// the app's hourly turn.
  Future<RetentionResult?> _sweep({required bool throttled}) async {
    if (_disposed || _brain.phase != BrainPhase.idle) return null;
    if (throttled) {
      final now = _brain.scheduler.elapsedMs();
      final last = _lastSweepMs;
      if (last != null && now - last < const Duration(hours: 1).inMilliseconds) return null;
      _lastSweepMs = now;
    }
    final r = await PersonLifecycle(
      store: _pipeline.store,
      files: _pipeline.files,
      vectors: _pipeline.vectors,
      widget: _pipeline.widget,
      log: log,
    ).sweepRetention();
    log.log('Retention', LogLevel.info, 'retention sweep: ${r.audioDeleted} audio, ${r.clipsDeleted} clips deleted');
    return r;
  }

  /// A detail chip ("₹12,000", "Friday") tapped on the overlay: kept as a
  /// chip Note on the live call and its Person, once.
  void saveChip(String token, Map<String, Object?> data) {
    // The label adds the day to a relative date ("kal · 16 Dec").
    final label = data['label'];
    final raw = label is String && label.trim().isNotEmpty ? label : data['rawText'];
    if (_disposed || raw is! String || raw.trim().isEmpty) return;
    final live = _brain.liveCallFor(token);
    if (live == null) return;
    final kind = data['kind'];
    final title = kind is String && kind.isNotEmpty
        ? '${kind[0].toUpperCase()}${kind.substring(1)} from the call'
        : null;
    final store = _pipeline.store;
    try {
      final dupe = store.m.db.select("SELECT 1 FROM note WHERE kind = 'chip' AND call_id = ? AND body = ?", [
        live.callId,
        raw.trim(),
      ]);
      if (dupe.isNotEmpty) return;
      store.notes.create(kind: 'chip', body: raw.trim(), title: title, personId: live.personId, callId: live.callId);
    } on Object catch (e) {
      log.log('Guard', LogLevel.warn, 'chip not saved: ${e.runtimeType}');
    }
  }

  /// Pitch mode "Quick answer": Ask on the caller's latest words, bound to
  /// their Person, within 5 s. One at a time; a late answer for an ended or
  /// different call is dropped.
  Future<void> quickAnswer(String token) async {
    if (_disposed || _quickAnswering == token) return;
    void send(QuickAnswerView v) {
      if (_disposed || _brain.token != token) return;
      sendToOverlay?.call({OverlayMsg.type: OverlayMsg.quickAnswer, 'token': token, 'answer': v.toJson()});
    }

    // The local Memory answer: shown offline, and kept when Ask is slow,
    // fails or finds nothing.
    QuickAnswerView? local() {
      final hit = _brain.localAnswerFor(token);
      if (hit == null) return null;
      return QuickAnswerView(
        QuickAnswerState.answered,
        text: [hit.text, ?hit.detail].join('\n'),
        source: hit.label,
      );
    }

    final query = _brain.quickAnswerQuery(token);
    // An interview question is not answered for the User, from Memory or Ask.
    if (query != null) {
      if (offScope(query.question, heard: true) case final why?) {
        send(QuickAnswerView(QuickAnswerState.answered, text: why.line));
        return;
      }
    }
    if (query == null || !_brain.connectivity.isOnline) {
      send(local() ?? const QuickAnswerView(QuickAnswerState.unavailable));
      return;
    }
    _quickAnswering = token;
    send(const QuickAnswerView(QuickAnswerState.working));
    try {
      final a = await _quickAsk.ask(query.question, personId: query.personId, heard: true).answer;
      send(
        a.outcome == AskOutcome.answered || a.outcome == AskOutcome.declined
            ? QuickAnswerView(QuickAnswerState.answered, text: a.text, source: a.citations.firstOrNull?.label)
            : local() ?? const QuickAnswerView(QuickAnswerState.notFound),
      );
    } catch (_) {
      log.log('Guard', LogLevel.warn, 'Quick answer unavailable');
      send(local() ?? const QuickAnswerView(QuickAnswerState.unavailable));
    } finally {
      if (_quickAnswering == token) _quickAnswering = null;
    }
  }

  /// [closeCall]: the User turned protection off, so an open call ends here.
  Future<void> dispose({bool closeCall = false}) async {
    if (_disposed) return;
    _disposed = true;
    _cancelNotice?.call();
    earVoice?.stop();
    await _commits.cancel();
    await _assistSub.cancel();
    await _researchSub.cancel();
    try {
      await _brain.dispose(closeCall: closeCall);
      if (closeCall) sendToApp({GuardMsg.type: GuardMsg.memoryChanged});
      await _settingsRead;
      await _stopping;
      // Join an already running ingest before closing its SQLite connection.
      // The disposed brain will never start a new drain.
      await _brain.drainDueJobs();
    } finally {
      _replay.close();
      try {
        await pcm.dispose();
      } finally {
        await closeResources?.call();
      }
    }
  }
}

/// Passes every trust view to the [EarVoice] (the first Likely scam, and
/// silence under a warning) and stops it when the call's view goes.
class EarVoiceOverlayTap implements OverlaySink {
  EarVoiceOverlayTap(this.inner, this.voice, this.token);
  final OverlaySink inner;
  final EarVoice voice;

  /// The live token, read when the core issues the frame.
  final String? Function() token;

  @override
  Future<void> show(LiveCallView view) {
    voice.onView(token(), view);
    return inner.show(view);
  }

  @override
  Future<void> update(LiveCallView view) {
    voice.onView(token(), view);
    return inner.update(view);
  }

  @override
  Future<void> dismiss() {
    voice.stop();
    return inner.dismiss();
  }

  @override
  Future<void> showOtpShield() => inner.showOtpShield();
}
