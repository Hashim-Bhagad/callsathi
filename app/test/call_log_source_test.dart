import 'package:callsathi/platform/adapters/call_log_source.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The call-log adapter reads the app's own `callsathi/call_log` channel
/// (READ_CALL_LOG only). The call_log plugin needed WRITE_CALL_LOG, which
/// CallSathi never holds, so every read failed on a phone.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('callsathi/call_log');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Map<String, Object?> row(String? number, int type, int date, {int duration = 30, String? name}) =>
      {'number': number, 'type': type, 'date': date, 'duration': duration, 'name': name};

  test('maps rows to E.164 entries, newest last, and asks only for rows after the watermark', () async {
    Object? asked;
    messenger.setMockMethodCallHandler(channel, (call) async {
      asked = call.arguments;
      return [
        row('098765 43210', 2, 3000, duration: 75, name: 'Raju'),
        row('+91 90045 21132', 3, 2000, duration: 0, name: '  '),
        row('9876543210', 1, 1000), // at the watermark: already seen
        row('AX-HDFCBK', 1, 4000), // sender id, not a number
        row('9123456789', 4, 5000), // voicemail
        row('9123456789', 6, 6000), // blocked
        row(null, 1, 7000),
        row('9123456789', 101, 8000), // Wi-Fi incoming
        row('9123456789', 100, 9000), // Wi-Fi outgoing
        row('9123456789', 5, 10000), // rejected
        row('9123456789', 7, 11000), // answered on another device
      ];
    });

    final entries = await const DeviceCallLogSource().entriesSince(1000);

    expect(asked, {'fromMs': 1000});
    expect(entries.map((e) => (e.e164, e.direction, e.startedAtMs, e.durationS)).toList(), [
      ('+919004521132', CallDirection.missed, 2000, 0),
      ('+919876543210', CallDirection.outgoing, 3000, 75),
      ('+919123456789', CallDirection.incoming, 8000, 30),
      ('+919123456789', CallDirection.outgoing, 9000, 30),
      ('+919123456789', CallDirection.missed, 10000, 30),
      ('+919123456789', CallDirection.incoming, 11000, 30),
    ]);
    expect(entries.first.cachedName, isNull, reason: 'a blank cached name is no name');
    expect(entries[1].cachedName, 'Raju');
  });

  test('no rows and a refused read', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => null);
    expect(await const DeviceCallLogSource().entriesSince(0), isEmpty);

    messenger.setMockMethodCallHandler(channel, (call) async => throw PlatformException(code: 'PERMISSION'));
    // The brain catches this and retries on the next reconcile.
    expect(const DeviceCallLogSource().entriesSince(0), throwsA(isA<PlatformException>()));
  });
}
