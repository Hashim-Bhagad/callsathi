import 'dart:async';

import 'package:callsathi/guard/mic_capture.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Plugin implements PcmSource {
  int starts = 0;
  int stops = 0;

  @override
  Future<Stream<Uint8List>> start() async {
    starts++;
    return const Stream.empty();
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const events = EventChannel('callsathi/mic_pcm');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late NativeAudioRecordPcmSource source;
  late int listens;
  late int cancels;
  late MockStreamHandlerEventSink sink;

  setUp(() {
    source = NativeAudioRecordPcmSource();
    listens = cancels = 0;
    messenger.setMockStreamHandler(
      events,
      MockStreamHandler.inline(
        onListen: (_, events) {
          listens++;
          sink = events;
        },
        onCancel: (_) => cancels++,
      ),
    );
  });
  tearDown(() async {
    await source.dispose();
    messenger.setMockStreamHandler(events, null);
  });

  test('listen forwards PCM bytes and stop closes the stream and cancels once', () async {
    final frames = await source.start();
    expect(listens, 0);
    final bytes = Uint8List.fromList([0, 128, 255, 127]);
    final result = expectLater(frames, emitsInOrder([orderedEquals(bytes), emitsDone]));
    sink.success(bytes);
    await Future<void>.delayed(Duration.zero);
    await source.stop();
    await result;
    await source.dispose();
    expect(cancels, 1);
  });

  test('a native read failure reaches the listener as a platform error', () async {
    final frames = await source.start();
    final result = expectLater(
      frames,
      emitsInOrder([emitsError(isA<PlatformException>().having((e) => e.code, 'code', 'read')), emitsDone]),
    );
    sink.error(code: 'read');
    sink.endOfStream();
    await result;
  });

  test('a cancelled or revoked stream cannot keep the mic open or cancel a later call', () async {
    final revoked = await source.start();
    await source.stop();
    final sub = (await source.start()).listen((_) {});
    await revoked.drain<void>();
    expect(listens, 1);
    expect(cancels, 0);
    await sub.cancel();
    await source.stop();
    expect(cancels, 1);
    (await source.start()).listen((_) {});
    await source.dispose();
    expect(cancels, 2);
  });

  test('the Guard defaults to the plugin and pins each choice until stop', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final plugin = _Plugin();
    final guard = GuardPcmSource(prefs, plugin: plugin);
    addTearDown(guard.dispose);

    await guard.start();
    expect(plugin.starts, 1);
    await prefs.setBool(MicInput.prefKey, true);
    expect(guard.active, MicInput.plugin);
    await guard.stop();
    expect(plugin.stops, 1);

    (await guard.start()).listen((_) {});
    expect(listens, 1);
    await prefs.setBool(MicInput.prefKey, false);
    expect(guard.active, MicInput.native);
    await guard.stop();
    expect(cancels, 1);
    expect(guard.active, isNull);

    await guard.start();
    expect(plugin.starts, 2);
    await guard.stop();
  });
}
