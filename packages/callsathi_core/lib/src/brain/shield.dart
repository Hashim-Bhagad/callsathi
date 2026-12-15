/// OTP shield eligibility across calls (BRAIN_DESIGN 4.1): small expiring
/// windows independent of the current session, so a new call never erases
/// a previous call's window that still qualifies.
library;

import 'dart:collection';

import '../dto/enums.dart';
import '../trust/otp_shield.dart';

class ShieldWindow {
  const ShieldWindow({
    required this.call, required this.endedElapsed,
    required this.startedAtMs,
    required this.endedAtMs,
    required this.unsaved,
    required this.risky,
  });

  final ({int id, int rev}) call;
  final int endedElapsed;

  /// OFFHOOK time (wall clock, as the SMS receipt time is).
  final int startedAtMs;
  final int endedAtMs;
  final bool unsaved;

  /// Ended at Be careful or Likely scam.
  final bool risky;

  OtpShieldDecision decide(SmsSignal sms) => OtpShield.decideSignal(
        sms: sms,
        callStartedAtMs: startedAtMs,
        callEndedAtMs: endedAtMs,
        level: risky ? TrustLevel.beCareful : TrustLevel.looksReal,
        party: unsaved ? PartyKind.unsavedPerson : PartyKind.savedContact,
      );
}

class ShieldWindows {
  static const maxRemembered = 256;

  final List<ShieldWindow> _windows = [];
  final LinkedHashSet<String> _seen = LinkedHashSet();

  List<ShieldWindow> get windows => List.unmodifiable(_windows);

  void add(ShieldWindow w) {
    _windows.removeWhere((x) => x.call == w.call);
    _windows.add(w);
  }

  void removeWhere(bool Function(ShieldWindow) test) => _windows.removeWhere(test);

  /// Drops windows whose 120 s have passed at monotonic time [nowMs].
  void prune(int nowMs) => _windows.removeWhere((w) => nowMs - w.endedElapsed >= OtpShield.afterCallMs);

  /// True the first time [eventId] is seen (repeated deliveries are ignored).
  bool firstSighting(String eventId) {
    if (!_seen.add(eventId)) return false;
    while (_seen.length > maxRemembered) {
      _seen.remove(_seen.first);
    }
    return true;
  }
}
