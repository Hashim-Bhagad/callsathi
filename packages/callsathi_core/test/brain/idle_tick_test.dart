import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/testing.dart' show FakeScheduler;
import 'package:test/test.dart';
import 'script.dart';

/// A scheduler that remembers the delay of every timer the brain asks for.
class _CountingScheduler extends FakeScheduler {
  _CountingScheduler(super.clock);
  final delays = <int>[];

  @override
  void Function() schedule(Duration delay, void Function() callback) {
    delays.add(delay.inMilliseconds);
    return super.schedule(delay, callback);
  }
}

class _CountingScript extends Script {
  late final _counting = _CountingScheduler(wall);
  @override
  _CountingScheduler get scheduler => _counting;
}

/// SPEC story 100 and FINAL_PLAN hours 17-22: idle CPU near zero. The Guard's
/// loop ticks at 1 Hz with no call, at 5 Hz during one, and speeds up as soon
/// as a call starts.
void main() {
  late _CountingScript h;
  tearDown(() => h.close());

  test('idle Guard ticks at 1 Hz, a call at 5 Hz from its first event, then back to 1 Hz', () async {
    h = _CountingScript();
    await h.init();
    final ticks = h.scheduler.delays;

    ticks.clear();
    await h.advance(10000);
    expect(ticks, isNotEmpty);
    expect(ticks.toSet(), {CallBrain.idleTickMs}, reason: 'no 200 ms ticks while idle');
    expect(ticks.length, lessThanOrEqualTo(11), reason: '10 s idle is about 10 ticks, not 50');

    ticks.clear();
    h.ring();
    await flush();
    expect(ticks, contains(CallBrain.callTickMs), reason: 'the ring switches the loop to call speed at once');

    h.speaker(true);
    h.off();
    await flush();
    ticks.clear();
    await h.advance(2000);
    expect(ticks.where((d) => d == CallBrain.callTickMs).length, greaterThanOrEqualTo(9),
        reason: 'a live call ticks at 5 Hz');
    expect(ticks.where((d) => d == CallBrain.idleTickMs), isEmpty);

    h.hang();
    await h.advance(3000);
    ticks.clear();
    await h.advance(5000);
    expect(ticks.where((d) => d == CallBrain.callTickMs), isEmpty, reason: 'back to 1 Hz after the call');
    expect(ticks.where((d) => d == CallBrain.idleTickMs), isNotEmpty);
  });
}
