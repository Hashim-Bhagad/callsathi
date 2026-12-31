import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../platform/model_files.dart' show ModelFiles;
import '../../platform/platform_api.dart';
import '../../platform/providers.dart' show vectorIndexProvider;
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart' show isNpuProvider;
import '../../ui/model_check_card.dart';
import '../onboarding/voice_model_download.dart' show VoiceModelDownloadStatus, voiceModelDownloadProvider;
import 'voice_models.dart';

/// Chooses the VectorIndex first, so `VectorIndexStatus.current` (what the
/// platform reports as the vector index) is set before the facts are read.
/// Auto-disposed, so each visit reads fresh facts (a call or a model check
/// since the last visit changes them).
final onPhoneAiFactsProvider = FutureProvider.autoDispose<OnPhoneAiFacts>((ref) async {
  try {
    await ref.watch(vectorIndexProvider.future);
  } on Object {
    // The facts still load; the vector index reads "Not reported".
  }
  return ref.watch(platformApiProvider).onPhoneAiFacts();
});

/// Verifiable facts about the phone's AI (user story 94).
class OnPhoneAiScreen extends ConsumerWidget {
  const OnPhoneAiScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final facts = ref.watch(onPhoneAiFactsProvider);
    final store = ref.read(memoryDatabaseProvider).info;
    final t = Theme.of(context).textTheme;
    final readout = CsType.of(context).readout;
    return Scaffold(
      appBar: AppBar(title: const Text('On-phone AI')),
      body: facts.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => EmptyState(
          icon: Icons.memory_outlined,
          title: "Couldn't read the model facts",
          body: 'The phone did not answer. Try again.',
          action: OutlinedButton(
            onPressed: () => ref.invalidate(onPhoneAiFactsProvider),
            child: const Text('Try again'),
          ),
        ),
        data: (f) => ListView(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.xxxl),
          children: [
            // What runs leads: the model by name, then how fast it is here.
            _ActiveModel(f.modelId),
            const SizedBox(height: Space.lg),
            // The bigger model's background download, while there is one to show.
            const VoiceModelDownloadStatus(key: Key('onPhoneAiDownload'), bottomGap: Space.md),
            // One number with its small label: the speed on this phone.
            const Eyebrow('Milliseconds per window'),
            const SizedBox(height: Space.sm),
            if (f.msPerWindow == null)
              Text('Not measured yet', style: t.titleMedium)
            else
              Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text('${f.msPerWindow}', style: readout),
                  const SizedBox(width: Space.sm),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 5),
                    child: Text('ms', style: CsType.of(context).label),
                  ),
                ],
              ),
            if (f.executionProvider != OnPhoneAiFacts.notChecked) ...[
              const SizedBox(height: Space.sm),
              Text(
                isNpuProvider(f.executionProvider) ? 'Runs on the NPU.' : 'Runs on the CPU.',
                key: const Key('runsOn'),
                style: t.bodyLarge,
              ),
            ],
            if (f.xlsrTooSlowMs != null) ...[
              const SizedBox(height: Space.sm),
              Text(
                slowModelFallbackNote(f.xlsrTooSlowMs!),
                key: const Key('xlsrTooSlow'),
                style: t.bodySmall,
              ),
            ],
            const SizedBox(height: Space.lg),
            const _CheckAgain(),
            const SectionTitle('On calls'),
            Card(
              child: Column(
                children: [
                  ValueRow(
                    label: 'Last window',
                    value: f.lastWindowMs == null ? 'No call yet' : '${f.lastWindowMs} ms',
                    mono: f.lastWindowMs != null,
                  ),
                  const Divider(),
                  ValueRow(label: 'Windows checked today', value: '${f.windowsToday}'),
                ],
              ),
            ),
            const SectionTitle('How well it checks'),
            Text(
              'XLS-R, the trained model (fp32, on a computer): 2.97% EER and 0.996 ROC-AUC on 3,733 held-out test clips. '
              'XLS-R, the phone build (int8): 5.42% EER, and 13 of 16 team clones caught, on a paired 332-clip set.',
              key: const Key('xlsrNumbers'),
              style: t.bodyMedium?.copyWith(color: Palette.grey500),
            ),
            // The numbers above are XLS-R's, so say when this phone runs the smaller model.
            if (f.modelId.startsWith('aasist-l')) ...[
              const SizedBox(height: Space.sm),
              Text(
                'This phone runs AASIST-L, the smaller built-in model: 25.3% EER on 454 English clips.',
                key: const Key('aasistNumbers'),
                style: t.bodyMedium?.copyWith(color: Palette.grey500),
              ),
            ],
            if (isNpuProvider(f.executionProvider) && f.modelId == ModelFiles.npuId) ...[
              const SizedBox(height: Space.sm),
              Text(
                "The NPU build (fp16), on Qualcomm AI Hub's hosted Snapdragon SM8975: 60 ms a window. "
                'On 27 test windows it marked all 8 AI voices at 0.8 or above and none of 17 real people at 0.5.',
                key: const Key('npuNumbers'),
                style: t.bodyMedium?.copyWith(color: Palette.grey500),
              ),
            ],
            if (isNpuProvider(f.executionProvider) && f.modelId == ModelFiles.pairV04NpuId) ...[
              const SizedBox(height: Space.sm),
              Text(
                "The VoiceGuard Pair v0.4 NPU build (fp16), on Qualcomm AI Hub's hosted Snapdragon SM8975: "
                '73 ms a window. Internal accuracy numbers are not in yet.',
                key: const Key('pairV04NpuNumbers'),
                style: t.bodyMedium?.copyWith(color: Palette.grey500),
              ),
            ],
            const SizedBox(height: Space.xxl),
            // For anyone who wants to verify: ids, checksum and cipher, folded.
            Card(
              child: Theme(
                data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  key: const Key('technicalDetails'),
                  leading: const Icon(Icons.memory_outlined),
                  title: const Text('Technical details'),
                  subtitle: Text(
                    'Model id, checksum, cipher',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.grey500),
                  ),
                  childrenPadding: const EdgeInsets.only(bottom: Space.sm),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ValueRow(label: 'Model id', value: f.modelId),
                    _ChecksumRow(f.sha256),
                    ValueRow(label: 'Execution provider', value: f.executionProvider),
                    ValueRow(label: 'Vector index', value: f.vectorIndex ?? 'Not reported', mono: f.vectorIndex != null),
                    ValueRow(label: 'Memory cipher', value: f.cipherVersion ?? store.cipherVersion ?? 'Not encrypted'),
                    ValueRow(
                      label: 'SQLite',
                      value: store.fts5 ? store.sqliteVersion : '${store.sqliteVersion} (LIKE fallback)',
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// "VoiceGuard Lite is checking voices", with a way to the Voice models
/// screen. The raw id stays in the facts below.
class _ActiveModel extends StatelessWidget {
  const _ActiveModel(this.modelId);
  final String modelId;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final model = lookupVoiceModel(modelId)?.model;
    // One tap target for the whole block, as before: it opens Voice models.
    return Semantics(
      button: true,
      hint: 'Opens Voice models',
      child: InkWell(
        key: const Key('activeVoiceModel'),
        borderRadius: BorderRadius.circular(Shape.radius),
        onTap: () => context.push(Routes.voiceModels),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                modelId == OnPhoneAiFacts.notChecked
                    ? 'No voice model has been checked on this phone yet'
                    : '${voiceModelName(modelId)} is checking voices',
                style: t.headlineSmall,
              ),
              if (model != null) ...[
                const SizedBox(height: Space.xs),
                Text(model.description, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
              ],
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: Shape.minTouch),
                child: Row(
                  children: [
                    Flexible(
                      child: Text('See all voice models', style: t.labelLarge?.copyWith(color: Palette.amber500)),
                    ),
                    const SizedBox(width: Space.xs),
                    const Icon(Icons.chevron_right, size: 18, color: Palette.amber500),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Runs the same model check as the onboarding step, then reads the facts
/// again. The button is off while a check or download runs.
class _CheckAgain extends ConsumerStatefulWidget {
  const _CheckAgain();

  @override
  ConsumerState<_CheckAgain> createState() => _CheckAgainState();
}

class _CheckAgainState extends ConsumerState<_CheckAgain> {
  ModelCheckResult? _result;
  bool _running = false;
  ModelDownloadProgress? _download;

  Future<void> _run({bool allowMobileData = false}) async {
    setState(() => (_running = true, _download = null));
    final r = await runModelCheckSafely(
      ref.read(platformApiProvider),
      allowMobileData: allowMobileData,
      onDownloadProgress: (p) {
        if (mounted) setState(() => _download = p);
      },
    );
    if (!mounted) return;
    setState(() => (_result = r, _running = false, _download = null));
    // The check saved new facts (speed, model): show them.
    ref.invalidate(onPhoneAiFactsProvider);
    if (r.error == null && !r.downloadNeedsWifi && r.downloadError == null) {
      ref.read(voiceModelDownloadProvider.notifier).clearWaiting();
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        OutlinedButton.icon(
          key: const Key('modelCheckAgain'),
          onPressed: _running ? null : _run,
          icon: _running
              ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.refresh),
          label: Text(_running ? 'Checking' : 'Check again'),
        ),
        if (_running && _download != null) ...[
          const SizedBox(height: Space.md),
          LinearProgressIndicator(key: const Key('modelDownloadBar'), value: _download!.fraction),
          const SizedBox(height: Space.xs),
          Text(modelDownloadLabel(_download!), style: Theme.of(context).textTheme.bodySmall),
        ],
        if (r != null) ...[
          const SizedBox(height: Space.md),
          Semantics(
            liveRegion: true,
            child: ModelCheckResultCard(
              result: r,
              again: 'Check again',
              failedHint: 'Tap Check again. If it still fails, the voice check will not run on calls.',
              showFacts: false,
              onUseMobileData: _running ? null : () => _run(allowMobileData: true),
            ),
          ),
        ],
      ],
    );
  }
}

/// The SHA-256, long enough to wrap: on its own lines, selectable so it
/// can be copied and compared.
class _ChecksumRow extends StatelessWidget {
  const _ChecksumRow(this.value);
  final String? value;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('SHA-256', style: t.bodyMedium?.copyWith(color: Palette.grey500)),
          const SizedBox(height: Space.xs),
          if (value case final v?)
            SelectableText(v, style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.paper))
          else
            Text('Not reported', style: t.bodyMedium),
        ],
      ),
    );
  }
}
