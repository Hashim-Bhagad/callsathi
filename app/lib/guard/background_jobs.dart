/// workmanager jobs: the daily retention sweep, and a 15-minute watch that
/// posts the 8 pm daily digest, drains the job queue and asks the User to
/// turn protection back on when the Guard is not running (after a reboot or
/// a kill). WorkManager re-arms its
/// jobs after a reboot by itself.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../platform/adapters/notifier.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/adapters/widget_refresher.dart';
import '../platform/dev_log.dart';
import '../platform/storage.dart';
import 'background_hooks.dart';
import 'daily_digest_job.dart';
import 'guard_service.dart';

abstract final class BackgroundJobs {
  static const retentionTask = 'callsathi.retentionSweep';
  static const guardWatchTask = 'callsathi.guardWatch';

  /// One-off name for [sweepSoon]; the task itself is [retentionTask].
  static const retentionNowName = 'callsathi.retentionSweep.now';

  /// App engine only. Idempotent (existing periodic work is kept).
  static Future<void> register() async {
    await Workmanager().initialize(backgroundJobsDispatcher);
    await Workmanager().registerPeriodicTask(
      retentionTask,
      retentionTask,
      frequency: const Duration(hours: 24),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.notRequired, requiresBatteryNotLow: true),
    );
    await Workmanager().registerPeriodicTask(
      guardWatchTask,
      guardWatchTask,
      frequency: const Duration(minutes: 15),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.notRequired),
    );
  }

  /// App open while call protection is off: the retention sweep runs once in
  /// workmanager's engine, not in the app engine. A sweep already waiting is kept.
  static Future<void> sweepSoon() async {
    await Workmanager().initialize(backgroundJobsDispatcher);
    await Workmanager().registerOneOffTask(
      retentionNowName,
      retentionTask,
      existingWorkPolicy: ExistingWorkPolicy.keep,
      constraints: Constraints(networkType: NetworkType.notRequired),
    );
  }
}

/// workmanager's background entry point (its own engine).
@pragma('vm:entry-point')
void backgroundJobsDispatcher() {
  Workmanager().executeTask((task, input) async {
    const log = DevLog();
    try {
      switch (task) {
        case BackgroundJobs.retentionTask:
          final db = await openMemoryDatabase(KeystoreSecretStore());
          try {
            await runRetentionSweep(db, widget: HomeScreenWidgetRefresher(), log: log);
          } finally {
            db.close();
          }
        case BackgroundJobs.guardWatchTask:
          // The 8 pm digest rides on this 15-minute watch (see daily_digest_job.dart).
          try {
            await DailyDigestJob.maybeShow(log: log);
          } on Object catch (e) {
            log.log('Digest', LogLevel.warn, 'daily digest failed: ${e.runtimeType}');
          }
          final running = await FlutterForegroundTask.isRunningService;
          if (running) return true; // the Guard drains its own queue
          // Reminder failures must not block durable local file cleanup.
          try {
            final wanted = await SharedPreferencesAsync().getBool(GuardService.wantedPrefKey) ?? false;
            if (wanted) await LocalNotifier.showTurnOnProtection();
          } on Object catch (e) {
            log.log('Background', LogLevel.warn, 'protection reminder failed: ${e.runtimeType}');
          }
          final db = await openMemoryDatabase(KeystoreSecretStore());
          try {
            await drainJobQueue(db, log: log);
          } finally {
            db.close();
          }
      }
      return true;
    } on Object catch (e) {
      log.log('Background', LogLevel.warn, '$task failed: ${e.runtimeType}');
      return false;
    }
  });
}
