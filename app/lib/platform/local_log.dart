/// A small rotating log file on the phone, for "an exportable local log"
/// (FINAL_PLAN). Every engine (app, Guard, workmanager, overlay) appends to
/// the same file in app-private storage. Debug lines are never written, and
/// long digit runs (phone numbers, OTP codes) are masked as a second guard on
/// top of the log rule (callers never pass transcript text, quotes, codes,
/// numbers, names or search text at info level or above).
library;

import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:path_provider/path_provider.dart';

abstract final class LocalLog {
  /// Both files together stay under this.
  static const maxBytes = 500 * 1024;
  static const fileName = 'callsathi.log';
  static const oldFileName = 'callsathi.log.1';
  static const exportFileName = 'callsathi-log.txt';

  static Directory? _dir;
  static Future<void>? _resolving;
  static bool _off = false;
  static final List<String> _pending = [];

  /// Tests point the log at a temp folder; null turns the file off.
  static void useDirectory(Directory? dir) {
    _dir = dir;
    _off = dir == null;
    _resolving = null;
    _pending.clear();
  }

  static final _digits = RegExp(r'\+?\d[\d \-.]{2,}\d');

  /// Masks every run of 4 or more digits (with spaces, dashes or dots
  /// inside): phone numbers, and OTP codes, which can be 4 digits long.
  static String redact(String message) => message.replaceAll(_digits, '<digits>');

  /// One line: UTC time, level, tag, message. Never throws.
  static void write(String tag, LogLevel level, String message, {DateTime? now}) {
    if (level == LogLevel.debug || _off) return;
    final at = (now ?? DateTime.now()).toUtc().toIso8601String();
    final line = '$at ${level.name.toUpperCase()} $tag: ${redact(message).replaceAll('\n', ' ')}\n';
    final dir = _dir;
    if (dir != null) {
      _append(dir, line);
      return;
    }
    // Only on the phone; desktop tests choose a folder with [useDirectory].
    if (!Platform.isAndroid) return;
    if (_pending.length < 100) _pending.add(line);
    _resolving ??= _resolve();
  }

  static Future<void> _resolve() async {
    try {
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/logs');
      if (!dir.existsSync()) dir.createSync(recursive: true);
      _dir = dir;
      for (final line in _pending) {
        _append(dir, line);
      }
    } on Object {
      _off = true;
    } finally {
      _pending.clear();
    }
  }

  /// Held while one engine appends to or rotates the file. Every engine
  /// (app, Guard, workmanager, overlay) runs in its own isolate of one
  /// process. File locks do not exclude each other there, and Dart's append
  /// mode seeks to the end and then writes (no O_APPEND), so two engines
  /// writing at once overwrite each other's lines. The lock is a file
  /// created with O_EXCL: only one creator wins.
  static const lockFileName = 'callsathi.log.lock';

  /// A lock older than this was left by an engine that died holding it.
  static const staleLock = Duration(seconds: 30);

  /// How long a writer waits for the lock, at most, before it writes
  /// without it. Logging never blocks the caller for longer.
  static const lockWait = Duration(milliseconds: 20);

  static void _append(Directory dir, String line) {
    final lock = File('${dir.path}/$lockFileName');
    final locked = _takeLock(lock);
    try {
      final file = File('${dir.path}/$fileName');
      // Only the lock holder rotates: an engine without it just appends, so
      // two engines that both saw the file full never rename it twice.
      if (locked && file.existsSync() && file.lengthSync() + line.length > maxBytes ~/ 2) {
        file.renameSync('${dir.path}/$oldFileName');
      }
    } on Object {
      // A failed rotation still writes the line below.
    }
    try {
      File('${dir.path}/$fileName').writeAsStringSync(line, mode: FileMode.append, flush: true);
    } on Object {
      // Logging must never break the caller.
    } finally {
      if (locked) {
        try {
          lock.deleteSync();
        } on Object {
          // Gone already (taken over as stale).
        }
      }
    }
  }

  /// Takes the lock, waiting at most [lockWait]. A lock older than
  /// [staleLock] is removed and taken. False: write without it.
  static bool _takeLock(File lock) {
    final deadline = DateTime.now().add(lockWait);
    var staleChecked = false;
    while (true) {
      try {
        lock.createSync(exclusive: true);
        return true;
      } on FileSystemException {
        // Held by another engine, or left by one that died.
      } on Object {
        return false;
      }
      if (!staleChecked) {
        staleChecked = true;
        try {
          if (DateTime.now().difference(lock.lastModifiedSync()) > staleLock) {
            lock.deleteSync();
            continue;
          }
        } on Object {
          // Released between the two calls: try again below.
        }
      }
      if (!DateTime.now().isBefore(deadline)) return false;
      sleep(const Duration(milliseconds: 1));
    }
  }

  /// The folder in use, once known.
  static Future<Directory?> directory() async {
    if (_dir == null && !_off && Platform.isAndroid) await (_resolving ??= _resolve());
    return _dir;
  }

  /// Writes the older file then the current one into [exportFileName] and
  /// returns its path. Null when there is nothing logged yet.
  static Future<String?> export() async {
    final dir = await directory();
    if (dir == null) return null;
    final parts = [
      for (final name in const [oldFileName, fileName])
        if (File('${dir.path}/$name').existsSync()) File('${dir.path}/$name').readAsStringSync(),
    ];
    final text = parts.join();
    if (text.isEmpty) return null;
    final out = File('${dir.path}/$exportFileName');
    out.writeAsStringSync(text, flush: true);
    return out.path;
  }
}
