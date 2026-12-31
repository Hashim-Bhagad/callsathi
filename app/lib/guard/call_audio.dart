import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'caller_side.dart';

export 'caller_side.dart';

/// PCM16 little-endian, 16 kHz, mono. [mix] is the whole call. [caller] is
/// the Other party's side of a stereo frame, or the left side while nobody
/// knows whose is whose ([sidesKnown] false). [sidesKnown] is null for the mic.
typedef PcmFrame = ({Uint8List mix, Uint8List? caller, bool? sidesKnown});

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

  /// Which side carries the Other party ([CallerSide] name): the User's
  /// answer after a call, or the Debug choice. Unset means not known.
  static const sidePrefKey = 'debug.call_audio_side';

  /// The old Debug switch: true put the Other party on the right. Still read
  /// when [sidePrefKey] is unset.
  static const swapPrefKey = 'debug.call_audio_swapped';

  /// The [SideMeter.firstVoice] of the last call, for the Debug sound check.
  static const soundCheckPrefKey = 'call_audio.first_voice';

  /// The stored side, with the old switch kept.
  static CallerSide side(SharedPreferences prefs) =>
      CallerSide.parse(prefs.getString(sidePrefKey)) ??
      (prefs.getBool(swapPrefKey) == true ? CallerSide.right : CallerSide.auto);

  static Future<void> setSide(SharedPreferences prefs, CallerSide side) async {
    await prefs.setString(sidePrefKey, side.name);
    await prefs.remove(swapPrefKey);
  }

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

/// Turns the helper's stereo stream into [PcmFrame]s. Which channel is the
/// Other party depends on the phone, see [CallerSide].
class CallAudioPcmSource {
  CallAudioPcmSource({this.side = CallerSide.auto});

  final CallerSide side;
  final meter = SideMeter();

  static const _events = EventChannel('callsathi/call_pcm');
  Uint8List _rest = Uint8List(0);
  int _fill = 0, _sumL = 0, _sumR = 0;
  bool _heardL = false, _heardR = false;

  /// The last sound was equal on both sides: one mix, so no side is known.
  bool _oneMix = false;

  /// True once either side had a sample that is not exactly zero.
  bool get heard => _heardL || _heardR;

  /// True once the Other party could have been heard. A forced side needs a
  /// sample there. In auto the side is not known yet, so both sides need one:
  /// a phone that gives only one direction of the call still falls back to
  /// the mic, wherever it puts that direction.
  bool get heardCaller => switch (side) {
    CallerSide.left => _heardL,
    CallerSide.right => _heardR,
    CallerSide.auto => _heardL && _heardR,
  };

  /// Listening opens the capture and cancelling closes it.
  Stream<PcmFrame> frames() =>
      _events.receiveBroadcastStream().cast<Uint8List>().map(split).where((f) => f.mix.isNotEmpty);

  PcmFrame split(Uint8List chunk) {
    final bytes = _rest.isEmpty ? chunk : (BytesBuilder(copy: false)..add(_rest)..add(chunk)).takeBytes();
    final n = bytes.length ~/ 4;
    _rest = Uint8List.fromList(Uint8List.sublistView(bytes, n * 4));
    final stereo = ByteData.sublistView(bytes);
    final mix = ByteData(n * 2), caller = ByteData(n * 2);
    final right = side == CallerSide.right;
    var same = true, silent = true;
    for (var i = 0; i < n; i++) {
      final left = stereo.getInt16(i * 4, Endian.little), r = stereo.getInt16(i * 4 + 2, Endian.little);
      if (left != r) same = false;
      if (left != 0 || r != 0) silent = false;
      if (left != 0) _heardL = true;
      if (r != 0) _heardR = true;
      // Added, not averaged: an average halves a voice while the other is silent.
      mix.setInt16(i * 2, (left + r).clamp(-32768, 32767), Endian.little);
      caller.setInt16(i * 2, right ? r : left, Endian.little);
      _sumL += left * left;
      _sumR += r * r;
      if (++_fill == SideMeter.frameSamples) {
        meter.addFrame(_sumL, _sumR);
        _fill = _sumL = _sumR = 0;
      }
    }
    if (n > 0) {
      meter.chunks++;
      if (same) meter.sameChunks++;
    }
    if (!silent) _oneMix = same;
    final sidesKnown = !_oneMix && side != CallerSide.auto;
    // Two equal sides are one mix sent twice. Adding them would only clip it.
    return same
        ? (mix: caller.buffer.asUint8List(), caller: null, sidesKnown: sidesKnown)
        : (mix: mix.buffer.asUint8List(), caller: caller.buffer.asUint8List(), sidesKnown: sidesKnown);
  }
}
