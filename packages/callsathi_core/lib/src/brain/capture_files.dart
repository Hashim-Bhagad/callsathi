/// The temporary whole-call WAV on disk (BRAIN_DESIGN 3.6): written as
/// `capture/<token>.wav.part` with a placeholder header, finalised and
/// renamed to `.wav` on close. Opaque names only.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'ports.dart';

class IoCaptureFiles implements CaptureFiles {
  IoCaptureFiles(this.directory);

  /// App-private, e.g. `<files>/capture`.
  final String directory;

  @override
  Future<CaptureSink> open(String token) async {
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(token)) throw ArgumentError.value(token, 'token');
    await Directory(directory).create(recursive: true);
    final part = File(p.join(directory, '$token.wav.part'));
    final raf = await part.open(mode: FileMode.write);
    try {
      await raf.writeFrom(wavHeader(0));
    } catch (_) {
      await raf.close();
      await part.delete();
      rethrow;
    }
    return _IoSink(part, raf, p.join(directory, '$token.wav'));
  }

  @override
  Future<int> sweep({required Set<String> keepPaths}) async {
    final dir = Directory(directory);
    if (!await dir.exists()) return 0;
    var n = 0;
    await for (final e in dir.list()) {
      if (e is! File) continue;
      final name = p.basename(e.path);
      if (!(name.endsWith('.wav.part') || name.endsWith('.wav'))) continue;
      if (keepPaths.contains(e.path)) continue;
      try {
        await e.delete();
        n++;
      } on FileSystemException {
        // Retried on the next start.
      }
    }
    return n;
  }

  @override
  Future<void> delete(String path) async {
    final f = File(path);
    if (await f.exists()) await f.delete();
  }

  /// 44-byte PCM16 mono 16 kHz header for [dataBytes] of samples.
  static Uint8List wavHeader(int dataBytes, {int sampleRate = 16000}) {
    final b = ByteData(44);
    void ascii(int at, String s) {
      for (var i = 0; i < s.length; i++) {
        b.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    ascii(0, 'RIFF');
    b.setUint32(4, 36 + dataBytes, Endian.little);
    ascii(8, 'WAVE');
    ascii(12, 'fmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little); // PCM
    b.setUint16(22, 1, Endian.little); // mono
    b.setUint32(24, sampleRate, Endian.little);
    b.setUint32(28, sampleRate * 2, Endian.little);
    b.setUint16(32, 2, Endian.little);
    b.setUint16(34, 16, Endian.little);
    ascii(36, 'data');
    b.setUint32(40, dataBytes, Endian.little);
    return b.buffer.asUint8List();
  }
}

class _IoSink implements CaptureSink {
  _IoSink(this._part, this._raf, this._finalPath);

  final File _part;
  final RandomAccessFile _raf;
  final String _finalPath;
  final List<Uint8List> _buffer = [];
  Future<void> _chain = Future.value();
  int _bytes = 0;
  bool _closed = false;
  bool _failed = false;

  @override
  void add(Uint8List pcm16le) {
    if (_closed || _failed) return;
    _bytes += pcm16le.length;
    _buffer.add(Uint8List.fromList(pcm16le));
    if (_buffer.length >= 10) _drain();
  }

  void _drain() {
    if (_buffer.isEmpty) return;
    final chunk = BytesBuilder(copy: false);
    for (final b in _buffer) {
      chunk.add(b);
    }
    _buffer.clear();
    final bytes = chunk.takeBytes();
    _chain = _chain.then((_) async {
      if (_failed) return;
      try {
        await _raf.writeFrom(bytes);
      } catch (_) {
        // Observe I/O errors immediately, then reject promotion at close.
        _failed = true;
      }
    });
  }

  @override
  Future<String> close() async {
    _closed = true;
    _drain();
    await _chain;
    if (_failed) throw const FileSystemException('Capture write failed');
    await _raf.setPosition(0);
    await _raf.writeFrom(IoCaptureFiles.wavHeader(_bytes));
    await _raf.close();
    await _part.rename(_finalPath);
    return _finalPath;
  }

  @override
  Future<void> discard() async {
    _closed = true;
    _buffer.clear();
    try {
      await _chain;
      await _raf.close();
    } catch (_) {
      // Already closed or failed: unlink anyway.
    }
    if (await _part.exists()) await _part.delete();
  }
}
