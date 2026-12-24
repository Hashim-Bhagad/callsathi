import 'dart:async';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart' show Log, LogLevel, NullLog;
import 'package:flutter/services.dart' show EventChannel;
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'call_audio.dart';

/// A source of call audio: PCM16 little-endian, mono, 16 kHz.
abstract interface class PcmSource {
  /// Starts capture. The stream ends when [stop] is called.
  Future<Stream<Uint8List>> start();
  Future<void> stop();
  Future<void> dispose();
}

/// Mic capture with the `record` plugin inside the Guard's microphone
/// foreground service.
///
/// - Audio source `voiceRecognition`, never `voiceCommunication` (its echo
///   canceller removes the loudspeaker voice we need to hear).
/// - No AGC, echo cancel or noise suppression: VoiceGuard was trained on raw audio.
/// - The plugin must not touch the call's audio routing: no Bluetooth SCO, no
///   speakerphone, no audio-mode change, no audio focus request.
/// - Capture during a call relies on the enabled accessibility service
///   exemption [verify on device, Dec 16: the gate for everything live].
class RecordPcmSource implements PcmSource {
  RecordPcmSource({AudioRecorder? recorder}) : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;

  static const config = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: 16000,
    numChannels: 1,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    audioInterruption: AudioInterruptionMode.none,
    // The default pauses the recorder for good when a headset or Bluetooth
    // device goes away, with no error, so the Trust check starved (M2).
    // Follow the new default input instead.
    audioRouteChange: AudioRouteChangeMode.follow,
    androidConfig: AndroidRecordConfig(
      audioSource: AndroidAudioSource.voiceRecognition,
      manageBluetooth: false,
      speakerphone: false,
      muteAudio: false,
      audioManagerMode: AudioManagerMode.modeNormal, // modeNormal = leave the mode alone
    ),
  );

  @override
  Future<Stream<Uint8List>> start() async {
    if (await _recorder.isRecording()) await _recorder.stop();
    return _recorder.startStream(config);
  }

  @override
  Future<void> stop() async {
    if (await _recorder.isRecording()) await _recorder.stop();
  }

  @override
  Future<void> dispose() => _recorder.dispose();
}

/// Direct AudioRecord fallback on the Guard engine. Listening opens the mic.
class NativeAudioRecordPcmSource implements PcmSource {
  static const _events = EventChannel('callsathi/mic_pcm');
  Future<void> Function()? _stop;

  @override
  Future<Stream<Uint8List>> start() async {
    await stop();
    final frames = StreamController<Uint8List>();
    StreamSubscription<Uint8List>? subscription;
    frames.onListen = () {
      if (frames.isClosed) return;
      subscription = _events.receiveBroadcastStream().cast<Uint8List>().listen(
        frames.add,
        onError: frames.addError,
        onDone: frames.close,
      );
    };
    frames.onCancel = () => subscription?.cancel();
    _stop = () async {
      await subscription?.cancel();
      // A revoked capture may never have had a listener.
      unawaited(frames.close());
    };
    return frames.stream;
  }

  @override
  Future<void> stop() async {
    final stopCapture = _stop;
    _stop = null;
    await stopCapture?.call();
  }

  @override
  Future<void> dispose() => stop();
}

enum MicInput {
  plugin('record plugin'),
  native('Android AudioRecord');

  const MicInput(this.label);
  final String label;
  static const prefKey = 'debug.native_mic';

  static MicInput selected(SharedPreferences prefs) => prefs.getBool(prefKey) == true ? native : plugin;
}

/// GuardBrain reloads prefs before each start. Pin that choice until stop,
/// even if Debug changes the setting while the call is in progress.
class GuardPcmSource implements PcmSource {
  GuardPcmSource(this.prefs, {this._plugin, this.log = const NullLog()});

  final SharedPreferences prefs;
  final Log log;
  final _native = NativeAudioRecordPcmSource();
  PcmSource? _plugin;
  PcmSource? _active;

  /// Set while call audio is the source.
  CallAudioVia? _callAudio;

  /// The call-audio split of the current call, for the side it uses.
  CallAudioPcmSource? _split;
  bool _callAudioReady = false;
  int _run = 0;
  int _check = 0;
  void Function()? _fallBack;
  Future<void> Function()? _closeCall;
  Future<void> _switching = Future.value();

  MicInput? get active => switch (_active) {
    null => null,
    NativeAudioRecordPcmSource() => MicInput.native,
    _ => MicInput.plugin,
  };

  String? get activeLabel => switch ((_callAudio, _split?.chooser)) {
    (final via?, final chooser?) =>
      '${via.label}, Other party on the ${chooser.side.name} '
          '(${chooser.mode == CallerSide.auto ? 'auto' : 'set in Debug'})',
    (final via?, null) => via.label,
    _ => active?.label,
  };

  bool get usesCallAudio => _callAudio != null;

  /// Whether the Other party's side is known on this phone, by the Debug
  /// choice or learned over earlier calls, and this call agrees. Otherwise it
  /// is only the side that talks more, which can be the User.
  bool get sidesKnown => switch (_split?.chooser) {
    null => false,
    final c when c.mode != CallerSide.auto => true,
    final c => LearnedSide.of(prefs.getInt(CallAudio.sideVotesPrefKey) ?? 0) == c.side,
  };

  bool get callAudioOn => prefs.getBool(CallAudio.prefKey) == true;

  /// The User turned call audio off: a running call goes on with the mic.
  void dropCallAudio() {
    _check++;
    _callAudioReady = false;
    _fallBack?.call();
  }

  /// The answer of the last [checkCallAudio].
  bool get callAudioReady => _callAudioReady;

  /// Whether the next call can use call audio: turned on, and a helper is ready.
  Future<CallAudioStatus?> checkCallAudio() async {
    final check = ++_check;
    final status = callAudioOn ? await CallAudio.status() : null;
    // A slow answer must not undo a newer one.
    if (check != _check) return null;
    _callAudioReady = status?.state == CallAudioState.ready;
    return _callAudioReady ? status : null;
  }

  PcmSource _mic() => _active = switch (MicInput.selected(prefs)) {
    MicInput.plugin => _plugin ??= RecordPcmSource(),
    MicInput.native => _native,
  };

  /// The mic only. A call uses [startCall].
  @override
  Future<Stream<Uint8List>> start() => _mic().start();

  /// Longer than a helper takes to start or fail by itself.
  static const _openLimit = Duration(seconds: 10);

  /// How long only the User's side may have sound.
  static const _callerLimit = Duration(seconds: 60);

  static Future<bool> _speakerUnknown() async => false;

  static PcmFrame _micFrame(Uint8List bytes) => (mix: bytes, caller: null);

  /// Call audio if it is on and ready, else the mic.
  ///
  /// [onSide] runs when auto moves the Other party to the other channel.
  ///
  /// The same stream goes on with the mic, after [onMic], when call audio
  /// fails or ends, sends nothing for [open], starts with only zeros for
  /// [silence], or keeps the Other party's side at zero for [caller]. With the
  /// speaker on the mic would hear them, so then [speakerCheck] is enough.
  /// Zeros later change nothing: a hold or a network drop does that.
  Future<Stream<PcmFrame>> startCall({
    required Duration silence,
    required void Function() onMic,
    void Function()? onSide,
    Duration caller = _callerLimit,
    Duration open = _openLimit,
    Duration speakerCheck = const Duration(seconds: 6),
    Future<bool> Function() speakerOn = _speakerUnknown,
  }) async {
    final run = ++_run;
    final status = await checkCallAudio();
    if (run != _run) return const Stream.empty();
    if (status == null) return (await start()).map(_micFrame);
    _callAudio = status.via;

    final out = StreamController<PcmFrame>();
    final call = _split = CallAudioPcmSource(side: CallAudio.side(prefs), start: CallAudio.learnedSide(prefs));
    StreamSubscription<PcmFrame>? input;
    Timer? limit;
    var closed = false;
    var helperOpen = false;
    var reported = false;

    // Once per call: numbers only. A clear call also teaches this phone's side.
    void report() {
      if (reported || call.chooser.chunks == 0) return;
      reported = true;
      log.log('CallAudio', LogLevel.info, call.chooser.summary());
      if (call.chooser.learned case final side?) {
        final votes = LearnedSide.vote(prefs.getInt(CallAudio.sideVotesPrefKey) ?? 0, side);
        unawaited(prefs.setInt(CallAudio.sideVotesPrefKey, votes).then((_) {}, onError: (Object _) {}));
      }
    }

    // Cancelling does not wait for Android, so ask for the end as well.
    Future<void> release() async {
      report();
      limit?.cancel();
      await input?.cancel();
      if (!helperOpen) return;
      helperOpen = false;
      await CallAudio.release();
    }

    Future<void> useMic() async {
      // The helper lets go of the call before the mic opens.
      await release();
      if (closed || run != _run) return;
      final mic = _mic();
      onMic();
      try {
        final frames = await mic.start();
        if (closed || run != _run) return await mic.stop();
        var opened = false;
        input = frames.map(_micFrame).listen(
          (frame) {
            opened = true;
            out.add(frame);
          },
          // The Android mic opens on listen, so a failed open arrives here.
          onError: (Object e, StackTrace s) => out.addError(opened ? e : const CaptureLost(), s),
          onDone: out.close,
        );
      } catch (_, s) {
        if (closed || run != _run) return;
        out.addError(const CaptureLost(), s);
        unawaited(out.close());
      }
    }

    void fallBack() {
      if (run != _run || _callAudio == null) return;
      _callAudio = null;
      _split = null;
      _switching = useMic();
    }

    void wait(Duration time) {
      limit?.cancel();
      limit = Timer(time, fallBack);
    }

    void userOnlyFor(Duration left) {
      final step = left < speakerCheck ? left : speakerCheck;
      limit?.cancel();
      limit = Timer(step, () async {
        final over = left <= step || await speakerOn();
        if (closed || run != _run || _callAudio == null || call.heardCaller) return;
        over ? fallBack() : userOnlyFor(left - step);
      });
    }

    out.onListen = () {
      wait(open);
      var opened = false, userOnly = false;
      var side = call.chooser.side;
      helperOpen = true;
      input = call.frames().listen(
        (frame) {
          if (call.chooser.side != side) {
            side = call.chooser.side;
            onSide?.call();
          }
          if (call.heardCaller) {
            limit?.cancel();
          } else if (call.heard && !userOnly) {
            userOnly = true;
            userOnlyFor(caller);
          } else if (!opened) {
            wait(silence);
          }
          opened = true;
          out.add(frame);
        },
        onError: (Object _) => fallBack(),
        onDone: fallBack,
      );
    };
    Future<void> close() {
      closed = true;
      return release();
    }

    out.onCancel = close;
    _fallBack = fallBack;
    _closeCall = () async {
      await close();
      // A revoked capture may never have had a listener.
      unawaited(out.close());
    };
    return out.stream;
  }

  @override
  Future<void> stop() async {
    _run++;
    _callAudio = null;
    _split = null;
    final source = _active;
    _active = null;
    final closeCall = _closeCall;
    _closeCall = _fallBack = null;
    await closeCall?.call();
    // A switch to the mic that was still opening stops it again by itself.
    await _switching;
    await source?.stop();
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _native.dispose();
    await _plugin?.dispose();
  }
}
