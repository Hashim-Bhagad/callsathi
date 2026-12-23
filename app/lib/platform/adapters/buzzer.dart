import 'package:flutter/services.dart';

/// A real vibration for the moments the User must not miss, even with the
/// phone at their ear: the OTP shield, and a call that rises to Be careful or
/// Likely scam. Each has its own pattern, so the User can tell them apart
/// without looking.
abstract interface class Buzzer {
  /// [pattern]: off/on durations in ms, as Android's waveform reads them.
  Future<void> buzz({List<int> pattern = BuzzPatterns.otpShield});
}

/// The patterns (off, on, off, on... in ms).
abstract final class BuzzPatterns {
  /// The OTP shield's, from FINAL_PLAN.
  static const otpShield = [0, 400, 200, 400];

  /// The soft voice level ("Voice sounds unusual"): one short, light tap.
  /// Never the Be careful or Likely scam pattern.
  static const softVoice = [0, 60];

  /// Be careful: two short taps.
  static const beCareful = [0, 120, 120, 120];

  /// Likely scam: three long pulses, clearly stronger than Be careful.
  static const likelyScam = [0, 700, 250, 700, 250, 700];
}

/// [Buzzer] over the app's native `Buzzer.kt`, attached to the Guard engine.
class ChannelBuzzer implements Buzzer {
  const ChannelBuzzer();

  static const _channel = MethodChannel('com.callsathi.app/buzz');

  @override
  Future<void> buzz({List<int> pattern = BuzzPatterns.otpShield}) async {
    try {
      await _channel.invokeMethod<bool>('buzz', {'pattern': pattern});
    } on Exception {
      // No vibrator, or an engine without the bridge: the screen still shows it.
    }
  }
}
