import 'dart:async';

import 'package:another_telephony/telephony.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

/// Sends one SMS. [onStatus] gets the radio's SENT and DELIVERED reports.
typedef SmsSender = Future<void> Function({
  required String to,
  required String body,
  required bool multipart,
  required void Function(SendStatus) onStatus,
});

/// [SmsGateway] over another_telephony (SmsManager). Used only for the
/// Emergency-contact alert. Anything we cannot confirm is
/// [SmsSendResult.unknown], which the core logs as "Delivery unknown" and
/// never resends.
///
/// H2:
/// - The part count comes from the real encoding (GSM-7 160/153, UCS-2
///   70/67), so a Hindi name or a "₹" sends as several parts instead of
///   failing as one.
/// - another_telephony checks READ_SMS, RECEIVE_SMS and SEND_SMS, and in the
///   Guard (no Activity) it never answers when one is missing. So the same
///   check runs here first (a missing one is [SmsSendResult.failed]), and the
///   call itself has a time limit.
class TelephonySmsGateway implements SmsGateway {
  TelephonySmsGateway({
    Telephony? telephony,
    SmsSender? sender,
    Future<bool> Function()? permitted,
    this.sentTimeout = const Duration(seconds: 30),
    this.invokeTimeout = const Duration(seconds: 10),
    this.log = const NullLog(),
  }) : _sender = sender ?? _telephonySender(telephony ?? Telephony.instance),
       _permitted = permitted ?? (() => Permission.sms.isGranted);

  final SmsSender _sender;
  final Future<bool> Function() _permitted;
  final Duration sentTimeout;
  final Duration invokeTimeout;
  final Log log;
  static const _tag = 'SmsGateway';

  static SmsSender _telephonySender(Telephony telephony) =>
      ({required to, required body, required multipart, required onStatus}) =>
          telephony.sendSms(to: to, message: body, isMultipart: multipart, statusListener: onStatus);

  @override
  Future<SmsSendResult> send(String toE164, String body) async {
    try {
      if (!await _permitted()) {
        log.log(_tag, LogLevel.warn, 'SMS permission missing. Alert not sent.');
        return SmsSendResult.failed;
      }
    } on Exception {
      return SmsSendResult.failed;
    }
    final sent = Completer<SmsSendResult>();
    try {
      await _sender(
        to: toE164,
        body: body,
        multipart: SmsParts.count(body) > 1,
        onStatus: (status) {
          // another_telephony fires SENT for every outcome of the radio send
          // (it does not pass the result code), so only a delivery report
          // proves the SMS arrived. Without one the result stays unknown.
          if (!sent.isCompleted && status == SendStatus.DELIVERED) {
            sent.complete(SmsSendResult.sent);
          }
        },
      ).timeout(invokeTimeout);
    } on PlatformException {
      return SmsSendResult.failed;
    } on MissingPluginException {
      return SmsSendResult.failed;
    } on TimeoutException {
      // The plugin never answered. It may still have sent: never resend.
      log.log(_tag, LogLevel.warn, 'SMS send did not answer');
      return SmsSendResult.unknown;
    }
    // No delivery report in time is "unknown", never "failed": a resend
    // could double-alert the Emergency contact.
    return sent.future.timeout(sentTimeout, onTimeout: () => SmsSendResult.unknown);
  }
}

/// How many SMS parts a text takes (3GPP TS 23.038), as Android's
/// SmsManager.divideMessage counts them.
abstract final class SmsParts {
  /// GSM-7 default alphabet, one septet each.
  static const _basic =
      '@£\$¥èéùìòÇ\nØø\rÅåΔ_ΦΓΛΩΠΨΣΘΞÆæßÉ !"#¤%&\'()*+,-./0123456789:;<=>?'
      '¡ABCDEFGHIJKLMNOPQRSTUVWXYZÄÖÑÜ§¿abcdefghijklmnopqrstuvwxyzäöñüà';

  /// GSM-7 extension table, two septets each (escape + char).
  static const _extended = '\f^{}\\[~]|€';

  static final Set<int> _basicSet = _basic.runes.toSet();
  static final Set<int> _extendedSet = _extended.runes.toSet();

  /// True when every character fits GSM-7.
  static bool isGsm7(String text) => text.runes.every((r) => _basicSet.contains(r) || _extendedSet.contains(r));

  static int count(String text) {
    if (text.isEmpty) return 1;
    if (isGsm7(text)) {
      var septets = 0;
      for (final r in text.runes) {
        septets += _extendedSet.contains(r) ? 2 : 1;
      }
      return septets <= 160 ? 1 : (septets / 153).ceil();
    }
    // UCS-2 counts UTF-16 code units.
    final units = text.length;
    return units <= 70 ? 1 : (units / 67).ceil();
  }
}
