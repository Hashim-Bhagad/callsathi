import 'dart:developer' as developer;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/foundation.dart';

import 'android_logcat.dart';
import 'local_log.dart';

/// [Log] for the phone. Info, warn and error lines go to the rotating
/// [LocalLog] file (Debug can export it) and to logcat under their own tag
/// (agent steps under `CallSathiAgent`), in every build mode, with long
/// digit runs masked. Everything also goes to dart:developer. Debug lines
/// never reach the file or the tagged logcat line, and are dropped in
/// release builds.
/// Callers must never pass transcript text, quotes, OTP codes, phone numbers,
/// names or search text at info level or above (AGENTS.md).
class DevLog implements Log {
  const DevLog();

  @override
  void log(String tag, LogLevel level, String message) {
    LocalLog.write(tag, level, message);
    if (level != LogLevel.debug) AndroidLogcat.write(tag, level, LocalLog.redact(message));
    if (level == LogLevel.debug && kReleaseMode) return;
    // Only debug lines go out as written; the rest are masked here too.
    final shown = level == LogLevel.debug ? message : LocalLog.redact(message);
    developer.log(
      shown,
      name: 'CallSathi.$tag',
      level: switch (level) {
        LogLevel.debug => 500,
        LogLevel.info => 800,
        LogLevel.warn => 900,
        LogLevel.error => 1000,
      },
    );
    if (!kReleaseMode) debugPrint('[$tag] ${level.name}: $shown');
  }
}
