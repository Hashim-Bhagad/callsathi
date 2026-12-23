/// The cloud clients, built in one place from [ApiKeys].
///
/// Public builds set CLOUD_BASE_URL to the HTTPS Worker origin and use the
/// app token in both key fields. The emulator can use http://10.0.2.2:8787.
/// An empty origin keeps the providers' default URLs.
library;

import 'package:callsathi_core/ask.dart' show SarvamTranslateClient;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show OffThreadEmbeddings, SarvamBatchClient, SttBackupClient;
import 'package:callsathi_core/trust.dart' show SarvamRealtimeTranscriber;

import 'api_keys.dart';

abstract final class CloudClients {
  static final _base = const String.fromEnvironment('CLOUD_BASE_URL').replaceFirst(RegExp(r'/+$'), '');

  /// True for both the Worker and the local stand-in.
  static bool get usesCustomBase => _base.isNotEmpty;

  static FireworksClient fireworks() => usesCustomBase
      ? FireworksClient(apiKey: ApiKeys.fireworks, baseUrl: '$_base/inference/v1')
      : FireworksClient(apiKey: ApiKeys.fireworks);

  /// Embeddings for the after-call pipelines: [direct] for small batches,
  /// and batches of 8 or more in a short-lived isolate with a fresh client
  /// from [fireworks], so a long Call's vectors (about 1 MB of JSON) are not
  /// decoded on the Guard or UI isolate (FINAL_PLAN 2.4).
  static OffThreadEmbeddings embeddings(FireworksClient direct) => OffThreadEmbeddings(direct, spawn: fireworks);

  static SarvamBatchClient sarvamBatch() => usesCustomBase
      ? SarvamBatchClient(apiKey: ApiKeys.sarvam, baseUrl: _base)
      : SarvamBatchClient(apiKey: ApiKeys.sarvam);

  /// Only the Worker has the backup models' key.
  static SttBackupClient? sttBackup() =>
      usesCustomBase ? SttBackupClient(apiKey: ApiKeys.sarvam, baseUrl: _base) : null;

  static SarvamTranslateClient sarvamTranslate() => usesCustomBase
      ? SarvamTranslateClient(apiKey: ApiKeys.sarvam, baseUrl: _base)
      : SarvamTranslateClient(apiKey: ApiKeys.sarvam);

  static SarvamRealtimeTranscriber sarvamRealtime({required Clock clock, Log log = const NullLog()}) => usesCustomBase
      ? SarvamRealtimeTranscriber(
          apiKey: ApiKeys.sarvam,
          clock: clock,
          log: log,
          endpoint: '${_base.replaceFirst('http', 'ws')}/speech-to-text-realtime/ws',
        )
      : SarvamRealtimeTranscriber(apiKey: ApiKeys.sarvam, clock: clock, log: log);
}
