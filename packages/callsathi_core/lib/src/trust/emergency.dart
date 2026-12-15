/// The Emergency-contact alert (FINAL_PLAN 2.2): one SMS per call after
/// Likely scam has held for 5 s. No cancel. An `unknown` result is logged
/// "Delivery unknown" and never resent.
library;

import 'dart:async';

import 'package:meta/meta.dart';

import '../dto/enums.dart';
import '../ports/ports.dart';

@immutable
class EmergencyAlert {
  const EmergencyAlert({required this.toE164, required this.body, required this.atMs, this.result});

  final String toE164;
  final String body;
  final int atMs;

  /// null while the send is in progress (or when no gateway was given).
  final SmsSendResult? result;

  EmergencyAlert withResult(SmsSendResult r) => EmergencyAlert(toE164: toE164, body: body, atMs: atMs, result: r);
}

class EmergencyAlerter {
  EmergencyAlerter({
    required this.clock,
    required this.userName,
    this.contactE164,
    this.otherPartyNumber,
    this.gateway,
    this.log = const NullLog(),
  });

  static const holdMs = 5000;
  static const _tag = 'emergency';

  final Clock clock;
  final String userName;
  final String? contactE164;
  final String? otherPartyNumber;
  final SmsGateway? gateway;
  final Log log;
  final _alerts = StreamController<EmergencyAlert>.broadcast();

  int? _likelySinceMs;
  bool _attempted = false;
  bool _callActive = true;

  /// The request, then (if a gateway was given) the same alert with its result.
  Stream<EmergencyAlert> get alerts => _alerts.stream;
  bool get attempted => _attempted;

  static String message({required String userName, required String topReason, required String? number}) =>
      'CallSathi: $userName is on a call that looks like a scam ($topReason) with ${number ?? 'a hidden number'}. '
      'Please call them now.';

  /// Report the current level and its top reason (on every change and tick).
  void update(TrustLevel level, String? topReason) {
    final now = clock.nowMs();
    if (level != TrustLevel.likelyScam || !_callActive) {
      _likelySinceMs = null;
      return;
    }
    _likelySinceMs ??= now;
    if (_attempted || contactE164 == null || now - _likelySinceMs! < holdMs) return;
    _attempted = true; // before any await: once per call, never resent
    final alert = EmergencyAlert(
      toE164: contactE164!,
      body: message(
        userName: userName,
        topReason: _lowerFirst(topReason ?? 'strong scam signs'),
        number: otherPartyNumber,
      ),
      atMs: now,
    );
    _alerts.add(alert);
    final g = gateway;
    if (g != null) unawaited(_send(g, alert));
  }

  Future<void> _send(SmsGateway g, EmergencyAlert alert) async {
    SmsSendResult r;
    try {
      r = await g.send(alert.toE164, alert.body);
    } catch (e) {
      r = SmsSendResult.unknown;
    }
    switch (r) {
      case SmsSendResult.sent:
        log.log(_tag, LogLevel.info, 'Alert sent');
      case SmsSendResult.failed:
        log.log(_tag, LogLevel.warn, 'Alert failed');
      case SmsSendResult.unknown:
        log.log(_tag, LogLevel.warn, 'Delivery unknown');
    }
    if (!_alerts.isClosed) _alerts.add(alert.withResult(r));
  }

  void endCall() {
    _callActive = false;
    _likelySinceMs = null;
  }

  Future<void> close() => _alerts.close();

  static String _lowerFirst(String s) {
    if (s.length < 2) return s;
    final second = s[1];
    return second.toLowerCase() == second && second.toUpperCase() != second ? s[0].toLowerCase() + s.substring(1) : s;
  }
}
