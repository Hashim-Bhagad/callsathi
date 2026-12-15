import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../platform/providers.dart' show vectorIndexProvider;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';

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

/// Says "on the NPU" only when the provider really is the NPU (QNN HTP).
bool isNpuProvider(String provider) => RegExp('qnn|htp|npu', caseSensitive: false).hasMatch(provider);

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
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
          children: [
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Eyebrow('Milliseconds per window'),
                  const SizedBox(height: 8),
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
                  const SizedBox(height: 8),
                  Text(
                    isNpuProvider(f.executionProvider) ? 'Runs on the NPU.' : 'Runs on the CPU.',
                    key: const Key('runsOn'),
                    style: t.bodyMedium,
                  ),
                  if (f.xlsrTooSlowMs != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      'XLS-R took ${f.xlsrTooSlowMs} ms a window on this phone, over the 4 s limit, '
                      'so the faster AASIST-L model runs.',
                      key: const Key('xlsrTooSlow'),
                      style: t.bodySmall,
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            Card(
              child: Column(
                children: [
                  _FactTile('Model id', f.modelId),
                  const Divider(),
                  _FactTile('SHA-256', f.sha256 ?? 'Not reported', selectable: true),
                  const Divider(),
                  _FactTile('Execution provider', f.executionProvider),
                  const Divider(),
                  _FactTile('Last window', f.lastWindowMs == null ? 'No call yet' : '${f.lastWindowMs} ms'),
                  const Divider(),
                  _FactTile('Windows checked today', '${f.windowsToday}'),
                  const Divider(),
                  _FactTile('Vector index', f.vectorIndex ?? 'Not reported'),
                  const Divider(),
                  _FactTile('Memory cipher', f.cipherVersion ?? store.cipherVersion ?? 'Not encrypted'),
                  const Divider(),
                  _FactTile('SQLite', store.fts5 ? store.sqliteVersion : '${store.sqliteVersion} (LIKE fallback)'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'The trained model (fp32, on a computer): 2.97% EER and 0.996 ROC-AUC on 3,733 held-out test clips. '
              'The phone build (int8): 5.42% EER, and 13 of 16 team clones caught, on a paired 332-clip set.',
              style: t.bodySmall,
            ),
            if (isNpuProvider(f.executionProvider)) ...[
              const SizedBox(height: 8),
              Text(
                "The NPU build (fp16), on Qualcomm AI Hub's hosted Snapdragon SM8975: 60 ms a window. "
                'On 27 test windows it marked all 8 AI voices at 0.8 or above and none of 17 real people at 0.5.',
                key: const Key('npuNumbers'),
                style: t.bodySmall,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FactTile extends StatelessWidget {
  const _FactTile(this.label, this.value, {this.selectable = false});
  final String label;
  final String value;
  final bool selectable;

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(color: Palette.paper);
    return ListTile(
      title: Text(label.toUpperCase(), style: CsType.of(context).label),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: selectable ? SelectableText(value, style: mono) : Text(value, style: mono),
      ),
    );
  }
}
