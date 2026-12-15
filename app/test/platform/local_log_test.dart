import 'dart:io';

import 'package:callsathi/platform/dev_log.dart';
import 'package:callsathi/platform/local_log.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('cs_log');
    LocalLog.useDirectory(dir);
  });
  tearDown(() {
    LocalLog.useDirectory(null);
    dir.deleteSync(recursive: true);
  });

  String current() => File('${dir.path}/${LocalLog.fileName}').readAsStringSync();

  test('DevLog writes info, warn and error to the file, never debug', () {
    const log = DevLog();
    log.log('Jobs', LogLevel.debug, 'debug detail');
    log.log('Jobs', LogLevel.info, 'job-queue drain: 3 jobs run');
    log.log('Guard', LogLevel.warn, 'Microphone stream failed');
    log.log('Bootstrap', LogLevel.error, 'Memory did not open: StartupCheckFailed');
    final lines = current().trim().split('\n');
    expect(lines, hasLength(3));
    expect(lines[0], endsWith('INFO Jobs: job-queue drain: 3 jobs run'));
    expect(lines[1], endsWith('WARN Guard: Microphone stream failed'));
    expect(lines[2], endsWith('ERROR Bootstrap: Memory did not open: StartupCheckFailed'));
    expect(current(), isNot(contains('debug detail')));
  });

  test('digit runs (numbers, codes) are masked; short counts stay', () {
    LocalLog.write('Sms', LogLevel.warn, 'from +91 98123 45678 code 482913, 2 parts\nsecond line');
    final text = current();
    expect(text, isNot(contains('98123')));
    expect(text, isNot(contains('482913')));
    expect(text, contains('<digits>'));
    expect(text, contains('2 parts second line'), reason: 'one line per entry');
  });

  test('4- and 5-digit codes and dotted numbers are masked too', () {
    LocalLog.write('Sms', LogLevel.warn, 'code 4829, pin 48291, number 98765.43210, 3 tries');
    final text = current();
    for (final d in ['4829', '48291', '98765', '43210']) {
      expect(text, isNot(contains(d)));
    }
    expect(text, contains('3 tries'));
  });

  test('rotates so both files stay under 500 KB, and export joins them oldest first', () async {
    final filler = 'x' * 1000;
    for (var i = 0; i < 1200; i++) {
      LocalLog.write('Fill', LogLevel.info, 'line $i $filler');
    }
    final old = File('${dir.path}/${LocalLog.oldFileName}');
    expect(old.existsSync(), isTrue);
    final total = old.lengthSync() + File('${dir.path}/${LocalLog.fileName}').lengthSync();
    expect(total, lessThanOrEqualTo(LocalLog.maxBytes));

    final path = await LocalLog.export();
    final text = File(path!).readAsStringSync();
    expect(text.length, total);
    // 4-digit line numbers are masked like codes; 3-digit ones stay.
    expect(text, contains('line 999 '));
    expect(text.indexOf(RegExp('line \\d+ ')), lessThan(text.indexOf('line 999 ')));
  });

  test('export is null when nothing was logged', () async {
    expect(await LocalLog.export(), isNull);
  });
}
