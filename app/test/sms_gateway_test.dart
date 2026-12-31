import 'dart:async';
import 'dart:io';

import 'package:callsathi/platform/adapters/sms_gateway.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:callsathi_core/trust.dart' show EmergencyAlerter;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const smsSendChannel = MethodChannel('callsathi/sms_send');
  const permissionChannel = MethodChannel('flutter.baseflow.com/permissions/methods');
  const legacyTelephonyChannel = MethodChannel('plugins.shounakmulay.com/foreground_sms_channel');

  tearDown(() {
    messenger.setMockMethodCallHandler(smsSendChannel, null);
    messenger.setMockMethodCallHandler(permissionChannel, null);
    messenger.setMockMethodCallHandler(legacyTelephonyChannel, null);
  });

  test('sends Emergency SMS with SEND_SMS alone even when Permission.sms group is denied', () async {
    var askedPermissionGroup = false;
    var calledLegacyPlugin = false;
    final nativeCalls = <(String, Object?)>[];

    // Simulate SEND_SMS granted while READ_SMS/RECEIVE_SMS are denied:
    // permission_handler reports Permission.sms as denied (0) because the group
    // requires all declared SMS permissions.
    messenger.setMockMethodCallHandler(permissionChannel, (call) async {
      askedPermissionGroup = true;
      return 0;
    });
    messenger.setMockMethodCallHandler(legacyTelephonyChannel, (call) async {
      calledLegacyPlugin = true;
      return null;
    });
    messenger.setMockMethodCallHandler(smsSendChannel, (call) async {
      nativeCalls.add((call.method, call.arguments));
      return switch (call.method) {
        'canSend' => true,
        'send' => 'sent',
        _ => null,
      };
    });

    final gateway = TelephonySmsGateway();
    final body = EmergencyAlerter.message(userName: 'Asha', topReason: 'asked for your OTP', number: '+919812345678');
    final result = await gateway.send('+919800000001', body);

    expect(result, SmsSendResult.sent);
    expect(askedPermissionGroup, isFalse, reason: 'must check SEND_SMS alone, not the full SMS permission group');
    expect(calledLegacyPlugin, isFalse, reason: 'must send via native SmsManager channel, not another_telephony');
    expect(nativeCalls.map((c) => c.$1).toList(), ['canSend', 'send']);
    expect(nativeCalls.last.$2, {
      'to': '+919800000001',
      'body': body,
      'timeoutMs': 30000,
    });
  });

  test('maps native outcomes honestly', () async {
    String nextOutcome = 'sent';
    messenger.setMockMethodCallHandler(smsSendChannel, (call) async {
      if (call.method == 'canSend') return true;
      if (call.method == 'send') return nextOutcome;
      return null;
    });

    final gateway = TelephonySmsGateway();
    final hindi = EmergencyAlerter.message(userName: 'राज', topReason: 'asked for your OTP', number: null);
    expect(await gateway.send('+919800000001', hindi), SmsSendResult.sent);

    nextOutcome = 'failed';
    expect(await gateway.send('+919800000001', 'short'), SmsSendResult.failed);

    nextOutcome = 'unknown';
    expect(await gateway.send('+919800000001', 'short'), SmsSendResult.unknown);

    nextOutcome = 'unexpected';
    expect(await gateway.send('+919800000001', 'short'), SmsSendResult.unknown);
  });

  test('fails without sending when SEND_SMS is denied or revoked mid-flight', () async {
    var sendCalled = false;
    messenger.setMockMethodCallHandler(smsSendChannel, (call) async {
      if (call.method == 'canSend') return false;
      sendCalled = true;
      return 'sent';
    });

    final log = MemoryLog();
    final gateway = TelephonySmsGateway(log: log);
    expect(await gateway.send('+919800000001', 'hi'), SmsSendResult.failed);
    expect(sendCalled, isFalse);
    expect(log.lines.single, contains('warn: SMS permission missing'));

    // Revoked between canSend and send:
    messenger.setMockMethodCallHandler(smsSendChannel, (call) async {
      if (call.method == 'canSend') return true;
      throw PlatformException(code: 'PERMISSION', message: 'SEND_SMS is not granted');
    });
    final log2 = MemoryLog();
    expect(await TelephonySmsGateway(log: log2).send('+919800000001', 'hi'), SmsSendResult.failed);
    expect(log2.lines.single, contains('warn: SMS permission missing'));
  });

  test('maps native send errors to failed and a hung channel to unknown', () async {
    messenger.setMockMethodCallHandler(smsSendChannel, (call) async {
      if (call.method == 'canSend') return true;
      throw PlatformException(code: 'SEND_FAILED', message: 'SecurityException');
    });
    expect(await TelephonySmsGateway().send('+919800000001', 'hi'), SmsSendResult.failed);

    // Unattached channel (MissingPluginException):
    messenger.setMockMethodCallHandler(smsSendChannel, null);
    expect(await TelephonySmsGateway().send('+919800000001', 'hi'), SmsSendResult.failed);

    // Hung channel never answers: returns unknown, never hangs.
    messenger.setMockMethodCallHandler(smsSendChannel, (call) {
      if (call.method == 'canSend') return Future.value(true);
      return Completer<String>().future;
    });
    final log = MemoryLog();
    final result = await TelephonySmsGateway(
      sentTimeout: const Duration(milliseconds: 15),
      invokeTimeout: const Duration(milliseconds: 15),
      log: log,
    ).send('+919800000001', 'hi').timeout(const Duration(seconds: 2));
    expect(result, SmsSendResult.unknown);
    expect(log.lines.single, contains('warn: SMS send did not answer'));
  });

  test('SmsBridge checks SEND_SMS alone and uses explicit immutable PendingIntents', () {
    final kt = File('android/app/src/main/kotlin/com/callsathi/app/sms/SmsBridge.kt').readAsStringSync();
    expect(kt, contains('const val SEND_CHANNEL = "callsathi/sms_send"'));
    expect(kt, contains('Manifest.permission.SEND_SMS'));
    expect(kt, isNot(contains('Manifest.permission.READ_SMS')));
    expect(kt, isNot(contains('Manifest.permission.RECEIVE_SMS')));
    expect(kt, contains('ContextCompat.RECEIVER_NOT_EXPORTED'));
    expect(kt, contains('PendingIntent.FLAG_IMMUTABLE'));
    expect(kt, contains('.setPackage(app.packageName)'));
    expect(kt, contains('sendMultipartTextMessage'));
    expect(kt, contains('sendTextMessage'));
    expect(kt, contains('Activity.RESULT_OK'));
  });
}
