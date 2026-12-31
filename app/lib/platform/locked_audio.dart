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

import 'package:callsathi_core/callsathi_core.dart' show MemoryDatabase;
import 'package:callsathi_core/memory.dart' show liveTranscriptKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audio_vault.dart';

class LockedAudio {
  LockedAudio(this.prefs, this.vault, {this.memory});

  final SharedPreferences prefs;
  final AudioVault vault;

  /// The Memory file, when open: rows that name a deleted file are cleared.
  final MemoryDatabase? Function()? memory;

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

  /// Deletes the listed files (only from the vault's own folders). Memory
  /// no longer points at them: a Call has no audio (and a transcription
  /// still waiting for it stops, keeping the Call as metadata only), a
  /// Proof clip has no file. A file that could not be deleted stays listed.
  /// Returns how many were removed.
  Future<int> deleteAll() async {
    final paths = await pending();
    final gone = <String>[];
    final failed = <String>[];
    for (final path in paths) {
      try {
        await vault.delete(path);
        gone.add(path);
      } on Object {
        failed.add(path);
      }
    }
    if (failed.isEmpty) {
      await prefs.remove(prefsKey);
    } else {
      await prefs.setStringList(prefsKey, failed);
    }
    _forget(gone);
    return gone.length;
  }

  void _forget(List<String> paths) {
    final m = memory?.call();
    if (m == null || paths.isEmpty) return;
    try {
      m.transaction(() {
        for (final path in paths) {
          final calls = [for (final r in m.db.select('SELECT id FROM call WHERE audio_path = ?', [path])) r['id'] as int];
          for (final id in calls) {
            m.db.execute(
              "UPDATE job SET state = 'cancelled', lease_until = NULL, claim_token = NULL "
              "WHERE call_id = ? AND kind = 'stt_submit' AND state IN ('queued','running')",
              [id],
            );
            m.db.execute(
              "UPDATE call SET audio_path = NULL, ingest_state = CASE WHEN ingest_state IN ('transcribing','queued_offline') "
              "AND NOT EXISTS (SELECT 1 FROM job WHERE call_id = call.id AND state IN ('queued','running')) "
              "THEN 'metadata_only' ELSE ingest_state END WHERE id = ?",
              [id],
            );
            m.db.execute(
              "DELETE FROM meta WHERE key = ? AND EXISTS (SELECT 1 FROM call WHERE id = ? AND ingest_state = 'metadata_only')",
              [liveTranscriptKey(id), id],
            );
          }
          m.db.execute('UPDATE proof_clip SET file_path = NULL WHERE file_path = ?', [path]);
        }
      });
    } on Object {
      // Memory closing: the rows name files that are gone, which the player
      // reports as no audio.
    }
  }
}

/// Null off Android and in tests: nothing is locked. Bootstrap overrides it.
final lockedAudioProvider = Provider<LockedAudio?>((ref) => null);

/// The locked files still on disk, for Settings.
final lockedAudioFilesProvider = FutureProvider<List<String>>(
  (ref) async => await ref.watch(lockedAudioProvider)?.pending() ?? const <String>[],
);
