import 'dart:async';

import 'package:audio_session/audio_session.dart';

/// Reads `AudioManager.isSpeakerphoneOn` through audio_session while a call
/// is off-hook. Read only: CallSathi never switches the speaker.
/// Polled once a second [verify on device that OEM dialers update this flag].
class SpeakerWatch {
  SpeakerWatch({this.interval = const Duration(seconds: 1), AndroidAudioManager? audioManager})
    : _am = audioManager ?? AndroidAudioManager();

  final Duration interval;
  final AndroidAudioManager _am;
  Timer? _timer;
  bool? _last;
  int _generation = 0;

  /// Calls [onChange] with the first reading and then on every change.
  void start(void Function(bool on) onChange) {
    stop();
    final generation = _generation;
    _last = null;
    Future<void> tick() async {
      bool on;
      try {
        on = await _am.isSpeakerphoneOn();
      } on Exception {
        return;
      }
      if (generation == _generation && on != _last) {
        _last = on;
        onChange(on);
      }
    }

    unawaited(tick());
    _timer = Timer.periodic(interval, (_) => tick());
  }

  /// One reading. False when Android does not say.
  Future<bool> isOn() async {
    try {
      return await _am.isSpeakerphoneOn();
    } on Exception {
      return false;
    }
  }

  void stop() {
    _generation++;
    _timer?.cancel();
    _timer = null;
  }
}
