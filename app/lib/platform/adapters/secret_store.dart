import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// [SecretStore] on Android Keystore (flutter_secure_storage, AES-GCM with a
/// Keystore-wrapped key). Each key is 32 bytes from [Random.secure], created
/// on first use and never logged.
///
/// Call [ensureKeys] from the app engine at startup (bootstrap does), before
/// the Guard can start, so two engines never race to create a key.
class KeystoreSecretStore implements SecretStore {
  KeystoreSecretStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            // Never wipe keys on a Keystore hiccup: a new key would make
            // Memory unreadable. Fail loudly instead.
            aOptions: AndroidOptions(resetOnError: false, storageNamespace: 'callsathi_keys'),
          );

  static const _dbKey = 'memory_db_key_v1';
  static const _privateKey = 'private_number_hmac_key_v1';
  static const _audioKey = 'audio_aes_gcm_v1';

  final FlutterSecureStorage _storage;
  final Map<String, Uint8List> _cache = {};

  @override
  Future<Uint8List> databaseKey() => _getOrCreate(_dbKey);

  @override
  Future<Uint8List> privateNumberKey() => _getOrCreate(_privateKey);

  Future<void> ensureKeys() async {
    await databaseKey();
    await privateNumberKey();
    await _getOrCreate(_audioKey);
  }

  /// Whether the audio key is stored. Bootstrap asks before [ensureKeys]:
  /// a missing key while sealed files exist means the phone lost it.
  Future<bool> hasAudioKey() async => _cache.containsKey(_audioKey) || await _storage.read(key: _audioKey) != null;

  /// Only the app bootstrap creates this key. A background engine on an
  /// upgrade must never race to create a different key or replace a lost one.
  Future<Uint8List> audioKey() => _getOrCreate(_audioKey, create: false);

  Future<Uint8List> _getOrCreate(String name, {bool create = true}) async {
    final cached = _cache[name];
    if (cached != null) return cached;
    final stored = await _storage.read(key: name);
    if (stored != null) {
      final bytes = base64Decode(stored);
      if (bytes.length != 32) throw StateError('Invalid stored key');
      return _cache[name] = bytes;
    }
    if (!create) throw StateError('Audio key unavailable');
    final rnd = Random.secure();
    final fresh = Uint8List.fromList(List<int>.generate(32, (_) => rnd.nextInt(256)));
    await _storage.write(key: name, value: base64Encode(fresh));
    // Re-read: if another engine wrote first, everyone uses the stored one.
    final again = await _storage.read(key: name);
    if (again == null) throw StateError('Key was not saved');
    final bytes = base64Decode(again);
    if (bytes.length != 32) throw StateError('Invalid stored key');
    return _cache[name] = bytes;
  }
}
