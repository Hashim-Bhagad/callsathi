import 'dart:io';

import 'package:callsathi/features/settings/voice_models.dart';
import 'package:callsathi/platform/adapters/model_switch.dart';
import 'package:callsathi/platform/model_download.dart';
import 'package:callsathi/platform/model_files.dart';
import 'package:callsathi_core/trust.dart' show TrustPolicy, voicePairModelId, voicePairV04ModelId;
import 'package:flutter_test/flutter_test.dart';

/// The v0.4 pair's slot: present, but inert until the lead pins the real
/// file. v0.2 stays the pair the app runs.
void main() {
  test('the v0.4 id is its own, and v0.2 is still the pair the app runs', () {
    expect(ModelFiles.pairV04Id, 'voiceguard-pair-v0.4-int8');
    expect(ModelFiles.pairV04Id, voicePairV04ModelId);
    expect(ModelFiles.pairId, voicePairModelId);
    expect(ModelFiles.pairId, isNot(ModelFiles.pairV04Id));
  });

  test('placeholder pins: not pinned, not configured, nothing to download', () async {
    expect(ModelFiles.pairV04Pinned, isFalse, reason: 'TODO(v0.4): flips once the real SHA-256 is in');
    expect(ModelDownload.pairV04Configured, isFalse);
    expect(await ModelDownload.ensurePairV04(allowMobileData: true), isNull);
  });

  test('a file named like v0.4 is never picked up while the pin is a placeholder', () async {
    final dir = Directory.systemTemp.createTempSync('v04_slot');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/${ModelFiles.pairV04FileName}').writeAsBytesSync(List.filled(64, 1));
    expect(await ModelFiles.findPairV04(dirs: [dir]), isNull);
  });

  test('a pin must be 64 hex', () {
    expect(ModelFiles.isRealPin(''), isFalse);
    expect(ModelFiles.isRealPin('TODO'), isFalse);
    expect(ModelFiles.isRealPin('a' * 64), isTrue);
  });

  test('the catalog hides the v0.4 entry until its pin is real', () {
    expect(voiceModels.map((m) => m.key), ['pair', 'xlsr', 'lite']);
    expect(voiceModels, isNot(contains(voicePairV04)));
    expect(lookupVoiceModel(ModelFiles.pairV04Id), isNull);
    // Once pinned it leads the list, newest first.
    expect(voiceModelCatalog(v04Pinned: true).map((m) => m.key), ['pair-v04', 'pair', 'xlsr', 'lite']);
    expect(voicePairV04.id, ModelFiles.pairV04Id);
    expect(voicePairV04.limitMs, SlowModelSwitch.pairLimitMs);
    expect(voicePairV04.inTest, isFalse, reason: 'TODO(v0.4): no numbers yet');
  });

  test('the v0.4 pair gets the pair time limit and its own thresholds', () {
    expect(SlowModelSwitch.limitFor(ModelFiles.pairV04Id), SlowModelSwitch.pairLimitMs);
    expect(TrustPolicy.seed.byModel.containsKey(ModelFiles.pairV04Id), isTrue);
  });
}
