import 'dart:async';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:phone_state/phone_state.dart';

import '../platform/phone_numbers.dart';
import '../platform/screening_channel.dart';

/// phone_state 4.0.1 emits TelephonyManager.callState (aggregate across
/// SIMs) on subscription, then individual PHONE_STATE broadcasts. Re-check
/// the aggregate on an IDLE edge before ending the session. Only this
/// detector listens to PhoneState.stream in the Guard engine.
class CallDetector {
  CallDetector({Stream<CallEvent>? screening, Stream<PhoneState>? phoneState, this.clock = const SystemClock()})
    : _screening = screening ?? ScreeningChannel.events(),
      _phoneState = phoneState ?? PhoneState.stream;

  final Stream<CallEvent> _screening;
  final Stream<PhoneState> _phoneState;
  final Clock clock;
  final _out = StreamController<CallEvent>();
  StreamSubscription<CallEvent>? _screenSub;
  StreamSubscription<PhoneState>? _phoneSub;
  bool _stopped = false;
  bool _offHook = false;
  bool _rang = false;
  String? _number;
  int? _lastIdle;
  Timer? _timeout;

  /// Single subscription buffers edges during Private gate / Memory startup.
  Stream<CallEvent> get events => _out.stream;

  Future<PhoneSnapshot?> start() {
    final initial = Completer<PhoneSnapshot?>();
    // The native bridge may replay the last screening event on attach.
    // Calls already in progress at boot are handled by the snapshot.
    final listeningSince = clock.nowMs();
    _screenSub = _screening.listen((event) {
      if (event.tsMs < (_lastIdle ?? listeningSince)) return;
      _number = event.e164;
      _out.add(event);
    }, onError: (_) {});
    _listen(initial: initial);
    return initial.future;
  }

  void _listen({Completer<PhoneSnapshot?>? initial, int? idleAt}) {
    var awaitingSnapshot = true;
    void snapshot(PhoneStateStatus status) {
      awaitingSnapshot = false;
      _timeout?.cancel();
      // Stamped now: CallBrain starts the restored call here, so a hang-up
      // buffered while Memory opens is not older than the call (H1).
      final at = clock.nowMs();
      final state = switch (status) {
        PhoneStateStatus.CALL_INCOMING => PhoneSnapshot(offHook: false, ringing: true, atMs: at),
        PhoneStateStatus.CALL_STARTED || PhoneStateStatus.CALL_OUTGOING => PhoneSnapshot(offHook: true, atMs: at),
        PhoneStateStatus.CALL_ENDED => PhoneSnapshot.idle,
        PhoneStateStatus.NOTHING => null,
      };
      if (initial != null) {
        initial.complete(state);
      } else if (idleAt != null) {
        if (state?.active == true) {
          // Another line is busy. Its identity cannot be established from
          // this snapshot. Suspend checks until the whole phone is idle.
          _ring(null, clock.nowMs());
        } else {
          _idle(idleAt);
        }
      }
    }

    // Without READ_PHONE_STATE the plugin may omit its initial reading.
    _timeout = Timer(const Duration(seconds: 1), () => snapshot(PhoneStateStatus.NOTHING));
    _phoneSub = _phoneState.listen(
      (s) {
        if (awaitingSnapshot) {
          snapshot(s.status);
          if (s.number == null) return;
        }
        _onPhoneState(s);
      },
      onError: (_) {
        if (awaitingSnapshot) snapshot(PhoneStateStatus.NOTHING);
      },
    );
  }

  Future<void> stop() async {
    _stopped = true;
    _timeout?.cancel();
    await _phoneSub?.cancel();
    await _screenSub?.cancel();
    // A single-subscription controller never completes close() if startup
    // failed before the brain subscribed.
    unawaited(_out.close());
  }

  void _ring(String? number, int now) {
    _rang = true;
    _number = number ?? _number;
    _out.add(CallEvent(kind: CallEventKind.detected, e164: number, direction: CallDirection.incoming, tsMs: now));
  }

  void _onPhoneState(PhoneState s) {
    final now = clock.nowMs();
    final number = toE164(s.number);
    switch (s.status) {
      case PhoneStateStatus.CALL_INCOMING:
        // Even a numberless RINGING may be call waiting or interrupt replay.
        _ring(number, now);
      case PhoneStateStatus.CALL_OUTGOING || PhoneStateStatus.CALL_STARTED:
        // On Android the plugin reports CALL_STARTED for either direction
        // and repeats it once a second with duration updates.
        if (number != null && number != _number) {
          _number = number;
          _out.add(
            CallEvent.detected(
              e164: number,
              tsMs: now,
              source: CallEventSource.phoneState,
              direction: _rang ? CallDirection.incoming : CallDirection.outgoing,
            ),
          );
        }
        if (_offHook) return;
        _offHook = true;
        _out.add(CallEvent.offHook(tsMs: now));
      case PhoneStateStatus.CALL_ENDED:
        unawaited(_confirmIdle(now));
      case PhoneStateStatus.NOTHING:
        break;
    }
  }

  Future<void> _confirmIdle(int at) async {
    await _phoneSub?.cancel();
    if (!_stopped) _listen(idleAt: at);
  }

  void _idle(int at) {
    _offHook = false;
    _rang = false;
    _number = null;
    _lastIdle = at;
    _out.add(CallEvent.hungUp(tsMs: at));
  }
}
