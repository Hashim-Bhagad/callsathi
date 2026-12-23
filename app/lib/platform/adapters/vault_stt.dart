import 'package:callsathi_core/callsathi_core.dart' show ApiError;
import 'package:callsathi_core/memory.dart';

import '../audio_vault.dart';

/// Only the upload step gets a local file, after all records authenticate.
class VaultStt implements SttBatch {
  VaultStt(this.delegate, this.vault);
  final SttBatch delegate;
  final AudioVault vault;

  /// A file that fails authentication never will pass: fail the job for
  /// good (a non-retryable 4xx, which the pipeline marks failed) instead of
  /// retrying and decrypting it again on every network change.
  @override
  Future<void> upload(String jobId, String filePath) async {
    try {
      return await vault.withPlaintext(filePath, (plain) => delegate.upload(jobId, plain));
    } on AudioIntegrityException {
      throw ApiError(422, 'call audio failed its integrity check');
    }
  }

  @override
  Future<String> createJob({required String languageCode, required List<String> keyterms}) =>
      delegate.createJob(languageCode: languageCode, keyterms: keyterms);

  @override
  Future<void> start(String jobId) => delegate.start(jobId);

  @override
  Future<SttJobStatus> status(String jobId) => delegate.status(jobId);

  @override
  Future<List<SttTurn>> download(String jobId) => delegate.download(jobId);
}

/// The same for the backup: it reads a decrypted copy that is then deleted.
class VaultSttBackup implements SttBackup {
  VaultSttBackup(this.delegate, this.vault);
  final SttBackup delegate;
  final AudioVault vault;

  @override
  Future<List<SttTurn>> transcribe(String filePath, {required List<String> keyterms}) =>
      vault.withPlaintext(filePath, (plain) => delegate.transcribe(plain, keyterms: keyterms));
}
