import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';

/// PCM16 little-endian, 16 kHz, mono. [mix] is the whole call. [caller] is the
/// Other party alone, or null when the source cannot tell the two apart.
typedef PcmFrame = ({Uint8List mix, Uint8List? caller});

/// The names are the ones `callaudio/CallAudioBridge.kt` sends.
enum CallAudioState { unsupported, notInstalled, notRunning, needsPermission, ready }

enum CallAudioVia {
  shizuku('Call audio (Shizuku)'),
  adb('Call audio (adb)');

  const CallAudioVia(this.label);
  final String label;
}

typedef CallAudioStatus = ({CallAudioState state, CallAudioVia via});

/// Both voices of a call with the speaker off, through a helper that Shizuku
/// or adb starts (android/.../callaudio/). Off unless the User turns it on.
abstract final class CallAudio {
  static const prefKey = 'call_audio';

  /// Debug: for a phone that puts the Other party on the right.
  static const swapPrefKey = 'debug.call_audio_swapped';

  static const _methods = MethodChannel('callsathi/call_audio');
  static const _off = (state: CallAudioState.unsupported, via: CallAudioVia.shizuku);

  static Future<CallAudioStatus> status() async {
    try {
      final m = await _methods.invokeMapMethod<String, String>('status').timeout(const Duration(seconds: 2));
      return (
        state: CallAudioState.values.asNameMap()[m?['state']] ?? _off.state,
        via: CallAudioVia.values.asNameMap()[m?['via']] ?? _off.via,
      );
    } on TimeoutException {
      // A helper that hangs must not hold up the mic.
      return (state: CallAudioState.notRunning, via: CallAudioVia.shizuku);
    } on PlatformException {
      return _off;
    } on MissingPluginException {
      return _off;
    }
  }

  /// Waits until the helper has let go of the call, so the mic can open. A
  /// helper that does not answer must not cost the mic.
  static Future<void> release() async {
    try {
      await _methods.invokeMethod<void>('stop').timeout(const Duration(seconds: 2));
    } on TimeoutException {
      // The helper hangs.
    } on PlatformException {
      // Nothing was open.
    } on MissingPluginException {
      // Not on Android.
    }
  }

  /// Opens the next step: the Play Store page, Shizuku, or its question.
  /// Returns at once; read [status] again when the app comes back.
  static Future<void> requestAccess() async {
    try {
      await _methods.invokeMethod<void>('requestAccess');
    } on PlatformException {
      // The state on screen still says what to do.
    } on MissingPluginException {
      // Not on Android.
    }
  }
}

/// Call audio failed and the mic did not open either.
class CaptureLost implements Exception {
  const CaptureLost();
}

/// Turns the helper's stereo stream into [PcmFrame]s. Left is the Other party
/// and right the User, unless [swapped].
class CallAudioPcmSource {
  CallAudioPcmSource({this.swapped = false});

  static const _events = EventChannel('callsathi/call_pcm');
  final bool swapped;
  Uint8List _rest = Uint8List(0);

  /// True once either side had a sample that is not exactly zero.
  bool heard = false;

  /// True once the Other party's side had one.
  bool heardCaller = false;

  /// Listening opens the capture and cancelling closes it.
  Stream<PcmFrame> frames() =>
      _events.receiveBroadcastStream().cast<Uint8List>().map(split).where((f) => f.mix.isNotEmpty);

  PcmFrame split(Uint8List chunk) {
    final bytes = _rest.isEmpty ? chunk : (BytesBuilder(copy: false)..add(_rest)..add(chunk)).takeBytes();
    final n = bytes.length ~/ 4;
    _rest = Uint8List.fromList(Uint8List.sublistView(bytes, n * 4));
    final stereo = ByteData.sublistView(bytes);
    final mix = ByteData(n * 2), caller = ByteData(n * 2);
    var same = true;
    for (var i = 0; i < n; i++) {
      final left = stereo.getInt16(i * 4, Endian.little), right = stereo.getInt16(i * 4 + 2, Endian.little);
      if (left != right) same = false;
      if (left != 0 || right != 0) heard = true;
      // Added, not averaged: an average halves a voice while the other is silent.
      final other = swapped ? right : left;
      if (other != 0) heardCaller = true;
      mix.setInt16(i * 2, (left + right).clamp(-32768, 32767), Endian.little);
      caller.setInt16(i * 2, other, Endian.little);
    }
    // Two equal sides are one mix sent twice. Adding them would only clip it.
    return same
        ? (mix: caller.buffer.asUint8List(), caller: null)
        : (mix: mix.buffer.asUint8List(), caller: caller.buffer.asUint8List());
  }
}
