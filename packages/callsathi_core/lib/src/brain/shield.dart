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
    required this.callStartedAtMs,
    required this.startedAtMs,
    required this.endedAtMs,
    required this.unsaved,
    required this.risky,
  });

  final ({int id, int rev}) call;
  final int endedElapsed;

  /// `call.started_at`, stable across recording picks and call-log reconciliation.
  final int callStartedAtMs;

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

  /// How long an OTP that matched no window is kept for a window added late
  /// (the 2 s and 8 s call-log reads after an earpiece outgoing call), at
  /// monotonic time. In memory only: the signal holds flags and an id (N2).
  static const holdMs = 9000;

  final List<ShieldWindow> _windows = [];
  final LinkedHashSet<String> _seen = LinkedHashSet();
  final List<({SmsSignal sms, int heldAt})> _held = [];

  List<ShieldWindow> get windows => List.unmodifiable(_windows);

  void add(ShieldWindow w) {
    _windows.removeWhere((x) => x.call.id == w.call.id);
    _windows.add(w);
  }

  void removeWhere(bool Function(ShieldWindow) test) => _windows.removeWhere(test);

  /// Drops windows whose 120 s have passed at monotonic time [nowMs].
  void prune(int nowMs) => _windows.removeWhere((w) => nowMs - w.endedElapsed >= OtpShield.afterCallMs);

  /// Keeps [sms], which no window took, for [holdMs] from monotonic [nowMs].
  void hold(SmsSignal sms, int nowMs) {
    _held.removeWhere((h) => nowMs - h.heldAt >= holdMs || h.sms.eventId == sms.eventId);
    _held.add((sms: sms, heldAt: nowMs));
    while (_held.length > maxRemembered) {
      _held.removeAt(0);
    }
  }

  /// The held signals still within [holdMs] at monotonic [nowMs].
  List<SmsSignal> held(int nowMs) {
    _held.removeWhere((h) => nowMs - h.heldAt >= holdMs);
    return [for (final h in _held) h.sms];
  }

  /// A held signal that fired a shield is not tried again.
  void release(SmsSignal sms) => _held.removeWhere((h) => identical(h.sms, sms));

  /// True the first time [eventId] is seen (repeated deliveries are ignored).
  bool firstSighting(String eventId) {
    if (!_seen.add(eventId)) return false;
    while (_seen.length > maxRemembered) {
      _seen.remove(_seen.first);
    }
    return true;
  }
}
