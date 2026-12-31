/// Research: the current search, its plain-words state, and the result with
/// dated sources, the range only when evidence allows, and a reply draft the
/// User copies or shares. The app never sends it.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../ui/common.dart';
import '../ui/format.dart';
import 'contract.dart';
import 'providers.dart';
import 'research_form.dart';
import 'store.dart';

/// "14:05, 19 Dec"
String checkedWords(DateTime at) {
  final ms = at.millisecondsSinceEpoch;
  return '${formatClock(ms)}, ${formatDayMonth(ms)}';
}

/// Plain words for a job that is not ready. Null for ready jobs.
String? stateWords(ResearchJob job) {
  final next = job.nextRunAt;
  return switch (job.state) {
    ResearchJobState.queued => 'Waiting to search. This can take a few minutes if the phone is saving battery.',
    ResearchJobState.running => 'Searching the web.',
    ResearchJobState.retrying => switch (job.problem) {
      ResearchProblem.offline =>
        'You are offline. CallSathi will search again when you are back online'
            '${next == null ? '' : ', from ${formatClock(next.millisecondsSinceEpoch)}'}.',
      _ =>
        'The search service is busy. CallSathi will try again'
            '${next == null ? '' : ' at ${formatClock(next.millisecondsSinceEpoch)}'}.',
    },
    ResearchJobState.failed => switch (job.problem) {
      ResearchProblem.quota => 'Today\'s web searches are used up. Try again tomorrow.',
      ResearchProblem.disabled => 'Web search is off in this version of CallSathi.',
      ResearchProblem.auth => 'CallSathi could not sign in to web search. Check the app setup.',
      ResearchProblem.refused =>
        'This search was not allowed. Change the item, size, grade, unit or city and try again.',
      ResearchProblem.badAnswer => 'The search answer could not be read. Try again later.',
      ResearchProblem.gaveUp => 'The search did not finish after 4 tries. Try again later.',
      _ => 'The search did not finish. Try again later.',
    },
    ResearchJobState.ready => null,
  };
}

class ResearchScreen extends ConsumerStatefulWidget {
  const ResearchScreen({super.key});

  @override
  ConsumerState<ResearchScreen> createState() => _ResearchScreenState();
}

class _ResearchScreenState extends ConsumerState<ResearchScreen> with WidgetsBindingObserver {
  Timer? _poll;
  bool _resuming = false;

  /// While a search is pending: the background engine writes the result,
  /// this screen reads it; jobs without background access run here.
  static const pollEvery = Duration(seconds: 2);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _resume();
    _poll = Timer.periodic(pollEvery, (_) {
      final jobs = ref.read(researchJobsProvider).value ?? const [];
      if (jobs.any((j) => j.active)) _resume();
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _resume();
  }

  Future<void> _resume() async {
    if (_resuming) return;
    _resuming = true;
    try {
      await ref.read(researchQueueProvider).resumeDue();
    } on Object {
      // Shown from the stored state on the next read.
    } finally {
      _resuming = false;
      if (mounted) ref.invalidate(researchJobsProvider);
    }
  }

  Future<void> _remove(ResearchJob job, {required bool cancel}) async {
    await ref.read(researchQueueProvider).remove(job.id);
    ref.invalidate(researchJobsProvider);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          cancel
              ? 'Search cancelled. A request already sent cannot be called back, but its result will not be kept.'
              : 'Removed from this phone.',
        ),
      ),
    );
  }

  void _newSearch([ResearchFields? initial]) =>
      Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ResearchFormScreen(initial: initial)));

  @override
  Widget build(BuildContext context) {
    final jobs = ref.watch(researchJobsProvider);
    final job = jobs.value?.firstOrNull;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Research'),
        actions: [
          IconButton(tooltip: 'New search', icon: const Icon(Icons.add), onPressed: _newSearch),
          const SizedBox(width: 4),
        ],
      ),
      body: switch (jobs) {
        AsyncValue(hasValue: false, hasError: false) => const Center(child: BusyMark()),
        AsyncValue(hasError: true, hasValue: false) => const EmptyState(
          title: 'Research could not be opened',
          body: 'Close CallSathi and open it again.',
          icon: Icons.error_outline,
        ),
        _ when job == null => EmptyState(
          title: 'No research yet',
          body: 'Check a public rate before you reply. Only the item, grade, unit and city are searched.',
          icon: Icons.travel_explore,
          action: PrimaryAction(label: 'New search', expand: false, onPressed: _newSearch),
        ),
        _ when job.state == ResearchJobState.ready => ResearchResultView(
          key: ValueKey(job.id),
          job: job,
          onDismiss: () => _remove(job, cancel: false),
        ),
        _ => _Pending(
          job: job,
          onCancel: () => _remove(job, cancel: true),
          onDismiss: () => _remove(job, cancel: false),
          onEdit: () => _newSearch(ResearchFields.of(job.request)),
        ),
      },
    );
  }
}

class _Pending extends StatelessWidget {
  const _Pending({required this.job, required this.onCancel, required this.onDismiss, required this.onEdit});
  final ResearchJob job;
  final VoidCallback onCancel;
  final VoidCallback onDismiss;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final failed = job.state == ResearchJobState.failed;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(job.publicText, style: CsType.of(context).mono),
        const SizedBox(height: 4),
        Text('Approved at ${checkedWords(job.consentAt)}', style: t.bodySmall?.copyWith(color: Palette.grey500)),
        const SizedBox(height: 16),
        SectionCard(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (failed)
                const Icon(Icons.info_outline, color: Palette.grey500)
              else
                const BusyMark(size: 20, semanticsLabel: 'Search pending'),
              const SizedBox(width: 12),
              Expanded(
                child: Text(stateWords(job)!, key: const Key('research-state'), style: t.bodyLarge),
              ),
            ],
          ),
        ),
        if (job.foreground && !failed) ...[
          const SizedBox(height: 8),
          Text(
            'Keep CallSathi open to finish this search. It tries again each time you come back.',
            style: t.bodySmall?.copyWith(color: Palette.grey500),
          ),
        ],
        const SizedBox(height: 16),
        if (failed) ...[
          if (job.problem == ResearchProblem.refused) PrimaryAction(label: 'Edit search', onPressed: onEdit),
          TextButton(onPressed: onDismiss, child: const Text('Dismiss')),
        ] else
          OutlinedButton(onPressed: onCancel, child: const Text('Cancel search')),
      ],
    );
  }
}

class ResearchResultView extends ConsumerStatefulWidget {
  const ResearchResultView({super.key, required this.job, required this.onDismiss});
  final ResearchJob job;
  final VoidCallback onDismiss;

  @override
  ConsumerState<ResearchResultView> createState() => _ResearchResultViewState();
}

class _ResearchResultViewState extends ConsumerState<ResearchResultView> {
  /// Core's rules, run on the stored body: deterministic, so the screen
  /// shows exactly what was checked.
  late final ResearchEvidence? _evidence = _evaluate();
  late final _draft = TextEditingController(text: _evidence?.draft ?? '');

  ResearchEvidence? _evaluate() {
    try {
      return evaluateEvidence(widget.job.request, widget.job.result!);
    } on FormatException {
      return null;
    }
  }

  @override
  void dispose() {
    _draft.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final evidence = _evidence;
    final result = widget.job.result!;
    final origin = widget.job.origin;
    final outbox = ref.read(researchOutboxProvider);
    if (evidence == null) {
      return EmptyState(
        title: 'This result could not be read',
        body: 'Dismiss it and search again.',
        icon: Icons.error_outline,
        action: TextButton(onPressed: widget.onDismiss, child: const Text('Dismiss and delete')),
      );
    }
    final unit = ResearchFields.unitWords(widget.job.request.unit);
    final city = widget.job.request.city;
    final usedUrls = {for (final r in evidence.rows) r.url};
    final others = [
      for (final s in result.sources)
        if (!usedUrls.contains(s.url)) s,
    ];

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [
            Expanded(child: Text(evidence.query, style: CsType.of(context).mono)),
            if (origin == ResultOrigin.saved) const Tag('Saved result'),
            if (origin == ResultOrigin.sample) const Tag.sample(),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          origin == ResultOrigin.live
              ? 'Checked at ${checkedWords(evidence.checkedAt)}'
              : 'Saved earlier. First checked at ${checkedWords(evidence.checkedAt)}',
          key: const Key('research-checked'),
          style: t.bodySmall?.copyWith(color: Palette.grey500),
        ),
        const SizedBox(height: 16),
        SectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                evidence.summary,
                key: Key('research-${evidence.strength.name}'),
                style: evidence.strength == EvidenceStrength.none ? t.titleLarge : t.headlineSmall,
              ),
              const SizedBox(height: 4),
              Text(switch (evidence.strength) {
                EvidenceStrength.strong || EvidenceStrength.fair =>
                  'In $city. Low: ${evidence.low!.publisher}, ${formatEvidenceDate(evidence.low!.effectiveDate)}. '
                      'High: ${evidence.high!.publisher}, ${formatEvidenceDate(evidence.high!.effectiveDate)}.',
                EvidenceStrength.single => 'Only one seller found, so this is not a range.',
                EvidenceStrength.none => 'Ask a dealer for their rate. The draft below does that.',
              }, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
            ],
          ),
        ),
        if (evidence.rows.isNotEmpty) ...[
          const SizedBox(height: 20),
          Eyebrow('Prices used (${evidence.rows.length})'),
          const SizedBox(height: 8),
          for (final row in evidence.rows)
            _SourceTile(
              title: row.publisher,
              price: '${row.amount} per $unit${_terms(row.terms)}',
              span: row.span,
              dated: 'Dated ${formatEvidenceDate(row.effectiveDate)}',
              checked: row.checkedAt,
              onOpen: () => outbox.open(Uri.parse(row.url)),
            ),
        ],
        if (others.isNotEmpty) ...[
          const SizedBox(height: 12),
          Eyebrow('Other pages checked (${others.length})'),
          const SizedBox(height: 8),
          for (final s in others)
            _SourceTile(
              title: s.title.isEmpty ? s.publisher : s.title,
              price: s.publisher,
              dated: s.publishedDate == null
                  ? 'No date on the page'
                  : 'Dated ${formatEvidenceDate(DateTime.parse(s.publishedDate!))}',
              checked: result.checkedAt,
              onOpen: () => outbox.open(Uri.parse(s.url)),
            ),
        ],
        const SizedBox(height: 20),
        const Eyebrow('Reply draft'),
        const SizedBox(height: 8),
        TextField(
          key: const Key('research-draft'),
          controller: _draft,
          minLines: 3,
          maxLines: 10,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        const SizedBox(height: 6),
        Text(
          'CallSathi never sends this. You choose who gets it in WhatsApp.',
          style: t.bodySmall?.copyWith(color: Palette.grey500),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.copy, size: 18),
                label: const Text('Copy'),
                onPressed: () async {
                  await outbox.copy(_draft.text);
                  if (context.mounted) {
                    ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Draft copied')));
                  }
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: FilledButton.icon(
                icon: const Icon(Icons.share, size: 18),
                label: const Text('Share'),
                onPressed: () => outbox.share(_draft.text),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        TextButton(onPressed: widget.onDismiss, child: const Text('Dismiss and delete')),
      ],
    );
  }

  static String _terms(EvidenceTerms terms) => [
    if (terms.gst == TermBasis.included) ', GST included',
    if (terms.gst == TermBasis.extra) ', plus GST',
    if (terms.freight == TermBasis.included) ', delivery included',
    if (terms.freight == TermBasis.extra) ', delivery extra',
  ].join();
}

class _SourceTile extends StatelessWidget {
  const _SourceTile({
    required this.title,
    required this.price,
    required this.dated,
    required this.checked,
    required this.onOpen,
    this.span,
  });
  final String title;
  final String price;
  final String? span;
  final String dated;
  final DateTime checked;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SectionCard(
        onTap: onOpen,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(title, style: t.titleSmall)),
                const Icon(Icons.open_in_new, size: 16, color: Palette.amber500),
              ],
            ),
            const SizedBox(height: 2),
            Text(price, style: t.bodyMedium),
            if (span != null) ...[
              const SizedBox(height: 4),
              Text('"$span"', style: t.bodyMedium?.copyWith(color: Palette.grey500)),
            ],
            const SizedBox(height: 4),
            Text('$dated · checked ${checkedWords(checked)}', style: t.bodySmall?.copyWith(color: Palette.grey500)),
          ],
        ),
      ),
    );
  }
}
