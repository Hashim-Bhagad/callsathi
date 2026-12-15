/// Finds the VoiceGuard model on the phone and fingerprints it.
///
/// - XLS-R int8 (356 MB) is pushed over adb, to either
///   `files/models/` (run-as) or `/sdcard/Android/data/com.callsathi.app/files/models/`.
/// - AASIST-L (0.8 MB) ships in the APK as a Flutter asset and is copied to
///   `files/models/` on first use, so ONNX Runtime opens it from a path.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';

import 'storage.dart';

class ModelFile {
  const ModelFile({required this.modelId, required this.path, required this.isWeakFallback});
  final String modelId;
  final String path;
  final bool isWeakFallback;
}

abstract final class ModelFiles {
  static const xlsrId = 'xlsr-aasist-indic-v0.1-int8';
  static const aasistId = 'aasist-l-indic-v0.1';
  static const aasistAsset = 'assets/models/$aasistId.onnx';

  /// The pinned hash of the int8 file on Hugging Face (override with
  /// `--dart-define=XLSR_SHA256=<hex>`). A mismatch rejects the file and
  /// VoiceGuard falls back to AASIST-L.
  static const expectedXlsrSha256 = String.fromEnvironment(
    'XLSR_SHA256',
    defaultValue: 'b2bc16f41eee06a4a345bdd549d6ec85f3945695f28660447181668ba2511f65',
  );

  /// Where a downloaded XLS-R goes (app-private).
  static Future<File> xlsrDownloadTarget() async => File('${(await modelsDir()).path}/$xlsrId.onnx');

  /// The first XLS-R file on the phone (and matching the pinned hash), or null.
  static Future<File?> findXlsr({void Function(String)? onWarning}) async {
    for (final dir in [await modelsDir(), await externalModelsDir()]) {
      if (dir == null) continue;
      final f = File('${dir.path}/$xlsrId.onnx');
      if (!f.existsSync()) continue;
      if (expectedXlsrSha256.isNotEmpty) {
        final sha = await sha256Of(f.path);
        if (sha != expectedXlsrSha256.toLowerCase()) {
          onWarning?.call('XLS-R file hash does not match XLSR_SHA256; using AASIST-L');
          continue;
        }
      }
      return f;
    }
    return null;
  }

  /// XLS-R if present (and matching the pinned hash), else AASIST-L.
  /// [skipXlsr]: XLS-R was measured too slow on this phone (FINAL_PLAN 8).
  static Future<ModelFile> resolve({void Function(String)? onWarning, bool skipXlsr = false}) async {
    final f = skipXlsr ? null : await findXlsr(onWarning: onWarning);
    if (f != null) return ModelFile(modelId: xlsrId, path: f.path, isWeakFallback: false);
    return ModelFile(modelId: aasistId, path: await _copyAasist(), isWeakFallback: true);
  }

  /// `size:mtime`, so a remembered fact about a file ends when the file changes.
  static String stampOf(File f) {
    final st = f.statSync();
    return '${st.size}:${st.modified.millisecondsSinceEpoch}';
  }

  static Future<String> _copyAasist() async {
    final dest = File('${(await modelsDir()).path}/$aasistId.onnx');
    final data = await rootBundle.load(aasistAsset);
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    if (!dest.existsSync() || dest.lengthSync() != bytes.length) {
      final tmp = File('${dest.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(dest.path);
    }
    return dest.path;
  }

  /// SHA-256 as lowercase hex, streamed in a background isolate and cached
  /// next to the file (keyed by size and modification time).
  static Future<String> sha256Of(String path) async {
    final stamp = stampOf(File(path));
    final cache = File('$path.sha256.json');
    if (cache.existsSync()) {
      try {
        final j = jsonDecode(cache.readAsStringSync()) as Map<String, dynamic>;
        if (j['stamp'] == stamp && j['sha256'] is String) return j['sha256'] as String;
      } on FormatException {
        // Recompute below.
      }
    }
    final hex = await Isolate.run(() async {
      final digest = await sha256.bind(File(path).openRead()).first;
      return digest.toString();
    });
    rememberSha256(path, hex);
    return hex;
  }

  /// Caches a hash already checked (a download), so loading skips a re-hash.
  static void rememberSha256(String path, String hex) {
    try {
      File('$path.sha256.json').writeAsStringSync(jsonEncode({'stamp': stampOf(File(path)), 'sha256': hex}));
    } on FileSystemException {
      // External storage can be read-only for us; the hash is still returned.
    }
  }
}
