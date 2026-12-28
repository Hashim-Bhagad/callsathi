/// Dart side of CallSathi's WhatsApp notification listener
/// (`android/app/src/main/kotlin/com/callsathi/app/whatsapp/`): what it read
/// and Memory has not stored yet.
library;

import 'package:callsathi_core/chat.dart' show WhatsAppNotice;
import 'package:flutter/services.dart';

abstract interface class WhatsAppInbox {
  /// Whether the User allowed notification access.
  Future<bool> isEnabled();

  /// Opens the phone's page for it. Returns at once; the caller checks again
  /// when the app comes back to the front.
  Future<void> openSettings();

  /// Off also throws away what waits.
  Future<void> setOn(bool on);

  /// Oldest first. They stay until [done] is called with `upTo`.
  Future<({int upTo, List<WhatsAppNotice> notices})> pending();
  Future<void> done(int upTo);

  /// One event each time something came. It carries no words.
  Stream<void> get arrivals;
}

class DeviceWhatsAppInbox implements WhatsAppInbox {
  const DeviceWhatsAppInbox();
  static const _methods = MethodChannel('callsathi/whatsapp');
  static const _events = EventChannel('callsathi/whatsapp_events');

  @override
  Future<bool> isEnabled() async => await _call<bool>('isEnabled') ?? false;

  @override
  Future<void> openSettings() => _call<bool>('openSettings');

  @override
  Future<void> setOn(bool on) => _call<void>('setOn', on);

  @override
  Future<({int upTo, List<WhatsAppNotice> notices})> pending() async {
    final m = await _call<Map<Object?, Object?>>('pending') ?? const {};
    return (
      upTo: m['upTo'] as int? ?? 0,
      notices: [
        for (final n in m['notices'] as List? ?? const [])
          if (n is Map) ?WhatsAppNotice.fromMap(n),
      ],
    );
  }

  @override
  Future<void> done(int upTo) => _call<void>('done', upTo);

  @override
  Stream<void> get arrivals => _events.receiveBroadcastStream().map((_) {});

  /// Null where the channel is not attached: workmanager's own engine, and
  /// tests.
  static Future<T?> _call<T>(String method, [Object? arguments]) async {
    try {
      return await _methods.invokeMethod<T>(method, arguments);
    } on MissingPluginException {
      return null;
    }
  }
}
