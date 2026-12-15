/// Riverpod providers for the core's ports in the app engine. Defaults throw;
/// `platformOverrides()` supplies the Android adapters, and tests override
/// them with the core's fakes (`package:callsathi_core/testing.dart`).
///
/// The Guard engine does not use Riverpod: it builds its ports directly in
/// `GuardTaskHandler`.
library;

import 'dart:math';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/callsathi_core.dart' as core show Notifier;
import 'package:callsathi_core/ask.dart' show chooseVectorIndex;
import 'package:callsathi_core/memory.dart' show PrivateGate;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override, ProviderListenable;

import '../data/api_keys.dart';
import '../data/providers.dart' show memoryDatabaseProvider;
import 'adapters/call_log_source.dart';
import 'adapters/connectivity.dart';
import 'adapters/contacts_source.dart';
import 'adapters/notifier.dart';
import 'adapters/recording_source.dart';
import 'adapters/widget_refresher.dart';
import 'dev_log.dart';
import 'storage.dart' show sqliteVecLoadError;

Never _missing(String name) => throw UnimplementedError('$name is not overridden; call platformOverrides()');

final secretStoreProvider = Provider<SecretStore>((ref) => _missing('secretStoreProvider'));
final contactsSourceProvider = Provider<ContactsSource>((ref) => _missing('contactsSourceProvider'));
final callLogSourceProvider = Provider<CallLogSource>((ref) => _missing('callLogSourceProvider'));
final recordingSourceProvider = Provider<RecordingSource>((ref) => _missing('recordingSourceProvider'));
final connectivityProvider = Provider<Connectivity>((ref) => _missing('connectivityProvider'));
final notifierProvider = Provider<core.Notifier>((ref) => _missing('notifierProvider'));
final widgetRefresherProvider = Provider<WidgetRefresher>((ref) => _missing('widgetRefresherProvider'));
final logProvider = Provider<Log>((ref) => const DevLog());

/// The Android adapters for the providers above (except [secretStoreProvider],
/// which bootstrap creates first).
List<Override> portOverrides() => [
  contactsSourceProvider.overrideWithValue(DeviceContactsSource()),
  callLogSourceProvider.overrideWithValue(DeviceCallLogSource()),
  recordingSourceProvider.overrideWithValue(DeviceRecordingSource()),
  connectivityProvider.overrideWith((ref) {
    final c = DeviceConnectivity();
    ref.onDispose(c.dispose);
    return c;
  }),
  notifierProvider.overrideWithValue(LocalNotifier()),
  widgetRefresherProvider.overrideWithValue(HomeScreenWidgetRefresher()),
];

/// Reads [provider], or null when it is not overridden (tests, the sample).
T? tryReadPort<T>(Ref ref, ProviderListenable<T> provider) {
  try {
    return ref.watch(provider);
  } on Object {
    return null;
  }
}

// ------------------------------------------------------------ VectorIndex

/// Which VectorIndex the core chose, and why (On-phone AI and Debug).
class VectorIndexStatus {
  const VectorIndexStatus(this.name, this.reason);

  /// `sqlite-vec` or `blob-scan`.
  final String name;
  final String reason;

  /// "sqlite-vec (sqlite-vec v0.1.6 loaded)"
  String get label => '$name ($reason)';

  /// The last index chosen in this engine, for code outside Riverpod such
  /// as `AndroidPlatformApi(vectorIndexName: () => VectorIndexStatus.current?.label)`.
  static VectorIndexStatus? current;
}

/// The VectorIndex over the app engine's Memory (ADR-0008 amendment).
/// sqlite-vec is registered in `openMemoryDatabase` before Memory opens;
/// when it did not load, the core falls back to the blob scan and says why.
final vectorIndexProvider = FutureProvider<VectorIndex>((ref) async {
  final db = ref.watch(memoryDatabaseProvider);
  final index = await chooseVectorIndex(db, forceBlob: ApiKeys.forceBlobIndex, log: ref.watch(logProvider));
  final loadError = sqliteVecLoadError;
  final reason = index.name == 'blob-scan' && loadError != null
      ? '${index.reason}; load error: $loadError'
      : index.reason;
  VectorIndexStatus.current = VectorIndexStatus(index.name, reason);
  return index;
});

/// Null until the index is chosen.
final vectorIndexStatusProvider = Provider<VectorIndexStatus?>((ref) {
  final index = ref.watch(vectorIndexProvider).value;
  return index == null ? null : VectorIndexStatus.current ?? VectorIndexStatus(index.name, index.reason);
});

// ------------------------------------------------------------ Private gate

/// The Private gate over the app engine's Memory, keyed by the Keystore
/// HMAC key. Without a [secretStoreProvider] override (tests) it uses a
/// throwaway key, so HMACs written then are never trusted later.
final privateGateProvider = FutureProvider<PrivateGate>((ref) async {
  final db = ref.watch(memoryDatabaseProvider);
  final secrets = tryReadPort(ref, secretStoreProvider);
  if (secrets == null) {
    ref.watch(logProvider).log('CallSathiMemory', LogLevel.warn, 'no SecretStore: Private gate uses a throwaway key');
    return PrivateGate.withKey(db, throwawayKey());
  }
  return PrivateGate.open(db, secrets);
});

/// 32 random bytes that are never stored.
Uint8List throwawayKey() {
  final rnd = Random.secure();
  return Uint8List.fromList(List<int>.generate(32, (_) => rnd.nextInt(256)));
}
