import 'dart:async';
import 'dart:isolate';
import 'dart:ui';

import 'package:callsathi_core/brain.dart' show SmsSignal;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../overlay/overlay_protocol.dart';
import '../platform/adapters/notifier.dart';
import '../platform/adapters/overlay_sink.dart';
import '../platform/build_variant.dart';
import '../platform/dev_log.dart';
import '../platform/whatsapp_inbox.dart';
import '../research/handoff.dart' show researchOpenLink;
import '../whatsapp/whatsapp_service.dart' show WhatsAppWatch, runBackgroundWhatsApp;
import 'call_detector.dart';
import 'daily_digest_job.dart';
import 'guard_brain.dart';
import 'guard_brain_binding.dart';
import 'guard_protocol.dart';
import 'guard_service.dart';
import 'sms_listener.dart';

/// Owns the Android event sources. Only the core can request mic capture.
class GuardTaskHandler extends TaskHandler {
  static const Log _log = DevLog();
  final _overlay = OverlayWindowSink(log: _log, onChanged: _reportOverlay);

  static void _reportOverlay(OverlayPath? active) {
    try {
      FlutterForegroundTask.sendDataToMain({GuardMsg.type: GuardMsg.overlayStatus, 'source': active?.label});
    } catch (_) {
      // Debug may close while a window opens or shuts.
    }
  }

  final _detector = CallDetector();
  GuardBrain? _brain;
  ReceivePort? _port;
  StreamSubscription<CallEvent>? _calls;
  StreamSubscription<SmsSignal>? _sms;
  Future<void>? _starting;
  Timer? _digestTimer;
  WhatsAppWatch? _whatsApp;
  bool _destroyed = false;

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) => _starting = _start();

  Future<void> _start() async {
    try {
      final snapshot = await _detector.start();
      if (_destroyed) return;
      // A window the last Guard left open (it was killed) would sit on
      // screen until the next call (L2).
      await _overlay.closeOrphan();
      if (_destroyed) return;
      final brain = _brain = await createGuardBrain(
        overlay: _overlay,
        sendToApp: FlutterForegroundTask.sendDataToMain,
        log: _log,
      );
      if (_destroyed) return;
      // A snapshot can open a window immediately. Listen before its ready message.
      final port = _port = ReceivePort();
      IsolateNameServer.removePortNameMapping(guardPortName);
      IsolateNameServer.registerPortWithName(port.sendPort, guardPortName);
      port.listen(_onPortMessage);
      await brain.startGuard(snapshot);
      if (_destroyed) return;
      _calls = _detector.events.listen(brain.onCallEvent);
      // The download APK cannot receive SMS: no OTP shield there.
      if (!BuildVariant.current.isDownload) {
        _sms = SmsEvents.signals().listen(
          brain.onSms,
          onError: (Object _) {
            _log.log('Guard', LogLevel.warn, 'SMS events failed');
          },
        );
        _whatsApp = WhatsAppWatch(
          arrivals: const DeviceWhatsAppInbox().arrivals,
          check: ({required read}) => runBackgroundWhatsApp(log: _log, read: read),
          onCall: () => brain.token != null,
          onChanged: () => FlutterForegroundTask.sendDataToMain({GuardMsg.type: GuardMsg.memoryChanged}),
          log: _log,
        )..start();
      }
      FlutterForegroundTask.sendDataToMain({GuardMsg.type: GuardMsg.started});
      unawaited(ProtectionReminder.clear());
      _scheduleDigest();
    } catch (_) {
      _log.log('Guard', LogLevel.error, 'Guard startup failed. Capture disabled.');
      FlutterForegroundTask.sendDataToMain({GuardMsg.type: GuardMsg.stopped});
      if (!_destroyed) unawaited(FlutterForegroundTask.stopService());
    }
  }

  // A timer in the existing Guard engine needs no wake lock or exact alarm.
  // Recalculate after a delayed wake-up. Leave active calls undisturbed.
  void _scheduleDigest() {
    final now = DateTime.now();
    _digestTimer = Timer(DailyDigestJob.nextGuardCheck(now).difference(now), () {
      if (_destroyed) return;
      _scheduleDigest();
      if (_brain?.token == null) unawaited(_tryDigest());
    });
  }

  Future<void> _tryDigest() async {
    try {
      await DailyDigestJob.maybeShow(log: _log);
    } on Object catch (e) {
      _log.log('Digest', LogLevel.warn, 'daily digest failed: ${e.runtimeType}');
    }
  }

  void _onPortMessage(Object? raw) {
    if (_destroyed || raw is! Map) return;
    final msg = raw.cast<String, Object?>();
    switch (msg['type']) {
      case OverlayMsg.overlayAction:
        switch (msg['action']) {
          case OverlayActions.ready:
            final data = msg['data'];
            final port = data is Map ? data['port'] : null;
            _overlay.resendLast(accessibilityPort: port is SendPort ? port : null);
          case OverlayActions.otpShieldDismissed:
            final data = msg['data'];
            final id = data is Map ? data[OverlayMsg.shieldId] : null;
            Future<void> dismiss() => _overlay.dismissShield(id: id is int ? id : null);
            // Through the brain's overlay queue, so it cannot race a shield
            // or call view that is opening (N3).
            final brain = _brain;
            if (brain != null) {
              brain.overlayEffect(dismiss);
            } else {
              unawaited(dismiss());
            }
          case OverlayActions.askAboutPerson:
            final data = msg['data'];
            final id = data is Map ? data['personId'] : null;
            if (id is int) FlutterForegroundTask.launchApp('/memory?person=$id');
          case OverlayActions.openCall:
            final data = msg['data'];
            final id = data is Map ? data['callId'] : null, at = data is Map ? data['atMs'] : null;
            if (id is int && at is int) FlutterForegroundTask.launchApp('/calls/$id?at=$at');
          case OverlayActions.research:
            // "Look this up": the brain checks the suggestion is this live
            // call's and tells the app; the link brings the app forward and
            // carries the typed fields, so a cold start opens the same sheet.
            final s = _brain?.openResearch(msg);
            if (s != null) FlutterForegroundTask.launchApp(researchOpenLink(s));
          default:
            _brain?.onAction(msg);
        }
    }
  }

  // CallBrain owns its scheduler and job draining.
  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  void onReceiveData(Object data) {
    if (_destroyed || data is! Map) return;
    final msg = data.cast<String, Object?>();
    if (msg[GuardMsg.type] == GuardMsg.ping) {
      FlutterForegroundTask.sendDataToMain({GuardMsg.type: GuardMsg.pong});
      return;
    }
    if (msg[GuardMsg.type] == GuardMsg.overlayStatus) {
      _reportOverlay(_overlay.active);
      return;
    }
    unawaited(_deliver(msg));
  }

  Future<void> _deliver(Map<String, Object?> msg) async {
    await _starting;
    if (!_destroyed) await _brain?.onAppMessage(msg);
  }

  @override
  void onNotificationPressed() => FlutterForegroundTask.launchApp('/home');

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    _destroyed = true;
    await _starting;
    _digestTimer?.cancel();
    if (_port != null) {
      IsolateNameServer.removePortNameMapping(guardPortName);
      _port!.close();
    }
    var turnedOff = false;
    try {
      try {
        turnedOff = await SharedPreferencesAsync().getBool(GuardService.wantedPrefKey) == false;
        await _calls?.cancel();
        await _sms?.cancel();
        await _whatsApp?.stop();
        await _detector.stop();
      } finally {
        await _brain?.dispose(closeCall: turnedOff);
      }
    } catch (_) {
      _log.log('Guard', LogLevel.warn, 'Guard shutdown failed');
    } finally {
      await _overlay.dismissAll();
      FlutterForegroundTask.sendDataToMain({GuardMsg.type: GuardMsg.stopped});
    }
  }
}
