// The local log when several engines (app, Guard, workmanager, overlay)
// append to one file from their own isolates of one process.
import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:callsathi/platform/local_log.dart';
import 'package:callsathi_core/callsathi_core.dart' show LogLevel;
import 'package:flutter_test/flutter_test.dart';

const _linesPerWriter = 30;

/// One engine: waits for the start signal (at most 10 s), then writes its
/// lines and exits.
Future<void> _writer((String dir, int id, SendPort out) args) async {
  final (dir, id, out) = args;
  final go = ReceivePort();
  out.send(go.sendPort);
  try {
    await go.first.timeout(const Duration(seconds: 10));
  } on TimeoutException {
    Isolate.exit(out, 'no start');
  }
  LocalLog.useDirectory(Directory(dir));
  // Ids stay under 4 digits, so the log's digit mask leaves them alone.
  for (var j = 0; j < _linesPerWriter; j++) {
    LocalLog.write('test', LogLevel.info, 'w$id-l$j');
  }
  // Lines held while the other engine had the lock are written before exit.
  await LocalLog.flush();
  Isolate.exit(out, 'done');
}

/// The current file filled to just under the rotation size with numbered
/// lines, so the next line from either writer crosses it.
List<String> _fillToLimit(Directory dir) {
  const width = 100;
  final count = (LocalLog.maxBytes ~/ 2) ~/ width;
  final lines = [for (var i = 0; i < count; i++) 'pre-$i '.padRight(width - 1, 'x')];
  File('${dir.path}/${LocalLog.fileName}').writeAsStringSync(lines.map((l) => '$l\n').join());
  return lines;
}

/// Runs two writer isolates on [dir] at once. Every wait has a deadline,
/// and the isolates are killed whatever happens, so a failure can't hang.
Future<void> _runTwoWriters(Directory dir) async {
  const deadline = Duration(seconds: 10);
  final from = ReceivePort();
  final errors = ReceivePort();
  final events = StreamIterator(from);
  final isolates = <Isolate>[];
  try {
    for (final id in const [1, 2]) {
      isolates.add(
        await Isolate.spawn(_writer, (dir.path, id, from.sendPort), onError: errors.sendPort, onExit: errors.sendPort),
      );
    }
    final starts = <SendPort>[];
    while (starts.length < 2) {
      if (!await events.moveNext().timeout(deadline)) throw StateError('writer port closed');
      final e = events.current;
      if (e is SendPort) starts.add(e);
    }
    // Both start at once, so both see the full file.
    for (final s in starts) {
      s.send('go');
    }
    var done = 0;
    while (done < 2) {
      if (!await events.moveNext().timeout(deadline)) throw StateError('writer port closed');
      final e = events.current;
      if (e == 'done') {
        done++;
      } else if (e is String) {
        throw StateError('writer: $e');
      }
    }
  } finally {
    for (final i in isolates) {
      i.kill(priority: Isolate.immediate);
    }
    await events.cancel();
    errors.close();
  }
}

void main() {
  test('two engines crossing the size limit at once rotate once and lose no line', timeout: const Timeout(Duration(seconds: 30)), () async {
    // The race needs both engines between the size check and the rename, so
    // try it several times.
    for (var round = 0; round < 15; round++) {
      final dir = Directory.systemTemp.createTempSync('cs_log_');
      try {
        final before = _fillToLimit(dir);
        await _runTwoWriters(dir);
        final text = [
          for (final name in const [LocalLog.oldFileName, LocalLog.fileName])
            if (File('${dir.path}/$name').existsSync()) File('${dir.path}/$name').readAsStringSync(),
        ].join();
        final lines = text.split('\n').toSet();
        final lostBefore = before.where((l) => !lines.contains(l)).length;
        expect(lostBefore, 0, reason: 'round $round: $lostBefore lines from before the rotation were lost');
        for (var w = 1; w <= 2; w++) {
          for (var j = 0; j < _linesPerWriter; j++) {
            expect(text, contains('test: w$w-l$j\n'), reason: 'round $round: writer $w line $j');
          }
        }
        expect(File('${dir.path}/${LocalLog.lockFileName}').existsSync(), isFalse, reason: 'the lock is released');
      } finally {
        dir.deleteSync(recursive: true);
      }
    }
  });

  test('a lock left by an engine that died is taken over, so the file still rotates', timeout: const Timeout(Duration(seconds: 30)), () {
    final dir = Directory.systemTemp.createTempSync('cs_log_');
    addTearDown(() {
      LocalLog.useDirectory(null);
      dir.deleteSync(recursive: true);
    });
    final before = _fillToLimit(dir);
    File('${dir.path}/${LocalLog.lockFileName}')
      ..writeAsStringSync('')
      ..setLastModifiedSync(DateTime.now().subtract(LocalLog.staleLock * 2));
    LocalLog.useDirectory(dir);
    LocalLog.write('test', LogLevel.info, 'after');
    expect(File('${dir.path}/${LocalLog.oldFileName}').readAsStringSync(), startsWith('${before.first}\n'));
    expect(File('${dir.path}/${LocalLog.fileName}').readAsStringSync(), endsWith('test: after\n'));
    expect(File('${dir.path}/${LocalLog.lockFileName}').existsSync(), isFalse);
  });

  test('a slow lock holder: writes return at once, the lines wait, and none is lost or reordered', timeout: const Timeout(Duration(seconds: 30)), () async {
    final dir = Directory.systemTemp.createTempSync('cs_log_');
    addTearDown(() {
      LocalLog.useDirectory(null);
      dir.deleteSync(recursive: true);
    });
    final before = _fillToLimit(dir);
    final lock = File('${dir.path}/${LocalLog.lockFileName}')..writeAsStringSync('');
    LocalLog.useDirectory(dir);
    // Another engine holds the lock for 100 ms, however slow this machine is:
    // it is released only after every write below has returned.
    final slowest = Stopwatch();
    var worst = Duration.zero;
    for (var j = 0; j < 20; j++) {
      slowest
        ..reset()
        ..start();
      LocalLog.write('test', LogLevel.info, 'held-$j');
      if (slowest.elapsed > worst) worst = slowest.elapsed;
    }
    // 20 ms cap, plus room for a busy machine's scheduler.
    expect(worst, lessThan(LocalLog.lockWait + const Duration(milliseconds: 80)), reason: 'a write never waits long');
    final now = File('${dir.path}/${LocalLog.fileName}').readAsStringSync();
    expect(now, isNot(contains('held-')), reason: 'nothing is appended without the lock');
    await Future<void>.delayed(const Duration(milliseconds: 100));
    lock.deleteSync();
    await LocalLog.flush();

    final current = File('${dir.path}/${LocalLog.fileName}').readAsStringSync();
    final held = [for (var j = 0; j < 20; j++) 'test: held-$j'];
    final order = [for (final l in current.split('\n')) if (l.contains('test: held-')) l.substring(l.indexOf('test: '))];
    expect(order, held, reason: 'every held line, once, in order');
    expect(File('${dir.path}/${LocalLog.oldFileName}').readAsStringSync(), before.map((l) => '$l\n').join(),
        reason: 'rotated once, under the lock, with no line from before lost');
    expect(lock.existsSync(), isFalse);
  });

  test('a lock that never frees: held lines are written after the give-up time, never kept forever', timeout: const Timeout(Duration(seconds: 30)), () async {
    final dir = Directory.systemTemp.createTempSync('cs_log_');
    addTearDown(() {
      LocalLog.useDirectory(null);
      dir.deleteSync(recursive: true);
    });
    _fillToLimit(dir);
    File('${dir.path}/${LocalLog.lockFileName}').writeAsStringSync('');
    LocalLog.useDirectory(dir);
    LocalLog.write('test', LogLevel.info, 'stuck');
    await LocalLog.flush();
    expect(File('${dir.path}/${LocalLog.fileName}').readAsStringSync(), endsWith('test: stuck\n'));
    expect(File('${dir.path}/${LocalLog.oldFileName}').existsSync(), isFalse, reason: 'only a lock holder rotates');
    expect(File('${dir.path}/${LocalLog.lockFileName}').existsSync(), isTrue, reason: "another engine's lock is left alone");
  });
}
