/// Build-time keys, passed with
/// `flutter run --dart-define-from-file=dart_defines.json` (FINAL_PLAN
/// "Separate, quota-capped API keys", ADR-0009). Copy
/// `dart_defines.example.json` to `dart_defines.json` (git-ignored).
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
