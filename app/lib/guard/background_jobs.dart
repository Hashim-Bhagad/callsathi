/// workmanager jobs: the daily retention sweep, and a 15-minute watch that
/// posts the 8 pm daily digest, drains the job queue and asks the User, once
/// per outage, to turn protection back on when the Guard is not running
/// (after a reboot or a kill). WorkManager re-arms its jobs after a reboot by
/// itself. Also one-off research searches the User approved (see
/// research/queue.dart): connected work keyed by an opaque job id only.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import '../platform/adapters/notifier.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/adapters/widget_refresher.dart';
import '../platform/dev_log.dart';
import '../platform/storage.dart';
import '../research/queue.dart';
import '../research/store.dart';
import '../research/worker_client.dart';
import '../slack/slack_service.dart' show runBackgroundSlackCheck;
import '../whatsapp/whatsapp_service.dart' show runBackgroundWhatsApp;
import 'background_hooks.dart';
import 'daily_digest_job.dart';
import 'guard_service.dart';

abstract final class BackgroundJobs {
  static const retentionTask = 'callsathi.retentionSweep';
  static const guardWatchTask = 'callsathi.guardWatch';

  /// One-off name for [sweepSoon]; the task itself is [retentionTask].
  static const retentionNowName = 'callsathi.retentionSweep.now';

  /// One approved research search. Input holds the opaque job id only.
  static const researchTask = 'callsathi.research';
  static const researchJobKey = 'job';
  static String researchName(String jobId) => '$researchTask.$jobId';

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
  Workmanager().executeTask((task, input) => runBackgroundTask(task, input: input));
}

/// One workmanager run. Always true: both tasks are periodic, and a `false`
/// result makes WorkManager retry with exponential backoff up to 5 hours,
/// which would push the 15-minute watch (and the 8 pm digest and the
/// protection reminder riding on it) to a few runs a day while an error
/// repeats (Jobs M2). The next tick is the retry. The one-off sweep shares
/// [BackgroundJobs.retentionTask]; the daily run retries it.
@visibleForTesting
Future<bool> runBackgroundTask(
  String task, {
  Map<String, dynamic>? input,
  GuardWatch? watch,
  Future<void> Function()? retention,
  ResearchQueue? research,
}) async {
  const log = DevLog();
  try {
    switch (task) {
      case BackgroundJobs.retentionTask:
        await (retention ?? () => _retention(log))();
      case BackgroundJobs.guardWatchTask:
        await (watch ?? GuardWatch(log: log)).tick();
      case BackgroundJobs.researchTask:
        // The queue schedules its own retries (1, 5, 30 minutes), so a
        // failed search still returns true here.
        final id = input?[BackgroundJobs.researchJobKey];
        if (id is String && id.isNotEmpty) await (research ?? backgroundResearchQueue(log)).run(id);
    }
  } on Object catch (e) {
    log.log('Background', LogLevel.warn, '$task failed: ${e.runtimeType}');
  }
  return true;
}

/// The research queue in workmanager's engine: its own secure storage
/// handle and the Worker client from this build's defines.
ResearchQueue backgroundResearchQueue(Log log) => ResearchQueue(
  store: ResearchStore(SecureResearchKeyValue()),
  client: WorkerResearchClient.fromConfig(),
  scheduler: const WorkmanagerResearchScheduler(),
  log: log,
  // No notification yet: LocalNotifier puts every non-scam notice in the
  // Calls group and recounts its summary. A generic "Research is ready"
  // notice needs its own channel there (see the merge notes).
);

/// [ResearchScheduler] on workmanager: unique one-off connected work per job.
class WorkmanagerResearchScheduler implements ResearchScheduler {
  const WorkmanagerResearchScheduler();

  @override
  Future<void> schedule(String jobId, {Duration delay = Duration.zero}) async {
    await Workmanager().initialize(backgroundJobsDispatcher);
    await Workmanager().registerOneOffTask(
      BackgroundJobs.researchName(jobId),
      BackgroundJobs.researchTask,
      inputData: {BackgroundJobs.researchJobKey: jobId},
      initialDelay: delay,
      // A retry is scheduled from inside the running worker under the same
      // name: `replace` would cancel that worker mid-run, so chain it after
      // (the plugin maps `append` to Android's APPEND_OR_REPLACE).
      existingWorkPolicy: ExistingWorkPolicy.append,
      constraints: Constraints(networkType: NetworkType.connected),
    );
  }

  @override
  Future<void> cancel(String jobId) => Workmanager().cancelByUniqueName(BackgroundJobs.researchName(jobId));
}

Future<void> _retention(Log log) async {
  final db = await openMemoryDatabase(KeystoreSecretStore());
  try {
    await runRetentionSweep(db, widget: HomeScreenWidgetRefresher(), log: log);
  } finally {
    db.close();
  }
}

/// The 15-minute watch: the 8 pm digest, then, while the Guard is off, the
/// "turn on protection" reminder (once per outage) and the job queue.
class GuardWatch {
  GuardWatch({
    required this.log,
    Future<void> Function()? digest,
    Future<bool> Function()? guardRunning,
    Future<bool> Function()? wanted,
    Future<void> Function()? drain,
    Future<void> Function()? slack,
    Future<void> Function()? whatsApp,
  }) : _digest = digest ?? (() => DailyDigestJob.maybeShow(log: log)),
       _guardRunning = guardRunning ?? (() => FlutterForegroundTask.isRunningService),
       _wanted = wanted ?? (() async => await SharedPreferencesAsync().getBool(GuardService.wantedPrefKey) ?? false),
       _drain = drain ?? (() => _drainQueue(log)),
       _slack = slack ?? (() => runBackgroundSlackCheck(log: log)),
       _whatsApp = whatsApp ?? (() => runBackgroundWhatsApp(log: log, read: true));

  final Log log;
  final Future<void> Function() _digest;
  final Future<bool> Function() _guardRunning;
  final Future<bool> Function() _wanted;
  final Future<void> Function() _drain;
  final Future<void> Function() _slack;
  final Future<void> Function() _whatsApp;

  Future<void> tick() async {
    try {
      await _watch();
    } finally {
      // Last, and whether the Guard runs or not: the Guard does not read Slack.
      try {
        await _slack();
      } on Object catch (e) {
        log.log('CallSathiChat', LogLevel.warn, 'background Slack check failed: ${e.runtimeType}');
      }
      // The Guard does this too; a lease lets only one of them read. This
      // engine cannot see the listener's inbox, so with the Guard off new
      // messages wait there until the app opens.
      try {
        await _whatsApp();
      } on Object catch (e) {
        log.log('CallSathiChat', LogLevel.warn, 'background WhatsApp check failed: ${e.runtimeType}');
      }
    }
  }

  Future<void> _watch() async {
    // The 8 pm digest rides on this watch (see daily_digest_job.dart).
    try {
      await _digest();
    } on Object catch (e) {
      log.log('Digest', LogLevel.warn, 'daily digest failed: ${e.runtimeType}');
    }
    if (await _guardRunning()) {
      // A notice posted just before the app started the Guard goes (Jobs L2).
      await ProtectionReminder.clear();
      return; // the Guard drains its own queue
    }
    // Reminder failures must not block durable local file cleanup.
    try {
      if (await ProtectionReminder.remindOnce(wanted: await _wanted())) {
        // The UI could have started or disabled protection during the post.
        final running = await _guardRunning();
        if (running || !await _wanted()) await ProtectionReminder.clear();
        if (running) return;
      }
    } on Object catch (e) {
      log.log('Background', LogLevel.warn, 'protection reminder failed: ${e.runtimeType}');
    }
    await _drain();
  }

  static Future<void> _drainQueue(Log log) async {
    final db = await openMemoryDatabase(KeystoreSecretStore());
    try {
      await drainJobQueue(db, log: log);
    } finally {
      db.close();
    }
  }
}
