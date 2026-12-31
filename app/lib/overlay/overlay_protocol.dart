/// Messages between the Guard (brain) and the overlay engine.
///
/// Guard -> overlay: over an [IsolateNameServer] port named [overlayPortName],
/// falling back to `FlutterOverlayWindow.shareData` when the port is not
/// registered. The accessibility renderer instead supplies its own SendPort
/// with `ready`. Frames are plain JSON maps, never PCM or a database handle.
///
/// Overlay -> Guard: over the Guard's port named [guardPortName]
/// (`{type: 'overlayAction', action: ..., data: {...}}`).
library;

const overlayPortName = 'callsathi.overlay';
const guardPortName = 'callsathi.guard';

abstract final class OverlayMsg {
  static const type = 'type';

  /// `{type: 'view', view: LiveCallView.toJson(), token, challengeId,
  /// pitchMode, helpOffer, voiceOnly}`
  static const view = 'view';

  /// `{type: 'otpShield', shieldId: int}`: full screen "Do not read this
  /// code out." The id comes back with `otpShieldDismissed`.
  static const otpShield = 'otpShield';
  static const shieldId = 'shieldId';

  /// `{type: 'dismiss'}`: the window closes; clear everything.
  static const dismiss = 'dismiss';

  /// `{type: 'callEnded'}`: the call's view goes, an OTP shield stays.
  static const callEnded = 'callEnded';

  /// Overlay -> Guard: `{type: 'overlayAction', action: <name>, data: {...}}`.
  static const overlayAction = 'overlayAction';

  /// Guard -> overlay: `{type: 'quickAnswer', token, answer: QuickAnswerView.toJson()}`.
  static const quickAnswer = 'quickAnswer';

  /// Guard -> overlay: `{type: 'assist', token, assist: LiveAssist.toJson()}`.
  /// The automatic Quick answer slot (a local answer or "Look this up?"), its
  /// clear, and the verified changed quote (callsathi_core brain/assist.dart).
  static const assist = 'assist';
}

/// Pitch mode "Quick answer" (FINAL_PLAN 2.2): what the overlay shows after
/// the User taps it. The Guard runs Ask on the caller's latest words, bound to
/// their Person, within 5 s.
enum QuickAnswerState { working, answered, notFound, unavailable }

class QuickAnswerView {
  const QuickAnswerView(this.state, {this.text, this.source});
  final QuickAnswerState state;

  /// The answer (answered) in plain words, no citation markers.
  final String? text;

  /// Where it came from, e.g. "Ramesh · 3 Dec · 02:14" or a Note name.
  final String? source;

  Map<String, Object?> toJson() => {'state': state.name, 'text': ?text, 'source': ?source};

  static QuickAnswerView? fromJson(Object? j) {
    if (j is! Map) return null;
    final state = QuickAnswerState.values.where((s) => s.name == j['state']).firstOrNull;
    if (state == null) return null;
    return QuickAnswerView(state, text: j['text'] as String?, source: j['source'] as String?);
  }
}

/// Action names the overlay sends back (the brain decides what they mean).
abstract final class OverlayActions {
  /// Sent once the overlay engine listens; the Guard resends the newest frame.
  static const ready = 'ready';
  static const otpShieldDismissed = 'otpShieldDismissed'; // data: {shieldId: int}
  static const livenessResult = 'livenessResult'; // data: {passed: bool}
  static const startLiveCheck = 'startLiveCheck';
  static const checkWhatTheyAreSaying = 'checkWhatTheyAreSaying'; // ADR-0007

  /// "Do this on every call with Ramesh": the User's standing yes for this
  /// Saved contact, offered only after a tap on [checkWhatTheyAreSaying].
  static const helpEveryCall = 'helpEveryCall'; // ADR-0007
  static const startLiveness = 'startLiveness';
  static const expanded = 'expanded'; // data: {expanded: bool}
  static const saveChip = 'saveChip'; // data: {chipId: String}

  /// Caller brief "Ask about this Person": the Guard opens the app at Ask
  /// bound to that Person. data: {personId: int}
  static const askAboutPerson = 'askAboutPerson';

  /// "See that call" under a past price: the Guard opens the app at that Call
  /// and moment, without playing it. data: {callId: int, atMs: int}
  static const openCall = 'openCall';

  /// Pitch mode: answer what the caller just asked from Memory (5 s).
  static const quickAnswer = 'quickAnswer';

  /// "Call back on the saved number" on a payment-change warning: after the
  /// User hangs up, the Guard opens the dialer with the saved number or the
  /// contact picker. Never dials, never ends the call.
  static const callBackTrusted = 'callBackTrusted';
  /// "Look this up" on a research suggestion in the Quick answer slot. The
  /// Guard hands the suggestion to the app's Research form. data: {id: String}
  static const research = 'research';
}
