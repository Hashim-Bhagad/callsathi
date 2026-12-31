import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../overlay/overlay_protocol.dart';
import 'buzzer.dart';
import 'warning_alerts.dart';

enum OverlayPath {
  plugin('normal overlay'),
  accessibility('accessibility overlay');

  const OverlayPath(this.label);
  final String label;
  static const prefKey = 'debug.accessibility_overlay';

  static OverlayPath selected(SharedPreferences prefs) => prefs.getBool(prefKey) == true ? accessibility : plugin;
}

/// The Guard's [OverlaySink]. Pin the window path until dismiss, even if Debug
/// changes the preference or the normal permission check has to be retried.
///
/// - Throttled to 5 Hz: the newest [LiveCallView] wins, older frames are dropped.
/// - The normal overlay needs "Display over other apps" permission; otherwise the
///   Caller brief then shows on Home (user story 16).
/// - The OTP code itself is never passed here.
/// - Buzzes for the OTP shield, and posts a notice when its window cannot open.
/// - Each rise to Be careful or Likely scam buzzes in that level's pattern and
///   posts a heads-up notice ([WarningAlerter]), even when the window cannot
///   open.
class OverlayWindowSink implements OverlaySink {
  OverlayWindowSink({
    this.minInterval = const Duration(milliseconds: 200),
    Log log = const NullLog(),
    this.buzzer = const ChannelBuzzer(),
    WarningAlerter? warnings,
    this.onChanged,
  }) : _log = log, // ignore: prefer_initializing_formals
       warnings = warnings ?? WarningAlerter(buzzer: buzzer);

  static const _window = MethodChannel('callsathi/accessibility_overlay');
  final void Function(OverlayPath?)? onChanged;
  OverlayPath Function()? selection;
  OverlayPath? _pinned;
  SendPort? _accessibilityPort;
  Future<bool>? _opening;

  OverlayPath? get active => _shown ? _pinned : null;

  /// Read synchronously when the core issues the frame, before any plugin
  /// await. Never attach a later call's token on resend or delayed delivery.
  ({String? token, int? challengeId, bool pitchMode}) Function()? scope;

  /// Whether the card may offer "Do this on every call with ...", read with
  /// [scope].
  bool Function()? helpOffer;

  /// Whether this call is a Private person's voice-only session, read with
  /// [scope].
  bool Function()? voiceOnly;
  Map<String, Object?> _frame(LiveCallView view) {
    final session = scope?.call();
    return {
      OverlayMsg.type: OverlayMsg.view,
      'view': view.toJson(),
      'token': session?.token,
      'challengeId': session?.challengeId,
      // Pitch mode on: the card offers Quick answer.
      'pitchMode': session?.pitchMode ?? false,
      'helpOffer': helpOffer?.call() ?? false,
      'voiceOnly': voiceOnly?.call() ?? false,
    };
  }

  /// A Guard -> overlay message beside the frames (Quick answer). Dropped
  /// when the overlay is not shown.
  void sendExtra(Map<String, Object?> msg) {
    if (_shown) _send(msg);
  }

  final Duration minInterval;
  final Log _log;
  final Buzzer buzzer;

  /// Rise-only warning buzz and notice, per call.
  final WarningAlerter warnings;

  static const _tag = 'OverlaySink';

  /// Collapsed pill size in dp. flutter_overlay_window 1.0.2 reads
  /// showOverlay's size as pixels, so the overlay engine sets the dp size
  /// itself as soon as it starts (OverlayController.start).
  static const pillWidthDp = 260;
  static const pillHeightDp = 72;

  DateTime _lastSent = DateTime.fromMillisecondsSinceEpoch(0);
  Map<String, Object?>? _pending;
  Timer? _timer;
  bool _shown = false;
  bool _shield = false;
  Map<String, Object?>? _last;

  /// Numbers each OTP shield, so a Dismiss tapped on one never closes a
  /// newer one (M4).
  int _shieldId = 0;

  /// Bumped when the call view goes away; a [show] that was still opening
  /// the window then sends nothing (L2).
  int _viewGeneration = 0;

  /// The plugin closes its window asynchronously: `isActive` stays true for
  /// a moment after `closeOverlay`. The next open waits for it to go (H5).
  bool _closing = false;
  static const _closePoll = Duration(milliseconds: 50);
  static const _closeWait = Duration(seconds: 1);

  int get shieldId => _shieldId;

  /// The overlay engine says `ready` once it listens; frames sent before that
  /// are lost, so the Guard calls this to resend the newest one.
  void resendLast({SendPort? accessibilityPort}) {
    if (accessibilityPort != null) {
      if (_pinned != OverlayPath.accessibility) return;
      _accessibilityPort = accessibilityPort;
    } else if (_pinned == OverlayPath.accessibility) {
      return; // Ready from the plugin's cached renderer.
    }
    if (!_shown) return;
    final frame = _last;
    if (frame != null) _send(frame);
    if (_shield) _send(_shieldMsg());
  }

  Map<String, Object?> _shieldMsg() => {OverlayMsg.type: OverlayMsg.otpShield, OverlayMsg.shieldId: _shieldId};

  /// The User dismissed shield [id] (null: whichever is up). A shield may be
  /// the only window, up to two minutes after hang-up.
  Future<void> dismissShield({int? id}) async {
    if (id != null && id != _shieldId) return; // a newer shield is up
    _shield = false;
    if (_last == null) await _close();
  }

  @override
  Future<void> show(LiveCallView view) async {
    final frame = _frame(view);
    final generation = _viewGeneration;
    // Before the window opens: with the phone at the ear, or without overlay
    // permission, the buzz and the notice are how the User learns of it.
    _warn(view, frame['token'] as String?);
    if (!await _ensureShown()) return;
    // Dismissed while the window opened: this call is over.
    if (generation != _viewGeneration) return;
    _sendNow(frame);
  }

  @override
  Future<void> update(LiveCallView view) async {
    if (!_shown) return show(view);
    final frame = _frame(view);
    _queue(frame);
    _warn(view, frame['token'] as String?);
  }

  /// Once per rise. While the OTP shield is up it has buzzed already, so
  /// only the notice goes out.
  void _warn(LiveCallView view, String? token) {
    if (token == null) return;
    warnings.onFrame(token, view, shieldUp: _shield);
  }

  /// The call ended. Its view goes, but an OTP shield stays up: a code that
  /// arrives just before hang-up must not vanish with the call (H5).
  @override
  Future<void> dismiss() async {
    _viewGeneration++;
    final opening = _opening;
    if (opening != null) await opening;
    _timer?.cancel();
    _timer = null;
    _pending = null;
    _last = null;
    if (_shield && _shown) {
      _send({OverlayMsg.type: OverlayMsg.callEnded});
      return;
    }
    await _close();
  }

  /// Closes everything, the shield too: the Guard is stopping.
  Future<void> dismissAll() async {
    _viewGeneration++;
    final opening = _opening;
    if (opening != null) await opening;
    _shield = false;
    _last = null;
    await _close();
  }

  /// A window left by a Guard that died without closing it: this sink never
  /// opened it, so [dismiss] would not close it (L2). Call once at start.
  Future<void> closeOrphan() async {
    if (_shown || _opening != null) return;
    try {
      if (await FlutterOverlayWindow.isActive()) {
        await FlutterOverlayWindow.closeOverlay();
        await _waitClosed();
      }
    } on Exception catch (e) {
      _log.log(_tag, LogLevel.warn, 'orphan overlay check failed: ${e.runtimeType}');
    }
  }

  Future<void> _close() async {
    _timer?.cancel();
    _timer = null;
    _pending = null;
    _shield = false;
    _last = null;
    final path = active;
    if (path != null) _send({OverlayMsg.type: OverlayMsg.dismiss});
    _shown = false;
    _pinned = null;
    _accessibilityPort = null;
    if (path == null) return;
    onChanged?.call(null);
    try {
      if (path == OverlayPath.accessibility) {
        _window.setMethodCallHandler(null);
        await _window.invokeMethod<void>('closeOverlay');
      } else {
        // Before the await: an open that starts while this call runs must
        // wait for the old service to go (N3).
        _closing = true;
        await FlutterOverlayWindow.closeOverlay();
      }
    } on Exception catch (e) {
      _log.log(_tag, LogLevel.warn, 'closeOverlay failed: ${e.runtimeType}');
    }
  }

  /// Until the plugin's service reports it has gone, at most [_closeWait].
  Future<void> _waitClosed() async {
    final deadline = DateTime.now().add(_closeWait);
    try {
      while (await FlutterOverlayWindow.isActive()) {
        if (DateTime.now().isAfter(deadline)) return;
        await Future<void>.delayed(_closePoll);
      }
    } on Exception {
      // No answer: open as usual.
    }
  }

  @override
  Future<void> showOtpShield() async {
    final opened = await _ensureShown(full: true);
    unawaited(buzzer.buzz());
    if (!opened) {
      await warnings.notices.show(title: 'A code just arrived', body: 'Do not read it out. Banks never ask for it.');
      throw StateError('OTP shield did not open');
    }
    _shield = true;
    _shieldId++;
    _send(_shieldMsg());
  }

  /// [full]: the window opens full screen, for the OTP shield after
  /// hang-up (the call's window is gone by then). Opened at the pill's size,
  /// the shield's own resize raced the new window and lost, leaving a small
  /// black box with no Dismiss button. Full screen is MATCH_PARENT, which the
  /// plugin's pixel/dp mix-up does not touch.
  Future<bool> _ensureShown({bool full = false}) {
    if (_shown) return Future.value(true);
    // An OTP shield can race the first live frame.
    return _opening ??= _open(full).whenComplete(() => _opening = null);
  }

  Future<bool> _open(bool full) async {
    _pinned ??= selection?.call() ?? OverlayPath.plugin;
    final width = full ? WindowSize.matchParent : pillWidthDp;
    final height = full ? WindowSize.matchParent : pillHeightDp;
    if (_pinned == OverlayPath.accessibility) {
      _window.setMethodCallHandler(_onWindowEvent);
      try {
        final opened = await _window.invokeMethod<bool>('showOverlay', {
          'width': width,
          'height': height,
          'enableDrag': !full,
        });
        if (opened == true && _pinned == OverlayPath.accessibility) {
          _shown = true;
          onChanged?.call(active);
          return true;
        }
      } on Exception {
        // Missing bridge or revoked service. Use the same path as a declined show.
      }
      _fallBack();
    }
    try {
      // A window closed a moment ago still reads as active; opening onto
      // it would lose the new view when the old service finally stops (H5).
      if (_closing) {
        _closing = false;
        await _waitClosed();
      }
      if (!await FlutterOverlayWindow.isPermissionGranted()) return false;
      if (!await FlutterOverlayWindow.isActive()) {
        await FlutterOverlayWindow.showOverlay(
          width: width,
          height: height,
          alignment: OverlayAlignment.topCenter,
          flag: OverlayFlag.defaultFlag,
          enableDrag: !full,
          positionGravity: PositionGravity.auto,
          overlayTitle: 'CallSathi',
          overlayContent: 'Checking this call',
          notificationIcon: 'ic_stat_guard',
          visibility: NotificationVisibility.visibilitySecret,
        );
      }
      _shown = true;
      onChanged?.call(active);
      return true;
    } on Exception catch (e) {
      _log.log(_tag, LogLevel.warn, 'showOverlay failed: ${e.runtimeType}');
      return false;
    }
  }

  void _fallBack() {
    if (_pinned != OverlayPath.accessibility) return;
    _window.setMethodCallHandler(null);
    _accessibilityPort = null;
    _pinned = OverlayPath.plugin;
    _log.log(_tag, LogLevel.warn, 'Accessibility overlay unavailable. Using the normal overlay.');
  }

  Future<void> _onWindowEvent(MethodCall event) async {
    if (event.method != 'disconnected' || _pinned != OverlayPath.accessibility) return;
    final wasShown = _shown;
    _shown = false;
    _fallBack();
    if (!wasShown) return;
    onChanged?.call(null);
    if (await _ensureShown(full: _shield)) resendLast();
  }

  void _queue(Map<String, Object?> msg) {
    final since = DateTime.now().difference(_lastSent);
    if (since >= minInterval && _timer == null) {
      _sendNow(msg);
      return;
    }
    _pending = msg;
    _timer ??= Timer(minInterval - since < Duration.zero ? Duration.zero : minInterval - since, () {
      _timer = null;
      final p = _pending;
      _pending = null;
      if (p != null) _sendNow(p);
    });
  }

  void _sendNow(Map<String, Object?> msg) {
    _lastSent = DateTime.now();
    _send(msg);
  }

  void _send(Map<String, Object?> msg) {
    if (msg[OverlayMsg.type] == OverlayMsg.view) _last = msg;
    if (_pinned == OverlayPath.accessibility) {
      // Before ready, retain the current frame and shield for resendLast.
      _accessibilityPort?.send(msg);
      return;
    }
    final SendPort? port = IsolateNameServer.lookupPortByName(overlayPortName);
    if (port != null) {
      port.send(msg);
      return;
    }
    unawaited(
      FlutterOverlayWindow.shareData(msg).then(
        (_) {},
        onError: (Object e) {
          _log.log(_tag, LogLevel.debug, 'shareData failed: ${e.runtimeType}');
        },
      ),
    );
  }
}
