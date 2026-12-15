import 'package:flutter/services.dart';

/// A real vibration for the two moments the User must not miss: the OTP
/// shield and the first Likely scam of a call.
abstract interface class Buzzer {
  Future<void> buzz();
}

/// [Buzzer] over the app's native `Buzzer.kt`, attached to the Guard engine.
/// The pattern is the OTP shield's from FINAL_PLAN.
class ChannelBuzzer implements Buzzer {
  const ChannelBuzzer();

  static const _channel = MethodChannel('com.callsathi.app/buzz');
  static const pattern = [0, 400, 200, 400];

  @override
  Future<void> buzz() async {
    try {
      await _channel.invokeMethod<bool>('buzz', {'pattern': pattern});
    } on Exception {
      // No vibrator, or an engine without the bridge: the screen still shows it.
    }
  }
}
