/// The core services the app engine builds over its Memory connection:
/// PersonLifecycle (delete, Mark Private, retention), AskService and the
/// AfterCallPipeline behind "Pick the recording".
library;

import 'dart:async';

import 'package:callsathi_core/ask.dart' show AskService;
import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart'
    show
        AfterCallPipeline,
        AudioFiles,
        EnglishStatus,
        JobKind,
        MemoryStore,
        PersonLifecycle,
        PrivateGate,
        SttBackup,
        SttBatch,
        TranscriptTranslator;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/adapters/notifier.dart' show LocalNotifier;
import '../platform/adapters/vault_stt.dart';
import '../platform/audio_vault.dart';
import '../platform/platform_api.dart' show RecordingPickHooks, platformApiProvider;
import '../platform/providers.dart';
import 'api_keys.dart';
import 'cloud_clients.dart';
import 'providers.dart' show memoryDatabaseProvider, profileProvider, usingSampleProvider;

/// Builds the core PersonLifecycle. Files are the absolute paths Memory
/// stores (app-private audio under `audioDir()`, Proof clips); a dialer
/// content URI is not a file, so it is skipped and the UI mentions the
/// dialer's own copies.
PersonLifecycle buildLifecycle(
  MemoryDatabase db, {
  required PrivateGate gate,
  required VectorIndex vectors,
  WidgetRefresher? widget,
  AudioFiles? files,
  Log log = const NullLog(),
}) => PersonLifecycle(
  store: MemoryStore(db, gate: gate),
  files: files ?? AudioVault.device,
  vectors: vectors,
  widget: widget,
  log: log,
);

/// PersonLifecycle over the app engine's Memory: the Keystore-keyed Private
/// gate, the chosen VectorIndex and the home-screen widget.
final personLifecycleProvider = FutureProvider<PersonLifecycle>((ref) async {
  final db = ref.watch(memoryDatabaseProvider);
  final widget = tryReadPort(ref, widgetRefresherProvider);
  final log = ref.watch(logProvider);
  final gateF = ref.watch(privateGateProvider.future);
  final vectorsF = ref.watch(vectorIndexProvider.future);
  return buildLifecycle(db, gate: await gateF, vectors: await vectorsF, widget: widget, log: log);
});

/// Fireworks as both the Ask model and the embeddings. Null without a key.
final fireworksClientProvider = Provider<FireworksClient?>((ref) {
  if (!ApiKeys.hasFireworks) return null;
  final c = CloudClients.fireworks();
  ref.onDispose(c.close);
  return c;
});

/// The core Ask facade over the app engine's Memory. Fails when there is no
/// Fireworks key (callers check [ApiKeys.hasFireworks] first).
final askServiceProvider = FutureProvider<AskService>((ref) async {
  final fireworks = ref.watch(fireworksClientProvider);
  if (fireworks == null) throw StateError('FIREWORKS_API_KEY is not set');
  final db = ref.watch(memoryDatabaseProvider);
  final connectivity = tryReadPort(ref, connectivityProvider);
  final log = ref.watch(logProvider);
  final index = await ref.watch(vectorIndexProvider.future);
  // check_calendar and add_event's Free or Busy read the phone's calendar
  // only when the User has allowed it; Ask never asks for the permission.
  final calendar = ref.watch(platformApiProvider).calendar;
  final contacts = tryReadPort(ref, contactsSourceProvider);
  return AskService(
    db: db,
    index: index,
    embeddings: fireworks,
    llm: fireworks,
    connectivity: connectivity,
    log: log,
    calendar: calendar,
    // Their names are hidden in the messages Ask reads.
    contacts: () async => await contacts?.all() ?? const [],
  );
});

// ------------------------------------------------------------ English transcript

/// Makes the English lines of a Call's transcript, the first time the User
/// reads it in English (core `TranscriptTranslator`: Fireworks over the app
/// engine's Memory, behind the Private gate). Without the key it answers
/// offline; for the Sample it answers not eligible and sends nothing.
final ensureEnglishProvider = Provider<Future<EnglishStatus> Function(int callId)>((ref) {
  final fireworks = ref.watch(fireworksClientProvider);
  final db = ref.watch(memoryDatabaseProvider);
  final connectivity = tryReadPort(ref, connectivityProvider);
  final log = ref.watch(logProvider);
  Future<TranscriptTranslator>? translator;
  return (callId) async {
    if (fireworks == null) return EnglishStatus.offline;
    if (ref.read(usingSampleProvider)) return EnglishStatus.notEligible;
    final TranscriptTranslator t;
    try {
      t = await (translator ??= ref.read(privateGateProvider.future).then(
        (gate) => TranscriptTranslator(
          store: MemoryStore(db, gate: gate),
          llm: fireworks,
          connectivity: connectivity,
          log: log,
        ),
      ));
    } on Object {
      translator = null;
      return EnglishStatus.failed;
    }
    return t.ensureEnglish(callId);
  };
});

// ------------------------------------------------------------ After-call pipeline

/// The core AfterCallPipeline over the app engine's Memory, built from the
/// same parts as the Guard's job-queue drain (`guard/background_hooks.dart`):
/// the Private gate, the device recordings, Sarvam and Fireworks, the chosen
/// VectorIndex, Connectivity, the notifier and the widget.
///
/// Without both API keys the cloud steps cannot run, so the pipeline sees
/// the network as down: a picked recording is still copied and attached, and
/// its transcription stays queued for a build that has the keys.
final afterCallPipelineProvider = FutureProvider<AfterCallPipeline>((ref) async {
  final db = ref.watch(memoryDatabaseProvider);
  final log = ref.watch(logProvider);
  final recordings = ref.watch(recordingSourceProvider);
  final notifier = ref.watch(notifierProvider);
  final widget = ref.watch(widgetRefresherProvider);
  final gateF = ref.watch(privateGateProvider.future);
  final vectorsF = ref.watch(vectorIndexProvider.future);
  final fireworks = ref.watch(fireworksClientProvider);

  final hasKeys = fireworks != null && ApiKeys.hasSarvam;
  SttBatch stt = const _NoCloud();
  SttBackup? sttBackup;
  if (hasKeys) {
    final sarvam = CloudClients.sarvamBatch();
    ref.onDispose(sarvam.close);
    stt = VaultStt(sarvam, AudioVault.device);
    if (CloudClients.sttBackup() case final backup?) {
      ref.onDispose(backup.close);
      sttBackup = VaultSttBackup(backup, AudioVault.device);
    }
  }
  return AfterCallPipeline(
    store: MemoryStore(db, gate: await gateF),
    recordings: recordings,
    files: AudioVault.device,
    stt: stt,
    sttBackup: sttBackup,
    llm: hasKeys ? fireworks : const _NoCloud(),
    embeddings: hasKeys ? CloudClients.embeddings(fireworks) : const _NoCloud(),
    vectors: await vectorsF,
    connectivity: hasKeys ? ref.watch(connectivityProvider) : const _NoCloud(),
    notifier: notifier,
    widget: widget,
    log: log,
    // An Unsaved person's first calls get an inquiry brief.
    inquiryBriefs: true,
    // With call audio off, no drain started here runs a step made from call
    // audio, the same filter WorkManager uses (`backgroundSkipKinds`).
    skipKindsNow: () => callAudioAllowed(ref) ? null : JobKind.fromCallAudio,
  );
});

/// Whether the User allows steps made from call audio right now (the
/// recording opt-in), read at the moment of the action, not when the
/// pipeline was built.
bool callAudioAllowed(Ref ref) => ref.read(profileProvider).recordingOptIn;

/// "Pick the recording" and "Try again" over [afterCallPipelineProvider]: the
/// core's `candidatesForPick`, `pickRecording`, `skipPick` and `retryFailed`.
/// `platformOverrides()` installs it as `recordingPickHooksProvider`.
RecordingPickHooks recordingPickHooks(Ref ref) => RecordingPickHooks(
  candidates: (callId) async => (await ref.read(afterCallPipelineProvider.future)).candidatesForPick(callId),
  // The screen waits for the choice to be saved, not for every queued job:
  // the queue runs on in the background, as for "Try again".
  onPicked: (callId, chosen) async =>
      (await ref.read(afterCallPipelineProvider.future)).pickRecording(callId, chosen, waitForQueue: false),
  onSkip: (callId) async => (await ref.read(afterCallPipelineProvider.future)).skipPick(callId, waitForQueue: false),
  tryAgain: (callId) async {
    // Call audio turned off while a retry waits: nothing made from it runs.
    if (!callAudioAllowed(ref)) return false;
    final pipeline = await ref.read(afterCallPipelineProvider.future);
    // A Call waiting to try a step again runs it now ("Try again now").
    if (await pipeline.retryNow(callId)) return true;
    if (!pipeline.retryFailed(callId)) return false;
    // It is being tried again: its failure notice is out of date.
    unawaited(LocalNotifier.cancelFailed(callId));
    // The Guard's drain also picks the job up; one shared run either way.
    unawaited(pipeline.drain().then((_) {}, onError: (Object _) {}));
    return true;
  },
);

/// Stands in for the cloud when the API keys are not set. It reports the
/// network as down, so the pipeline never calls the other members; if one is
/// called anyway it throws, and the job retries later.
class _NoCloud implements SttBatch, LlmClient, EmbeddingApi, Connectivity {
  const _NoCloud();

  @override
  bool get isOnline => false;

  @override
  Stream<bool> get changes => const Stream.empty();

  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('API keys are not set');
}
