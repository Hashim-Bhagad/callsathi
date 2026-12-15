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
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';

import 'model_files.dart';
import 'platform_api.dart' show ModelDownloadProgress;

/// The download is waiting for Wi-Fi: the phone is on mobile data (or no
/// network) and the User has not allowed mobile data.
class ModelDownloadNeedsWifi implements Exception {
  const ModelDownloadNeedsWifi();
  @override
  String toString() => 'The voice model downloads on Wi-Fi';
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

  /// A download needs both the URL and the pinned hash; it never runs unchecked.
  static bool get configured => isConfigured(xlsrUrl, ModelFiles.expectedXlsrSha256);

  static bool isConfigured(String url, String sha256Hex) =>
      Uri.tryParse(url)?.scheme == 'https' && RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256Hex);

  /// Size of the XLS-R int8 file, shown before the User allows mobile data.
  static const xlsrMegabytes = 356;

  static Future<File?>? _inFlight;

  /// Downloads XLS-R if it is configured and not on the phone yet. Returns
  /// the new file, or null when there was nothing to do. One download at a time.
  /// Throws [ModelDownloadNeedsWifi] off Wi-Fi unless [allowMobileData].
  static Future<File?> ensureXlsr({
    void Function(ModelDownloadProgress)? onProgress,
    bool allowMobileData = false,
  }) {
    return _inFlight ??= () async {
      try {
        if (!configured) return null;
        return await ensureFile(
          url: Uri.parse(xlsrUrl),
          sha256Hex: ModelFiles.expectedXlsrSha256,
          existing: ModelFiles.findXlsr,
          target: ModelFiles.xlsrDownloadTarget,
          allowMobileData: allowMobileData,
          onUnmeteredNetwork: onWifi,
          onProgress: onProgress,
        );
      } finally {
        _inFlight = null;
      }
    }();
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
    HttpClient? client,
  }) async {
    if (await existing() != null) return null;
    if (!allowMobileData && !await onUnmeteredNetwork()) throw const ModelDownloadNeedsWifi();
    return fetch(url: url, sha256Hex: sha256Hex, dest: await target(), onProgress: onProgress, client: client);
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
    await part.parent.create(recursive: true);
    var have = part.existsSync() ? part.lengthSync() : 0;
    try {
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
      final sink = part.openWrite(mode: have == 0 ? FileMode.writeOnly : FileMode.append);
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
      try {
        await for (final chunk in response.timeout(idleTimeout)) {
          sink.add(chunk);
          received += chunk.length;
          report();
        }
      } finally {
        await sink.flush();
        await sink.close();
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
    } finally {
      if (client == null) http.close(force: true);
    }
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
