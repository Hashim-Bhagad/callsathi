import 'package:callsathi_core/brain.dart';
import 'package:flutter/services.dart';

/// Incoming SMS for the OTP shield, from CallSathi's own receiver
/// (`android/app/src/main/kotlin/com/callsathi/app/sms/SmsBridge.kt`),
/// straight into the Guard engine while call protection is on.
///
/// another_telephony's receiver is not used: it sent each SMS to whichever
/// Flutter engine attached last, and with the app on screen that was often an
/// engine that was not listening, so the shield never showed.
///
/// The body is classified here and dropped: only the body-free [SmsSignal]
/// (flags, an opaque id, the time it arrived) reaches the brain. Never log it.
abstract final class SmsEvents {
  static const _events = EventChannel('callsathi/sms_events');

  static Stream<SmsSignal> signals() =>
      _events.receiveBroadcastStream().map(parse).where((s) => s != null).cast<SmsSignal>();

  /// One event from the bridge: `body`, `sentAt` (the network's time stamp),
  /// `at` (when this phone got it) and `sub` (the SIM, -1 if unknown).
  static SmsSignal? parse(dynamic raw) {
    if (raw is! Map) return null;
    final body = raw['body'];
    final at = raw['at'];
    if (body is! String || body.isEmpty || at is! int) return null;
    final sentAt = raw['sentAt'] is int ? raw['sentAt'] as int : at;
    final sub = raw['sub'] is int ? raw['sub'] as int : -1;
    // The same message delivered twice keeps its id, so the shield fires once.
    return SmsSignal.classify(body, eventId: 'rx:$sub:$sentAt', receivedAtMs: at);
  }
}
