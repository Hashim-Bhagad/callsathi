/// The one-tap confirm sheet: the only place a web search can start.
///
/// The User sees the typed fields, the exact public text that will be sent,
/// and taps "Search web". A suggestion from a Call opens this sheet; it never
/// searches on its own, so a Person on the line cannot trigger spend.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../ui/common.dart';
import 'contract.dart';
import 'providers.dart';
import 'query.dart';
import 'store.dart';

/// What the User chose on the sheet.
sealed class ConfirmOutcome {
  const ConfirmOutcome();
}

/// "Search web": the approved job, already persisted and scheduled.
class Approved extends ConfirmOutcome {
  const Approved(this.job);
  final ResearchJob job;
}

/// "Edit": open the form with these fields.
class EditRequested extends ConfirmOutcome {
  const EditRequested(this.fields);
  final ResearchFields fields;
}

class Dismissed extends ConfirmOutcome {
  const Dismissed();
}

Future<ConfirmOutcome> showResearchConfirmSheet(
  BuildContext context,
  ResearchFields fields, {
  String? words,
  bool replay = false,
}) async {
  final outcome = await showModalBottomSheet<ConfirmOutcome>(
    context: context,
    isScrollControlled: true,
    useRootNavigator: true,
    showDragHandle: true,
    builder: (_) => ResearchConfirmSheet(fields: fields, words: words, replay: replay),
  );
  return outcome ?? const Dismissed();
}

class ResearchConfirmSheet extends ConsumerStatefulWidget {
  const ResearchConfirmSheet({super.key, required this.fields, this.words, this.replay = false});
  final ResearchFields fields;

  /// The Person's words from the Call, shown only.
  final String? words;

  /// From a replayed call: labelled, so it is never taken for a live one.
  final bool replay;

  @override
  ConsumerState<ResearchConfirmSheet> createState() => _ResearchConfirmSheetState();
}

class _ResearchConfirmSheetState extends ConsumerState<ResearchConfirmSheet> {
  bool _busy = false;

  Future<void> _search() async {
    setState(() => _busy = true);
    try {
      final job = await ref.read(researchQueueProvider).approve(widget.fields);
      ref.invalidate(researchJobsProvider);
      if (mounted) Navigator.of(context).pop(Approved(job));
    } on Object {
      if (!mounted) return;
      setState(() => _busy = false);
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('Could not save this search. Try again.')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final q = widget.fields;
    final check = ResearchQueries.check(q);
    final text = check.request?.query;
    final words = widget.words?.trim();

    Widget field(String label, String value, [ResearchField? f]) {
      final problem = f == null ? null : check.problems[f];
      if (problem == null && value.trim().isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 64,
              child: Text(label, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
            ),
            Expanded(
              child: Text(
                problem ?? value,
                style: t.bodyLarge?.copyWith(color: problem == null ? null : Palette.amber500),
              ),
            ),
          ],
        ),
      );
    }

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('Check a rate on the web?', style: t.titleLarge),
            const SizedBox(height: 12),
            if (widget.replay) ...[
              const Row(
                key: Key('research-replay'),
                children: [Tag.replay(), SizedBox(width: 8), Flexible(child: Text('From a replayed call'))],
              ),
              const SizedBox(height: 12),
            ],
            if (words != null && words.isNotEmpty) ...[
              Text('From the call: "$words"', style: t.bodyMedium?.copyWith(color: Palette.grey500)),
              Text('Only you see this. It is not searched.', style: t.bodySmall?.copyWith(color: Palette.grey500)),
              const SizedBox(height: 12),
            ],
            field('Item', q.item, ResearchField.item),
            field('Size', q.size, ResearchField.size),
            field('Grade', q.grade, ResearchField.grade),
            field('Unit', q.unit == null ? '' : 'per ${ResearchFields.unitWords(q.unit!)}', ResearchField.unit),
            field('City', q.city, ResearchField.city),
            field('Kind', ResearchFields.categoryWords(q.category)),
            const SizedBox(height: 16),
            const Eyebrow('Sent to web search'),
            const SizedBox(height: 6),
            Container(
              key: const Key('research-public-query'),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Palette.ink2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Palette.hairline),
              ),
              child: Text(text ?? 'Fill in the details first', style: CsType.of(context).mono),
            ),
            const SizedBox(height: 8),
            Text(
              'Only this text is sent. No names, phone numbers or call details. One search uses one of today\'s free searches.',
              style: t.bodySmall?.copyWith(color: Palette.grey500),
            ),
            const SizedBox(height: 16),
            PrimaryAction(
              label: 'Search web',
              icon: Icons.travel_explore,
              busy: _busy,
              onPressed: check.ok ? _search : null,
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(EditRequested(q)),
                    child: Text(check.ok ? 'Edit' : 'Add details'),
                  ),
                ),
                Expanded(
                  child: TextButton(
                    onPressed: _busy ? null : () => Navigator.of(context).pop(const Dismissed()),
                    child: const Text('Not now'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
