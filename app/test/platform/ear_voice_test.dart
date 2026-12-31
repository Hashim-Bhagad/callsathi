// shared_preferences_platform_interface comes with shared_preferences.
// ignore_for_file: depend_on_referenced_packages

import 'dart:async';

import 'package:callsathi/guard/guard_brain.dart' show EarVoiceOverlayTap;
import 'package:callsathi/platform/adapters/ear_voice.dart';
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

/// The private earbud voice: what is said, when, and what is never said.
class _Port implements EarVoicePort {
  final said = <String>[];
  var stops = 0;
  EarVoiceResult result = EarVoiceResult.spoken;
  Object? error;

  @override
  Future<EarVoiceResult> speak(String text) async {
    if (error != null) throw error!;
    said.add(text);
    return result;
  }

  @override
  Future<void> stop() async {
    stops++;
    if (error != null) throw error!;
  }
}

class _Clock implements Clock {
  int now = 1000000;
  @override
  int nowMs() => now;
}

class _Sink implements OverlaySink {
  final calls = <String>[];
  @override
  Future<void> show(LiveCallView view) async => calls.add('show');
  @override
  Future<void> update(LiveCallView view) async => calls.add('update');
  @override
  Future<void> dismiss() async => calls.add('dismiss');
  @override
  Future<void> showOtpShield() async => calls.add('shield');
}

LiveAssist tip(String spoken, {String token = 't1', int seq = 1, bool replay = false}) => LiveAssist(
  token: token,
  sequence: seq,
  kind: LiveAssistKind.tip,
  replay: replay,
  answer: AssistAnswer(source: AssistSource.word, text: 'Late 4 of the last 5 times', spoken: spoken),
);

LiveCallView view(TrustLevel level, {bool replay = false}) =>
    LiveCallView(trust: TrustState(level: level), replay: replay);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Port port;
  late _Clock clock;
  late bool on;
  late EarVoice voice;

  setUp(() {
    port = _Port();
    clock = _Clock();
    on = true;
    voice = EarVoice(port: port, clock: clock, enabled: () async => on);
  });

  Future<void> settle() => pumpEventQueue();

  test('speaks only with the setting on', () async {
    on = false;
    voice.onAssist(tip('Raju was late 4 of the last 5 times.'));
    await settle();
    expect(port.said, isEmpty);
    on = true;
    voice.onAssist(tip('Raju was late 4 of the last 5 times.', seq: 2));
    await settle();
    expect(port.said, ['Raju was late 4 of the last 5 times.']);
  });

  test('the setting defaults to off', () async {
    SharedPreferencesAsyncPlatform.instance = InMemorySharedPreferencesAsync.empty();
    expect(await EarVoiceSettings.read(), isFalse);
    final v = EarVoice(port: port, clock: clock); // reads the store: nothing set
    v.onAssist(tip('One.'));
    await settle();
    expect(port.said, isEmpty);
  });

  test('an answer with a sentence is spoken; one without is not', () async {
    voice.onAssist(
      const LiveAssist(
        token: 't1',
        sequence: 1,
        kind: LiveAssistKind.answer,
        answer: AssistAnswer(source: AssistSource.quote, text: '62 per sq ft'),
      ),
    );
    await settle();
    expect(port.said, isEmpty, reason: 'no spoken sentence: show it, say nothing');
    voice.onAssist(
      const LiveAssist(
        token: 't1',
        sequence: 2,
        kind: LiveAssistKind.answer,
        answer: AssistAnswer(source: AssistSource.quote, text: '62 per sq ft', spoken: 'Last time it was 62.'),
      ),
    );
    await settle();
    expect(port.said, ['Last time it was 62.']);
  });

  test('at most one sentence every 15 s, dropped and not queued', () async {
    voice.onAssist(tip('One.'));
    await settle();
    clock.now += 14999;
    voice.onAssist(tip('Two.', seq: 2));
    await settle();
    expect(port.said, ['One.']);
    clock.now += 1;
    voice.onAssist(tip('Three.', seq: 3));
    await settle();
    expect(port.said, ['One.', 'Three.'], reason: 'Two was dropped, not queued');
  });

  test('one at a time: a second sentence while the first is on its way is dropped', () async {
    final gate = Completer<bool>();
    final v = EarVoice(port: port, clock: clock, enabled: () => gate.future);
    v.onAssist(tip('One.'));
    v.onAssist(tip('Two.', seq: 2));
    gate.complete(true);
    await settle();
    expect(port.said, ['One.']);
  });

  test('never the same sentence twice in a call; a new call starts from nothing', () async {
    voice.onAssist(tip('Same.'));
    await settle();
    clock.now += 60000;
    voice.onAssist(tip('Same.', seq: 2));
    await settle();
    expect(port.said, ['Same.']);
    voice.onAssist(tip('Same.', token: 't2'));
    await settle();
    expect(port.said, ['Same.', 'Same.']);
  });

  test('the first Likely scam says the warning once, whatever the gap', () async {
    voice.onView('t1', view(TrustLevel.looksReal));
    voice.onAssist(tip('One.'));
    await settle();
    clock.now += 1000;
    voice.onView('t1', view(TrustLevel.likelyScam));
    await settle();
    expect(port.said, ['One.', EarVoice.scamLine]);
    expect(port.stops, 1, reason: 'the tip still playing stops first');
    voice.onView('t1', view(TrustLevel.likelyScam));
    clock.now += 60000;
    voice.onView('t1', view(TrustLevel.likelyScam));
    await settle();
    expect(port.said.where((s) => s == EarVoice.scamLine), hasLength(1));
    voice.onView('t2', view(TrustLevel.likelyScam));
    await settle();
    expect(port.said.where((s) => s == EarVoice.scamLine), hasLength(2), reason: 'once per call');
  });

  test('tips are silent under Be careful and Likely scam', () async {
    for (final level in [TrustLevel.beCareful, TrustLevel.likelyScam]) {
      final p = _Port();
      final v = EarVoice(port: p, clock: clock, enabled: () async => true);
      v.onView('t1', view(level));
      await settle();
      p.said.clear();
      v.onAssist(tip('Tip.'));
      await settle();
      expect(p.said, isEmpty, reason: level.name);
    }
  });

  test('nothing for a replay: no tip, no scam warning', () async {
    voice.onAssist(tip('Tip.', replay: true));
    voice.onView('r1', view(TrustLevel.likelyScam, replay: true));
    await settle();
    expect(port.said, isEmpty);
  });

  test('stops when the slot clears, and a sentence still on its way is not said', () async {
    voice.onAssist(tip('One.'));
    await settle();
    voice.onAssist(const LiveAssist(token: 't1', sequence: 2, kind: LiveAssistKind.clear));
    expect(port.stops, 1);
    voice.onAssist(const LiveAssist(token: 'other', sequence: 3, kind: LiveAssistKind.clear));
    expect(port.stops, 1, reason: 'another call');

    final gate = Completer<bool>();
    final v = EarVoice(port: port, clock: clock, enabled: () => gate.future);
    v.onAssist(tip('Late.', token: 't9'));
    v.stop();
    gate.complete(true);
    await settle();
    expect(port.said, ['One.'], reason: 'stopped before the setting was read');
  });

  test('the slot clearing under a warning leaves the scam warning alone', () async {
    const clear = LiveAssist(token: 't1', sequence: 2, kind: LiveAssistKind.clear);
    voice.onView('t1', view(TrustLevel.looksReal));
    voice.onAssist(tip('One.'));
    await settle();
    voice.onView('t1', view(TrustLevel.likelyScam));
    await settle();
    expect(port.stops, 1, reason: 'the tip stopped when the warning came up');
    voice.onAssist(clear);
    expect(port.stops, 1, reason: 'the warning is said in full');
    voice.stop();
    expect(port.stops, 2, reason: 'the call ending still stops it');

    // The warning is still on its way (the setting is being read).
    final gate = Completer<bool>();
    final p = _Port();
    final v = EarVoice(port: p, clock: clock, enabled: () => gate.future);
    v.onView('t1', view(TrustLevel.likelyScam));
    v.onAssist(clear);
    gate.complete(true);
    await settle();
    expect(p.said, [EarVoice.scamLine]);
    expect(p.stops, 0);
  });

  test('the call ending stops it: the overlay tap passes views and stops on dismiss', () async {
    final sink = _Sink();
    String? token = 't1';
    final tap = EarVoiceOverlayTap(sink, voice, () => token);
    await tap.show(view(TrustLevel.looksReal));
    await tap.update(view(TrustLevel.likelyScam));
    await settle();
    expect(port.said, [EarVoice.scamLine]);
    await tap.dismiss();
    expect(port.stops, greaterThanOrEqualTo(1));
    await tap.showOtpShield();
    expect(sink.calls, ['show', 'update', 'dismiss', 'shield']);
    token = null;
    await tap.update(view(TrustLevel.likelyScam));
    expect(sink.calls.last, 'update', reason: 'frames still reach the overlay');
  });

  test('a native refusal is harmless and does not use up the gap or the sentence', () async {
    port.result = EarVoiceResult.noHeadset;
    voice.onAssist(tip('One.'));
    await settle();
    port.result = EarVoiceResult.spoken;
    voice.onAssist(tip('One.', seq: 2));
    await settle();
    expect(port.said, ['One.', 'One.'], reason: 'refused, then said once earbuds were in');
  });

  test('errors never reach the call path', () async {
    port.error = StateError('boom');
    expect(() => voice.onAssist(tip('One.')), returnsNormally);
    expect(() => voice.onView('t1', view(TrustLevel.likelyScam)), returnsNormally);
    expect(voice.stop, returnsNormally);
    await settle();
    final v = EarVoice(port: _Port(), clock: clock, enabled: () async => throw StateError('prefs'));
    expect(() => v.onAssist(tip('Two.')), returnsNormally);
    await settle();
  });

  group('channel', () {
    const channel = MethodChannel('com.callsathi.app/ear_voice');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    tearDown(() => messenger.setMockMethodCallHandler(channel, null));

    test('maps the native answer; no bridge or an error is unavailable', () async {
      const p = ChannelEarVoice();
      expect(await p.speak('x'), EarVoiceResult.unavailable, reason: 'no bridge');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (c) async {
        calls.add(c);
        return 'noHeadset';
      });
      expect(await p.speak('Hello.'), EarVoiceResult.noHeadset);
      expect(calls.single.arguments, {'text': 'Hello.'});
      messenger.setMockMethodCallHandler(channel, (c) async => 'spoken');
      expect(await p.speak('Hello.'), EarVoiceResult.spoken);
      messenger.setMockMethodCallHandler(channel, (c) async => 'something new');
      expect(await p.speak('Hello.'), EarVoiceResult.unavailable);
      messenger.setMockMethodCallHandler(channel, (c) async => throw PlatformException(code: 'x'));
      expect(await p.speak('Hello.'), EarVoiceResult.unavailable);
      await p.stop();
    });
  });
}
