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

  static void _append(Directory dir, String line) {
    try {
      final file = File('${dir.path}/$fileName');
      if (file.existsSync() && file.lengthSync() + line.length > maxBytes ~/ 2) {
        file.renameSync('${dir.path}/$oldFileName');
      }
      File('${dir.path}/$fileName').writeAsStringSync(line, mode: FileMode.append, flush: true);
    } on Object {
      // Logging must never break the caller.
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
