/// Debug only: tools that set up a mentor demo on a test phone. Reached
/// from the hidden Debug screen. Nothing here calls, texts, writes a
/// contact or makes a paid request, and every result on screen is labelled.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart' show TrustReasons;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/platform_api.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/overlay/overlay_widgets.dart';
import 'demo_data.dart';

/// What Debug says after a demo request to the Guard.
String demoOutcomeText(GuardDemo action, ReplayOutcome outcome) => switch (outcome) {
  ReplayOutcome.started => switch (action) {
    GuardDemo.supplier =>
      'Supplier replay ready: tile ₹59/sq ft and Fe500 TMT ₹60/kg from a week ago. Now tap Replay call.',
    GuardDemo.scriptLookup || GuardDemo.scriptPayment => 'Scripted replay started. Look for the REPLAY label.',
  },
  ReplayOutcome.notRunning => 'Turn on call protection first, then try again.',
  ReplayOutcome.busy => 'Call protection is busy with a call or a replay. Try again when it ends.',
  ReplayOutcome.noReply => 'Call protection did not answer within ${replayReplyWait.inSeconds} seconds.',
  _ => "Call protection couldn't do that. Try again.",
};

/// What Debug says after Load demo workday.
String workdayText(DemoWorkdayStatus s) => switch (s) {
  DemoWorkdayStatus.added =>
    'Demo workday loaded. Suresh owes Vikram the flooring quote today, a site visit tomorrow, '
        'and Ramesh a ₹5,000 advance. The home screen widget is updated.',
  DemoWorkdayStatus.alreadyThere => 'The demo workday is already there.',
  DemoWorkdayStatus.realCallsExist =>
    'Memory has your own calls, so nothing was added. Use a test phone with no calls of its own.',
};

/// What Debug says after Add supplier examples.
String supplierExamplesText(({int added, bool showing}) r) {
  final head = r.added > 0
      ? 'Added 2 Sample calls: Balaji Steel and Om Steel Traders quote Fe500 TMT.'
      : 'The supplier examples are already there.';
  return r.showing
      ? '$head Open Calls, then More, then Compare quotes.'
      : '$head They show only while the app shows the Sample, so remove the demo workday first.';
}

/// What Debug says after Preview pending inquiry.
String pendingInquiryText(({int? callId, bool showing}) r) {
  if (r.callId == null) return "The Sample has no Vikram call, so nothing was added.";
  return r.showing
      ? "Added a Sample copy of Vikram's call that is still being processed. Open Calls: it is at the top, "
            'with live text only. His finished call is further down.'
      : 'Added, but it shows only while the app shows the Sample, so remove the demo workday first.';
}

/// The two voice warning levels, as the Guard sends them during a replay.
/// Simulated states for a preview, not a measured result.
enum WarningPreview {
  unusualVoice('Unusual voice'),
  aiVoice('AI voice');

  const WarningPreview(this.label);
  final String label;

  LiveCallView get view => LiveCallView(
    replay: true,
    trust: switch (this) {
      unusualVoice => const TrustState(
        level: TrustLevel.beCareful,
        reasons: [TrustReasons.voiceUnsure],
        meter: [0.3, 0.6, 0.6],
      ),
      aiVoice => TrustState(
        level: TrustLevel.beCareful,
        reasons: [TrustReasons.aiVoice(withNote: true)],
        meter: const [0.6, 0.9, 0.9],
      ),
    },
  );
}

/// The label every preview carries on screen.
const warningPreviewLabel = 'Warning preview · simulated state';

/// The real overlay pill and card for one warning level, on a dark call-like
/// background. Tap the pill to open the card, as on a call.
class WarningPreviewScreen extends StatefulWidget {
  const WarningPreviewScreen({super.key, required this.preview});
  final WarningPreview preview;

  @override
  State<WarningPreviewScreen> createState() => _WarningPreviewScreenState();
}

class _WarningPreviewScreenState extends State<WarningPreviewScreen> {
  var _open = false;

  @override
  Widget build(BuildContext context) {
    final view = widget.preview.view;
    return Scaffold(
      backgroundColor: Palette.ink0,
      appBar: AppBar(title: const Text('Preview warning')),
      body: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const _DemoLabel(warningPreviewLabel, key: Key('warningPreviewLabel')),
            Expanded(
              child: SingleChildScrollView(
                padding: OverlaySurface.pillMargin,
                child: _open
                    ? OverlayCard(view: view, haptics: false, onCollapse: () => setState(() => _open = false))
                    : Align(
                        alignment: Alignment.topLeft,
                        child: OverlayPill(view: view, haptics: false, onTap: () => setState(() => _open = true)),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A plain on-screen marker for anything a demo tool made.
class _DemoLabel extends StatelessWidget {
  const _DemoLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
    child: Chip(
      avatar: const Icon(Icons.science_outlined, size: 16),
      label: Text(text),
      visualDensity: VisualDensity.compact,
    ),
  );
}

/// Debug → Demo tools.
class DemoToolsCard extends ConsumerStatefulWidget {
  const DemoToolsCard({super.key});

  @override
  ConsumerState<DemoToolsCard> createState() => _DemoToolsCardState();
}

class _DemoToolsCardState extends ConsumerState<DemoToolsCard> {
  var _working = false;

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Future<void> _run(Future<String> Function() op) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      final text = await op();
      if (mounted) _snack(text);
    } on Object {
      if (mounted) _snack("Couldn't do that. Try again.");
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<String> _guard(GuardDemo action) async =>
      demoOutcomeText(action, await ref.read(platformApiProvider).guardDemo(action));

  void _preview(WarningPreview p) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => WarningPreviewScreen(preview: p)));

  Widget _button(String key, String label, IconData icon, VoidCallback? onPressed) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        key: Key(key),
        onPressed: _working ? null : onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Eyebrow('Demo tools'),
          const SizedBox(height: 6),
          Text(
            'For a demo on a test phone. Replays use their own separate Memory. Nothing here calls or texts anyone.',
            style: t.bodySmall,
          ),
          _button(
            'demoPrepareSupplier',
            'Prepare supplier replay',
            Icons.history,
            () => _run(() => _guard(GuardDemo.supplier)),
          ),
          const SizedBox(height: 12),
          Text('Preview warning', style: t.titleSmall),
          for (final p in WarningPreview.values)
            _button('demoPreview_${p.name}', p.label, Icons.record_voice_over_outlined, () => _preview(p)),
          const SizedBox(height: 12),
          Text('Compare quotes', style: t.titleSmall),
          const SizedBox(height: 4),
          Text(
            'Two Sample calls in which two steel suppliers quote Fe500 TMT for 2 tons. Added to the Sample only.',
            style: t.bodySmall,
          ),
          _button(
            'demoSupplierExamples',
            'Add supplier examples',
            Icons.compare_arrows,
            () => _run(() async => supplierExamplesText(ref.read(demoDataProvider).addSupplierExamples())),
          ),
          const SizedBox(height: 12),
          Text('Pending inquiry', style: t.titleSmall),
          const SizedBox(height: 4),
          Text(
            "A Sample copy of Vikram's inquiry while it is still being processed: live text, no transcript yet.",
            style: t.bodySmall,
          ),
          _button(
            'demoPendingInquiry',
            'Preview pending inquiry',
            Icons.hourglass_top,
            () => _run(() async => pendingInquiryText(ref.read(demoDataProvider).addPendingInquiry())),
          ),
          _button(
            'demoRemovePendingInquiry',
            'Remove pending inquiry',
            Icons.delete_outline,
            () => _run(
              () async => ref.read(demoDataProvider).removePendingInquiry()
                  ? 'Pending inquiry removed.'
                  : 'There is no pending inquiry.',
            ),
          ),
          const SizedBox(height: 12),
          Text('Demo workday', style: t.titleSmall),
          const SizedBox(height: 4),
          Text(
            'Fictional calls with Vikram and Ramesh from today, and three Promises Suresh owes. '
            'Only on a phone with no calls of its own.',
            style: t.bodySmall,
          ),
          _button(
            'demoLoadWorkday',
            'Load demo workday',
            Icons.work_outline,
            () => _run(() async => workdayText(await ref.read(demoDataProvider).loadWorkday())),
          ),
          _button(
            'demoSlackSample',
            'Add $sampleSlackSourceName',
            Icons.tag,
            () => _run(
              () async => await ref.read(demoDataProvider).addSlackSample()
                  ? '$sampleSlackSourceName added. Open Promises to see it.'
                  : 'Load the demo workday first.',
            ),
          ),
          _button(
            'demoRemoveWorkday',
            'Remove demo workday',
            Icons.delete_outline,
            () => _run(() async {
              final n = await ref.read(demoDataProvider).removeWorkday();
              return n == 0 ? 'There is no demo workday.' : 'Demo workday removed. Your own calls are unchanged.';
            }),
          ),
        ],
      ),
    );
  }
}
