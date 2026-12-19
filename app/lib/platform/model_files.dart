/// Finds the VoiceGuard model on the phone and fingerprints it.
///
/// - XLS-R int8 (356 MB) is pushed over adb, to either
///   `files/models/` (run-as) or `/sdcard/Android/data/com.callsathi.app/files/models/`.
/// - AASIST-L (0.8 MB) ships in the APK as a Flutter asset and is copied to
///   `files/models/` on first use, so ONNX Runtime opens it from a path.
/// - The NPU model (645 MB, for the Snapdragon SM8975 in the iQOO 16) is two
///   files in a folder of their own, `files/models/<npuDirName>/model.onnx`
///   and `model.bin`. model.onnx is one EPContext node that names
///   `./model.bin`, and ONNX Runtime finds that file next to the model.onnx
///   path, so the session is always opened from the path and model.bin is
///   never renamed.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:callsathi_core/trust.dart' show voicePairModelId, voicePairV04ModelId;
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

  /// Two models in one file: Spectra-AASIST and w2v-BERT (int8), and the
  /// average of their scores. Test builds only: it is pushed over adb to the
  /// same folders as XLS-R, and is never downloaded.
  static const pairId = voicePairModelId;

  /// The pinned hash of the pair (override with
  /// `--dart-define=PAIR_SHA256=<hex>`).
  static const expectedPairSha256 = String.fromEnvironment(
    'PAIR_SHA256',
    defaultValue: '3088db91e74ec9b76b555afad9a6d45e8d9299e4f51acfed02d22d101275ea69',
  );
  static const aasistAsset = 'assets/models/$aasistId.onnx';

  // --- The v0.4 pair (loudspeaker retrain). A SLOT ONLY: while its pin is a
  // placeholder nothing finds, downloads or runs it, and [resolve] keeps
  // the v0.2 pair. Override with --dart-define=PAIR_V04_SHA256=<hex>.
  // TODO(v0.4): fill from export report: file name, size and SHA-256 (the
  // URL with its Hugging Face commit is `ModelDownload.pairV04Url`).

  static const pairV04Id = voicePairV04ModelId;

  // TODO(v0.4): the exported file name, if it is not `<id>.onnx`.
  static const pairV04FileName = '$pairV04Id.onnx';

  // TODO(v0.4): exact size in bytes. 0 = unknown (placeholder).
  static const pairV04Bytes = 0;

  // TODO(v0.4): 64 lowercase hex. Empty = placeholder: never found or downloaded.
  static const _pairV04Pin = '';
  static const expectedPairV04Sha256 = String.fromEnvironment('PAIR_V04_SHA256', defaultValue: _pairV04Pin);

  /// A real SHA-256 (64 hex), not a placeholder.
  static bool isRealPin(String sha256Hex) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256Hex);

  /// The v0.4 pair has a real pin, so it may be found or downloaded.
  static bool get pairV04Pinned => isRealPin(expectedPairV04Sha256);

  /// Where a downloaded v0.4 pair goes (app-private).
  static Future<File> pairV04DownloadTarget() async => File('${(await modelsDir()).path}/$pairV04FileName');

  /// The v0.4 pair on the phone, matching its pinned size and hash, or null.
  /// Always null while the pin is a placeholder. Not used by [resolve] yet.
  static Future<File?> findPairV04({void Function(String)? onWarning, List<Directory>? dirs}) async {
    if (!pairV04Pinned) return null;
    for (final dir in dirs ?? [await modelsDir(), await externalModelsDir()].nonNulls) {
      final f = File('${dir.path}/$pairV04FileName');
      if (!f.existsSync()) continue;
      if (pairV04Bytes > 0 && f.lengthSync() != pairV04Bytes) {
        onWarning?.call('the v0.4 pair file has the wrong size; not using it');
        continue;
      }
      if (await sha256Of(f.path) == expectedPairV04Sha256.toLowerCase()) return f;
      onWarning?.call('the v0.4 pair file does not match its pinned hash; not using it');
    }
    return null;
  }

  /// The pinned hash of the int8 file on Hugging Face (override with
  /// `--dart-define=XLSR_SHA256=<hex>`). A mismatch rejects the file and
  /// VoiceGuard falls back to AASIST-L.
  static const expectedXlsrSha256 = String.fromEnvironment(
    'XLSR_SHA256',
    defaultValue: 'b2bc16f41eee06a4a345bdd549d6ec85f3945695f28660447181668ba2511f65',
  );

  // --- The NPU model (QNN HTP, compiled by Qualcomm AI Hub with QAIRT 2.53
  // for SM8975 / Hexagon v85, run as FP16). Pinned like the int8 file:
  // Hugging Face Hashim-Bhagad/voiceguard-xlsr-aasist-indic, commit
  // 74e4e2f1, folder npu/sm8975-qairt2.53-fp16/. Override with
  // --dart-define=NPU_ONNX_SHA256=<hex> and NPU_BIN_SHA256=<hex>.

  static const npuId = 'xlsr-aasist-indic-v0.1-fp16-npu';
  static const npuDirName = 'xlsr-npu-sm8975-qairt2.53-fp16';
  static const npuOnnxName = 'model.onnx';
  static const npuBinName = 'model.bin';
  static const npuOnnxBytes = 314;
  static const npuBinBytes = 644726784;

  static const _npuOnnxPin = 'daa639a5633cc409b02d5e5a829bb54c4f4d2afdf2bbcc1299deb8d42ead99b5';
  static const _npuBinPin = '2cd8b24b767c2d5d97e7fc2a0ecbede06598730b45d99aaf8313ccefc7a9c5e8';
  static const expectedNpuOnnxSha256 = String.fromEnvironment('NPU_ONNX_SHA256', defaultValue: _npuOnnxPin);
  static const expectedNpuBinSha256 = String.fromEnvironment('NPU_BIN_SHA256', defaultValue: _npuBinPin);

  /// The files are the pinned ones (no --dart-define override), so their
  /// pinned sizes apply.
  static bool get npuOnnxPinned => expectedNpuOnnxSha256.toLowerCase() == _npuOnnxPin;
  static bool get npuBinPinned => expectedNpuBinSha256.toLowerCase() == _npuBinPin;

  /// The NPU model's own folder (app-private).
  static Future<Directory> npuDir() async => Directory('${(await modelsDir()).path}/$npuDirName');

  static Future<File> npuOnnxTarget() async => File('${(await npuDir()).path}/$npuOnnxName');
  static Future<File> npuBinTarget() async => File('${(await npuDir()).path}/$npuBinName');

  /// model.onnx of the NPU model when both files are on the phone and both
  /// match their pinned hashes, else null. [dirs] is for tests.
  static Future<File?> findNpu({void Function(String)? onWarning, List<Directory>? dirs}) async {
    final candidates =
        dirs ?? [await npuDir(), if (await externalModelsDir() case final ext?) Directory('${ext.path}/$npuDirName')];
    for (final dir in candidates) {
      final onnx = File('${dir.path}/$npuOnnxName');
      final bin = File('${dir.path}/$npuBinName');
      if (!onnx.existsSync() || !bin.existsSync()) continue;
      if (await npuFileMatches(onnx, expectedNpuOnnxSha256) && await npuFileMatches(bin, expectedNpuBinSha256)) {
        return onnx;
      }
      onWarning?.call('NPU model files do not match their pinned hashes; not using them');
    }
    return null;
  }

  /// One file of the NPU model has its pinned hash. The size is checked
  /// first, so a wrong file costs no 645 MB read.
  static Future<bool> npuFileMatches(File f, String sha256Hex) async {
    if (!f.existsSync()) return false;
    final pinnedSize = switch (sha256Hex.toLowerCase()) {
      _npuOnnxPin => npuOnnxBytes,
      _npuBinPin => npuBinBytes,
      _ => null,
    };
    if (pinnedSize != null && f.lengthSync() != pinnedSize) return false;
    return await sha256Of(f.path) == sha256Hex.toLowerCase();
  }

  /// Where a downloaded XLS-R goes (app-private).
  static Future<File> xlsrDownloadTarget() async => File('${(await modelsDir()).path}/$xlsrId.onnx');

  /// The pair on the phone (and matching its pinned hash), or null.
  static Future<File?> findPair({void Function(String)? onWarning, List<Directory>? dirs}) async {
    for (final dir in dirs ?? [await modelsDir(), await externalModelsDir()].nonNulls) {
      final f = File('${dir.path}/$pairId.onnx');
      if (!f.existsSync()) continue;
      if (await sha256Of(f.path) == expectedPairSha256.toLowerCase()) return f;
      onWarning?.call('the pair file does not match its pinned hash; not using it');
    }
    return null;
  }

  /// The big CPU model that runs on this phone: the pair, else XLS-R.
  static Future<File?> findBig() async => await findPair() ?? await findXlsr();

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

  /// The pair if it was pushed, else XLS-R if present (both matching their
  /// pinned hashes), else AASIST-L. [skipXlsr]: the big model was measured too slow on this phone (FINAL_PLAN 8).
  static Future<ModelFile> resolve({void Function(String)? onWarning, bool skipXlsr = false}) async {
    final pair = skipXlsr ? null : await findPair(onWarning: onWarning);
    if (pair != null) return ModelFile(modelId: pairId, path: pair.path, isWeakFallback: false);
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
      } on TypeError {
        // Valid JSON of the wrong shape (null, a list): recompute below.
      } on FileSystemException {
        // Unreadable cache: recompute below.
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
