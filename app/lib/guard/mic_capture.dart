import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart' show EventChannel;
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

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
  GuardPcmSource(this.prefs, {this._plugin});

  final SharedPreferences prefs;
  final _native = NativeAudioRecordPcmSource();
  PcmSource? _plugin;
  PcmSource? _active;

  MicInput? get active => switch (_active) {
    null => null,
    NativeAudioRecordPcmSource() => MicInput.native,
    _ => MicInput.plugin,
  };

  @override
  Future<Stream<Uint8List>> start() {
    final source = _active = switch (MicInput.selected(prefs)) {
      MicInput.plugin => _plugin ??= RecordPcmSource(),
      MicInput.native => _native,
    };
    return source.start();
  }

  @override
  Future<void> stop() async {
    final source = _active;
    _active = null;
    await source?.stop();
  }

  @override
  Future<void> dispose() async {
    await _native.dispose();
    await _plugin?.dispose();
  }
}
