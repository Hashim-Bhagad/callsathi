/// Set both key fields to the same app token for the Worker. Never ship
/// provider keys in a public build. See tools/cloud_proxy/README.md.
///
/// With an empty key the app still runs; the cloud features that need it
/// (Ask, digest and embeddings on Fireworks, Sarvam transcription) are off.
/// Never log these values.
library;

abstract final class ApiKeys {
  static const fireworks = String.fromEnvironment('FIREWORKS_API_KEY');
  static const sarvam = String.fromEnvironment('SARVAM_API_KEY');

  static bool get hasFireworks => fireworks.isNotEmpty;
  static bool get hasSarvam => sarvam.isNotEmpty;

  /// `--dart-define=VECTOR_INDEX=blob` forces the blob-scan VectorIndex.
  static const forceBlobIndex = String.fromEnvironment('VECTOR_INDEX') == 'blob';
}
