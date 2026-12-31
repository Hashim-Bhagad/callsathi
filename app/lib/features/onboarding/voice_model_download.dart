/// The bigger voice model, downloaded in the background after the quick
/// onboarding check on VoiceGuard Lite. It keeps the Wi-Fi rule: off Wi-Fi it
/// waits (and tries again each time the app comes back) unless the User taps
/// "Use mobile data". Progress shows on the model step and on On-phone AI.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart' show profileProvider;
import '../../platform/platform_api.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/model_check_card.dart';
import '../settings/on_phone_ai_screen.dart' show onPhoneAiFactsProvider;
import '../settings/voice_models.dart' show lookupVoiceModel, voiceModelName;

enum VoiceModelDownloadPhase {
  /// Not started (or nothing to show).
  idle,
  downloading,

  /// Downloaded: one check on it, so On-phone AI names the model that runs.
  checking,
  needsWifi,
  failed,
  ready,
}

@immutable
class VoiceModelDownloadState {
  const VoiceModelDownloadState({
    this.phase = VoiceModelDownloadPhase.idle,
    this.progress,
    this.megabytes,
    this.error,
    this.modelId,
  });
  final VoiceModelDownloadPhase phase;
  final ModelDownloadProgress? progress;

  /// The size of the model this phone downloads, once known.
  final int? megabytes;

  /// The download's own message ([modelDownloadProblem] makes it plain).
  final String? error;

  /// The model the check after the download ran on.
  final String? modelId;

  bool get busy => phase == VoiceModelDownloadPhase.downloading || phase == VoiceModelDownloadPhase.checking;
}

class VoiceModelDownload extends Notifier<VoiceModelDownloadState> {
  bool _tried = false;

  @override
  VoiceModelDownloadState build() {
    // Wi-Fi may be on now. Still Wi-Fi only: mobile data needs the User's tap.
    final resume = _OnResume(() {
      if (state.phase == VoiceModelDownloadPhase.needsWifi && ref.read(profileProvider).recordingOptIn) {
        start();
      }
    });
    WidgetsBinding.instance.addObserver(resume);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(resume));
    // Call audio turned off: clear any pending Wi-Fi wait or failure card.
    ref.listen(profileProvider.select((p) => p.recordingOptIn), (_, on) {
      if (!on) clearWaiting();
    });
    return const VoiceModelDownloadState();
  }

  /// Clears a waiting or failed state (e.g. call audio turned off, or a
  /// manual "Check again" downloaded the model).
  void clearWaiting() {
    if (state.phase == VoiceModelDownloadPhase.needsWifi || state.phase == VoiceModelDownloadPhase.failed) {
      state = const VoiceModelDownloadState();
    }
  }

  /// On app open, tries once per process to fetch the bigger model on Wi-Fi
  /// (for a download that waited for Wi-Fi or stopped before a restart).
  Future<void> ensureOnOpen() => _tried ? Future.value() : start();

  /// Downloads the model this phone uses, then checks it once. One run at a time.
  Future<void> start({bool allowMobileData = false}) async {
    if (state.busy) return;
    _tried = true;
    final api = ref.read(platformApiProvider);
    state = VoiceModelDownloadState(phase: VoiceModelDownloadPhase.downloading, megabytes: state.megabytes);
    ModelFetchResult f;
    try {
      f = await api.downloadVoiceModel(
        allowMobileData: allowMobileData,
        onProgress: (p) {
          if (ref.mounted && state.phase == VoiceModelDownloadPhase.downloading) {
            state = VoiceModelDownloadState(
              phase: VoiceModelDownloadPhase.downloading,
              progress: p,
              megabytes: state.megabytes,
            );
          }
        },
      );
    } on Object catch (e) {
      f = ModelFetchResult(
        megabytes: state.megabytes ?? 356,
        error: 'The download stopped (${e.runtimeType})',
        downloaded: false,
      );
    }
    if (!ref.mounted) return;
    if (!f.ok) {
      if (!ref.read(profileProvider).recordingOptIn) {
        state = const VoiceModelDownloadState();
        return;
      }
      state = VoiceModelDownloadState(
        phase: f.needsWifi ? VoiceModelDownloadPhase.needsWifi : VoiceModelDownloadPhase.failed,
        megabytes: f.megabytes,
        error: f.error,
      );
      return;
    }
    if (!f.downloaded) {
      state = const VoiceModelDownloadState();
      return;
    }
    state = VoiceModelDownloadState(phase: VoiceModelDownloadPhase.checking, megabytes: f.megabytes);
    // The file is on the phone now, so this check downloads nothing more
    // (unless the NPU fails here and XLS-R int8 is needed instead).
    final r = await runModelCheckSafely(api);
    if (!ref.mounted) return;
    ref.invalidate(onPhoneAiFactsProvider);
    // Nothing to say: no download in this build, the bigger model is not for
    // this phone, or the check did not finish (a call holds the NPU, or it
    // failed). On-phone AI offers "Check again" for the last one.
    final nothingNew =
        !r.downloadNeedsWifi &&
        r.downloadError == null &&
        (r.error != null || (lookupVoiceModel(r.modelId)?.model.bundled ?? false));
    if (nothingNew) {
      state = const VoiceModelDownloadState();
      return;
    }
    state = VoiceModelDownloadState(
      phase: r.downloadNeedsWifi
          ? VoiceModelDownloadPhase.needsWifi
          : r.downloadError != null
          ? VoiceModelDownloadPhase.failed
          : VoiceModelDownloadPhase.ready,
      megabytes: r.downloadNeedsWifi || r.downloadError != null ? r.downloadMegabytes : f.megabytes,
      error: r.downloadError,
      modelId: r.modelId,
    );
  }
}

class _OnResume with WidgetsBindingObserver {
  _OnResume(this.onResume);
  final VoidCallback onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}

final voiceModelDownloadProvider = NotifierProvider<VoiceModelDownload, VoiceModelDownloadState>(
  VoiceModelDownload.new,
);

/// One small card with the background download's state. Nothing while idle.
class VoiceModelDownloadStatus extends ConsumerWidget {
  const VoiceModelDownloadStatus({super.key, this.bottomGap = 0});

  /// Space under the card, only while it shows.
  final double bottomGap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(voiceModelDownloadProvider);
    final t = Theme.of(context).textTheme;
    final notifier = ref.read(voiceModelDownloadProvider.notifier);
    final size = s.megabytes == null ? '' : ' (${s.megabytes} MB)';
    final (String title, String? body) = switch (s.phase) {
      VoiceModelDownloadPhase.idle => ('', null),
      VoiceModelDownloadPhase.downloading => (
        'Getting the bigger voice model',
        s.progress == null
            ? 'Calls are still checked meanwhile.'
            : '${modelDownloadLabel(s.progress!)}. Calls are still checked meanwhile.',
      ),
      VoiceModelDownloadPhase.checking => ('Checking the bigger voice model', 'One check on this phone, then it is ready.'),
      VoiceModelDownloadPhase.needsWifi => (
        'The bigger voice model waits for Wi-Fi',
        'It is big$size, so it downloads on Wi-Fi. Calls are still checked meanwhile.',
      ),
      VoiceModelDownloadPhase.failed => (
        "The bigger voice model didn't download",
        '${modelDownloadProblem(s.error ?? '', again: 'Try again')} Calls are still checked meanwhile.',
      ),
      VoiceModelDownloadPhase.ready => (
        '${voiceModelName(s.modelId ?? '')} is ready',
        'The voice model download is done.',
      ),
    };
    if (s.phase == VoiceModelDownloadPhase.idle) return const SizedBox.shrink();
    final card = Semantics(
      key: const Key('voiceModelDownload'),
      liveRegion: true,
      container: true,
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: t.titleSmall),
            if (s.busy) ...[
              const SizedBox(height: Space.sm),
              ExcludeSemantics(
                child: LinearProgressIndicator(
                  key: const Key('voiceModelDownloadBar'),
                  value: s.phase == VoiceModelDownloadPhase.downloading ? s.progress?.fraction : null,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ],
            if (body != null) ...[const SizedBox(height: Space.sm), Text(body, style: t.bodySmall)],
            if (s.phase == VoiceModelDownloadPhase.needsWifi) ...[
              const SizedBox(height: Space.md),
              OutlinedButton(
                key: const Key('voiceModelUseMobileData'),
                onPressed: () => notifier.start(allowMobileData: true),
                child: Text('Use mobile data$size'),
              ),
            ],
            if (s.phase == VoiceModelDownloadPhase.failed) ...[
              const SizedBox(height: Space.md),
              OutlinedButton(
                key: const Key('voiceModelTryAgain'),
                onPressed: notifier.start,
                child: const Text('Try again'),
              ),
            ],
          ],
        ),
      ),
    );
    return bottomGap == 0 ? card : Padding(padding: EdgeInsets.only(bottom: bottomGap), child: card);
  }
}
