/// Drives the mock realtime socket like SarvamRealtimeTranscriber does:
/// 100 ms frames of silence, then {"event":"end"}. Prints every event.
///
/// dart run tool/ws_probe.dart [ws://localhost:8787/speech-to-text-realtime/ws] [seconds]
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<void> main(List<String> args) async {
  final url = args.isNotEmpty ? args[0] : 'ws://localhost:8787/speech-to-text-realtime/ws';
  final seconds = args.length > 1 ? int.parse(args[1]) : 13;
  final ws = await WebSocket.connect('$url?model=saaras:v4&mode=codemix&language_code=hi-IN',
      headers: {'Api-Subscription-Key': 'dummy'});
  final sw = Stopwatch()..start();
  final done = Completer<void>();
  ws.listen((m) => stdout.writeln('[${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s] $m'),
      onDone: () => done.complete());
  final frame = base64Encode(Uint8List(3200)); // 100 ms of 16 kHz PCM16
  for (var i = 0; i < seconds * 10; i++) {
    ws.add(jsonEncode({'event': 'audio_input', 'audio': frame}));
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  ws.add(jsonEncode({'event': 'end'}));
  await done.future.timeout(const Duration(seconds: 5), onTimeout: () => ws.close());
  stdout.writeln('closed: ${ws.closeCode}');
}
