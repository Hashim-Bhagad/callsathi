/// Sealed recordings whose audio key the phone lost.
///
/// flutter_secure_storage returns null only when a key entry is gone (a
/// Keystore error throws, and `resetOnError` is off). If the audio key is
/// gone while sealed files are still on disk, those files can never be
/// opened again. Bootstrap then makes a new key, so new recordings keep
/// working, and lists the old files here. Settings shows how many there
/// are and offers to delete them, instead of each one failing on its own
/// with a message that suggests it was deleted.
library;

import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_vault.dart';

class LockedAudio {
  LockedAudio(this.prefs, this.vault);

  final SharedPreferences prefs;
  final AudioVault vault;

  static const prefsKey = 'audio_locked_files_v1';

  /// Bootstrap, after a missing audio key was replaced: every sealed file
  /// now on disk was sealed with the lost key.
  Future<void> remember(List<String> paths) async {
    if (paths.isEmpty) return;
    final all = {...?prefs.getStringList(prefsKey), ...paths}.toList()..sort();
    await prefs.setStringList(prefsKey, all);
  }

  /// The listed files still on disk.
  Future<List<String>> pending() async => [
    for (final path in prefs.getStringList(prefsKey) ?? const <String>[])
      if (await File(path).exists()) path,
  ];

  /// Deletes the listed files (only from the vault's own folders) and the
  /// list. Returns how many were removed.
  Future<int> deleteAll() async {
    final paths = await pending();
    for (final path in paths) {
      await vault.delete(path);
    }
    await prefs.remove(prefsKey);
    return paths.length;
  }
}

/// Null off Android and in tests: nothing is locked. Bootstrap overrides it.
final lockedAudioProvider = Provider<LockedAudio?>((ref) => null);

/// The locked files still on disk, for Settings.
final lockedAudioFilesProvider = FutureProvider<List<String>>(
  (ref) async => await ref.watch(lockedAudioProvider)?.pending() ?? const <String>[],
);
