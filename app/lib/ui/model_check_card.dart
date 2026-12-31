/// The voice model check, shared by the onboarding step and the On-phone AI
/// screen: one way to run it, and one card for what it found. Visible copy
/// only; never log what these produce.
library;

import 'package:material_ui/material_ui.dart';

import '../features/settings/voice_models.dart' show slowModelFallbackNote, voiceModelName;
import '../platform/platform_api.dart';
import '../theme/theme.dart';
import '../theme/tokens.dart';
import 'common.dart';

/// Runs the model check. An exception becomes a failed result: the exception
/// text is for developers, so the card shows plain words instead.
Future<ModelCheckResult> runModelCheckSafely(
  PlatformApi api, {
  bool allowMobileData = false,
  void Function(ModelDownloadProgress progress)? onDownloadProgress,
}) async {
  try {
    return await api.runModelCheck(allowMobileData: allowMobileData, onDownloadProgress: onDownloadProgress);
  } on Object catch (e) {
    return ModelCheckResult(
      modelId: 'aasist-l-indic-v0.1',
      executionProvider: 'none',
      msPerWindow: 0,
      error: 'The check stopped (${e.runtimeType}).',
    );
  }
}

int _mb(int bytes) => (bytes / 1000000).round();

/// "Downloading the voice model: 120 of 356 MB", in whole megabytes.
String modelDownloadLabel(ModelDownloadProgress p) {
  final total = p.totalBytes;
  return total == null || total == 0
      ? 'Downloading the voice model: ${_mb(p.receivedBytes)} MB so far'
      : 'Downloading the voice model: ${_mb(p.receivedBytes)} of ${_mb(total)} MB';
}

/// One plain line about a failed download and what to do, from the
/// download's own message (`ModelDownload`). Never shows HTTP codes,
/// exception text or byte counts; sizes are in MB. [again] is the button
/// that tries again ("Run again", "Check again").
String modelDownloadProblem(String raw, {required String again}) {
  final space = RegExp(r'needs (\d+) MB free, and the phone has (\d+) MB').firstMatch(raw);
  if (space != null) {
    return 'It needs ${space[1]} MB free, and the phone has ${space[2]} MB. Free up space, then tap $again.';
  }
  if (raw.contains('ran out of space')) return 'The phone ran out of space. Free up space, then tap $again.';
  if (raw.startsWith('Could not save')) return "The phone couldn't save it. Tap $again to try once more.";
  if (raw.contains('needs a SHA-256')) return "This version of CallSathi can't download it.";
  if (raw.contains('SHA-256')) return 'The file arrived damaged, so it was deleted. Tap $again to download it again.';
  final stopped = RegExp(r'stopped at (\d+) of (\d+) bytes').firstMatch(raw);
  if (stopped != null) {
    final got = _mb(int.parse(stopped[1]!));
    final total = _mb(int.parse(stopped[2]!));
    return 'It stopped at $got of $total MB. Check your internet connection, then tap $again.';
  }
  return 'Check your internet connection, then tap $again.';
}

/// The model a check ran on while the download waited or failed: AASIST-L,
/// or (say on a phone that already had int8 while the NPU model waited) the
/// model that was on the phone.
String _usedModel(ModelCheckResult r) => r.modelId == 'aasist-l-indic-v0.1'
    ? 'VoiceGuard Lite, which comes inside the app'
    : '${voiceModelName(r.modelId)}, already on the phone';

/// What one model check found: passed with its speed, or failed, plus any
/// download that failed or waits for Wi-Fi.
class ModelCheckResultCard extends StatelessWidget {
  const ModelCheckResultCard({
    super.key,
    required this.result,
    required this.again,
    required this.failedHint,
    this.onUseMobileData,
    this.showFacts = true,
  });

  final ModelCheckResult result;

  /// The label of the button that runs the check again.
  final String again;

  /// What a failed check means here, after "The voice model didn't run on this phone."
  final String failedHint;

  /// Runs the check again with mobile data allowed. Null while a check runs.
  final VoidCallback? onUseMobileData;

  /// False where the screen already lists the model facts (On-phone AI).
  final bool showFacts;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final t = Theme.of(context).textTheme;
    final passed = r.error == null;
    final onNpu = RegExp('qnn|npu|htp', caseSensitive: false).hasMatch(r.executionProvider);
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow(
            passed
                ? 'Model check passed'
                : r.busy
                ? 'Model check skipped'
                : 'Model check failed',
          ),
          const SizedBox(height: 12),
          if (passed && showFacts) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text('${r.msPerWindow}', style: CsType.of(context).readout),
                const SizedBox(width: 6),
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text('ms per window', style: CsType.of(context).label),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _Fact('Model', voiceModelName(r.modelId)),
            _Fact('Provider', r.executionProvider),
            if (r.sha256 case final h? when h.isNotEmpty) _Fact('SHA-256', h.length > 16 ? '${h.substring(0, 16)}…' : h),
            const SizedBox(height: 8),
            Text(onNpu ? 'Runs on the NPU.' : 'Runs on the CPU.', style: t.bodyMedium),
            if (r.xlsrTooSlowMs != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                slowModelFallbackNote(r.xlsrTooSlowMs!),
                key: const Key('modelXlsrTooSlow'),
                style: t.bodySmall,
              ),
            ],
          ] else if (passed)
            Text(
              '${r.msPerWindow} ms per window, just now. The facts on this screen are from this check.',
              key: const Key('modelCheckPassedNow'),
              style: t.bodyMedium,
            )
          else if (r.busy) ...[
            Text('A call is using the voice model right now.', style: t.bodyMedium),
            const SizedBox(height: Space.sm),
            Text('Try again after the call ends.', style: t.bodySmall),
          ] else ...[
            Text("The voice model didn't run on this phone.", style: t.bodyMedium),
            const SizedBox(height: Space.sm),
            Text(failedHint, style: t.bodySmall),
          ],
          if (r.downloadError != null) ...[
            const SizedBox(height: Space.sm),
            Text(
              // A failed check ran on no model, so it never says which one it used.
              passed
                  ? "The full voice model didn't download, so this check used ${_usedModel(r)}. "
                        '${modelDownloadProblem(r.downloadError!, again: again)}'
                  : 'The voice model download also failed. ${modelDownloadProblem(r.downloadError!, again: again)}',
              key: const Key('modelDownloadFailed'),
              style: t.bodySmall,
            ),
          ],
          if (r.downloadNeedsWifi) ...[
            const SizedBox(height: Space.sm),
            Text(
              'The full voice model is ${r.downloadMegabytes} MB, so it downloads on Wi-Fi. '
              '${passed ? 'Until then, this check used ${_usedModel(r)}. ' : ''}'
              'Connect to Wi-Fi and tap $again, or use mobile data now.',
              key: const Key('modelNeedsWifi'),
              style: t.bodySmall,
            ),
            const SizedBox(height: Space.sm),
            OutlinedButton(
              key: const Key('modelUseMobileData'),
              onPressed: onUseMobileData,
              child: Text('Use mobile data (${r.downloadMegabytes} MB)'),
            ),
          ],
        ],
      ),
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value);
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      children: [
        SizedBox(width: 92, child: Text(label.toUpperCase(), style: CsType.of(context).label)),
        Expanded(child: Text(value, style: CsType.of(context).mono)),
      ],
    ),
  );
}
