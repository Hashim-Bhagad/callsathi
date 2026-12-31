/// "Call back on the saved number": the safe step for a payment-change
/// warning, or a voice that may not be the Saved contact's.
///
/// The User taps it during the call. CallSathi never dials and never ends
/// the call: once the User hangs up, the dialer opens with the saved number
/// (a Saved contact), or the contact picker opens so the User chooses a
/// number they already trust (anyone else). The User presses call.
library;

import 'dart:async';

import 'package:android_intent_plus/android_intent.dart';
import 'package:android_intent_plus/flag.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../platform/phone_numbers.dart' show dialForm;

/// What happens once the call is over.
sealed class CallBackStep {
  const CallBackStep();
}

/// Open the dialer with this saved number filled in.
final class DialSaved extends CallBackStep {
  const DialSaved(this.e164);
  final String e164;

  @override
  bool operator ==(Object other) => other is DialSaved && other.e164 == e164;

  @override
  int get hashCode => e164.hashCode;
}

/// Open the contact picker: the User picks a number they already trust.
final class PickTrusted extends CallBackStep {
  const PickTrusted();

  @override
  bool operator ==(Object other) => other is PickTrusted;

  @override
  int get hashCode => 0;
}

/// The app route that opens the contact picker, then the dialer.
const callBackPickRoute = '/call-back';

class CallBackTrusted {
  CallBackTrusted({
    required this.contacts,
    Future<void> Function(String e164)? dial,
    Future<void> Function()? pick,
    this.log = const NullLog(),
  }) : _dial = dial ?? openDialer,
       _pick = pick ?? _openPicker;

  final ContactsSource contacts;
  final Log log;
  final Future<void> Function(String e164) _dial;
  final Future<void> Function() _pick;

  static const _tag = 'CallBack';

  String? _e164;
  bool _inCall = false;
  bool _offHook = false;
  CallBackStep? _pending;

  /// The step waiting for hang-up (tests).
  CallBackStep? get pending => _pending;

  /// The saved number when the caller is a Saved contact, else the picker.
  /// A contact's number that matches the call is the one to use; it is the
  /// number as saved in the address book.
  static CallBackStep choose(SavedContactInfo? contact, String? callE164) {
    if (contact == null || contact.numbersE164.isEmpty) return const PickTrusted();
    final n = contact.numbersE164.contains(callE164) ? callE164! : contact.numbersE164.first;
    return DialSaved(n);
  }

  void onCallEvent(CallEvent e) {
    switch (e.kind) {
      // Off hook, this is another caller waiting, or the number of this call
      // arriving late. What the User asked for still stands.
      case CallEventKind.detected when _offHook:
        _e164 ??= e.e164;
      case CallEventKind.detected:
        _e164 = e.e164;
        _inCall = true;
        _pending = null;
      case CallEventKind.offHook:
        _inCall = _offHook = true;
      case CallEventKind.hungUp:
        _inCall = _offHook = false;
        final step = _pending;
        _pending = null;
        if (step != null) unawaited(_run(step));
      default:
    }
  }

  /// The User tapped the button. Runs after the call ends, or now if it
  /// already has.
  Future<void> request() async {
    SavedContactInfo? contact;
    final e164 = _e164;
    if (e164 != null) {
      try {
        contact = await contacts.lookupByNumber(e164);
      } on Object catch (e) {
        log.log(_tag, LogLevel.warn, 'contact lookup failed: ${e.runtimeType}');
      }
    }
    final step = choose(contact, e164);
    log.log(_tag, LogLevel.info, 'call back requested: ${step is DialSaved ? 'saved number' : 'picker'}');
    if (_inCall) {
      _pending = step;
    } else {
      await _run(step);
    }
  }

  Future<void> _run(CallBackStep step) async {
    try {
      switch (step) {
        case DialSaved(:final e164):
          await _dial(e164);
        case PickTrusted():
          await _pick();
      }
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'call back could not open: ${e.runtimeType}');
    }
  }

  /// ACTION_DIAL, never ACTION_CALL: the number is filled in and the User
  /// presses call. From the Guard's engine, so a new task.
  static Future<void> openDialer(String e164) => AndroidIntent(
    action: 'android.intent.action.DIAL',
    data: Uri(scheme: 'tel', path: dialForm(e164)).toString(),
    flags: const [Flag.FLAG_ACTIVITY_NEW_TASK],
  ).launch();

  /// The picker needs an Activity for its result: the app opens it.
  static Future<void> _openPicker() async => FlutterForegroundTask.launchApp(callBackPickRoute);
}
