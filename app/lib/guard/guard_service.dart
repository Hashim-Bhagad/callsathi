/// Starting and stopping the Guard (the microphone foreground service) from
/// the app engine. Android only allows a microphone foreground service to
/// start while the app is visible (or from a notification or widget tap that
/// opens it), so the UI calls [GuardService.start] at the end of onboarding
/// and on every app open.
library;

import 'dart:async';

import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/adapters/notifier.dart';
import 'guard_protocol.dart';
import 'guard_task_handler.dart';

/// The Guard engine's entry point (flutter_foreground_task callback).
@pragma('vm:entry-point')
void guardEntryPoint() {
  FlutterForegroundTask.setTaskHandler(GuardTaskHandler());
}

abstract final class GuardService {
  static const _serviceId = 4000;

  /// Set while the User wants protection on; read after a reboot.
  static const wantedPrefKey = 'guard.wanted';

  static final _running = StreamController<bool>.broadcast();
  static final _fromGuard = StreamController<Map<String, Object?>>.broadcast();
  static bool _initialised = false;
  static bool _last = false;

  /// Messages the Guard (and its brain) sent to the app engine.
  static Stream<Map<String, Object?>> get messages => _fromGuard.stream;

  /// App engine only. Bootstrap calls this before runApp.
  static void init() {
    if (_initialised) return;
    _initialised = true;
    FlutterForegroundTask.initCommunicationPort();
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: NotificationChannels.guardChannelId,
        channelName: NotificationChannels.guardChannelName,
        channelDescription: 'Shown while CallSathi is protecting your calls',
        channelImportance: NotificationChannelImportance.MIN,
        priority: NotificationPriority.MIN,
        onlyAlertOnce: true,
        showWhen: false,
        showBadge: false,
        playSound: false,
        enableVibration: false,
      ),
      iosNotificationOptions: const IOSNotificationOptions(showNotification: false),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        // A microphone service cannot start from BOOT_COMPLETED on Android 14+;
        // after a reboot we post "Tap to turn on call protection" instead.
        autoRunOnBoot: false,
        autoRunOnMyPackageReplaced: false,
        // A restart from the background would be refused the same way.
        allowAutoRestart: false,
        // No wake lock (FINAL_PLAN hours 17-22). Audio capture keeps the CPU up
        // during a call; a job cut short by sleep is retried by WorkManager.
        allowWakeLock: false,
        allowWifiLock: false,
        stopWithTask: false,
      ),
    );
    FlutterForegroundTask.addTaskDataCallback(_onData);
  }

  static void _onData(Object data) {
    if (data is! Map) return;
    final msg = data.cast<String, Object?>();
    switch (msg[GuardMsg.type]) {
      case GuardMsg.started || GuardMsg.pong:
        _set(true);
      case GuardMsg.stopped:
        _set(false);
    }
    _fromGuard.add(msg);
  }

  static void _set(bool running) {
    if (running == _last) return;
    _last = running;
    _running.add(running);
  }

  static Future<bool> isRunning() async {
    final r = await FlutterForegroundTask.isRunningService;
    _set(r);
    return r;
  }

  /// The current state, then every change.
  static Stream<bool> watch() async* {
    yield await isRunning();
    yield* _running.stream;
  }

  /// Starts the Guard. Returns false if the mic permission is missing (the
  /// system would refuse a microphone foreground service) or the start failed.
  static Future<bool> start() async {
    init();
    if (await isRunning()) {
      send({GuardMsg.type: GuardMsg.appOpened});
      // Also for installs from before the mirror existed.
      await _mirrorWanted(true);
      // A watch tick may have posted the notice just before this start (L2).
      await ProtectionReminder.clear();
      return true;
    }
    if (!await Permission.microphone.isGranted) return false;
    final result = await FlutterForegroundTask.startService(
      serviceId: _serviceId,
      serviceTypes: const [ForegroundServiceTypes.microphone],
      notificationTitle: 'CallSathi is protecting your calls',
      notificationText: 'Tap to open CallSathi',
      notificationIcon: const NotificationIcon(metaDataName: 'com.callsathi.app.GUARD_ICON'),
      notificationInitialRoute: '/calls',
      callback: guardEntryPoint,
    );
    final ok = result is ServiceRequestSuccess;
    if (ok) {
      await SharedPreferencesAsync().setBool(wantedPrefKey, true);
      await _mirrorWanted(true);
      // The Android service can be up even when the Guard engine fails.
      // GuardTaskHandler clears the reminder once the brain is ready.
    }
    _set(await FlutterForegroundTask.isRunningService);
    return ok;
  }

  static Future<void> stop() async {
    await SharedPreferencesAsync().setBool(wantedPrefKey, false);
    await _mirrorWanted(false);
    await FlutterForegroundTask.stopService();
    _set(false);
    await ProtectionReminder.clear();
  }

  /// The same flag in the legacy SharedPreferences file, where the native
  /// BootReceiver reads it ("flutter.guard.wanted" in FlutterSharedPreferences).
  static Future<void> _mirrorWanted(bool wanted) async {
    try {
      await (await SharedPreferences.getInstance()).setBool(wantedPrefKey, wanted);
    } on Object {
      // The 15-minute watch still posts the notice.
    }
  }

  /// One event per `memoryChanged` message from the Guard.
  static Stream<void> get memoryChanged =>
      messages.where((m) => m[GuardMsg.type] == GuardMsg.memoryChanged).map((_) {});

  /// Wait for the Guard to accept or refuse the replay.
  static Future<ReplayOutcome> replay(String wavPath) async {
    if (!await isRunning()) return ReplayOutcome.notRunning;
    return requestReplay(wavPath, messages: messages, send: send);
  }

  /// Debug demo tools: wait for the Guard to do it or refuse.
  static Future<ReplayOutcome> demo(GuardDemo action) async {
    if (!await isRunning()) return ReplayOutcome.notRunning;
    return requestDemo(action, messages: messages, send: send);
  }

  /// Debug can open mid-call. Request the current source as well as changes.
  static Stream<String?> watchMic() => _watchSource(GuardMsg.micStatus);
  static Stream<String?> watchOverlay() => _watchSource(GuardMsg.overlayStatus);

  static Stream<String?> _watchSource(String type) {
    final status = messages
        .where((m) => m[GuardMsg.type] == type || m[GuardMsg.type] == GuardMsg.stopped)
        .map((m) => m['source'] as String?);
    if (_initialised) send({GuardMsg.type: type});
    return status;
  }

  /// Send only after the app has committed the edit.
  static void privacyChanged() {
    if (_initialised) send({GuardMsg.type: GuardMsg.privacyChanged});
  }

  static void settingsChanged() {
    if (_initialised) send({GuardMsg.type: GuardMsg.settingsChanged});
  }

  /// App engine -> Guard (JSON map). Dropped if the Guard is not running.
  static void send(Map<String, Object?> message) => FlutterForegroundTask.sendDataToTask(message);
}
