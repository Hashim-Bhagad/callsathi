import 'package:callsathi/platform/android_logcat.dart';
import 'package:callsathi/platform/dev_log.dart';
import 'package:callsathi/platform/local_log.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('agent steps keep the CallSathiAgent tag; other tags get a CallSathi prefix', () {
    expect(AndroidLogcat.tagFor(AgentStep.logTag), 'CallSathiAgent');
    expect(AndroidLogcat.tagFor('CallSathiMemory'), 'CallSathiMemory');
    expect(AndroidLogcat.tagFor('Guard'), 'CallSathi.Guard');
  });

  test('levels map to android/log.h priorities', () {
    expect(AndroidLogcat.priorityOf(LogLevel.debug), 3);
    expect(AndroidLogcat.priorityOf(LogLevel.info), 4);
    expect(AndroidLogcat.priorityOf(LogLevel.warn), 5);
    expect(AndroidLogcat.priorityOf(LogLevel.error), 6);
  });

  test('off Android the logcat write is a no-op and DevLog never throws', () {
    LocalLog.useDirectory(null);
    AndroidLogcat.write(AgentStep.logTag, LogLevel.info, 'step 0 plan 3ms');
    for (final l in LogLevel.values) {
      const DevLog().log(AgentStep.logTag, l, 'step 1 tool searchCalls n=3 12ms');
    }
  });
}
