/// Work that runs when no call is active, outside the Guard's event loop:
/// the retention sweep and the job-queue drain. Each receives its own Memory
/// connection (opened with `openMemoryDatabase`, so sqlite-vec is registered).
library;

import 'package:callsathi_core/ask.dart' show BlobScanIndex, chooseVectorIndex;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart'
    show AfterCallPipeline, JobKind, MemoryStore, PersonLifecycle, PrivateGate, drainCleanupJobs;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/api_keys.dart';
import '../data/cloud_clients.dart';
import '../data/providers.dart' show ProfileKeys;
import '../platform/adapters/connectivity.dart';
import '../platform/adapters/notifier.dart';
import '../platform/adapters/recording_source.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/adapters/vault_stt.dart';
import '../platform/adapters/widget_refresher.dart';
import '../platform/audio_vault.dart';

/// Daily: delete audio past `audio_expires_at` unless pinned, and unpinned
/// Proof clips of expired calls (core `PersonLifecycle.sweepRetention`), then
/// refresh the widget (it also redraws at midnight).
Future<void> runRetentionSweep(
  MemoryDatabase db, {
  required WidgetRefresher widget,
  required Log log,
  SecretStore? secrets,
}) async {
  final gate = await PrivateGate.open(db, secrets ?? KeystoreSecretStore());
  final store = MemoryStore(db, gate: gate);
  final lifecycle = PersonLifecycle(
    store: store,
    files: AudioVault.device,
    // The sweep never reads vectors; the blob scan needs no extension.
    vectors: BlobScanIndex(db, reason: 'retention sweep'),
    widget: widget,
    log: log,
  );
  final r = await lifecycle.sweepRetention();
  await store.promises.refreshWidget(widget);
  log.log(
    'Retention',
    LogLevel.info,
    'retention sweep: ${r.audioDeleted} audio, ${r.clipsDeleted} clips deleted, ${r.failedFiles} failed',
  );
}

/// The job kinds a background drain leaves queued. Without the recording
/// opt-in, nothing made from call audio runs, but Notes and Person edits are
/// still embedded for meaning search (Jobs L5).
Set<String>? backgroundSkipKinds({required bool recordingOptIn}) =>
    recordingOptIn ? null : JobKind.fromCallAudio;

/// When the Guard was killed: run due jobs (find_recording -> stt_submit ->
/// stt_poll -> digest -> embed) through the core AfterCallPipeline, the same
/// way the Guard's job queue would. Without both API keys the cloud steps
/// cannot run, so the jobs stay queued for a build that has the keys.
Future<void> drainJobQueue(MemoryDatabase db, {required Log log, SecretStore? secrets}) async {
  // Erasure and retention must finish even if consent or keys were removed.
  await drainCleanupJobs(db, files: AudioVault.device, log: log);
  if (!ApiKeys.hasFireworks || !ApiKeys.hasSarvam) {
    log.log('Jobs', LogLevel.info, 'cloud jobs skipped: API keys not set');
    return;
  }
  // A killed Guard must not let WorkManager bypass the recording opt-in.
  final prefs = await SharedPreferences.getInstance();
  await prefs.reload();
  final skipKinds = backgroundSkipKinds(recordingOptIn: prefs.getBool(ProfileKeys.recordingOptIn) == true);
  final gate = await PrivateGate.open(db, secrets ?? KeystoreSecretStore());
  final fireworks = CloudClients.fireworks();
  final stt = CloudClients.sarvamBatch();
  final backup = CloudClients.sttBackup();
  final connectivity = DeviceConnectivity();
  try {
    // In airplane mode, do not start cloud jobs on the default guess (L3).
    await connectivity.ready;
    final pipeline = AfterCallPipeline(
      store: MemoryStore(db, gate: gate),
      recordings: DeviceRecordingSource(),
      stt: VaultStt(stt, AudioVault.device),
      sttBackup: backup == null ? null : VaultSttBackup(backup, AudioVault.device),
      files: AudioVault.device,
      llm: fireworks,
      embeddings: CloudClients.embeddings(fireworks),
      vectors: await chooseVectorIndex(db, forceBlob: ApiKeys.forceBlobIndex, log: log),
      connectivity: connectivity,
      notifier: LocalNotifier(),
      widget: HomeScreenWidgetRefresher(),
      log: log,
      // An Unsaved person's first calls get an inquiry brief.
      inquiryBriefs: true,
    );
    final ran = await pipeline.drain(skipKinds: skipKinds);
    log.log('Jobs', LogLevel.info, 'job-queue drain: $ran jobs run');
  } finally {
    fireworks.close();
    stt.close();
    backup?.close();
    await connectivity.dispose();
  }
}
