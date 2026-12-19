import 'dart:io';

import 'package:callsathi/features/settings/voice_models.dart';
import 'package:callsathi/platform/adapters/model_switch.dart';
import 'package:callsathi/platform/adapters/npu_voiceguard_engine.dart';
import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi_core/trust.dart'
    show TrustPolicy, voicePairModelId, voicePairV04ModelId, voicePairV04NpuModelId;
import 'package:flutter_test/flutter_test.dart';

import 'fake_model_file.dart';

const _commit = 'e4f829c9b4fbd8236738197ce26ef47312a01808';

/// The v0.4 pair: pinned, downloadable and listed (the default model).
void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('v04'));
  tearDown(() => dir.deleteSync(recursive: true));

  group('pins', () {
    test('the v0.4 ids are their own, and v0.2 keeps its id', () {
      expect(ModelFiles.pairV04Id, 'voiceguard-pair-v0.4-int8');
      expect(ModelFiles.pairV04Id, voicePairV04ModelId);
      expect(ModelFiles.pairV04NpuId, voicePairV04NpuModelId);
      expect(ModelFiles.pairId, voicePairModelId);
      expect(ModelFiles.pairId, isNot(ModelFiles.pairV04Id));
    });

    test('int8 and NPU files are pinned by size and SHA-256', () {
      expect(ModelFiles.pairV04Pinned, isTrue);
      expect(ModelFiles.pairV04SizePinned, isTrue);
      expect(ModelFiles.pairV04FileName, 'voiceguard-pair-v0.4-int8.onnx');
      expect(ModelFiles.pairV04Bytes, 635151801);
      expect(ModelFiles.expectedPairV04Sha256, 'e300d14264ba23187c010d63d039a471ca098db9434d66a3120c837ac11dce14');
      expect(ModelFiles.pairV04NpuOnnxBytes, 546);
      expect(ModelFiles.pairV04NpuBinBytes, 989261824);
      expect(
        ModelFiles.expectedPairV04NpuOnnxSha256,
        'd8320b2e338a8aebf9853a188ec6f002e73455fecbc6465aa10120315b299a56',
      );
      expect(
        ModelFiles.expectedPairV04NpuBinSha256,
        'fc5f373a645ae68f8db67545eaef901b79e37e7a2aa7b95668f714191b799509',
      );
      expect(ModelFiles.pairV04NpuOnnxPinned && ModelFiles.pairV04NpuBinPinned, isTrue);
    });

    test('the URLs are pinned to the Hugging Face commit, never a branch', () {
      const base = 'https://huggingface.co/Hashim-Bhagad/voiceguard-xlsr-aasist-indic/resolve/$_commit';
      expect(ModelDownload.pairV04Url, '$base/voiceguard-pair-v0.4-int8.onnx');
      expect(ModelDownload.pairV04NpuUrlBase, '$base/npu/pair-v0.4-sm8975-qairt2.53-fp16');
      expect(ModelDownload.pairV04Configured, isTrue);
      expect(ModelDownload.pairV04NpuConfigured, isTrue);
    });

    test('the download size shown is the v0.4 one: 989 MB on the NPU, 635 MB on the CPU', () {
      expect(ModelDownload.megabytesFor(npu: true), 989);
      expect(ModelDownload.megabytesFor(npu: false), 635);
    });

    test('a pin must be 64 hex', () {
      expect(ModelFiles.isRealPin(''), isFalse);
      expect(ModelFiles.isRealPin('TODO'), isFalse);
      expect(ModelFiles.isRealPin('a' * 64), isTrue);
    });
  });

  group('finding v0.4 on the phone', () {
    test('the right size and hash is found', () async {
      final f = fakeModel(
        '${dir.path}/${ModelFiles.pairV04FileName}',
        ModelFiles.pairV04Bytes,
        ModelFiles.expectedPairV04Sha256,
      );
      expect((await ModelFiles.findPairV04(dirs: [dir]))?.path, f.path);
    });

    test('a wrong size is skipped before any hashing', () async {
      File('${dir.path}/${ModelFiles.pairV04FileName}').writeAsBytesSync(List.filled(64, 1));
      final warnings = <String>[];
      expect(await ModelFiles.findPairV04(dirs: [dir], onWarning: warnings.add), isNull);
      expect(warnings.single, contains('wrong size'));
      expect(File('${dir.path}/${ModelFiles.pairV04FileName}.sha256.json').existsSync(), isFalse);
    });

    test('the right size with another hash is not used', () async {
      fakeModel('${dir.path}/${ModelFiles.pairV04FileName}', ModelFiles.pairV04Bytes, 'b' * 64);
      final warnings = <String>[];
      expect(await ModelFiles.findPairV04(dirs: [dir], onWarning: warnings.add), isNull);
      expect(warnings.single, contains('pinned hash'));
    });

    test('the NPU build needs both files, each with its pin, in its own folder', () async {
      final npu = '${dir.path}/${ModelFiles.pairV04NpuDirName}';
      final onnx = fakeModel(
        '$npu/model.onnx',
        ModelFiles.pairV04NpuOnnxBytes,
        ModelFiles.expectedPairV04NpuOnnxSha256,
      );
      expect(await ModelFiles.findPairV04Npu(dirs: [Directory(npu)]), isNull, reason: 'model.bin is missing');
      fakeModel('$npu/model.bin', ModelFiles.pairV04NpuBinBytes, ModelFiles.expectedPairV04NpuBinSha256);
      expect((await ModelFiles.findPairV04Npu(dirs: [Directory(npu)]))?.path, onnx.path);
      expect(ModelFiles.npuModelOf(onnx), (
        modelId: voicePairV04NpuModelId,
        binSha256: ModelFiles.expectedPairV04NpuBinSha256,
      ));
    });
  });

  group('old files go only once v0.4 of the same kind is here', () {
    void oldModels() {
      for (final name in ['${ModelFiles.pairId}.onnx', '${ModelFiles.xlsrId}.onnx']) {
        File('${dir.path}/$name').writeAsStringSync('old');
        File('${dir.path}/$name.sha256.json').writeAsStringSync('{}');
      }
      File('${dir.path}/${ModelFiles.npuDirName}/model.bin')
        ..parent.createSync()
        ..writeAsStringSync('old npu');
      File('${dir.path}/${ModelFiles.pairV04FileName}').writeAsStringSync('new');
      File('${dir.path}/${ModelFiles.pairV04NpuDirName}/model.bin')
        ..parent.createSync()
        ..writeAsStringSync('new npu');
    }

    List<String> left() => [for (final e in dir.listSync()) e.uri.pathSegments.where((s) => s.isNotEmpty).last]..sort();

    test('v0.4 int8 replaces the v0.2 pair and XLS-R int8, and keeps every NPU folder', () async {
      oldModels();
      final freed = await ModelFiles.deleteSuperseded(npu: false, dir: dir);
      expect(freed, 10, reason: 'two 3-byte model files and their 2-byte hash caches');
      expect(left(), [ModelFiles.pairV04NpuDirName, ModelFiles.pairV04FileName, ModelFiles.npuDirName]..sort());
    });

    test('the v0.4 NPU build replaces the XLS-R NPU folder, and keeps the CPU models as its fallback', () async {
      oldModels();
      await ModelFiles.deleteSuperseded(npu: true, dir: dir);
      expect(left(), contains('${ModelFiles.pairId}.onnx'));
      expect(left(), contains('${ModelFiles.xlsrId}.onnx'));
      expect(left(), contains(ModelFiles.pairV04NpuDirName));
      expect(left(), isNot(contains(ModelFiles.npuDirName)));
    });

    test('nothing to delete is fine', () async {
      expect(await ModelFiles.deleteSuperseded(npu: false, dir: dir), 0);
      expect(await ModelFiles.deleteSuperseded(npu: true, dir: dir), 0);
    });
  });

  group('catalog', () {
    test('v0.4 leads the list, newest first', () {
      expect(voiceModels.map((m) => m.key), ['pair-v04', 'pair', 'xlsr', 'lite']);
      expect(lookupVoiceModel(ModelFiles.pairV04Id)?.model, voicePairV04);
      expect(voiceModelName(ModelFiles.pairV04Id), 'VoiceGuard Pair v0.4');
      expect(voiceModelName(ModelFiles.pairV04NpuId), 'VoiceGuard Pair v0.4 on the NPU');
    });

    test('sizes and speeds, measured on Qualcomm AI Hub and not yet on a phone', () {
      expect(voicePairV04.size, '635 MB');
      expect(voicePairV04.speeds.single.ms, 376);
      final npu = voicePairV04.variants.single;
      expect(npu.id, ModelFiles.pairV04NpuId);
      expect(npu.size, '989 MB');
      expect(npu.speeds.single.ms, 73);
      for (final s in [...voicePairV04.speeds, ...npu.speeds]) {
        expect(s.where, contains('Qualcomm AI Hub'));
        expect(s.where, contains('not yet on a phone'));
      }
      expect(voicePairV04.description, contains('older model files are removed'));
      expect(voicePairV04.inTest, isFalse, reason: 'no internal test numbers yet');
    });

    test('its copy has no em dash and never says fake', () {
      for (final w in [voicePairV04.description, voicePairV04.runsOn, ...voicePairV04.speeds.map((s) => s.where)]) {
        expect(w, isNot(contains('—')), reason: w);
        expect(w.toLowerCase(), isNot(contains('fake')), reason: w);
      }
    });
  });

  test('the v0.4 pair gets the pair time limit and the fitted thresholds on both builds', () {
    expect(SlowModelSwitch.limitFor(ModelFiles.pairV04Id), SlowModelSwitch.pairLimitMs);
    expect(voicePairV04.limitMs, SlowModelSwitch.pairLimitMs);
    for (final id in [ModelFiles.pairV04Id, ModelFiles.pairV04NpuId]) {
      final t = TrustPolicy.seed.forModel(id);
      expect((t.tLo, t.tHi, t.offset), (0.72, 0.92, 2.0), reason: id);
    }
  });

  test('a remembered NPU failure is keyed by the v0.4 build too, so it gets a new try', () {
    expect(NpuSettings.keyFor('b'), contains(ModelFiles.expectedPairV04NpuBinSha256));
    expect(NpuSettings.keyFor('b'), contains(ModelFiles.expectedNpuBinSha256));
  });
}
