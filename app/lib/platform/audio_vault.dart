import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart' show Log, LogLevel, MemoryDatabase;
import 'package:callsathi_core/memory.dart' show AudioFiles;
import 'package:cryptography/cryptography.dart';
import 'package:path_provider/path_provider.dart';

import 'adapters/secret_store.dart';
import 'dev_log.dart';
import 'storage.dart';

class AudioIntegrityException implements Exception {
  const AudioIntegrityException();
  @override
  String toString() => 'Audio authentication failed';
}

/// CSA1: magic, big-endian chunk size, PCM flag and a random 12-byte file ID.
/// Each record is nonce (12), ciphertext (up to 64 KiB), GCM tag (16).
/// AAD binds the entire header, uint64 index and final bit. A short last
/// record is mandatory, even for empty files and exact chunk multiples.
class AudioVault implements AudioFiles {
  AudioVault({required this.key, this.directory = audioDir, this.cache = getTemporaryDirectory});

  /// Each engine (UI, Guard, WorkManager isolate) gets its own and sweeps
  /// dead scratch as soon as it first touches the vault.
  static final device = AudioVault(key: KeystoreSecretStore().audioKey)..startSweep();
  final Future<Uint8List> Function() key;
  final Future<Directory> Function() directory;
  final Future<Directory> Function() cache;
  final _cipher = AesGcm.with256bits();
  final _shareTimers = <String, Timer>{};

  static const chunkSize = 64 * 1024;
  static const _headerSize = 21;
  static const _overhead = 12 + 16;
  static const _magic = 0x43534131;
  static const _prefix = 'csa1_';
  static final _random = Random.secure();

  /// Shared by every engine in this process (UI, Guard, WorkManager), and
  /// different for a later process that reuses the PID: the kernel start
  /// time from /proc/self/stat. Names the scratch directories, so a sweep
  /// never removes a live engine's plaintext but always removes a dead one's.
  static final String processTag = _processTag();

  static String _processTag() {
    try {
      final stat = File('/proc/self/stat').readAsStringSync();
      // Fields after the ')' that ends the command name start at field 3;
      // field 22 is the start time.
      final start = stat.substring(stat.lastIndexOf(')') + 2).split(' ')[19];
      if (RegExp(r'^\d+$').hasMatch(start)) return '${pid}_$start';
    } on Object {
      // No /proc: the PID alone.
    }
    return '$pid';
  }

  /// This engine (Dart isolate) within the process: engines share
  /// [processTag], so a sweep tells a dead engine's scratch from a live one's
  /// by this tag and the scratch heartbeat ([scratchAlive]).
  static final String engineTag = _hex(4);

  /// A scratch directory whose heartbeat is older than this, from another
  /// engine of this process, belongs to an engine that died (the isolate was
  /// killed without unwinding `finally`).
  static const scratchAlive = Duration(minutes: 10);
  static const _heartbeat = Duration(minutes: 1);
  static const _aliveFile = '.alive';

  static String _hex(int bytes) =>
      [for (var i = 0; i < bytes; i++) _random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();

  /// The name in encrypted Memory also marks vault files. A damaged or
  /// missing magic must never downgrade a new file to legacy plaintext.
  Future<String> destination(String name, {bool capture = false}) async {
    if (!RegExp(r'^[a-zA-Z0-9_.-]+$').hasMatch(name)) throw ArgumentError('Invalid audio name');
    final root = (await directory()).path;
    final folder = capture ? '$root/capture' : root;
    return '$folder/$_prefix$name';
  }

  /// Import directly from the read-only source. Never stage plaintext here.
  Future<String> importFile(File source, String path) async {
    final out = File(path);
    if (out.parent.path != (await directory()).path || !out.uri.pathSegments.last.startsWith(_prefix)) {
      throw ArgumentError('Invalid audio destination');
    }
    final writer = await _begin(path, pcm: false);
    try {
      await for (final bytes in source.openRead()) {
        await writer.write(bytes);
      }
      return await writer.finish();
    } catch (_) {
      await writer.discard();
      rethrow;
    }
  }

  Future<_Writer> _begin(String path, {required bool pcm}) async {
    await _sweepOnce();
    final secret = SecretKey(await key());
    final header = ByteData(_headerSize)
      ..setUint32(0, _magic)
      ..setUint32(4, chunkSize)
      ..setUint8(8, pcm ? 1 : 0);
    final bytes = header.buffer.asUint8List()..setAll(9, _cipher.newNonce());
    // A per-writer name, so a .part left by a killed process never blocks
    // a retry. Live captures keep `<token>.wav.part`, which the capture
    // sweep knows; every capture token is new.
    final part = File(pcm ? '$path.part' : '$path.${_hex(6)}.part');
    await part.parent.create(recursive: true);
    await part.create(exclusive: true);
    try {
      final output = await part.open(mode: FileMode.write);
      try {
        await output.writeFrom(bytes);
        return _Writer(_cipher, secret, bytes, part, output, path);
      } catch (_) {
        await output.close();
        rethrow;
      }
    } catch (_) {
      await part.delete();
      rethrow;
    }
  }

  /// Every finished vault file: imports and clips, and live captures.
  Future<List<String>> sealedFiles() async {
    final root = await directory();
    final found = <String>[];
    for (final dir in [root, Directory('${root.path}/capture')]) {
      if (!await dir.exists()) continue;
      await for (final entry in dir.list(followLinks: false)) {
        final name = entry.uri.pathSegments.last;
        if (entry is File && name.startsWith(_prefix) && !name.endsWith('.part')) found.add(entry.path);
      }
    }
    return found;
  }

  static Uint8List _aad(Uint8List header, int index, bool last) {
    final data = ByteData(_headerSize + 9)
      ..setUint64(_headerSize, index)
      ..setUint8(_headerSize + 8, last ? 1 : 0);
    return data.buffer.asUint8List()..setAll(0, header);
  }

  // share_plus keeps the basename. Give each clip a neutral, distinct
  // alias that any engine can reconstruct on erase, even after a restart.
  static Future<String> _clipAlias(String name) async {
    final hash = await Sha256().hash(utf8.encode(name));
    final token = base64Url.encode(hash.bytes.take(9).toList());
    final ext = RegExp(r'\.(wav|m4a|3gp)$').firstMatch(name.toLowerCase())?[0] ?? '';
    return 'CallSathi clip $token$ext';
  }

  /// The callback cannot see partially verified data. Its lifetime also
  /// controls cleanup on failure, e.g. a cancelled upload or disposed player.
  Future<T> withPlaintext<T>(String path, Future<T> Function(String) use, {bool forClipShare = false}) async {
    if (path.startsWith('file://')) path = Uri.parse(path).toFilePath();
    if (path.startsWith('content://') && !forClipShare) return use(path);
    final file = File(path);
    final name = file.uri.pathSegments.last;
    final outputName = forClipShare ? await _clipAlias(name) : name;
    final input = await file.open();
    Directory? scratch;
    Timer? beat;
    try {
      String? plain;
      try {
        final header = await input.read(_headerSize);
        final fields = ByteData.sublistView(header);
        if (header.length < 4 || fields.getUint32(0) != _magic) {
          if (name.startsWith(_prefix)) throw const AudioIntegrityException();
        } else {
          if (header.length != _headerSize || fields.getUint32(4) != chunkSize || header[8] > 1) {
            throw const AudioIntegrityException();
          }
          scratch = await _scratch();
          beat = _beat(scratch);
          final out = File('${scratch.path}/$outputName');
          final output = await out.open(mode: FileMode.write);
          try {
            await _decrypt(header, input, output);
          } finally {
            await output.close();
          }
          plain = out.path;
        }
      } finally {
        await input.close();
      }
      if (forClipShare && plain == null) {
        // Legacy plaintext clips must keep their original name on disk.
        return await withScratch((dir) async {
          final copy = await file.copy('${dir.path}/$outputName');
          return use(copy.path);
        });
      }
      return await use(plain ?? path);
    } finally {
      beat?.cancel();
      if (scratch != null) await _remove(scratch);
    }
  }

  /// Keeps [dir]'s heartbeat fresh while it is in use, so other engines'
  /// sweeps leave it alone.
  Timer _beat(Directory dir) {
    final alive = File('${dir.path}/$_aliveFile');
    void touch() {
      try {
        alive.writeAsStringSync('', flush: false);
      } on Object {
        // Gone: an erase removed it.
      }
    }

    touch();
    return Timer.periodic(_heartbeat, (_) => touch());
  }

  Future<void> _decrypt(Uint8List header, RandomAccessFile input, RandomAccessFile output) async {
    final secret = SecretKey(await key());
    const record = chunkSize + _overhead;
    var remaining = await input.length() - _headerSize;
    if (remaining < _overhead || remaining % record < _overhead) throw const AudioIntegrityException();
    if (header[8] == 1) {
      // Live PCM has no size when recording starts. Recreate its WAV
      // header only in cache, using the authenticated record lengths.
      final bytes = remaining - (remaining ~/ record + 1) * _overhead;
      await output.writeFrom(IoCaptureFiles.wavHeader(bytes));
    }
    for (var index = 0; remaining > 0; index++) {
      final count = min(remaining, record);
      final bytes = await input.read(count);
      if (bytes.length != count) throw const AudioIntegrityException();
      remaining -= count;
      final box = SecretBox.fromConcatenation(bytes, nonceLength: 12, macLength: 16);
      try {
        final clear = await _cipher.decrypt(box, secretKey: secret, aad: _aad(header, index, remaining == 0));
        await output.writeFrom(clear);
      } on SecretBoxAuthenticationError {
        throw const AudioIntegrityException();
      }
    }
    if (await input.readByte() != -1) throw const AudioIntegrityException();
  }

  Future<Directory> _scratch() async {
    await _sweepOnce();
    return (await cache()).createTemp('cs_audio_${processTag}_${engineTag}_');
  }

  /// Starts this engine's sweep of dead scratch (see [_sweepOnce]).
  void startSweep() => unawaited(_sweepOnce());

  Future<void>? _swept;

  /// Plaintext left by a killed process must not wait for the next UI
  /// start: the Guard or WorkManager may be the only engine for days. So the
  /// first vault use in each engine sweeps dead scratch and stale .part
  /// files. Picker and share copies are left to the UI-start [sweep], which
  /// runs before any pick or share can be in flight.
  Future<void> _sweepOnce() => _swept ??= _sweepScratch();

  Future<void> _sweepScratch() async {
    try {
      final stale = DateTime.now().subtract(scratchAlive);
      await for (final entry in (await cache()).list(followLinks: false)) {
        final name = entry.path.split('/').last;
        if (!name.startsWith('cs_audio_') || name.startsWith('cs_audio_${processTag}_${engineTag}_')) continue;
        if (!name.startsWith('cs_audio_${processTag}_')) {
          // A process that has exited.
          await _remove(entry);
        } else if (entry is Directory && (await _lastBeat(entry)).isBefore(stale)) {
          // Another engine of this process that died mid-use.
          await _remove(entry);
        }
      }
      final root = await directory();
      if (!await root.exists()) return;
      final cutoff = DateTime.now().subtract(const Duration(minutes: 5));
      await for (final entry in root.list(followLinks: false)) {
        if (entry is File && entry.path.endsWith('.part') && entry.uri.pathSegments.last.startsWith(_prefix) &&
            (await entry.stat()).modified.isBefore(cutoff)) {
          await _remove(entry);
        }
      }
    } on Object {
      // Cleanup must never block the vault. Retried by the next engine.
    }
  }

  Future<DateTime> _lastBeat(Directory dir) async {
    final beat = await File('${dir.path}/$_aliveFile').stat();
    if (beat.type != FileSystemEntityType.notFound) return beat.modified;
    return (await dir.stat()).modified;
  }

  /// Temporary output for codecs which require a filesystem path.
  Future<T> withScratch<T>(Future<T> Function(Directory) use) async {
    final dir = await _scratch();
    final beat = _beat(dir);
    try {
      return await use(dir);
    } finally {
      beat.cancel();
      await _remove(dir);
    }
  }

  /// Only direct children of our two private directories. A stale DB row
  /// referring to the dialer (including a file path) grants no delete rights.
  @override
  Future<void> delete(String path) async {
    if (!path.startsWith('/')) return;
    final file = File(path);
    if (!await file.exists()) return;
    final root = await (await directory()).resolveSymbolicLinks();
    final parent = await file.parent.resolveSymbolicLinks();
    if (parent != root && parent != '$root/capture') return;
    await file.delete();
    final name = file.uri.pathSegments.last;
    final cacheDir = await cache();
    // Remove open plaintext and share_plus copies, including pre-upgrade
    // shares that still use the original name, without waiting for expiry.
    final names = [name, await _clipAlias(name)];
    for (final copy in names) {
      await _remove(File('${cacheDir.path}/share_plus/$copy'));
    }
    try {
      await for (final entry in cacheDir.list(followLinks: false)) {
        if (entry is Directory && entry.path.split('/').last.startsWith('cs_audio_')) {
          for (final copy in names) {
            await _remove(File('${entry.path}/$copy'));
          }
        }
      }
    } on FileSystemException {
      // No cache folder.
    }
  }

  /// Sealed files no Memory row or queued job names, older than [grace]
  /// (a copy still being committed is younger): left by a process killed
  /// between writing the file and committing its row. [known] is every path
  /// Memory still uses (see `knownAudioPaths`). Returns how many went.
  Future<int> sweepOrphans(Set<String> known, {Duration grace = const Duration(hours: 1)}) async {
    var n = 0;
    final cutoff = DateTime.now().subtract(grace);
    for (final path in await sealedFiles()) {
      if (known.contains(path)) continue;
      try {
        if ((await File(path).stat()).modified.isAfter(cutoff)) continue;
        await File(path).delete();
        n++;
      } on FileSystemException {
        // Gone already.
      }
    }
    return n;
  }

  /// File picker and photo_manager sometimes return a cache copy and
  /// sometimes the original. Only remove copies inside the app cache.
  Future<void> releaseImport(String path) async {
    if (!path.startsWith('/')) return;
    final file = File(path);
    final base = file.uri.pathSegments.last;
    if (!path.contains('/file_picker/') && !base.startsWith('pm_') && !base.startsWith('cs_pick_')) return;
    if (!await file.exists()) return;
    final root = await (await cache()).resolveSymbolicLinks();
    final parent = await file.parent.resolveSymbolicLinks();
    if (parent == '$root/file_picker' ||
        parent.startsWith('$root/file_picker/') ||
        (parent == root && (base.startsWith('pm_') || base.startsWith('cs_pick_')))) {
      await _remove(file);
    }
  }

  /// share_plus makes its own FileProvider copy. The chooser returns
  /// before the receiver opens it, so allow a short handoff interval.
  /// Sharing the same file again cancels the earlier timer and also leaves a
  /// freshly overwritten copy to the later share's own interval.
  Future<void> expireShare(String path, {Duration handoff = const Duration(minutes: 5)}) async {
    final copy = File('${(await cache()).path}/share_plus/${File(path).uri.pathSegments.last}');
    _shareTimers.remove(copy.path)?.cancel();
    final stat = await copy.stat();
    final before = stat.type == FileSystemEntityType.notFound ? DateTime.now() : stat.modified;
    late final Timer timer;
    timer = Timer(handoff, () async {
      if (identical(_shareTimers[copy.path], timer)) _shareTimers.remove(copy.path);
      if ((await copy.stat()).modified.isAfter(before)) return;
      await _remove(copy);
    });
    _shareTimers[copy.path] = timer;
  }

  Future<void> sweep() async {
    await _sweepScratch();
    final root = await cache();
    final cutoff = DateTime.now().subtract(const Duration(minutes: 5));
    await for (final entry in root.list(followLinks: false)) {
      final name = entry.path.split('/').last;
      if (name == 'share_plus' || name == 'file_picker') {
        if (entry is! Directory) continue;
        await for (final item in entry.list(followLinks: false)) {
          if (name == 'file_picker' || (await item.stat()).modified.isBefore(cutoff)) {
            await _remove(item);
          } else {
            // The previous process may have died during a handoff.
            await expireShare(item.path);
          }
        }
      } else if (name.startsWith('cs_pick_') || RegExp(r'^ask_\d+\.m4a$').hasMatch(name)) {
        await _remove(entry);
      } else if (name.startsWith('pm_') && (await entry.stat()).modified.isBefore(cutoff)) {
        await _remove(entry);
      }
    }
  }

  static Future<void> _remove(FileSystemEntity entry) async {
    try {
      await entry.delete(recursive: true);
    } on FileSystemException {
      // Already gone, or retry on next process start.
    }
  }
}

class _Writer {
  _Writer(this.cipher, this.key, this.header, this.part, this.output, this.path);

  final AesGcm cipher;
  final SecretKey key;
  final Uint8List header;
  final File part;
  final RandomAccessFile output;
  final String path;
  final _buffer = Uint8List(AudioVault.chunkSize);
  int _used = 0;
  int _index = 0;

  Future<void> write(List<int> bytes) async {
    for (var offset = 0; offset < bytes.length;) {
      final n = min(_buffer.length - _used, bytes.length - offset);
      _buffer.setRange(_used, _used + n, bytes, offset);
      offset += n;
      _used += n;
      if (_used == _buffer.length) await _flush(false);
    }
  }

  Future<void> _flush(bool last) async {
    final box = await cipher.encrypt(
      Uint8List.sublistView(_buffer, 0, _used),
      secretKey: key,
      nonce: cipher.newNonce(),
      aad: AudioVault._aad(header, _index++, last),
    );
    await output.writeFrom(box.concatenation());
    _used = 0;
  }

  Future<String> finish() async {
    await _flush(true);
    await output.flush();
    await output.close();
    await part.rename(path);
    return path;
  }

  Future<void> discard() async {
    try {
      await output.close();
    } on FileSystemException {
      // A failed rename can leave the file closed.
    } finally {
      if (await part.exists()) await part.delete();
    }
  }
}

/// Reuse the core's orphan sweep for both old WAVs and new vault captures.
/// Only sealed chunks ever reach disk, including during a live call.
class VaultCaptureFiles implements CaptureFiles {
  VaultCaptureFiles(this.vault, {this.log = const DevLog()});
  final AudioVault vault;
  final Log log;

  @override
  Future<CaptureSink> open(String token) async {
    final path = await vault.destination('$token.wav', capture: true);
    return _Capture(await vault._begin(path, pcm: true), log);
  }

  @override
  Future<void> delete(String path) => vault.delete(path);

  @override
  Future<int> sweep({required Set<String> keepPaths}) async =>
      IoCaptureFiles('${(await vault.directory()).path}/capture').sweep(keepPaths: keepPaths);
}

class _Capture implements CaptureSink {
  _Capture(this.writer, this.log);
  final _Writer writer;
  final Log log;
  Future<void> _pending = Future.value();
  int _queued = 0;
  bool _failed = false;
  bool _closed = false;

  @override
  void add(Uint8List pcm16le) {
    if (_closed || _failed) return;
    // The mic cannot be paused for I/O. Drop the capture on a sustained
    // stall instead of buffering an unbounded call or saving a gap.
    _queued += pcm16le.length;
    if (_queued > 8 * AudioVault.chunkSize) {
      _drop('write stall');
      return;
    }
    final bytes = Uint8List.fromList(pcm16le);
    _pending = _pending.then((_) async {
      try {
        if (!_failed) await writer.write(bytes);
      } catch (e) {
        _drop('${e.runtimeType}');
      } finally {
        _queued -= bytes.length;
      }
    });
  }

  /// The call's capture is lost; say so once (no path, no audio).
  void _drop(String why) {
    if (_failed) return;
    _failed = true;
    log.log('CallSathiVault', LogLevel.warn, 'live capture dropped: $why');
  }

  @override
  Future<String> close() async {
    _closed = true;
    await _pending;
    try {
      if (_failed) throw const FileSystemException('Capture write failed');
      return await writer.finish();
    } catch (_) {
      await writer.discard();
      rethrow;
    }
  }

  @override
  Future<void> discard() async {
    if (_closed) return;
    _closed = true;
    _failed = true;
    await _pending;
    await writer.discard();
  }
}

/// Every audio path Memory still uses: Call audio, Proof clips, and the
/// paths queued jobs hold (a live capture waiting for its recording search,
/// files waiting for cleanup).
Set<String> knownAudioPaths(MemoryDatabase m) {
  final out = <String>{
    for (final r in m.db.select('SELECT audio_path FROM call WHERE audio_path IS NOT NULL')) r['audio_path'] as String,
    for (final r in m.db.select('SELECT file_path FROM proof_clip WHERE file_path IS NOT NULL')) r['file_path'] as String,
  };
  for (final r in m.db.select("SELECT payload_json FROM job WHERE state IN ('queued','running') AND payload_json IS NOT NULL")) {
    try {
      final p = jsonDecode(r['payload_json'] as String);
      if (p is! Map) continue;
      if (p['temp_wav'] case final String t) out.add(t);
      if (p['paths'] case final List l) out.addAll(l.whereType<String>());
    } on FormatException {
      // Not ours.
    }
  }
  return out;
}
