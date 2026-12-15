import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';

import '../phone_numbers.dart';

/// [CallLogSource] over CallLog.Calls, read by the app's own CallLogReader
/// (Kotlin, channel `callsathi/call_log`) with READ_CALL_LOG alone.
///
/// Not the call_log plugin: its 6.0.1 refuses every query unless
/// WRITE_CALL_LOG is granted as well, and CallSathi never asks for write
/// access (the manifest removes it), so every call-log read failed on a phone.
class DeviceCallLogSource implements CallLogSource {
  const DeviceCallLogSource({this.channel = const MethodChannel('callsathi/call_log')});

  final MethodChannel channel;

  @override
  Future<List<CallLogEntry>> entriesSince(int watermarkMs) async {
    final rows = await channel.invokeListMethod<Map<Object?, Object?>>('since', {'fromMs': watermarkMs}) ?? const [];
    final out = <CallLogEntry>[];
    for (final r in rows) {
      final ts = (r['date'] as num?)?.toInt();
      final e164 = toE164(r['number'] as String?);
      final direction = _direction((r['type'] as num?)?.toInt());
      if (ts == null || ts <= watermarkMs || e164 == null || direction == null) continue;
      final name = r['name'] as String?;
      out.add(
        CallLogEntry(
          e164: e164,
          direction: direction,
          startedAtMs: ts,
          durationS: (r['duration'] as num?)?.toInt() ?? 0,
          cachedName: (name == null || name.trim().isEmpty) ? null : name,
        ),
      );
    }
    out.sort((a, b) => a.startedAtMs.compareTo(b.startedAtMs));
    return out;
  }

  /// CallLog.Calls.TYPE. 100 and 101 are the Wi-Fi outgoing and incoming codes
  /// some phones use. Voicemail (4), blocked (6) and unknown types are skipped.
  static CallDirection? _direction(int? type) => switch (type) {
    1 || 7 || 101 => CallDirection.incoming, // incoming, answered on another device, Wi-Fi in
    2 || 100 => CallDirection.outgoing, // outgoing, Wi-Fi out
    3 || 5 => CallDirection.missed, // missed, rejected
    _ => null,
  };
}
