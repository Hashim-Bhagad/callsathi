/// The User's own side of their chats, from the encrypted backup WhatsApp
/// itself keeps on the phone. Optional: it needs the 64-digit key and access
/// to files. Read again each time WhatsApp writes a new one, once a day.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

/// Where the phone keeps the key and the file.
abstract interface class WhatsAppBackupAccess {
  Future<Uint8List?> key();
  Future<void> setKey(Uint8List? key);

  /// Android's "All files access": the folder is WhatsApp's.
  Future<bool> isAllowed();
  Future<void> openSettings();

  /// The newest encrypted backup, or null.
  Future<File?> file();

  /// App-private, for the opened database. It is deleted within seconds.
  Future<Directory> workFolder();
}

class DeviceWhatsAppBackupAccess implements WhatsAppBackupAccess {
  const DeviceWhatsAppBackupAccess();
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false, storageNamespace: 'callsathi_whatsapp'),
  );
  static const _key = 'backup_key_v1';
  static const _files = [
    '/storage/emulated/0/Android/media/com.whatsapp/WhatsApp/Databases/msgstore.db.crypt15',
    '/storage/emulated/0/Android/media/com.whatsapp.w4b/WhatsApp Business/Databases/msgstore.db.crypt15',
  ];

  @override
  Future<Uint8List?> key() async {
    final v = await _storage.read(key: _key);
    return v == null ? null : base64Decode(v);
  }

  @override
  Future<void> setKey(Uint8List? key) =>
      key == null ? _storage.delete(key: _key) : _storage.write(key: _key, value: base64Encode(key));

  @override
  Future<bool> isAllowed() => Permission.manageExternalStorage.isGranted;

  @override
  Future<void> openSettings() => Permission.manageExternalStorage.request();

  @override
  Future<File?> file() async {
    ({File file, DateTime at})? newest;
    for (final path in _files) {
      final f = File(path), s = await f.stat();
      if (s.type == FileSystemEntityType.file && (newest == null || s.modified.isAfter(newest.at))) newest = (file: f, at: s.modified);
    }
    return newest?.file;
  }

  @override
  Future<Directory> workFolder() => getTemporaryDirectory();
}

/// Why the User's side could not be read, in plain words.
enum BackupTrouble {
  noAccess("CallSathi can't open WhatsApp's folder. Allow access to all files."),
  noFile('No encrypted backup on this phone yet. In WhatsApp, open Chat backup and tap Back up.'),
  wrongKey("This key doesn't open the backup. Copy all 64 digits and letters from WhatsApp."),
  noSpace('Not enough free space on this phone to open the backup. Free up some space and try again.'),
  damaged("The backup isn't complete yet. Try again when WhatsApp has finished it."),
  unknown('This version of WhatsApp writes its backup in a way CallSathi cannot read yet.');

  const BackupTrouble(this.text);
  final String text;
}

class WhatsAppBackup {
  WhatsAppBackup(this.m, this.access, {this.log = const NullLog()});
  final MemoryDatabase m;
  final WhatsAppBackupAccess access;
  final Log log;

  static const _onKey = 'chat:whatsapp_backup_on', _fileKey = 'chat:whatsapp_backup_file', _troubleKey = 'chat:whatsapp_backup_trouble';

  /// Without touching the Keystore.
  bool get isOn => m.getMeta(_onKey) == '1';

  /// When WhatsApp wrote the backup read last.
  int? get readAtMs => int.tryParse(m.getMeta(_fileKey) ?? '');
  BackupTrouble? get trouble => BackupTrouble.values.asNameMap()[m.getMeta(_troubleKey)];

  /// Keeps [key] only when it opens the backup. Null when it did.
  Future<BackupTrouble?> connect(Uint8List key, WhatsAppStore store, List<SavedContactInfo> contacts) async {
    final (:trouble, changed: _) = await _read(key, store, contacts);
    if (trouble != null) {
      m.setMeta(_troubleKey, null);
      return trouble;
    }
    if (!store.isOn) return null;
    await access.setKey(key);
    m.setMeta(_onKey, '1');
    return null;
  }

  /// Forgets the key and deletes any opened backup left in the cache folder.
  Future<void> disconnect() async {
    for (final k in const [_onKey, _fileKey, _troubleKey]) {
      m.setMeta(k, null);
    }
    await access.setKey(null);
    await sweep(all: true);
  }

  /// Deletes opened backup files left behind by a kill: those older than five
  /// minutes, as a newer one can be a backup being opened right now, or with
  /// [all] every one.
  Future<void> sweep({bool all = false}) => sweepOrphans(access, all: all);

  /// Reads the backup when WhatsApp wrote a new one. Returns how many messages
  /// were new, edited or deleted.
  Future<int> check(WhatsAppStore store, List<SavedContactInfo> contacts) async {
    if (!isOn || !store.isOn) return 0;
    final key = await access.key();
    if (key == null) {
      // The phone lost it (its data was restored): ask for it again.
      await disconnect();
      return 0;
    }
    return (await _read(key, store, contacts, onlyNew: true)).changed;
  }

  Future<({BackupTrouble? trouble, int changed})> _read(
    Uint8List key,
    WhatsAppStore store,
    List<SavedContactInfo> contacts, {
    bool onlyNew = false,
  }) async {
    BackupTrouble? trouble;
    var changed = 0;
    // One per read: the app and the Guard can both be here.
    final folder = Directory('${(await access.workFolder()).path}/wa_backup');
    final open = File('${folder.path}/${DateTime.now().microsecondsSinceEpoch}.db');
    try {
      await sweepOrphans(access);
      if (!await access.isAllowed()) {
        trouble = BackupTrouble.noAccess;
      } else if (await access.file() case final file?) {
        final at = (await file.lastModified()).millisecondsSinceEpoch;
        if (onlyNew && at == readAtMs) {
          // Read already, and it can be reached again.
          m.setMeta(_troubleKey, null);
          return (trouble: null, changed: 0);
        }
        await folder.create(recursive: true);
        final since = store.clock.nowMs() - WhatsAppStore.keepMessages.inMilliseconds;
        final chats = await _open(file.path, key, open.path, since);
        // Turned off meanwhile.
        if (!store.isOn) return (trouble: null, changed: 0);
        changed = store.takeBackup(chats, contacts);
        m.setMeta(_fileKey, '$at');
        log.log('CallSathiChat', LogLevel.info, 'WhatsApp backup read: $changed messages new or changed');
      } else {
        trouble = BackupTrouble.noFile;
      }
    } on BackupException catch (e) {
      trouble = switch (e.problem) {
        BackupProblem.wrongKey => BackupTrouble.wrongKey,
        BackupProblem.damaged => BackupTrouble.damaged,
        BackupProblem.notEncryptedBackup || BackupProblem.unknownLayout => BackupTrouble.unknown,
      };
    } on FileSystemException catch (e) {
      trouble = e.osError?.errorCode == 28 ? BackupTrouble.noSpace : BackupTrouble.damaged;
    } finally {
      if (open.existsSync()) open.deleteSync();
    }
    if (trouble != null) log.log('CallSathiChat', LogLevel.warn, 'WhatsApp backup not read: ${trouble.name}');
    m.setMeta(_troubleKey, trouble?.name);
    return (trouble: trouble, changed: changed);
  }

  /// Not a closure in [_read]: an isolate must not be sent the database.
  static Future<List<WhatsAppNotice>> _open(String backup, Uint8List key, String out, int sinceMs) => Isolate.run(() {
    final db = File(out);
    decryptBackup(File(backup), key, db);
    return readBackupChats(db, sinceMs: sinceMs);
  });

  /// An opened backup left behind when the app was killed holds every chat.
  static Future<void> sweepOrphans(WhatsAppBackupAccess access, {bool all = false}) async {
    try {
      final folder = Directory('${(await access.workFolder()).path}/wa_backup');
      if (!folder.existsSync()) return;
      if (all) {
        folder.deleteSync(recursive: true);
        return;
      }
      final old = DateTime.now().subtract(const Duration(minutes: 5));
      for (final f in folder.listSync()) {
        try {
          if (f.statSync().modified.isBefore(old)) f.deleteSync(recursive: true);
        } on FileSystemException {
          // Already deleted by another engine.
        }
      }
    } on Object {
      // Best effort: never block start or delete.
    }
  }
}
