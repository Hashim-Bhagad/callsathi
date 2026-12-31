import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';

/// [SmsGateway] over Android's `SmsManager` via CallSathi's own
/// `callsathi/sms_send` channel (`SmsBridge.kt`), which needs only `SEND_SMS`.
///
/// Used only for the Emergency-contact alert. Anything we cannot confirm is
/// [SmsSendResult.unknown], which the core logs as "Delivery unknown" and
/// never resends.
///
/// Why not `another_telephony` or `Permission.sms`: both require `READ_SMS`
/// and `RECEIVE_SMS` alongside `SEND_SMS`, so a User who skipped Read SMS (the
/// OTP shield) and allowed only Send SMS could never send an Emergency alert.
class TelephonySmsGateway implements SmsGateway {
  const TelephonySmsGateway({
    this.channel = defaultChannel,
    this.sentTimeout = const Duration(seconds: 30),
    this.invokeTimeout = const Duration(seconds: 10),
    this.log = const NullLog(),
  });

  static const defaultChannel = MethodChannel('callsathi/sms_send');

  final MethodChannel channel;
  final Duration sentTimeout;
  final Duration invokeTimeout;
  final Log log;
  static const _tag = 'SmsGateway';

  Future<bool> _canSend() async =>
      (await channel.invokeMethod<bool>('canSend').timeout(invokeTimeout)) == true;

  @override
  Future<SmsSendResult> send(String toE164, String body) async {
    try {
      if (!await _canSend()) {
        log.log(_tag, LogLevel.warn, 'SMS permission missing. Alert not sent.');
        return SmsSendResult.failed;
      }
    } on Exception {
      return SmsSendResult.failed;
    }
    try {
      final outcome = await channel
          .invokeMethod<String>('send', {
            'to': toE164,
            'body': body,
            'timeoutMs': sentTimeout.inMilliseconds,
          })
          .timeout(sentTimeout + invokeTimeout);
      return switch (outcome) {
        'sent' => SmsSendResult.sent,
        'failed' => SmsSendResult.failed,
        _ => SmsSendResult.unknown,
      };
    } on PlatformException catch (e) {
      if (e.code == 'PERMISSION') {
        log.log(_tag, LogLevel.warn, 'SMS permission missing. Alert not sent.');
      }
      return SmsSendResult.failed;
    } on MissingPluginException {
      return SmsSendResult.failed;
    } on TimeoutException {
      // The channel never answered. It may still have sent: never resend.
      log.log(_tag, LogLevel.warn, 'SMS send did not answer');
      return SmsSendResult.unknown;
    }
  }
}
