import 'dart:async';

import 'package:another_telephony/telephony.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';

/// [SmsGateway] over another_telephony (SmsManager). Used only for the
/// Emergency-contact alert. Anything we cannot confirm is
/// [SmsSendResult.unknown], which the core logs as "Delivery unknown" and
/// never resends.
class TelephonySmsGateway implements SmsGateway {
  TelephonySmsGateway({Telephony? telephony, this.sentTimeout = const Duration(seconds: 30)})
    : _telephony = telephony ?? Telephony.instance;

  final Telephony _telephony;
  final Duration sentTimeout;

  @override
  Future<SmsSendResult> send(String toE164, String body) async {
    final sent = Completer<SmsSendResult>();
    try {
      await _telephony.sendSms(
        to: toE164,
        message: body,
        isMultipart: body.length > 160,
        statusListener: (status) {
          // another_telephony fires SENT for every outcome of the radio send
          // (it does not pass the result code), so only a delivery report
          // proves the SMS arrived. Without one the result stays unknown.
          if (!sent.isCompleted && status == SendStatus.DELIVERED) {
            sent.complete(SmsSendResult.sent);
          }
        },
      );
    } on PlatformException {
      return SmsSendResult.failed;
    } on MissingPluginException {
      return SmsSendResult.failed;
    }
    // No delivery report in time is "unknown", never "failed": a resend
    // could double-alert the Emergency contact.
    return sent.future.timeout(sentTimeout, onTimeout: () => SmsSendResult.unknown);
  }
}
