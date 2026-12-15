import 'package:callsathi/platform/accessibility_channel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The accessibility row reads CallSathi's own service (callsathi/accessibility),
/// not flutter_accessibility_service's, which crashed the app at boot.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('callsathi/accessibility');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <String>[];
  var enabled = false;

  setUp(() {
    calls.clear();
    enabled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'isEnabled' => enabled,
        'openSettings' => true,
        _ => null,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('reads the service state and opens Settings', () async {
    expect(await AccessibilityChannel.isEnabled(), isFalse);
    await AccessibilityChannel.openSettings();
    enabled = true; // the User turned it on and came back
    expect(await AccessibilityChannel.isEnabled(), isTrue);
    expect(calls, ['isEnabled', 'openSettings', 'isEnabled']);
  });

  test('no channel (not Android): off, and opening Settings does nothing', () async {
    messenger.setMockMethodCallHandler(channel, null);
    expect(await AccessibilityChannel.isEnabled(), isFalse);
    await AccessibilityChannel.openSettings();
  });
}
