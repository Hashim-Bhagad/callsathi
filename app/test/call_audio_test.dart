import 'dart:async';
import 'dart:typed_data';

import 'package:callsathi/guard/call_audio.dart';
import 'package:callsathi_core/testing.dart' show MemoryLog;
import 'package:callsathi/guard/mic_capture.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stereo PCM16 LE from (left, right) pairs.
Uint8List stereo(List<(int, int)> frames) {
  final b = ByteData(frames.length * 4);
  for (final (i, (l, r)) in frames.indexed) {
    b.setInt16(i * 4, l, Endian.little);
    b.setInt16(i * 4 + 2, r, Endian.little);
  }
  return b.buffer.asUint8List();
}

List<int> samples(Uint8List? pcm) => [
  if (pcm != null)
    for (var i = 0; i + 1 < pcm.length; i += 2) ByteData.sublistView(pcm).getInt16(i, Endian.little),
];

class _Mic implements PcmSource {
  final frames = StreamController<Uint8List>.broadcast(sync: true);
  Completer<void>? opening;
  Object? error;
  int starts = 0;
  int stops = 0;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    await opening?.future;
    if (error case final e?) throw e;
    return frames.stream;
  }

  @override
  Future<void> stop() async => stops++;

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const events = EventChannel('callsathi/call_pcm');
  const methods = MethodChannel('callsathi/call_audio');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final silence = Uint8List(3200);
  final speech = stereo([for (var i = 0; i < 800; i++) (100, 7)]);

  group('stereo to mix and caller', () {
    test('the sides are added and clipped, never averaged', () {
      final f = CallAudioPcmSource().split(stereo([(1000, 500), (30000, 30000), (-30000, -20000), (5, -5)]));
      expect(samples(f.mix), [1500, 32767, -32768, 0]);
      expect(samples(f.caller), [1000, 30000, -30000, 5]);
    });

    test('silence on one side leaves the other at full level', () {
      final f = CallAudioPcmSource().split(stereo([(0, 900), (0, -900)]));
      expect(samples(f.mix), [900, -900]);
      expect(samples(f.caller), [0, 0]);
    });

    test('identical sides are one mix: no caller, and not doubled', () {
      final f = CallAudioPcmSource().split(stereo([(20000, 20000), (-7, -7)]));
      expect(samples(f.mix), [20000, -7]);
      expect(f.caller, isNull);
    });

    for (final (side, start) in [(CallerSide.right, null), (CallerSide.auto, CallerSide.right)]) {
      test('duplicated speech has no known side with ${start == null ? 'a forced side' : 'a learned side'}', () {
        final source = CallAudioPcmSource(side: side, start: start);
        expect(source.split(stereo([(50, 70)])).sidesKnown, isTrue);
        expect(source.split(silence).sidesKnown, isTrue);

        final duplicated = source.split(stereo([(20000, 20000), (-7, -7)]));
        expect(samples(duplicated.mix), [20000, -7]);
        expect(duplicated.caller, isNull);
        expect(duplicated.sidesKnown, isFalse);
        expect(source.split(silence).sidesKnown, isFalse);
        expect(source.split(stereo([(0, 100)])).sidesKnown, isTrue);
      });
    }

    test('odd chunk lengths keep every sample in place', () {
      final whole = stereo([(1, 10), (2, 20), (3, 30)]);
      final source = CallAudioPcmSource();
      final mix = <int>[], caller = <int>[];
      for (final (from, to) in [(0, 3), (3, 4), (4, 9), (9, 12)]) {
        final f = source.split(Uint8List.sublistView(whole, from, to));
        mix.addAll(samples(f.mix));
        caller.addAll(samples(f.caller));
      }
      expect(mix, [11, 22, 33]);
      expect(caller, [1, 2, 3]);
    });

    test('forced right: the Other party is on the right', () {
      final f = CallAudioPcmSource(side: CallerSide.right).split(stereo([(1, 10)]));
      expect(samples(f.caller), [10]);
      expect(samples(f.mix), [11]);
    });

    test('one sample on either side counts as heard, zeros do not', () {
      final source = CallAudioPcmSource()..split(silence);
      expect(source.heard, isFalse);
      source.split(stereo([(0, 1)]));
      expect((source.heard, source.heardCaller), (true, false));
      source.split(stereo([(1, 0)]));
      expect(source.heardCaller, isTrue);
      expect((CallAudioPcmSource(side: CallerSide.right)..split(stereo([(0, 1)]))).heardCaller, isTrue);
    });
  });

  group('the Debug side setting', () {
    Future<SharedPreferences> prefsWith(Map<String, Object> values) async {
      SharedPreferences.setMockInitialValues(values);
      return SharedPreferences.getInstance();
    }

    test('unset is auto', () async {
      expect(CallAudio.side(await prefsWith({})), CallerSide.auto);
    });

    test('the old swap switch still forces right until a side is chosen', () async {
      final prefs = await prefsWith({CallAudio.swapPrefKey: true});
      expect(CallAudio.side(prefs), CallerSide.right);
      expect(CallAudio.side(await prefsWith({CallAudio.swapPrefKey: false})), CallerSide.auto);
      await CallAudio.setSide(prefs, CallerSide.auto);
      expect(CallAudio.side(prefs), CallerSide.auto);
      expect(prefs.containsKey(CallAudio.swapPrefKey), isFalse);
    });

    test('a chosen side wins, and an unknown word is auto', () async {
      for (final side in CallerSide.values) {
        expect(CallAudio.side(await prefsWith({CallAudio.sidePrefKey: side.name, CallAudio.swapPrefKey: true})), side);
      }
      expect(CallAudio.side(await prefsWith({CallAudio.sidePrefKey: 'middle'})), CallerSide.auto);
    });

    test('auto starts from the learned side once two calls agree', () async {
      expect(CallAudio.learnedSide(await prefsWith({})), isNull);
      expect(CallAudio.learnedSide(await prefsWith({CallAudio.sideVotesPrefKey: 1})), isNull);
      expect(CallAudio.learnedSide(await prefsWith({CallAudio.sideVotesPrefKey: 2})), CallerSide.right);
    });
  });

  group('which source a call uses', () {
    late SharedPreferences prefs;
    late _Mic mic;
    late GuardPcmSource guard;
    late Map<String, String> status;
    late MockStreamHandlerEventSink sink;
    late MemoryLog log;
    late int opens, closes, micTakesOver, releases;
    Completer<void>? checking, releasing;

    Future<void> setUpWith({required bool on}) async {
      SharedPreferences.setMockInitialValues({CallAudio.prefKey: on});
      prefs = await SharedPreferences.getInstance();
      mic = _Mic();
      log = MemoryLog();
      guard = GuardPcmSource(prefs, plugin: mic, log: log);
      status = {'state': 'ready', 'via': 'shizuku'};
      opens = closes = micTakesOver = releases = 0;
      checking = releasing = null;
      messenger.setMockMethodCallHandler(methods, (call) async {
        if (call.method == 'stop') {
          releases++;
          await releasing?.future;
          return null;
        }
        await checking?.future;
        return status;
      });
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(
          onListen: (_, s) {
            opens++;
            sink = s;
          },
          onCancel: (_) => closes++,
        ),
      );
    }

    tearDown(() async {
      await guard.stop();
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockStreamHandler(events, null);
    });

    Future<List<PcmFrame>> listen({
      Duration caller = const Duration(seconds: 60),
      Future<bool> Function()? speakerOn,
      Duration open = const Duration(seconds: 10),
    }) async {
      final got = <PcmFrame>[];
      final stream = await guard.startCall(
        silence: const Duration(milliseconds: 60),
        caller: caller,
        open: open,
        speakerCheck: const Duration(milliseconds: 50),
        speakerOn: speakerOn ?? () async => false,
        onMic: () => micTakesOver++,
      );
      stream.listen(got.add, onError: (_) {});
      await pumpEventQueue();
      return got;
    }

    test('off: the mic, and the helper is never asked', () async {
      await setUpWith(on: false);
      final got = await listen();
      mic.frames.add(Uint8List.fromList([1, 0]));
      expect(got.single.caller, isNull);
      expect(got.single.sidesKnown, isNull);
      expect(samples(got.single.mix), [1]);
      expect((mic.starts, opens, micTakesOver), (1, 0, 0));
      expect(guard.activeLabel, MicInput.plugin.label);
    });

    for (final state in ['unsupported', 'notInstalled', 'notRunning', 'needsPermission', 'a new word']) {
      test('on but $state: the mic', () async {
        await setUpWith(on: true);
        status = {'state': state, 'via': 'shizuku'};
        await listen();
        expect((mic.starts, opens, micTakesOver), (1, 0, 0));
        expect(guard.usesCallAudio, isFalse);
      });
    }

    test('on and ready: call audio, and the mic stays closed', () async {
      await setUpWith(on: true);
      status['via'] = 'adb';
      final got = await listen();
      sink.success(speech);
      await pumpEventQueue();
      expect(samples(got.single.caller).first, 100);
      expect(samples(got.single.mix).first, 107);
      expect(guard.activeLabel, 'Call audio (adb), Other party on the left (auto)');
      await guard.stop();
      expect((mic.starts, opens, closes), (0, 1, 1));
      expect(guard.activeLabel, isNull);
    });

    test('caller on the right: auto follows it, logs numbers once, and learns the side', () async {
      await setUpWith(on: true);
      var sides = 0;
      final got = <PcmFrame>[];
      final stream = await guard.startCall(
        silence: const Duration(seconds: 6),
        onMic: () => micTakesOver++,
        onSide: () => sides++,
      );
      stream.listen(got.add);
      await pumpEventQueue();
      // 40 s: the right side talks in syllables, the left is a quiet room.
      int right(int i, int j) => (i * 1600 + j) % 3840 < 2560 ? ((j % 73) - 36) * 90 : (j % 9) - 4;
      for (var i = 0; i < 400; i++) {
        sink.success(stereo([for (var j = 0; j < 1600; j++) ((j * 31 % 41) - 20, right(i, j))]));
      }
      await pumpEventQueue();
      expect(sides, 1);
      expect(guard.activeLabel, 'Call audio (Shizuku), Other party on the right (auto)');
      expect(samples(got.last.caller), [for (var j = 0; j < 1600; j++) right(399, j)]);
      expect(log.lines, isEmpty);
      await guard.stop();
      expect(log.lines.single, startsWith('[CallAudio] info: call audio: Other party right (auto, start left, 1 moves)'));
      expect(log.lines.single, isNot(contains(RegExp(r'\+?\d{10}'))));
      expect(prefs.getInt(CallAudio.sideVotesPrefKey), 1);
    });

    for (final (votes, known) in [(0, false), (-1, false), (-2, true), (2, true)]) {
      test('frames identify a learned side at $votes votes only when it is known', () async {
        await setUpWith(on: true);
        await prefs.setInt(CallAudio.sideVotesPrefKey, votes);
        final got = await listen();
        sink.success(stereo([(5, 9)]));
        await pumpEventQueue();
        expect(got.single.sidesKnown, known);
        expect(samples(got.single.caller), [votes == 2 ? 9 : 5]);
      });
    }

    test('a forced side is used and logged as forced', () async {
      await setUpWith(on: true);
      await prefs.setString(CallAudio.sidePrefKey, 'right');
      final got = await listen();
      sink.success(stereo([(5, 9)]));
      await pumpEventQueue();
      expect(samples(got.single.caller), [9]);
      expect(guard.activeLabel, 'Call audio (Shizuku), Other party on the right (set in Debug)');
      expect(got.single.sidesKnown, isTrue);
      await guard.stop();
      expect(log.lines.single, contains('Other party right (forced'));
      expect(prefs.getInt(CallAudio.sideVotesPrefKey), isNull);
    });

    test('opening fails: the mic takes over the same stream', () async {
      await setUpWith(on: true);
      final got = await listen();
      sink.error(code: 'open');
      sink.endOfStream();
      await pumpEventQueue();
      expect((mic.starts, micTakesOver), (1, 1));
      expect(guard.activeLabel, MicInput.plugin.label);
      mic.frames.add(Uint8List.fromList([9, 0]));
      await pumpEventQueue();
      expect(samples(got.single.mix), [9]);
      await guard.stop();
      expect(mic.stops, 1);
    });

    test('an error or an early end mid-call: the mic, once', () async {
      for (final end in [() => sink.error(code: 'ended'), () => sink.endOfStream()]) {
        await setUpWith(on: true);
        await listen();
        sink.success(speech);
        await pumpEventQueue();
        end();
        await pumpEventQueue();
        expect((mic.starts, micTakesOver), (1, 1));
        await guard.stop();
      }
    });

    test('only zeros from the start: the mic after the limit', () async {
      await setUpWith(on: true);
      await listen();
      sink.success(silence);
      await pumpEventQueue();
      expect(mic.starts, 0);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect((mic.starts, micTakesOver, closes), (1, 1, 1));
    });

    test('a helper that never sends anything: the mic after its own limit', () async {
      await setUpWith(on: true);
      await listen(open: const Duration(milliseconds: 150));
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(mic.starts, 0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect((mic.starts, micTakesOver), (1, 1));
    });

    test("only the User's side has sound: the mic after the longer limit", () async {
      await setUpWith(on: true);
      await listen(caller: const Duration(milliseconds: 150));
      for (var i = 0; i < 3; i++) {
        sink.success(stereo([for (var i = 0; i < 800; i++) (0, 7)]));
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }
      expect(mic.starts, 0);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect((mic.starts, micTakesOver), (1, 1));
    });

    test("only the User's side has sound and the speaker comes on: the mic at the next check", () async {
      await setUpWith(on: true);
      var speaker = false;
      await listen(speakerOn: () async => speaker);
      sink.success(stereo([(0, 7)]));
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(mic.starts, 0);
      speaker = true;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect((mic.starts, micTakesOver), (1, 1));
    });

    test('both sides have sound: the speaker does not matter', () async {
      await setUpWith(on: true);
      await listen(speakerOn: () async => true);
      sink.success(stereo([(0, 7)]));
      await pumpEventQueue();
      sink.success(speech);
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(mic.starts, 0);
    });

    test('a helper that hangs when asked: the mic, after 2 seconds', () async {
      await setUpWith(on: true);
      checking = Completer<void>();
      await listen();
      expect((mic.starts, opens, micTakesOver), (1, 0, 0));
      checking!.complete();
      await pumpEventQueue();
      expect((mic.starts, opens), (1, 0));
    });

    test('the mic opens only after the helper has let go', () async {
      await setUpWith(on: true);
      await listen();
      releasing = Completer<void>();
      sink.error(code: 'ended');
      await pumpEventQueue();
      expect((releases, mic.starts), (1, 0));
      releasing!.complete();
      await pumpEventQueue();
      expect((releases, mic.starts), (1, 1));
    });

    test('a stop waits for the helper to let go', () async {
      await setUpWith(on: true);
      await listen();
      releasing = Completer<void>();
      var stopped = false;
      final stopping = guard.stop().then((_) => stopped = true);
      await pumpEventQueue();
      expect((releases, stopped), (1, false));
      releasing!.complete();
      await stopping;
      expect(mic.starts, 0);
    });

    test('turned off during a call: the same stream goes on with the mic', () async {
      await setUpWith(on: true);
      final got = await listen();
      sink.success(speech);
      await pumpEventQueue();
      await prefs.setBool(CallAudio.prefKey, false);
      guard.dropCallAudio();
      await pumpEventQueue();
      expect((releases, closes, mic.starts, micTakesOver), (1, 1, 1, 1));
      expect(guard.callAudioReady, isFalse);
      mic.frames.add(Uint8List.fromList([9, 0]));
      await pumpEventQueue();
      expect(samples(got.last.mix), [9]);
      guard.dropCallAudio();
      await pumpEventQueue();
      expect(mic.starts, 1);
    });

    test('a slow answer does not undo turning it off', () async {
      await setUpWith(on: true);
      checking = Completer<void>();
      final asked = guard.checkCallAudio();
      await pumpEventQueue();
      guard.dropCallAudio();
      checking!.complete();
      expect(await asked, isNull);
      expect(guard.callAudioReady, isFalse);
    });

    test('zeros later in the call change nothing', () async {
      await setUpWith(on: true);
      await listen();
      sink.success(speech);
      await pumpEventQueue();
      for (var i = 0; i < 4; i++) {
        sink.success(silence);
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      expect((mic.starts, micTakesOver), (0, 0));
      expect(guard.usesCallAudio, isTrue);
    });

    test('a stop while the helper is asked opens nothing', () async {
      await setUpWith(on: true);
      checking = Completer<void>();
      final starting = guard.startCall(silence: const Duration(seconds: 6), onMic: () => micTakesOver++);
      await pumpEventQueue();
      await guard.stop();
      checking!.complete();
      await (await starting).drain<void>();
      expect((mic.starts, opens, micTakesOver), (0, 0, 0));
    });

    test('a stop before anyone listens ends the stream', () async {
      await setUpWith(on: true);
      final stream = await guard.startCall(silence: const Duration(seconds: 6), onMic: () => micTakesOver++);
      await guard.stop();
      await stream.drain<void>();
      expect(guard.usesCallAudio, isFalse);
      expect(mic.starts, 0);
    });

    test('a stop while the mic takes over leaves no mic open', () async {
      await setUpWith(on: true);
      final opening = mic.opening = Completer<void>();
      await listen();
      sink.error(code: 'open');
      await pumpEventQueue();
      expect(mic.starts, 1);
      final stopping = guard.stop();
      opening.complete();
      await stopping;
      expect(mic.stops, greaterThan(0));
      expect(mic.frames.hasListener, isFalse);
      expect(guard.activeLabel, isNull);
    });

    test('the mic fails too: the stream says so and ends', () async {
      await setUpWith(on: true);
      mic.error = StateError('busy');
      final stream = await guard.startCall(silence: const Duration(seconds: 6), onMic: () => micTakesOver++);
      final result = expectLater(stream, emitsInOrder([emitsError(isA<CaptureLost>()), emitsDone]));
      await pumpEventQueue();
      sink.error(code: 'open');
      await result;
      expect(micTakesOver, 1);
    });

    test('a mic that fails as it opens counts as lost, a later error does not', () async {
      for (final opened in [false, true]) {
        await setUpWith(on: true);
        final errors = <Object>[];
        final stream = await guard.startCall(silence: const Duration(seconds: 6), onMic: () => micTakesOver++);
        stream.listen((_) {}, onError: errors.add);
        await pumpEventQueue();
        sink.error(code: 'open');
        await pumpEventQueue();
        if (opened) mic.frames.add(Uint8List(2));
        mic.frames.addError(StateError('busy'));
        await pumpEventQueue();
        expect(errors.single, opened ? isStateError : isA<CaptureLost>());
        await guard.stop();
      }
    });
  });
}
