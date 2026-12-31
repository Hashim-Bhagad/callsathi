import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi_core/brain.dart' show LiveAssist, LiveAssistKind, ResearchSuggestion;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver;
import 'package:flutter_overlay_window/flutter_overlay_window.dart';

import 'overlay_protocol.dart';

/// What the overlay shows right now. Everything arrives from the Guard; the
/// overlay engine owns nothing (no database, no PCM).
@immutable
class OverlayFrame {
  const OverlayFrame({
    this.view,
    this.token,
    this.challengeId,
    this.otpShield = false,
    this.expanded = false,
    this.pitchMode = false,
    this.helpOffer = false,
    this.voiceOnly = false,
    this.quickAnswer,
    this.shieldId,
    this.stampVerdict = false,
    this.assist,
    this.changedQuote,
    this.assistSequence = 0,
  });

  final LiveCallView? view;
  final String? token;
  final int? challengeId;

  /// Full screen "Do not read this code out. Banks never ask for it."
  final bool otpShield;
  final bool expanded;

  /// Pitch mode is on, so the card offers Quick answer.
  final bool pitchMode;

  /// The User tapped for live text on this Saved contact's call: the card
  /// offers to do it on every call with them.
  final bool helpOffer;

  /// A Private person's voice-only session: never stream its words.
  final bool voiceOnly;

  /// The latest Quick answer for this call, if the User asked for one.
  final QuickAnswerView? quickAnswer;

  /// Which OTP shield is up, as the Guard numbered it.
  final int? shieldId;

  /// True only on the frame where this call first turned Likely scam: the
  /// card stamps its verdict once. Any later frame drops it, so collapsing
  /// and opening the card again does not replay it.
  final bool stampVerdict;

  /// The automatic item in the Quick answer slot (a local answer or "Look
  /// this up?"), for this call. A tapped Quick answer wins over it.
  final LiveAssist? assist;

  /// The prior quote when the price just said is a verified change.
  final LastQuote? changedQuote;

  /// The tip or answer to show as text while the overlay is collapsed, so
  /// what the earbuds say can always be read too. Null while the card is
  /// open (it shows the same item) and under a warning, as on the card.
  LiveAssist? get caption {
    final a = assist, v = view;
    if (a == null || a.answer == null || v == null || expanded || otpShield) return null;
    if (a.kind != LiveAssistKind.tip && a.kind != LiveAssistKind.answer) return null;
    return v.trust.level.rank < TrustLevel.beCareful.rank ? a : null;
  }

  /// The newest assist sequence applied for this call; older ones are late.
  final int assistSequence;

  /// The same frame with the assist slot or the changed quote replaced.
  OverlayFrame withAssist({
    required int sequence,
    LiveAssist? assist,
    bool keepAssist = false,
    LastQuote? changedQuote,
    bool keepQuote = true,
  }) => OverlayFrame(
    view: view,
    token: token,
    challengeId: challengeId,
    otpShield: otpShield,
    expanded: expanded,
    pitchMode: pitchMode,
    helpOffer: helpOffer,
    voiceOnly: voiceOnly,
    quickAnswer: quickAnswer,
    shieldId: shieldId,
    assist: keepAssist ? this.assist : assist,
    changedQuote: keepQuote ? this.changedQuote : changedQuote,
    assistSequence: sequence,
  );

  OverlayFrame copyWith({
    LiveCallView? view,
    bool? otpShield,
    bool? expanded,
    QuickAnswerView? quickAnswer,
    bool dropQuickAnswer = false,
    int? shieldId,
    bool stampVerdict = false,
  }) => OverlayFrame(
    view: view ?? this.view,
    token: token,
    challengeId: challengeId,
    otpShield: otpShield ?? this.otpShield,
    expanded: expanded ?? this.expanded,
    pitchMode: pitchMode,
    helpOffer: helpOffer,
    voiceOnly: voiceOnly,
    quickAnswer: dropQuickAnswer ? null : quickAnswer ?? this.quickAnswer,
    shieldId: shieldId ?? this.shieldId,
    stampVerdict: stampVerdict,
    assist: assist,
    changedQuote: changedQuote,
    assistSequence: assistSequence,
  );
}

/// Receives frames from the Guard and lets the overlay widgets act.
class OverlayController {
  OverlayController._();

  static const _collapsedW = 260;
  static const _collapsedH = 72;
  static const _expandedH = 440;

  /// The caption's window: as wide as the card, tall enough for two lines,
  /// a detail and a source at the pill's largest text size.
  static const _captionH = 168;

  /// The same for the closing card's title and three lines.
  static const _closingH = 268;

  static int _captionHeight(LiveAssist a) => a.answer!.lines.isEmpty ? _captionH : _closingH;

  /// The height the collapsed window was last given for a caption; null when
  /// it was sized for the pill.
  int? _captionSized;

  /// The collapsed window follows the caption coming and going.
  void _syncCaption() {
    final f = frame.value;
    if (f.expanded || f.otpShield || f.view == null) return;
    final caption = f.caption;
    if ((caption == null ? null : _captionHeight(caption)) != _captionSized) unawaited(_resize());
  }

  /// The expanded card never covers more than this share of the screen; past
  /// it the card scrolls inside its window.
  static const _maxScreenShare = 0.8;

  /// The expanded window's height in dp, as last asked of the plugin (null
  /// while collapsed), and the card's last fitted height for the next expand.
  int? _expandedAt;
  int? _fitted;

  final ValueNotifier<OverlayFrame> frame = ValueNotifier(const OverlayFrame());
  ReceivePort? _port;
  StreamSubscription<dynamic>? _shareSub;

  static OverlayController start({bool accessibility = false}) {
    final c = OverlayController._();
    final port = ReceivePort();
    port.listen(c._onMessage);
    c._port = port;
    if (accessibility) {
      // The plugin's cached engine keeps its name and listener between calls.
      // Send our private return port with ready. The service already sizes in dp.
      c.sendAction(OverlayActions.ready, {'port': port.sendPort});
      return c;
    }
    IsolateNameServer.removePortNameMapping(overlayPortName);
    IsolateNameServer.registerPortWithName(port.sendPort, overlayPortName);
    // Fallback path: FlutterOverlayWindow.shareData from the Guard engine.
    c._shareSub = FlutterOverlayWindow.overlayListener.listen(c._onMessage);
    // flutter_overlay_window 1.0.2 adds the window at showOverlay's size in
    // pixels, not dp (resizeOverlay converts). On a 420 dpi phone the pill
    // came up at 99 x 27 dp, clipped. This engine starts with the app, before
    // any window, and a call's first frame can arrive before its window, so
    // the size is fixed when the window reports its size.
    final watch = _WindowWatch(c._checkWindow);
    WidgetsBinding.instance.addObserver(watch);
    c._watch = watch;
    c._checkWindow();
    c.sendAction(OverlayActions.ready);
    return c;
  }

  _WindowWatch? _watch;

  /// The collapsed pill's window must be [_collapsedW] x [_collapsedH] dp,
  /// and the OTP shield's must fill the screen.
  void _checkWindow() {
    final f = frame.value;
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    if (view == null || view.devicePixelRatio <= 0) return;
    final size = view.physicalSize / view.devicePixelRatio;
    if (size.isEmpty) return; // hidden, or no window yet
    if (f.otpShield) {
      // A window that came up small (a resize sent before it existed) is
      // made full screen once it reports its size.
      if (size.height < _collapsedH * 3) unawaited(_resize(full: true));
      return;
    }
    if (f.expanded) return;
    if (f.caption case final a?) {
      if ((size.height - _captionHeight(a)).abs() > 2) unawaited(_resize());
      return;
    }
    if ((size.width - _collapsedW).abs() > 2 || (size.height - _collapsedH).abs() > 2) unawaited(_resize());
  }

  void _onMessage(dynamic raw) {
    if (raw is! Map) return;
    _apply(raw);
    _syncCaption();
  }

  void _apply(Map<dynamic, dynamic> raw) {
    final msg = raw.cast<String, Object?>();
    switch (msg[OverlayMsg.type]) {
      case OverlayMsg.view:
        final v = msg['view'];
        if (v is Map) {
          try {
            final token = msg['token'] as String?;
            final same = frame.value.token == token;
            // A new call starts collapsed, in a window shown again at the
            // plugin's pixel size; set the dp size (not over the OTP shield).
            if (!same) _fitted = null; // another call's card
            if (!same && !frame.value.otpShield) unawaited(_resize());
            frame.value = OverlayFrame(
              view: LiveCallView.fromJson(v.cast<String, Object?>()),
              token: token,
              challengeId: msg['challengeId'] as int?,
              expanded: same && frame.value.expanded,
              otpShield: frame.value.otpShield,
              pitchMode: msg['pitchMode'] == true,
              helpOffer: msg['helpOffer'] == true,
              voiceOnly: msg['voiceOnly'] == true,
              quickAnswer: same ? frame.value.quickAnswer : null,
              shieldId: frame.value.shieldId,
              assist: same ? frame.value.assist : null,
              changedQuote: same ? frame.value.changedQuote : null,
              assistSequence: same ? frame.value.assistSequence : 0,
            );
            _alertOnScam(token);
          } on Object {
            // A malformed frame is dropped; the next one replaces it.
          }
        }
      case OverlayMsg.otpShield:
        final id = msg[OverlayMsg.shieldId];
        frame.value = frame.value.copyWith(otpShield: true, shieldId: id is int ? id : null);
        unawaited(_resize(full: true));
        // Take key focus while the shield covers the screen, so Back
        // reaches it and dismisses it (H8).
        unawaited(_focus(true));
      case OverlayMsg.callEnded:
        // The call is over; a shield that is up stays until dismissed (H5).
        frame.value = OverlayFrame(otpShield: frame.value.otpShield, shieldId: frame.value.shieldId);
      case OverlayMsg.dismiss:
        frame.value = const OverlayFrame();
        unawaited(_focus(false));
      case OverlayMsg.quickAnswer:
        // Only for the call on screen; a late answer for an ended call is dropped.
        final answer = QuickAnswerView.fromJson(msg['answer']);
        if (answer != null && msg['token'] == frame.value.token && frame.value.token != null) {
          frame.value = frame.value.copyWith(quickAnswer: answer);
        }
      case OverlayMsg.assist:
        _onAssist(msg);
    }
  }

  /// Only for the call on screen, and never an older one than shown.
  void _onAssist(Map<String, Object?> msg) {
    final f = frame.value;
    final a = LiveAssist.fromJson(msg['assist']);
    if (a == null || f.token == null || a.token != f.token || msg['token'] != f.token) return;
    if (a.sequence <= f.assistSequence) return;
    frame.value = switch (a.kind) {
      LiveAssistKind.answer ||
      LiveAssistKind.tip ||
      LiveAssistKind.research => f.withAssist(sequence: a.sequence, assist: a),
      LiveAssistKind.clear => f.withAssist(sequence: a.sequence),
      LiveAssistKind.quote => f.withAssist(
        sequence: a.sequence,
        keepAssist: true,
        keepQuote: false,
        changedQuote: a.changedQuote,
      ),
    };
  }

  /// The User hides the automatic item; the Pitch highlight comes back.
  void dismissAssist() {
    final f = frame.value;
    if (f.assist == null) return;
    frame.value = f.withAssist(sequence: f.assistSequence);
    _syncCaption();
  }

  /// "Look this up": the Guard hands the suggestion to the app's Research form.
  void openResearch(ResearchSuggestion s) {
    final f = frame.value;
    if (f.token == null) return;
    sendAction(OverlayActions.research, {'id': s.id}, f);
    dismissAssist();
  }

  /// The call the Likely scam alert already went off for.
  String? _alerted;

  /// The first time a call turns Likely scam, the card opens by itself, so
  /// the reasons and "Hang up and call back" are in view without a tap, and
  /// stamps its verdict once. The Guard's sink buzzes the phone at the same
  /// moment; that is the one vibration (the widgets add none for it). Once
  /// per call: a User who closes the card again keeps it closed. Not over
  /// the OTP shield.
  void _alertOnScam(String? token) {
    final f = frame.value;
    if (token == null || _alerted == token || f.otpShield || f.view?.trust.level != TrustLevel.likelyScam) return;
    _alerted = token;
    // setExpanded updates the frame before its first await.
    if (!f.expanded) unawaited(setExpanded(true));
    frame.value = frame.value.copyWith(stampVerdict: true);
  }

  /// Pitch mode "Quick answer": shows "working" at once, then the Guard's answer.
  void requestQuickAnswer() {
    final f = frame.value;
    if (f.token == null || f.quickAnswer?.state == QuickAnswerState.working) return;
    frame.value = f.copyWith(quickAnswer: const QuickAnswerView(QuickAnswerState.working));
    sendAction(OverlayActions.quickAnswer, const {}, f);
  }

  /// Pill <-> expanded card. The window resizes; the widgets follow [frame].
  /// Opening the card shows the automatic item of the moment, so a finished
  /// Quick answer from before makes room for it.
  Future<void> setExpanded(bool expanded) async {
    final f = frame.value;
    frame.value = f.copyWith(
      expanded: expanded,
      dropQuickAnswer: expanded && f.assist != null && f.quickAnswer?.state != QuickAnswerState.working,
    );
    await _resize(expanded: expanded);
    sendAction(OverlayActions.expanded, {'expanded': expanded});
  }

  /// The expanded card reports its full height in dp; the window follows it
  /// (a Live check panel or a Quick answer makes the card taller than 440 dp),
  /// up to [_maxScreenShare] of the screen.
  void fitExpanded(double contentDp) {
    final f = frame.value;
    if (!f.expanded || f.otpShield || contentDp <= 0) return;
    final want = contentDp.ceil().clamp(_collapsedH, _maxExpandedH());
    final at = _expandedAt;
    if (at != null && (want - at).abs() <= 4) return;
    _fitted = want;
    unawaited(_resize(expanded: true, height: want));
  }

  int _maxExpandedH() {
    final display = WidgetsBinding.instance.platformDispatcher.implicitView?.display;
    if (display == null || display.devicePixelRatio <= 0 || display.size.isEmpty) return 640;
    return (display.size.height / display.devicePixelRatio * _maxScreenShare).floor();
  }

  /// The large Dismiss button on the OTP shield, or Back.
  Future<void> dismissOtpShield() async {
    final before = frame.value;
    if (!before.otpShield) return; // a second tap or Back while it closes
    final id = before.shieldId;
    frame.value = before.copyWith(otpShield: false);
    unawaited(_focus(false));
    await _resize(expanded: frame.value.expanded);
    // A newer shield arrived while the window resized: leave it up (M4).
    if (frame.value.otpShield) return;
    final delivered = sendAction(OverlayActions.otpShieldDismissed, {OverlayMsg.shieldId: ?id});
    // No Guard to close the window (it stopped without closing it): with no
    // call on screen, close it here, or an empty window would block taps.
    if (!delivered && frame.value.view == null) {
      try {
        await FlutterOverlayWindow.closeOverlay();
      } on Object {
        // Already closed, or the service renderer (its service closes it).
      }
    }
  }

  /// Overlay -> Guard. The brain decides what each action means. False when
  /// no Guard is listening.
  bool sendAction(String action, [Map<String, Object?> data = const {}, OverlayFrame? origin]) {
    final port = IsolateNameServer.lookupPortByName(guardPortName);
    if (port == null) return false;
    port.send(<String, Object?>{
      OverlayMsg.type: OverlayMsg.overlayAction,
      'action': action,
      'data': data,
      'token': origin?.token,
      'challengeId': origin?.challengeId,
    });
    return true;
  }

  /// The normal overlay's window is not focusable, so Back goes to the app
  /// below. The full-screen shield takes focus; the pill and card give it
  /// back. The service renderer sets this itself when it goes full screen.
  Future<void> _focus(bool on) async {
    try {
      await FlutterOverlayWindow.updateFlag(on ? OverlayFlag.focusPointer : OverlayFlag.defaultFlag);
    } on Object {
      // Window closed, or the service renderer.
    }
  }

  Future<void> _resize({bool expanded = false, bool full = false, int? height}) async {
    final shown = expanded || full ? null : frame.value.caption;
    final caption = _captionSized = shown == null ? null : _captionHeight(shown);
    _expandedAt = expanded && !full ? (height ?? _expandedAt ?? _fitted ?? _expandedH) : null;
    try {
      if (full) {
        await FlutterOverlayWindow.resizeOverlay(WindowSize.matchParent, WindowSize.matchParent, false);
      } else if (expanded) {
        await FlutterOverlayWindow.resizeOverlay(WindowSize.matchParent, _expandedAt!, true);
      } else if (caption != null) {
        await FlutterOverlayWindow.resizeOverlay(WindowSize.matchParent, caption, true);
      } else {
        await FlutterOverlayWindow.resizeOverlay(_collapsedW, _collapsedH, true);
      }
    } on Object {
      // Window already closed.
    }
  }

  Future<void> dispose() async {
    final watch = _watch;
    if (watch != null) WidgetsBinding.instance.removeObserver(watch);
    if (_shareSub != null) IsolateNameServer.removePortNameMapping(overlayPortName);
    _port?.close();
    await _shareSub?.cancel();
    frame.dispose();
  }
}

/// Calls back when the overlay window is added or changes size.
class _WindowWatch with WidgetsBindingObserver {
  _WindowWatch(this.onChange);
  final VoidCallback onChange;

  @override
  void didChangeMetrics() => onChange();
}
