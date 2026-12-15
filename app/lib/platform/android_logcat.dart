import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:callsathi_core/callsathi_core.dart';

typedef _LogWriteC = Int32 Function(Int32 priority, Pointer<Uint8> tag, Pointer<Uint8> text);
typedef _LogWrite = int Function(int priority, Pointer<Uint8> tag, Pointer<Uint8> text);
typedef _MallocC = Pointer<Uint8> Function(IntPtr size);
typedef _Malloc = Pointer<Uint8> Function(int size);
typedef _FreeC = Void Function(Pointer<Uint8> p);
typedef _Free = void Function(Pointer<Uint8> p);

/// Writes a line straight to Android logcat under its own tag through
/// liblog, so `adb logcat -s CallSathiAgent` works in every build mode
/// (release too) and in every engine (app, Guard, workmanager, overlay),
/// with no platform channel. FINAL_PLAN: agent steps are "logged to logcat
/// under the tag `CallSathiAgent`". Never throws; on any failure it turns
/// itself off and the line still goes to the local log file.
abstract final class AndroidLogcat {
  static _LibLog? _lib;
  static bool _off = false;

  /// The logcat tag for a [Log] tag: names that already say CallSathi keep
  /// their name, the rest get a `CallSathi.` prefix so one filter finds all.
  static String tagFor(String tag) => tag.startsWith('CallSathi') ? tag : 'CallSathi.$tag';

  /// android/log.h priorities.
  static int priorityOf(LogLevel level) => switch (level) {
        LogLevel.debug => 3,
        LogLevel.info => 4,
        LogLevel.warn => 5,
        LogLevel.error => 6,
      };

  static void write(String tag, LogLevel level, String message) {
    if (_off || !Platform.isAndroid) return;
    try {
      final lib = _lib ??= _LibLog();
      final t = lib.cString(tagFor(tag));
      final m = lib.cString(message);
      try {
        lib.write(priorityOf(level), t, m);
      } finally {
        lib.free(t);
        lib.free(m);
      }
    } catch (_) {
      _off = true;
    }
  }
}

class _LibLog {
  _LibLog()
      : write = DynamicLibrary.open('liblog.so').lookupFunction<_LogWriteC, _LogWrite>('__android_log_write'),
        _malloc = DynamicLibrary.process().lookupFunction<_MallocC, _Malloc>('malloc'),
        free = DynamicLibrary.process().lookupFunction<_FreeC, _Free>('free');

  final _LogWrite write;
  final _Malloc _malloc;
  final _Free free;

  /// A NUL-terminated UTF-8 copy of [s] in native memory; the caller frees it.
  Pointer<Uint8> cString(String s) {
    final bytes = utf8.encode(s);
    final p = _malloc(bytes.length + 1);
    if (p == nullptr) throw StateError('malloc');
    p.asTypedList(bytes.length + 1)
      ..setAll(0, bytes)
      ..[bytes.length] = 0;
    return p;
  }
}
