/// A small rotating log file on the phone, for "an exportable local log"
/// (FINAL_PLAN). Every engine (app, Guard, workmanager, overlay) appends to
/// the same file in app-private storage. Debug lines are never written, and
/// long digit runs (phone numbers, OTP codes) are masked as a second guard on
/// top of the log rule (callers never pass transcript text, quotes, codes,
/// numbers, names or search text at info level or above).
library;

import 'dart:async';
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
    _retry?.cancel();
    _retry = null;
    _held.clear();
    _heldSince = null;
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

  /// How long a writer waits for the lock, at most, before it holds the line
  /// for a retry. Logging never blocks the caller for longer.
  static const lockWait = Duration(milliseconds: 20);

  /// Lines this isolate could not write because another engine held the
  /// lock. Written, in order, by the next writer or retry that gets it.
  static final List<String> _held = [];
  static Directory? _heldDir;
  static DateTime? _heldSince;
  static Timer? _retry;

  /// At most this many lines wait for the lock; past it they are written
  /// without it (last resort, a burst while the lock is stuck).
  static const maxHeld = 200;

  /// How often a held line retries the lock.
  static const retryEvery = Duration(milliseconds: 50);

  /// After this long without the lock (a holder that died, before
  /// [staleLock] lets us take it over), held lines are written without it,
  /// so they are never kept forever.
  static const giveUpAfter = Duration(seconds: 2);

  static void _append(Directory dir, String line) {
    if (_heldDir != null && _heldDir!.path != dir.path) _held.clear();
    _heldDir = dir;
    _held.add(line);
    _heldSince ??= DateTime.now();
    if (_drain(dir, wait: lockWait)) return;
    if (_held.length >= maxHeld) {
      _writeHeld(dir);
      return;
    }
    _retry ??= Timer(retryEvery, _onRetry);
  }

  static void _onRetry() {
    _retry = null;
    final dir = _heldDir;
    if (dir == null || _held.isEmpty) return;
    if (_drain(dir, wait: Duration.zero)) return;
    if (DateTime.now().difference(_heldSince!) >= giveUpAfter) {
      _writeHeld(dir);
      return;
    }
    _retry = Timer(retryEvery, _onRetry);
  }

  /// Takes the lock and writes every held line in one append, rotating first
  /// if they would pass the size. False: the lock is busy, nothing written.
  static bool _drain(Directory dir, {required Duration wait}) {
    final lock = File('${dir.path}/$lockFileName');
    if (!_takeLock(lock, wait)) return false;
    try {
      _writeHeld(dir, rotate: true);
    } finally {
      try {
        lock.deleteSync();
      } on Object {
        // Gone already (taken over as stale).
      }
    }
    return true;
  }

  /// Writes the held lines. Only a lock holder passes [rotate], so two
  /// engines that both saw the file full never rename it twice.
  static void _writeHeld(Directory dir, {bool rotate = false}) {
    final text = _held.join();
    _held.clear();
    _heldSince = null;
    _retry?.cancel();
    _retry = null;
    final file = File('${dir.path}/$fileName');
    if (rotate) {
      try {
        if (file.existsSync() && file.lengthSync() + text.length > maxBytes ~/ 2) {
          file.renameSync('${dir.path}/$oldFileName');
        }
      } on Object {
        // A failed rotation still writes the lines below.
      }
    }
    try {
      file.writeAsStringSync(text, mode: FileMode.append, flush: true);
    } on Object {
      // Logging must never break the caller.
    }
  }

  /// Waits, at most [timeout], until this isolate's held lines are written.
  /// Call before reading the files, or before an isolate exits.
  static Future<void> flush({Duration timeout = const Duration(seconds: 3)}) async {
    final end = DateTime.now().add(timeout);
    while (_held.isNotEmpty && DateTime.now().isBefore(end)) {
      final dir = _heldDir;
      if (dir == null) break;
      if (_drain(dir, wait: Duration.zero)) break;
      if (DateTime.now().difference(_heldSince!) >= giveUpAfter) {
        _writeHeld(dir);
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  /// Takes the lock, waiting at most [wait]. A lock older than [staleLock]
  /// is removed and taken. False: the lock is busy.
  static bool _takeLock(File lock, Duration wait) {
    final deadline = DateTime.now().add(wait);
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
    await flush();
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
