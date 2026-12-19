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
/// - The v0.4 pair is the default. Its int8 file (635 MB) goes in
///   `files/models/`, its NPU build (989 MB) in a folder of its own like the
///   XLS-R NPU model. Older models stay until a v0.4 file of the same kind
///   is on the phone and matches its pin ([supersededBy]).
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:callsathi_core/trust.dart' show voicePairModelId, voicePairV04ModelId, voicePairV04NpuModelId;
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

  // --- The v0.4 pair (loudspeaker retrain), the default model. Hugging
  // Face Hashim-Bhagad/voiceguard-xlsr-aasist-indic, commit e4f829c9 (the
  // URLs are in `ModelDownload`). Input `waveform` [1, 64600] like v0.2; the
  // app reads the pair logit (`spoof_logit` in int8, `output_0` on the NPU).
  // Override with --dart-define=PAIR_V04_SHA256=<hex> (and the NPU ones
  // below).

  static const pairV04Id = voicePairV04ModelId;
  static const pairV04FileName = 'voiceguard-pair-v0.4-int8.onnx';
  static const pairV04Bytes = 635151801;

  static const _pairV04Pin = 'e300d14264ba23187c010d63d039a471ca098db9434d66a3120c837ac11dce14';
  static const expectedPairV04Sha256 = String.fromEnvironment('PAIR_V04_SHA256', defaultValue: _pairV04Pin);

  /// A real SHA-256 (64 hex), not a placeholder.
  static bool isRealPin(String sha256Hex) => RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256Hex);

  /// The v0.4 pair has a real pin, so it may be found or downloaded.
  static bool get pairV04Pinned => isRealPin(expectedPairV04Sha256);

  /// The pinned file (no --dart-define override), so its pinned size applies.
  static bool get pairV04SizePinned => expectedPairV04Sha256.toLowerCase() == _pairV04Pin;

  /// Where a downloaded v0.4 pair goes (app-private).
  static Future<File> pairV04DownloadTarget() async => File('${(await modelsDir()).path}/$pairV04FileName');

  /// The v0.4 pair on the phone, matching its pinned size and hash, or null.
  /// The size is checked first, so a wrong file costs no 635 MB read.
  static Future<File?> findPairV04({void Function(String)? onWarning, List<Directory>? dirs}) async {
    if (!pairV04Pinned) return null;
    for (final dir in dirs ?? [await modelsDir(), await externalModelsDir()].nonNulls) {
      final f = File('${dir.path}/$pairV04FileName');
      if (!f.existsSync()) continue;
      if (pairV04SizePinned && f.lengthSync() != pairV04Bytes) {
        onWarning?.call('the v0.4 pair file has the wrong size; not using it');
        continue;
      }
      if (await sha256Of(f.path) == expectedPairV04Sha256.toLowerCase()) return f;
      onWarning?.call('the v0.4 pair file does not match its pinned hash; not using it');
    }
    return null;
  }

  // --- The v0.4 pair's NPU build (QAIRT 2.53, SM8975, FP16; needs QNN 2.52
  // or newer). model.onnx names `./model.bin`, so both live in one folder,
  // like the XLS-R NPU model. No score offset against int8.

  static const pairV04NpuId = voicePairV04NpuModelId;
  static const pairV04NpuDirName = 'pair-v0.4-npu-sm8975-qairt2.53-fp16';
  static const pairV04NpuOnnxBytes = 546;
  static const pairV04NpuBinBytes = 989261824;

  static const _pairV04NpuOnnxPin = 'd8320b2e338a8aebf9853a188ec6f002e73455fecbc6465aa10120315b299a56';
  static const _pairV04NpuBinPin = 'fc5f373a645ae68f8db67545eaef901b79e37e7a2aa7b95668f714191b799509';
  static const expectedPairV04NpuOnnxSha256 =
      String.fromEnvironment('PAIR_V04_NPU_ONNX_SHA256', defaultValue: _pairV04NpuOnnxPin);
  static const expectedPairV04NpuBinSha256 =
      String.fromEnvironment('PAIR_V04_NPU_BIN_SHA256', defaultValue: _pairV04NpuBinPin);

  static bool get pairV04NpuOnnxPinned => expectedPairV04NpuOnnxSha256.toLowerCase() == _pairV04NpuOnnxPin;
  static bool get pairV04NpuBinPinned => expectedPairV04NpuBinSha256.toLowerCase() == _pairV04NpuBinPin;

  /// The v0.4 NPU build's own folder (app-private).
  static Future<Directory> pairV04NpuDir() async => Directory('${(await modelsDir()).path}/$pairV04NpuDirName');

  static Future<File> pairV04NpuOnnxTarget() async => File('${(await pairV04NpuDir()).path}/$npuOnnxName');
  static Future<File> pairV04NpuBinTarget() async => File('${(await pairV04NpuDir()).path}/$npuBinName');

  /// model.onnx of the v0.4 NPU build when both files are on the phone and
  /// match their pins, else null. [dirs] is for tests.
  static Future<File?> findPairV04Npu({void Function(String)? onWarning, List<Directory>? dirs}) async {
    final candidates = dirs ??
        [
          await pairV04NpuDir(),
          if (await externalModelsDir() case final ext?) Directory('${ext.path}/$pairV04NpuDirName'),
        ];
    for (final dir in candidates) {
      final onnx = File('${dir.path}/$npuOnnxName');
      final bin = File('${dir.path}/$npuBinName');
      if (!onnx.existsSync() || !bin.existsSync()) continue;
      if (await npuFileMatches(onnx, expectedPairV04NpuOnnxSha256) &&
          await npuFileMatches(bin, expectedPairV04NpuBinSha256)) {
        return onnx;
      }
      onWarning?.call('v0.4 NPU model files do not match their pinned hashes; not using them');
    }
    return null;
  }

  /// The NPU model to try on this phone: the v0.4 NPU build; else, when the
  /// v0.4 int8 file is here, none (v0.4 on the CPU beats the older model on
  /// the NPU); else the XLS-R NPU model, as before v0.4. [dirs] (model
  /// folders, each NPU build in its own subfolder) is for tests.
  static Future<File?> findPreferredNpu({void Function(String)? onWarning, List<Directory>? dirs}) async {
    List<Directory>? sub(String name) => dirs == null ? null : [for (final d in dirs) Directory('${d.path}/$name')];
    return await findPairV04Npu(onWarning: onWarning, dirs: sub(pairV04NpuDirName)) ??
        (await findPairV04(onWarning: onWarning, dirs: dirs) != null
            ? null
            : await findNpu(onWarning: onWarning, dirs: sub(npuDirName)));
  }

  /// Which NPU model [onnx] is (from its folder): its model id and the
  /// pinned hash of its model.bin.
  static ({String modelId, String binSha256}) npuModelOf(File onnx) => onnx.parent.path.endsWith(pairV04NpuDirName)
      ? (modelId: pairV04NpuId, binSha256: expectedPairV04NpuBinSha256)
      : (modelId: npuId, binSha256: expectedNpuBinSha256);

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

  /// One file of an NPU model has its pinned hash. The size is checked
  /// first, so a wrong file costs no 645 MB (or 989 MB) read.
  static Future<bool> npuFileMatches(File f, String sha256Hex) async {
    if (!f.existsSync()) return false;
    final pinnedSize = switch (sha256Hex.toLowerCase()) {
      _npuOnnxPin => npuOnnxBytes,
      _npuBinPin => npuBinBytes,
      _pairV04NpuOnnxPin => pairV04NpuOnnxBytes,
      _pairV04NpuBinPin => pairV04NpuBinBytes,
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

  /// The big CPU model that runs on this phone: the v0.4 pair, else the
  /// v0.2 pair, else XLS-R.
  static Future<File?> findBig() async => switch (await bigCpuModel()) {
    final m? => File(m.path),
    null => null,
  };

  /// The big CPU model, each matching its pinned hash: the v0.4 pair, else
  /// the v0.2 pair, else XLS-R int8, else null. [dirs] is for tests.
  static Future<ModelFile?> bigCpuModel({void Function(String)? onWarning, List<Directory>? dirs}) async {
    if (await findPairV04(onWarning: onWarning, dirs: dirs) case final f?) {
      return ModelFile(modelId: pairV04Id, path: f.path, isWeakFallback: false);
    }
    if (await findPair(onWarning: onWarning, dirs: dirs) case final f?) {
      return ModelFile(modelId: pairId, path: f.path, isWeakFallback: false);
    }
    if (await findXlsr(onWarning: onWarning, dirs: dirs) case final f?) {
      return ModelFile(modelId: xlsrId, path: f.path, isWeakFallback: false);
    }
    return null;
  }

  /// The first XLS-R file on the phone (and matching the pinned hash), or null.
  static Future<File?> findXlsr({void Function(String)? onWarning, List<Directory>? dirs}) async {
    for (final dir in dirs ?? [await modelsDir(), await externalModelsDir()]) {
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

  /// The CPU model: the v0.4 pair, else the v0.2 pair if it was pushed,
  /// else XLS-R if present (each matching its pinned hash), else AASIST-L.
  /// The NPU build is tried before this, by `VoiceGuardChooser` with
  /// [findPreferredNpu]: ONNX Runtime on the CPU cannot open it.
  /// [skipXlsr]: the big model was measured too slow on this phone (FINAL_PLAN 8).
  static Future<ModelFile> resolve({void Function(String)? onWarning, bool skipXlsr = false}) async {
    if (!skipXlsr) {
      if (await bigCpuModel(onWarning: onWarning) case final big?) return big;
    }
    return ModelFile(modelId: aasistId, path: await _copyAasist(), isWeakFallback: true);
  }

  /// The app-private files a verified v0.4 file of the same kind replaces:
  /// the v0.4 int8 file replaces the v0.2 pair and XLS-R int8 (the CPU
  /// models), the v0.4 NPU build replaces the XLS-R NPU folder. Neither is
  /// read again once the replacement is here, so they only take space (up to
  /// 991 MB on the CPU side, 645 MB on the NPU). A CPU model stays while
  /// only the NPU build is here, as the NPU's fallback. Files pushed to
  /// external storage are left alone.
  static Future<List<FileSystemEntity>> supersededBy({required bool npu, Directory? dir}) async {
    final models = dir ?? await modelsDir();
    final List<FileSystemEntity> out = npu
        ? [Directory('${models.path}/$npuDirName')]
        : [
            for (final name in ['$pairId.onnx', '$xlsrId.onnx']) ...[
              File('${models.path}/$name'),
              File('${models.path}/$name.sha256.json'),
              File('${models.path}/$name.part'),
            ],
          ];
    return [for (final e in out) if (e.existsSync()) e];
  }

  /// Deletes [supersededBy]. Returns the bytes freed (best effort: a file
  /// that cannot be deleted stays and is not counted).
  static Future<int> deleteSuperseded({required bool npu, Directory? dir}) async {
    var freed = 0;
    for (final e in await supersededBy(npu: npu, dir: dir)) {
      try {
        final size = e is File
            ? e.lengthSync()
            : [for (final f in (e as Directory).listSync(recursive: true)) if (f is File) f.lengthSync()]
                .fold<int>(0, (a, b) => a + b);
        await e.delete(recursive: true);
        freed += size;
      } on FileSystemException {
        // In use or read-only: it stays, and is tried again after the next download.
      }
    }
    return freed;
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
