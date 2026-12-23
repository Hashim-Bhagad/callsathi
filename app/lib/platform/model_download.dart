/// First-run XLS-R download for a shared APK (SPEC "Delivery", FINAL_PLAN 8
/// "Delivery": a download from Hugging Face with a SHA-256 check, with
/// AASIST-L covering the wait).
///
/// The file is on Hugging Face (Hashim-Bhagad/voiceguard-xlsr-aasist-indic,
/// uploaded Dec 15, 2026), pinned to its commit and SHA-256, so a changed
/// file can never be loaded. A build can point elsewhere with:
///
/// ```
/// --dart-define=XLSR_URL=https://huggingface.co/<repo>/resolve/<commit>/xlsr-aasist-indic-v0.1-int8.onnx
/// --dart-define=XLSR_SHA256=<64 hex>
/// ```
///
/// Set XLSR_URL to an empty string to turn the download off; VoiceGuard
/// then uses the bundled AASIST-L until the file is pushed with adb.
///
/// The file is 356 MB, so it downloads on Wi-Fi (or Ethernet) only, unless
/// the User taps "Use mobile data" after seeing the size.
///
/// On a phone that can run the NPU model (Snapdragon SM8975, the iQOO 16),
/// the NPU model downloads INSTEAD of int8: two files, `model.onnx` (314 bytes)
/// and `model.bin` (645 MB), into one folder (see [ModelFiles.npuDir]), with
/// the same Wi-Fi rule, resume and SHA-256 check for each. Override with
/// `--dart-define=NPU_URL_BASE=https://huggingface.co/<repo>/resolve/<commit>/<folder>`
/// (an empty string turns the NPU download off).
///
/// Since v0.4 the normal flow ([ensureDefault]) fetches the v0.4 pair
/// instead: its NPU build (989 MB) on an SM8975, its int8 file (635 MB)
/// elsewhere, pinned to Hugging Face commit e4f829c9 with the same Wi-Fi
/// rule, resume and SHA-256 check. The phone keeps the model it has until
/// the v0.4 file is complete and matches its pin; only then are the older
/// files of the same kind deleted ([ModelFiles.deleteSuperseded]).
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';

import 'adapters/npu_voiceguard_engine.dart' show NpuChannel;
import 'model_files.dart';
import 'storage.dart' show modelsDir;
import 'platform_api.dart' show ModelDownloadProgress;

/// One file of a model folder (the NPU model is model.onnx plus model.bin).
class ModelPart {
  const ModelPart({required this.url, required this.sha256Hex, required this.target, this.expectedBytes});
  final Uri url;
  final String sha256Hex;
  final Future<File> Function() target;

  /// The pinned size, so progress has one total from the start and the free
  /// space check knows what is needed.
  final int? expectedBytes;
}

/// The download is waiting for Wi-Fi: the phone is on mobile data (or no
/// network) and the User has not allowed mobile data.
class ModelDownloadNeedsWifi implements Exception {
  const ModelDownloadNeedsWifi();
  @override
  String toString() => 'The voice model downloads on Wi-Fi';
}

/// Not enough free space for the download (checked before it starts).
class ModelDownloadNoSpace extends ModelDownloadException {
  ModelDownloadNoSpace({required this.neededBytes, required this.freeBytes})
    : super(
        'The voice model needs ${(neededBytes / 1000000).ceil()} MB free, '
        'and the phone has ${(freeBytes / 1000000).floor()} MB',
      );
  final int neededBytes;
  final int freeBytes;
}

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract final class ModelDownload {
  /// The pinned XLS-R file URL (a commit, never a branch). Empty: no download.
  static const xlsrUrl = String.fromEnvironment(
    'XLSR_URL',
    defaultValue: 'https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic/resolve/ad9f1a070b0a9c75579e74c425c75f037b088594/xlsr-aasist-indic-v0.1-int8.onnx',
  );

  /// The pinned folder of the NPU model on Hugging Face (a commit, never a
  /// branch). `model.onnx` and `model.bin` sit under it. Empty: no download.
  static const npuUrlBase = String.fromEnvironment(
    'NPU_URL_BASE',
    defaultValue: 'https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic/resolve/74e4e2f103f2ecb1d7b46e80453a4c648644ba7f/npu/sm8975-qairt2.53-fp16',
  );

  static bool get npuConfigured =>
      isConfigured('$npuUrlBase/${ModelFiles.npuOnnxName}', ModelFiles.expectedNpuOnnxSha256) &&
      isConfigured('$npuUrlBase/${ModelFiles.npuBinName}', ModelFiles.expectedNpuBinSha256);

  /// Size of both NPU files together (644,726,784 + 314 bytes).
  static const npuMegabytes = 645;

  /// The download size shown to the User for the model this phone gets
  /// from [ensureDefault].
  static int megabytesFor({required bool npu}) => npu
      ? (pairV04NpuConfigured ? pairV04NpuMegabytes : npuMegabytes)
      : (pairV04Configured ? pairV04Megabytes : xlsrMegabytes);

  /// A download needs both the URL and the pinned hash; it never runs unchecked.
  static bool get configured => isConfigured(xlsrUrl, ModelFiles.expectedXlsrSha256);

  static bool isConfigured(String url, String sha256Hex) =>
      Uri.tryParse(url)?.scheme == 'https' && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256Hex);

  /// Size of the XLS-R int8 file, shown before the User allows mobile data.
  static const xlsrMegabytes = 356;

  /// The v0.4 pair's pinned folder on Hugging Face (a commit, never a
  /// branch). Empty: no v0.4 download.
  static const pairV04UrlBase = String.fromEnvironment(
    'PAIR_V04_URL_BASE',
    defaultValue: 'https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic/resolve/e4f829c9b4fbd8236738197ce26ef47312a01808',
  );

  /// The v0.4 int8 file.
  static String get pairV04Url => '$pairV04UrlBase/${ModelFiles.pairV04FileName}';

  /// The v0.4 NPU build's folder (`model.onnx` and `model.bin` under it).
  static String get pairV04NpuUrlBase => '$pairV04UrlBase/npu/pair-v0.4-sm8975-qairt2.53-fp16';

  /// Both the URL and a real pin are set ([ModelFiles.pairV04Pinned]).
  static bool get pairV04Configured =>
      pairV04UrlBase.isNotEmpty && ModelFiles.pairV04Pinned && isConfigured(pairV04Url, ModelFiles.expectedPairV04Sha256);

  static bool get pairV04NpuConfigured =>
      pairV04UrlBase.isNotEmpty &&
      isConfigured('$pairV04NpuUrlBase/${ModelFiles.npuOnnxName}', ModelFiles.expectedPairV04NpuOnnxSha256) &&
      isConfigured('$pairV04NpuUrlBase/${ModelFiles.npuBinName}', ModelFiles.expectedPairV04NpuBinSha256);

  /// v0.4 int8 (635,151,801 bytes) and the NPU build (989,261,824 + 546).
  static const pairV04Megabytes = 635;
  static const pairV04NpuMegabytes = 989;

  /// The model the normal flow downloads on this phone: v0.4 when it is
  /// configured, else the older one ([ensureXlsr] or [ensureNpu]).
  static Future<File?> ensureDefault({
    required bool npu,
    void Function(ModelDownloadProgress)? onProgress,
    bool allowMobileData = false,
  }) {
    if (npu) {
      return pairV04NpuConfigured
          ? ensurePairV04Npu(onProgress: onProgress, allowMobileData: allowMobileData)
          : ensureNpu(onProgress: onProgress, allowMobileData: allowMobileData);
    }
    return pairV04Configured
        ? ensurePairV04(onProgress: onProgress, allowMobileData: allowMobileData)
        : ensureXlsr(onProgress: onProgress, allowMobileData: allowMobileData);
  }

  static Future<File?>? _pairV04InFlight;

  /// Downloads the v0.4 int8 file if it is not on the phone yet, then
  /// deletes the CPU models it replaces. Returns the new file, or null when
  /// there was nothing to download. One download at a time.
  static Future<File?> ensurePairV04({void Function(ModelDownloadProgress)? onProgress, bool allowMobileData = false}) {
    if (!pairV04Configured) return Future.value();
    return _pairV04InFlight ??= () async {
      try {
        final f = await ensureFile(
          url: Uri.parse(pairV04Url),
          sha256Hex: ModelFiles.expectedPairV04Sha256,
          existing: ModelFiles.findPairV04,
          target: ModelFiles.pairV04DownloadTarget,
          allowMobileData: allowMobileData,
          onUnmeteredNetwork: onWifi,
          onProgress: onProgress,
          expectedBytes: ModelFiles.pairV04SizePinned ? ModelFiles.pairV04Bytes : null,
          freeBytes: () async => const NpuChannel().freeBytes((await modelsDir()).path),
        );
        // Also after "nothing to do", so files left by an older build go too.
        if (await ModelFiles.findPairV04() != null) await ModelFiles.deleteSuperseded(npu: false);
        return f;
      } finally {
        _pairV04InFlight = null;
      }
    }();
  }

  static Future<File?>? _pairV04NpuInFlight;

  /// Downloads the v0.4 NPU build if it is not on the phone yet, then
  /// deletes the XLS-R NPU folder it replaces. Returns its model.onnx, or
  /// null when there was nothing to download.
  static Future<File?> ensurePairV04Npu({void Function(ModelDownloadProgress)? onProgress, bool allowMobileData = false}) {
    if (!pairV04NpuConfigured) return Future.value();
    return _pairV04NpuInFlight ??= () async {
      try {
        final f = await ensureFolder(
          parts: [
            ModelPart(
              url: Uri.parse('$pairV04NpuUrlBase/${ModelFiles.npuOnnxName}'),
              sha256Hex: ModelFiles.expectedPairV04NpuOnnxSha256,
              target: ModelFiles.pairV04NpuOnnxTarget,
              expectedBytes: ModelFiles.pairV04NpuOnnxPinned ? ModelFiles.pairV04NpuOnnxBytes : null,
            ),
            ModelPart(
              url: Uri.parse('$pairV04NpuUrlBase/${ModelFiles.npuBinName}'),
              sha256Hex: ModelFiles.expectedPairV04NpuBinSha256,
              target: ModelFiles.pairV04NpuBinTarget,
              expectedBytes: ModelFiles.pairV04NpuBinPinned ? ModelFiles.pairV04NpuBinBytes : null,
            ),
          ],
          freeBytes: () async => const NpuChannel().freeBytes((await modelsDir()).path),
          existing: ModelFiles.findPairV04Npu,
          matches: ModelFiles.npuFileMatches,
          allowMobileData: allowMobileData,
          onUnmeteredNetwork: onWifi,
          onProgress: onProgress,
        );
        if (await ModelFiles.findPairV04Npu() != null) await ModelFiles.deleteSuperseded(npu: true);
        return f;
      } finally {
        _pairV04NpuInFlight = null;
      }
    }();
  }

  static Future<File?>? _inFlight;

  /// Downloads XLS-R if it is configured and not on the phone yet. Returns
  /// the new file, or null when there was nothing to do. One download at a time.
  /// Throws [ModelDownloadNeedsWifi] off Wi-Fi unless [allowMobileData].
  static Future<File?> ensureXlsr({void Function(ModelDownloadProgress)? onProgress, bool allowMobileData = false}) {
    return _inFlight ??= () async {
      try {
        if (!configured) return null;
        return await ensureFile(
          url: Uri.parse(xlsrUrl),
          sha256Hex: ModelFiles.expectedXlsrSha256,
          existing: ModelFiles.findBig,
          target: ModelFiles.xlsrDownloadTarget,
          allowMobileData: allowMobileData,
          onUnmeteredNetwork: onWifi,
          onProgress: onProgress,
          // The int8 file is about 356 MB; its exact size is not pinned.
          expectedBytes: xlsrMegabytes * 1000 * 1000,
          freeBytes: () async => const NpuChannel().freeBytes((await modelsDir()).path),
        );
      } finally {
        _inFlight = null;
      }
    }();
  }

  static Future<File?>? _npuInFlight;

  /// Downloads the NPU model if it is configured and not on the phone yet.
  /// Returns its model.onnx, or null when there was nothing to do.
  static Future<File?> ensureNpu({void Function(ModelDownloadProgress)? onProgress, bool allowMobileData = false}) {
    return _npuInFlight ??= () async {
      try {
        if (!npuConfigured) return null;
        return await ensureFolder(
          parts: [
            ModelPart(
              url: Uri.parse('$npuUrlBase/${ModelFiles.npuOnnxName}'),
              sha256Hex: ModelFiles.expectedNpuOnnxSha256,
              target: ModelFiles.npuOnnxTarget,
              expectedBytes: ModelFiles.npuOnnxPinned ? ModelFiles.npuOnnxBytes : null,
            ),
            ModelPart(
              url: Uri.parse('$npuUrlBase/${ModelFiles.npuBinName}'),
              sha256Hex: ModelFiles.expectedNpuBinSha256,
              target: ModelFiles.npuBinTarget,
              expectedBytes: ModelFiles.npuBinPinned ? ModelFiles.npuBinBytes : null,
            ),
          ],
          freeBytes: () async => const NpuChannel().freeBytes((await modelsDir()).path),
          existing: ModelFiles.findNpu,
          matches: ModelFiles.npuFileMatches,
          allowMobileData: allowMobileData,
          onUnmeteredNetwork: onWifi,
          onProgress: onProgress,
        );
      } finally {
        _npuInFlight = null;
      }
    }();
  }

  /// Room kept free beyond the model itself.
  static const headroomBytes = 150 * 1000 * 1000;

  /// [ensureNpu] without the build constants, so tests can drive it. Nothing
  /// to do when [existing] finds the model. Otherwise, before each part that
  /// does not [matches] its hash, the network rule is checked again (Wi-Fi
  /// can drop between parts), then the part is fetched. With every part's
  /// [ModelPart.expectedBytes] known, progress has one total for all parts
  /// and the free space is checked first. Returns the first part's file.
  static Future<File?> ensureFolder({
    required List<ModelPart> parts,
    required Future<File?> Function() existing,
    required Future<bool> Function(File file, String sha256Hex) matches,
    required bool allowMobileData,
    required Future<bool> Function() onUnmeteredNetwork,
    void Function(ModelDownloadProgress)? onProgress,
    Future<int?> Function()? freeBytes,
    HttpClient? client,
  }) async {
    try {
      return await _ensureFolder(
        parts: parts,
        existing: existing,
        matches: matches,
        allowMobileData: allowMobileData,
        onUnmeteredNetwork: onUnmeteredNetwork,
        onProgress: onProgress,
        freeBytes: freeBytes,
        client: client,
      );
    } on FileSystemException catch (e) {
      throw _fileError(e);
    }
  }

  static Future<File?> _ensureFolder({
    required List<ModelPart> parts,
    required Future<File?> Function() existing,
    required Future<bool> Function(File file, String sha256Hex) matches,
    required bool allowMobileData,
    required Future<bool> Function() onUnmeteredNetwork,
    void Function(ModelDownloadProgress)? onProgress,
    Future<int?> Function()? freeBytes,
    HttpClient? client,
  }) async {
    if (await existing() != null) return null;
    final dests = [for (final p in parts) await p.target()];
    final have = [for (var i = 0; i < parts.length; i++) await matches(dests[i], parts[i].sha256Hex)];
    final sizesKnown = parts.every((p) => p.expectedBytes != null);
    final total = sizesKnown ? parts.fold<int>(0, (n, p) => n + p.expectedBytes!) : null;
    if (sizesKnown && freeBytes != null) {
      var needed = headroomBytes;
      for (var i = 0; i < parts.length; i++) {
        if (have[i]) continue;
        needed += remainingBytes(dests[i], parts[i].expectedBytes!);
      }
      final free = await freeBytes();
      if (free != null && free < needed) throw ModelDownloadNoSpace(neededBytes: needed, freeBytes: free);
    }
    final files = <File>[];
    var done = 0;
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      final dest = dests[i];
      if (have[i]) {
        files.add(dest);
        done += dest.lengthSync();
        continue;
      }
      if (!allowMobileData && !await onUnmeteredNetwork()) throw const ModelDownloadNeedsWifi();
      final base = done;
      final f = await fetch(
        url: part.url,
        sha256Hex: part.sha256Hex,
        dest: dest,
        client: client,
        onProgress: onProgress == null
            ? null
            : (p) => onProgress(
                ModelDownloadProgress(
                  receivedBytes: base + p.receivedBytes,
                  totalBytes: total ?? (p.totalBytes == null ? null : base + p.totalBytes!),
                ),
              ),
      );
      files.add(f);
      done += f.lengthSync();
    }
    return files.first;
  }

  /// [ensureXlsr] without the build constants, so tests can drive it.
  /// Nothing to do when [existing] finds the file; otherwise the network rule
  /// applies first, then [fetch].
  static Future<File?> ensureFile({
    required Uri url,
    required String sha256Hex,
    required Future<File?> Function() existing,
    required Future<File> Function() target,
    required bool allowMobileData,
    required Future<bool> Function() onUnmeteredNetwork,
    void Function(ModelDownloadProgress)? onProgress,
    int? expectedBytes,
    Future<int?> Function()? freeBytes,
    HttpClient? client,
  }) async {
    final File dest;
    try {
      if (await existing() != null) return null;
      if (!allowMobileData && !await onUnmeteredNetwork()) throw const ModelDownloadNeedsWifi();
      dest = await target();
      if (expectedBytes != null && freeBytes != null) {
        final needed = headroomBytes + remainingBytes(dest, expectedBytes);
        final free = await freeBytes();
        if (free != null && free < needed) throw ModelDownloadNoSpace(neededBytes: needed, freeBytes: free);
      }
    } on FileSystemException catch (e) {
      throw _fileError(e);
    }
    return fetch(url: url, sha256Hex: sha256Hex, dest: dest, onProgress: onProgress, client: client);
  }

  /// Wi-Fi or Ethernet is up. A failed check counts as not on Wi-Fi, so the
  /// download never starts on mobile data by mistake.
  static Future<bool> onWifi() async {
    try {
      final results = await Connectivity().checkConnectivity();
      return results.contains(ConnectivityResult.wifi) || results.contains(ConnectivityResult.ethernet);
    } on Object {
      return false;
    }
  }

  /// Streams [url] into `<dest>.part`, resuming from its length with a Range
  /// request, then checks SHA-256 and renames it to [dest]. A wrong hash
  /// deletes the part file. A broken connection keeps it for the next try.
  static Future<File> fetch({
    required Uri url,
    required String sha256Hex,
    required File dest,
    void Function(ModelDownloadProgress)? onProgress,
    HttpClient? client,
    Duration idleTimeout = const Duration(seconds: 60),
  }) async {
    // The https rule lives in [configured]; tests serve over loopback http.
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256Hex)) {
      throw const ModelDownloadException('Download needs a SHA-256 to check');
    }
    final http = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 30));
    final part = File('${dest.path}.part');
    try {
      await part.parent.create(recursive: true);
      var have = part.existsSync() ? part.lengthSync() : 0;
      final request = await http.getUrl(url);
      if (have > 0) request.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final response = await request.close();
      int? total;
      switch (response.statusCode) {
        case HttpStatus.partialContent:
          total = _totalFromContentRange(response.headers.value(HttpHeaders.contentRangeHeader));
          total ??= response.contentLength < 0 ? null : have + response.contentLength;
        case HttpStatus.ok:
          // The server ignored the Range header: start over.
          have = 0;
          total = response.contentLength < 0 ? null : response.contentLength;
        case HttpStatus.requestedRangeNotSatisfiable:
          // The part file may already be complete; the hash decides.
          await response.drain<void>();
          return await _verify(part, dest, sha256Hex);
        default:
          await response.drain<void>();
          throw ModelDownloadException('Download failed: HTTP ${response.statusCode}');
      }
      // RandomAccessFile, not IOSink: each write is awaited (real backpressure),
      // and a write error such as ENOSPC is thrown here, at the write. An
      // IOSink reports it on `done` instead, and a later flush() then waits
      // forever, or close() replaces it with "File closed".
      final raf = await part.open(mode: have == 0 ? FileMode.writeOnly : FileMode.append);
      var received = have;
      var reported = -1;
      void report() {
        if (onProgress == null) return;
        // About every 1% (or 1 MB when the size is unknown), plus the end.
        final step = total == null ? 1 << 20 : (total ~/ 100).clamp(1, 1 << 30);
        if (reported >= 0 && received - reported < step && received != total) return;
        reported = received;
        onProgress(ModelDownloadProgress(receivedBytes: received, totalBytes: total));
      }

      report();
      var failed = true;
      try {
        await for (final chunk in response.timeout(idleTimeout)) {
          await raf.writeFrom(chunk);
          received += chunk.length;
          report();
        }
        await raf.flush();
        failed = false;
      } finally {
        try {
          await raf.close();
        } on FileSystemException {
          // An earlier error is the one that matters; a close error alone is.
          if (!failed) rethrow;
        }
      }
      if (total != null && received != total) {
        throw ModelDownloadException('Download stopped at $received of $total bytes');
      }
      return await _verify(part, dest, sha256Hex);
    } on TimeoutException {
      throw const ModelDownloadException('Download stalled');
    } on SocketException catch (e) {
      throw ModelDownloadException('Download failed: ${e.message}');
    } on HttpException catch (e) {
      throw ModelDownloadException('Download failed: ${e.message}');
    } on FileSystemException catch (e) {
      throw _fileError(e, part: part);
    } finally {
      if (client == null) http.close(force: true);
    }
  }

  /// A file error as a [ModelDownloadException]. ENOSPC (28): the part file
  /// only keeps the phone full, so it goes.
  static ModelDownloadException _fileError(FileSystemException e, {File? part}) {
    if (e.osError?.errorCode == 28) {
      if (part != null) {
        try {
          if (FileSystemEntity.isLinkSync(part.path)) {
            Link(part.path).deleteSync();
          } else if (part.existsSync()) {
            part.deleteSync();
          }
        } on FileSystemException {
          // Nothing more to free.
        }
      }
      return const ModelDownloadException('The phone ran out of space while saving the voice model');
    }
    return ModelDownloadException('Could not save the voice model: ${e.osError?.message ?? e.message}');
  }

  /// Bytes still to fetch for a part of [expected] bytes, given its part file.
  static int remainingBytes(File dest, int expected) {
    final partial = File('${dest.path}.part');
    final have = partial.existsSync() ? partial.lengthSync() : 0;
    return (expected - have).clamp(0, expected);
  }

  static Future<File> _verify(File part, File dest, String sha256Hex) async {
    final path = part.path;
    final hex = await Isolate.run(() async => (await sha256.bind(File(path).openRead()).first).toString());
    if (hex != sha256Hex.toLowerCase()) {
      await part.delete();
      throw const ModelDownloadException('The downloaded model failed its SHA-256 check');
    }
    final file = await part.rename(dest.path);
    ModelFiles.rememberSha256(file.path, hex);
    return file;
  }

  /// `bytes 100-199/1000` -> 1000.
  static int? _totalFromContentRange(String? v) {
    if (v == null) return null;
    final slash = v.lastIndexOf('/');
    return slash < 0 ? null : int.tryParse(v.substring(slash + 1).trim());
  }
}
