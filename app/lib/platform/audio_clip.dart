/// Cutting a Proof clip out of a call's audio without re-encoding.
///
/// * WAV (live captures): the PCM bytes are sliced here in Dart.
/// * m4a/AAC and AMR/3gp (dialer recordings): Android's MediaExtractor +
///   MediaMuxer copy the compressed samples (Kotlin `AudioClipper`, channel
///   `callsathi/audio`). No package on pub.dev does this without bundling
///   FFmpeg, and `pubspec.yaml` is frozen.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'audio_vault.dart';

abstract final class AudioClip {
  static const _channel = MethodChannel('callsathi/audio');

  /// Writes [startMs, endMs) of [sourcePath] to [outPath]. Returns [outPath],
  /// or null if the file cannot be cut (unsupported container, bad range).
  static Future<String?> cut({
    required String sourcePath,
    required int startMs,
    required int endMs,
    required String outPath,
    AudioVault? vault,
  }) async {
    if (endMs <= startMs) return null;
    final store = vault ?? AudioVault.device;
    try {
      return await store.withPlaintext(sourcePath, (plain) => store.withScratch((dir) async {
        final temporary = '${dir.path}/${File(outPath).uri.pathSegments.last}';
        final cut = await _cut(plain, startMs, endMs, temporary);
        if (cut == null) return null;
        return store.importFile(File(cut), outPath);
      }));
    } on Object {
      // Unsupported audio, a corrupt source or no space to seal the clip.
      return null;
    }
  }

  static Future<String?> _cut(String sourcePath, int startMs, int endMs, String outPath) async {
    final src = File(sourcePath);
    if (!src.existsSync()) return null;
    await File(outPath).parent.create(recursive: true);
    if (sourcePath.toLowerCase().endsWith('.wav')) {
      // Look only at bounded RIFF metadata, then stream just the selected PCM.
      final input = await src.open();
      final _WavSlice? slice;
      try {
        slice = _layout(await input.read(65536), await input.length(), startMs, endMs);
      } finally {
        await input.close();
      }
      if (slice == null) return null;
      final output = File(outPath).openWrite();
      try {
        output.add(slice.header);
        await output.addStream(src.openRead(slice.start, slice.end));
      } finally {
        await output.close();
      }
      return outPath;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('cutClip', {
        'source': sourcePath,
        'startUs': startMs * 1000,
        'endUs': endMs * 1000,
        'out': outPath,
      });
      return ok == true ? outPath : null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// A new RIFF/WAVE file holding [startMs, endMs) of [wav]'s PCM data.
  /// Keeps the `fmt ` chunk; drops every other chunk. Null if [wav] is not
  /// PCM WAV or the range is outside it.
  static Uint8List? sliceWav(Uint8List wav, int startMs, int endMs) {
    final slice = _layout(wav, wav.length, startMs, endMs);
    if (slice == null) return null;
    return (BytesBuilder(copy: false)
      ..add(slice.header)
      ..add(Uint8List.sublistView(wav, slice.start, slice.end))).takeBytes();
  }

  static _WavSlice? _layout(Uint8List wav, int length, int startMs, int endMs) {
    if (wav.length < 12) return null;
    final b = ByteData.sublistView(wav);
    if (String.fromCharCodes(wav, 0, 4) != 'RIFF' || String.fromCharCodes(wav, 8, 12) != 'WAVE') return null;
    Uint8List? fmt;
    int? dataStart;
    int? dataLen;
    var off = 12;
    while (off + 8 <= wav.length) {
      final id = String.fromCharCodes(wav, off, off + 4);
      final len = b.getUint32(off + 4, Endian.little);
      final body = off + 8;
      if (id == 'fmt ') fmt = Uint8List.sublistView(wav, body, (body + len).clamp(body, wav.length));
      if (id == 'data') {
        dataStart = body;
        // Streams written live may leave the size as 0 or 0xFFFFFFFF.
        dataLen = (len == 0 || body + len > length) ? length - body : len;
        break;
      }
      off = body + len + (len.isOdd ? 1 : 0);
    }
    if (fmt == null || fmt.length < 16 || dataStart == null || dataLen == null) return null;
    final f = ByteData.sublistView(fmt);
    final byteRate = f.getUint32(8, Endian.little);
    final blockAlign = f.getUint16(12, Endian.little);
    if (byteRate == 0 || blockAlign == 0) return null;

    int at(int ms) {
      final raw = (ms * byteRate) ~/ 1000;
      return (raw - raw % blockAlign).clamp(0, dataLen!);
    }

    final from = at(startMs);
    final to = at(endMs);
    if (to <= from) return null;
    final pcmLength = to - from;

    final header = ByteData(12 + 8 + fmt.length + (fmt.length.isOdd ? 1 : 0) + 8);
    var h = 0;
    void tag(String s) {
      for (final c in s.codeUnits) {
        header.setUint8(h++, c);
      }
    }

    tag('RIFF');
    header.setUint32(h, header.lengthInBytes - 8 + pcmLength, Endian.little);
    h += 4;
    tag('WAVE');
    tag('fmt ');
    header.setUint32(h, fmt.length, Endian.little);
    h += 4;
    final headerBytes = header.buffer.asUint8List();
    headerBytes.setRange(h, h + fmt.length, fmt);
    h += fmt.length + (fmt.length.isOdd ? 1 : 0);
    tag('data');
    header.setUint32(h, pcmLength, Endian.little);
    return (header: headerBytes, start: dataStart + from, end: dataStart + to);
  }
}

typedef _WavSlice = ({Uint8List header, int start, int end});
