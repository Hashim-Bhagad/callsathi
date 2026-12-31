import 'package:callsathi_core/ask.dart' show chooseVectorIndex;
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/trust.dart' show ModelThresholds, TrustPolicy;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/api_keys.dart';
import '../data/cloud_clients.dart';
import '../data/memory_repo.dart' show MemoryRepo;
import '../data/providers.dart' show ProfileKeys, sarvamLanguageCode;
import '../platform/adapters/call_log_source.dart';
import '../platform/adapters/connectivity.dart';
import '../platform/adapters/contacts_source.dart';
import '../platform/adapters/ear_voice.dart';
import '../platform/adapters/npu_voiceguard_engine.dart';
import '../platform/adapters/notifier.dart';
import '../platform/adapters/overlay_sink.dart';
import '../platform/adapters/recording_source.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/adapters/sms_gateway.dart';
import '../platform/adapters/vault_stt.dart';
import '../platform/adapters/widget_refresher.dart';
import '../platform/audio_vault.dart';
import '../platform/build_variant.dart';
import '../platform/phone_numbers.dart';
import '../platform/storage.dart';
import 'background_hooks.dart' show backgroundSkipKinds;
import 'guard_brain.dart';
import 'mic_capture.dart';
import 'speaker_watch.dart';

/// Construct all resources in the Guard engine. Failure to load encrypted
/// Memory or its privacy key must leave the mic completely unbound.
Future<GuardBrain> createGuardBrain({
  required OverlayWindowSink overlay,
  required void Function(Map<String, Object?>) sendToApp,
  required Log log,
}) async {
  final secrets = KeystoreSecretStore();
  final db = await openMemoryDatabase(secrets);
  DeviceConnectivity? network;
  FireworksClient? fireworks;
  SarvamBatchClient? batch;
  SttBackupClient? backup;
  Future<void> close() async {
    fireworks?.close();
    batch?.close();
    backup?.close();
    try {
      await network?.dispose();
    } finally {
      db.close();
    }
  }

  try {
    final gate = await PrivateGate.open(db, secrets);
    final store = MemoryStore(db, gate: gate);
    final prefs = await SharedPreferences.getInstance();
    overlay.selection = () => OverlayPath.selected(prefs);
    final connectivity = network = DeviceConnectivity();
    final client = fireworks = CloudClients.fireworks();
    final stt = batch = CloudClients.sarvamBatch();
    final sttBackup = backup = CloudClients.sttBackup();
    final llm = ApiKeys.hasFireworks ? client : _UnavailableLlm();
    RealtimeTranscriber realtime() {
      if (!ApiKeys.hasSarvam) throw StateError('Transcription unavailable');
      return CloudClients.sarvamRealtime(clock: store.clock, log: log);
    }

    final pipeline = AfterCallPipeline(
      store: store,
      recordings: _GuardRecordings(prefs),
      stt: VaultStt(stt, AudioVault.device),
      sttBackup: sttBackup == null ? null : VaultSttBackup(sttBackup, AudioVault.device),
      files: AudioVault.device,
      llm: llm,
      embeddings: CloudClients.embeddings(client),
      vectors: await chooseVectorIndex(db, forceBlob: ApiKeys.forceBlobIndex, log: log),
      connectivity: _IngestConnectivity(connectivity),
      notifier: LocalNotifier(),
      widget: HomeScreenWidgetRefresher(),
      log: log,
      // An Unsaved person's first calls get an inquiry brief.
      inquiryBriefs: true,
      // Without call audio, Notes and Person edits are still embedded, while
      // call-audio steps stay queued (same filter as core_services and WorkManager).
      skipKindsNow: () => backgroundSkipKinds(recordingOptIn: prefs.getBool(ProfileKeys.recordingOptIn) == true),
    );
    final guard = GuardBrain(
      pipeline: pipeline,
      scheduler: SystemScheduler(),
      contacts: DeviceContactsSource(log: log),
      callLog: DeviceCallLogSource(),
      files: VaultCaptureFiles(AudioVault.device),
      voiceGuard: VoiceGuardChooser.device(log: log),
      realtimeFactory: realtime,
      llm: llm,
      sms: TelephonySmsGateway(log: log),
      overlay: overlay,
      connectivity: connectivity,
      settings: guardSettings(prefs, db),
      readSettings: () async {
        // The app writes the legacy SharedPreferences store in its engine.
        await prefs.reload();
        return guardSettings(prefs, db);
      },
      pcm: GuardPcmSource(prefs, log: log),
      speaker: SpeakerWatch(),
      sendToApp: sendToApp,
      log: log,
      closeResources: close,
      sendToOverlay: overlay.sendExtra,
      earVoice: EarVoice(clock: store.clock, log: log),
    );
    overlay.scope = () => (token: guard.token, challengeId: guard.challengeId, pitchMode: guard.pitchMode);
    overlay.helpOffer = () => guard.helpOffer;
    overlay.voiceOnly = () => guard.voiceOnly;
    return guard;
  } catch (_) {
    await close();
    rethrow;
  }
}

/// Who gets the Likely scam SMS. None in the download APK: it cannot send
/// SMS (no SEND_SMS), so the alert is never attempted there, even when the
/// full APK saved a contact before.
String? emergencyContactFor(SharedPreferences prefs, {BuildVariant variant = BuildVariant.current}) =>
    variant.isDownload ? null : toE164(prefs.getString(ProfileKeys.emergencyE164));

GuardSettings guardSettings(SharedPreferences prefs, MemoryDatabase db) {
  final language = sarvamLanguageCode(prefs.getString(ProfileKeys.language) ?? '');
  final profile = UserProfile(
    name: prefs.getString(ProfileKeys.name),
    languageCode: language,
    businessTerms: prefs.getStringList(ProfileKeys.terms) ?? const [],
  );
  return (
    recordingAllowed: prefs.getBool(ProfileKeys.recordingOptIn) ?? false,
    brain: BrainSettings(
      userName: profile.name ?? '',
      emergencyContactE164: emergencyContactFor(prefs),
      languageCode: profile.languageCode,
      livenessLanguage: language.split('-').first,
      keyterms: buildKeyterms(db, profile),
      policy: _policy(db),
      allowSavedOptIn: true,
      // Tier 2 every 20 s (FINAL_PLAN 6.2). TrustSession runs it only on a
      // streamed call with an Unsaved person; its replies also fill the chips.
      periodicConfirm: true,
      pitchMode: prefs.getBool(ProfileKeys.pitchMode) ?? false,
      liveCheckAllCalls: prefs.getBool(ProfileKeys.liveCheckAllCalls) ?? false,
    ),
  );
}

TrustPolicy _policy(MemoryDatabase db) {
  var policy = TrustPolicy.seed;
  try {
    policy = TrustPolicy.decode(db.getMeta(TrustPolicy.metaKey));
  } on FormatException {
    // A bad stored policy: the seeds, and the Debug overrides still apply.
  } on TypeError {
    // The same.
  }
  final Map<String, Object?> overrides;
  try {
    overrides = MemoryRepo(db).policyOverrides();
  } on FormatException {
    return policy;
  } on TypeError {
    return policy;
  }
  // Ignore a malformed or out-of-range pair without dropping later models.
  for (final entry in overrides.entries) {
    if (entry.value case {'t_lo': num lo, 't_hi': num hi} when lo.isFinite && hi.isFinite) {
      try {
        policy = policy.withModel(entry.key, ModelThresholds.fromJson({
          't_lo': lo,
          't_hi': hi,
          'c': policy.forModel(entry.key).offset,
        }));
      } on FormatException {
        // An old override at 0 or 1: keep this model's fitted policy.
      }
    }
  }
  return policy;
}

/// Leave remote work queued without either key. Recording discovery and
/// cleanup still run locally, and Sarvam live needs only its own key.
class _IngestConnectivity implements Connectivity {
  _IngestConnectivity(this.network);
  final Connectivity network;
  @override
  bool get isOnline => ApiKeys.hasFireworks && ApiKeys.hasSarvam && network.isOnline;
  @override
  Stream<bool> get changes => network.changes.map((_) => isOnline);
}

class _GuardRecordings extends DeviceRecordingSource {
  _GuardRecordings(this.settings);
  final SharedPreferences settings;
  @override
  Future<List<RecordingCandidate>> query({required int fromMs, required int toMs}) async {
    await settings.reload();
    if (settings.getBool(ProfileKeys.recordingOptIn) != true) return const [];
    return super.query(fromMs: fromMs, toMs: toMs);
  }
}

class _UnavailableLlm implements LlmClient {
  @override
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? jsonSchema,
    String schemaName = 'output',
    double temperature = 0.2,
    int? maxTokens,
    String? reasoningEffort,
    Duration? timeout,
  }) async => throw ApiError(0, 'Confirmation unavailable');
}
