import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_overlay_window/flutter_overlay_window.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../overlay/overlay_protocol.dart';
import 'buzzer.dart';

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
///   Caller brief then shows in the Calls tab (user story 16).
/// - The OTP code itself is never passed here.
/// - Buzzes when the OTP shield opens, and the first time a call turns
///   Likely scam (once per call).
class OverlayWindowSink implements OverlaySink {
  OverlayWindowSink({
    this.minInterval = const Duration(milliseconds: 200),
    Log log = const NullLog(),
    this.buzzer = const ChannelBuzzer(),
    this.onChanged,
  }) : _log = log; // ignore: prefer_initializing_formals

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
  Map<String, Object?> _frame(LiveCallView view) {
    final session = scope?.call();
    return {
      OverlayMsg.type: OverlayMsg.view,
      'view': view.toJson(),
      'token': session?.token,
      'challengeId': session?.challengeId,
      // Pitch mode on: the card offers Quick answer.
      'pitchMode': session?.pitchMode ?? false,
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

  /// The call the Likely scam buzz already went off for.
  String? _buzzedFor;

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
    if (_shield) _send({OverlayMsg.type: OverlayMsg.otpShield});
  }

  Future<void> dismissShield() async {
    _shield = false;
    // A shield may be the only window, up to two minutes after hang-up.
    if (_last == null) await dismiss();
  }

  @override
  Future<void> show(LiveCallView view) async {
    final frame = _frame(view);
    if (!await _ensureShown()) return;
    _sendNow(frame);
    _buzzOnScam(view, frame['token'] as String?);
  }

  @override
  Future<void> update(LiveCallView view) async {
    if (!_shown) return show(view);
    final frame = _frame(view);
    _queue(frame);
    _buzzOnScam(view, frame['token'] as String?);
  }

  /// Once per call. Not while the OTP shield is up: it buzzed already.
  void _buzzOnScam(LiveCallView view, String? token) {
    if (token == null || token == _buzzedFor || _shield || view.trust.level != TrustLevel.likelyScam) return;
    _buzzedFor = token;
    unawaited(buzzer.buzz());
  }

  @override
  Future<void> dismiss() async {
    final opening = _opening;
    if (opening != null) await opening;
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
        await FlutterOverlayWindow.closeOverlay();
      }
    } on Exception catch (e) {
      _log.log(_tag, LogLevel.warn, 'closeOverlay failed: ${e.runtimeType}');
    }
  }

  @override
  Future<void> showOtpShield() async {
    if (!await _ensureShown(full: true)) return;
    _shield = true;
    _send({OverlayMsg.type: OverlayMsg.otpShield});
    unawaited(buzzer.buzz());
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
