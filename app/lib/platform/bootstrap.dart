/// App-engine startup for the Android layer. `main.dart` calls
/// [platformOverrides] before `runApp` and passes the result to
/// `ProviderScope(overrides: ...)`.
library;

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:shared_preferences/shared_preferences.dart';

import '../data/core_services.dart' show recordingPickHooks;
import '../data/providers.dart' show memoryDatabaseProvider;
import '../guard/background_jobs.dart';
import '../guard/guard_service.dart';
import 'adapters/secret_store.dart';
import 'android_platform_api.dart';
import 'audio_vault.dart';
import 'deep_links.dart';
import 'locked_audio.dart';
import 'dev_log.dart';
import 'platform_api.dart';
import 'providers.dart';
import 'storage.dart';

/// Initialises the plugins the app engine owns and returns the Riverpod
/// overrides that swap the fakes for the Android implementations:
/// [platformApiProvider], [memoryDatabaseProvider] (the Keystore-keyed
/// SQLite3MultipleCiphers file), [recordingPickHooksProvider] (the core
/// AfterCallPipeline) and the port providers in `providers.dart`.
///
/// Requires `WidgetsFlutterBinding.ensureInitialized()` first.
Future<List<Override>> platformOverrides() async {
  const log = DevLog();
  final secrets = KeystoreSecretStore();
  // Create the keys here, before the Guard can start, so two engines never
  // race to create them.
  final hadAudioKey = await secrets.hasAudioKey();
  await secrets.ensureKeys();
  MemoryDatabase? db;
  final locked = LockedAudio(await SharedPreferences.getInstance(), AudioVault.device, memory: () => db);
  if (!hadAudioKey) {
    // Sealed files with no key: the phone lost it, and they can never be
    // opened again. The new key keeps new recordings working; Settings
    // offers to delete the old files.
    try {
      final orphaned = await AudioVault.device.sealedFiles();
      if (orphaned.isNotEmpty) {
        await locked.remember(orphaned);
        log.log('Bootstrap', LogLevel.error, 'Audio key was missing; ${orphaned.length} recordings are locked');
      }
    } on Object catch (e) {
      log.log('Bootstrap', LogLevel.warn, 'Locked audio check failed: ${e.runtimeType}');
    }
  }
  try {
    await AudioVault.device.sweep();
  } on Object catch (e) {
    log.log('Bootstrap', LogLevel.warn, 'Audio cleanup failed: ${e.runtimeType}');
  }

  // The app engine's own Memory connection. If the startup check fails
  // (e.g. cipher missing or incompatible FTS5 file), the screens keep the
  // in-memory default and the labelled sample rather than storing anything
  // unencrypted.
  try {
    final open = db = await openMemoryDatabase(secrets);
    if (!open.info.fts5) {
      log.log('Bootstrap', LogLevel.warn, 'SQLite FTS5 unavailable; using LIKE search fallback');
    }
    // Sealed files no row names (a process killed between writing a copy
    // and committing it). Locked files wait for the User in Settings.
    final known = {...knownAudioPaths(open), ...await locked.pending()};
    final removed = await AudioVault.device.sweepOrphans(known);
    if (removed > 0) log.log('Bootstrap', LogLevel.info, 'removed $removed unused recordings');
  } on Object catch (e) {
    log.log('Bootstrap', LogLevel.error, 'Memory did not open: ${e.runtimeType}');
  }

  GuardService.init();
  await DeepLinks.start();
  try {
    await BackgroundJobs.register();
  } on Object catch (e) {
    log.log('Bootstrap', LogLevel.warn, 'background jobs not registered: ${e.runtimeType}');
  }

  final openDb = db;
  final api = AndroidPlatformApi(
    storeInfo: openDb == null ? null : () => openDb.info,
    vectorIndexName: () => VectorIndexStatus.current?.label,
  );
  return [
    platformApiProvider.overrideWithValue(api),
    secretStoreProvider.overrideWithValue(secrets),
    lockedAudioProvider.overrideWithValue(locked),
    if (openDb != null) memoryDatabaseProvider.overrideWithValue(openDb),
    recordingPickHooksProvider.overrideWith(recordingPickHooks),
    ...portOverrides(),
  ];
}
