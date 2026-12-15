/// The cloud clients, built in one place from [ApiKeys].
///
/// A test build can point every client at a local stand-in with
/// `--dart-define=CLOUD_BASE_URL=http://10.0.2.2:8787` (the emulator's
/// address for the laptop). Real builds leave it empty and talk to
/// api.fireworks.ai and api.sarvam.ai.
library;

import 'package:callsathi_core/ask.dart' show SarvamTranslateClient;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show OffThreadEmbeddings, SarvamBatchClient;
import 'package:callsathi_core/trust.dart' show SarvamRealtimeTranscriber;

import 'api_keys.dart';

abstract final class CloudClients {
  static const _base = String.fromEnvironment('CLOUD_BASE_URL');

  /// True in a test build that talks to a local stand-in.
  static bool get usesStandIn => _base.isNotEmpty;

  static FireworksClient fireworks() => usesStandIn
      ? FireworksClient(apiKey: ApiKeys.fireworks, baseUrl: '$_base/inference/v1')
      : FireworksClient(apiKey: ApiKeys.fireworks);

  /// Embeddings for the after-call pipelines: [direct] for small batches,
  /// and batches of 8 or more in a short-lived isolate with a fresh client
  /// from [fireworks], so a long Call's vectors (about 1 MB of JSON) are not
  /// decoded on the Guard or UI isolate (FINAL_PLAN 2.4).
  static OffThreadEmbeddings embeddings(FireworksClient direct) => OffThreadEmbeddings(direct, spawn: fireworks);

  static SarvamBatchClient sarvamBatch() => usesStandIn
      ? SarvamBatchClient(apiKey: ApiKeys.sarvam, baseUrl: _base)
      : SarvamBatchClient(apiKey: ApiKeys.sarvam);

  static SarvamTranslateClient sarvamTranslate() => usesStandIn
      ? SarvamTranslateClient(apiKey: ApiKeys.sarvam, baseUrl: _base)
      : SarvamTranslateClient(apiKey: ApiKeys.sarvam);

  static SarvamRealtimeTranscriber sarvamRealtime({required Clock clock, Log log = const NullLog()}) => usesStandIn
      ? SarvamRealtimeTranscriber(
          apiKey: ApiKeys.sarvam,
          clock: clock,
          log: log,
          endpoint: '${_base.replaceFirst('http', 'ws')}/speech-to-text-realtime/ws',
        )
      : SarvamRealtimeTranscriber(apiKey: ApiKeys.sarvam, clock: clock, log: log);
}
