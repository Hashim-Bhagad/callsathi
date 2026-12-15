/// Dart side of the Kotlin call-screening module
/// (`android/app/src/main/kotlin/com/callsathi/app/screening/`).
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';

import 'phone_numbers.dart';

class ScreeningChannel {
  ScreeningChannel._();

  static const _events = EventChannel('callsathi/screening_events');
  static const _methods = MethodChannel('callsathi/screening');

  /// Every call the screening service saw, already allowed. Available in the
  /// Guard engine and the app engine. Calls with no usable number (hidden,
  /// short codes) are dropped here; phone_state still reports their state.
  static Stream<CallEvent> events() =>
      _events.receiveBroadcastStream().map(_parse).where((e) => e != null).cast<CallEvent>();

  static CallEvent? _parse(dynamic raw) {
    if (raw is! Map) return null;
    final e164 = toE164(raw['number'] as String?);
    final direction = switch (raw['direction']) {
      'in' => CallDirection.incoming,
      'out' => CallDirection.outgoing,
      _ => null,
    };
    final ts = (raw['ts'] as num?)?.toInt() ?? DateTime.now().millisecondsSinceEpoch;
    if (e164 == null || direction == null) return null;
    return CallEvent.detected(e164: e164, direction: direction, tsMs: ts, source: CallEventSource.screening);
  }

  /// App engine only (needs the Activity).
  static Future<bool> isRoleHeld() async {
    try {
      return await _methods.invokeMethod<bool>('isRoleHeld') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  static Future<bool> isRoleAvailable() async {
    try {
      return await _methods.invokeMethod<bool>('isRoleAvailable') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// Shows the system "Set CallSathi as your caller ID and spam app" dialog.
  static Future<bool> requestRole() async {
    try {
      return await _methods.invokeMethod<bool>('requestRole') ?? false;
    } on MissingPluginException {
      return false;
    }
  }
}
