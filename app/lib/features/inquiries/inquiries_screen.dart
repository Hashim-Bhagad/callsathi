/// New inquiries: Unsaved callers who asked about the User's work, each as a
/// short card built only from what was said on the call. The list, the card
/// on Call detail, the state the User sets (New, Followed up, Not a lead) and
/// the entry on the Calls tab.
library;

import 'package:callsathi_core/memory.dart' show InquiryBrief, InquiryField, InquiryRow, InquiryState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';

/// Who to show for an inquiry: the Person's shown name ("Probably: " on an
/// inferred one), else the name the caller gave on the call, else "Unsaved number".
String inquiryWho(PersonRow? p, InquiryBrief brief) {
  if (p != null && (p.isSaved || p.name == p.displayName)) return MemoryRepo.shownName(p);
  final said = brief.callerName?.text;
  return said == null ? 'Unsaved number' : 'Probably: $said';
}

/// The card's lines, in order: label and field.
List<(String, InquiryField)> inquiryLines(InquiryBrief b) => [
  ('Wants', b.want),
  if (b.budget case final f?) ('Budget', f),
  if (b.timing case final f?) ('When', f),
  if (b.source case final f?) ('Heard of you', f),
  if (b.nextStep case final f?) ('Next step', f),
  if (b.callerName case final f?) ('Name', f),
  if (b.company case final f?) ('Company', f),
];

class InquiriesScreen extends ConsumerWidget {
  const InquiriesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(inquiriesProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('New inquiries')),
      body: items.isEmpty
          ? const EmptyState(
              icon: Icons.storefront_outlined,
              title: 'No inquiries yet',
              body: 'When someone you have not saved calls to ask about your work, a short card shows up here.',
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 40),
              itemCount: items.length,
              separatorBuilder: (_, _) => const Divider(indent: 16, endIndent: 16),
              itemBuilder: (_, i) => _InquiryTile(row: items[i]),
            ),
    );
  }
}

class _InquiryTile extends ConsumerWidget {
  const _InquiryTile({required this.row});
  final InquiryRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final who = inquiryWho(ref.watch(memoryRepoProvider).person(row.personId), row.brief);
    final next = row.brief.nextStep?.text;
    return ListTile(
      key: ValueKey('inquiry-${row.callId}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      onTap: () => context.push(Routes.call(row.callId)),
      title: Text(who, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 2),
          Text(formatWhen(row.startedAt), style: mono),
          const SizedBox(height: 2),
          Text(row.brief.want.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodyMedium),
          if (next != null)
            Text('Next: $next', maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodySmall),
        ],
      ),
      trailing: InquiryStateButton(row: row),
    );
  }
}

/// The state chip; tap to set New, Followed up or Not a lead.
class InquiryStateButton extends ConsumerWidget {
  const InquiryStateButton({super.key, required this.row});
  final InquiryRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = switch (row.state) {
      InquiryState.newLead => Palette.amber500,
      InquiryState.followedUp => Palette.grey500,
      InquiryState.notLead => Palette.grey500,
    };
    return PopupMenuButton<InquiryState>(
      key: ValueKey('inquiryState-${row.callId}'),
      tooltip: 'Set inquiry state',
      initialValue: row.state,
      onSelected: (s) => _set(context, ref, s),
      itemBuilder: (_) => [for (final s in InquiryState.values) PopupMenuItem(value: s, child: Text(s.label))],
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.sm, horizontal: Space.xs),
        child: Tag(row.state.label, color: color, icon: Icons.expand_more),
      ),
    );
  }

  void _set(BuildContext context, WidgetRef ref, InquiryState s) {
    final before = row.state;
    if (s == before) return;
    final actions = ref.read(memoryActionsProvider);
    actions.run((r) => r.setInquiryState(row.callId, s));
    if (s != InquiryState.notLead) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Marked Not a lead. It is off the list.'),
          action: SnackBarAction(label: 'Undo', onPressed: () => actions.run((r) => r.setInquiryState(row.callId, before))),
        ),
      );
  }
}

/// The inquiry card on Call detail. [onEvidence] plays the call from the
/// turn a line came from; null when the call has no audio.
class InquiryCard extends StatelessWidget {
  const InquiryCard({super.key, required this.row, this.onEvidence});
  final InquiryRow row;
  final void Function(int turnIdx)? onEvidence;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final label = CsType.of(context).label.copyWith(color: Palette.grey500);
    return SectionCard(
      key: const Key('inquiryCard'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow('New inquiry', trailing: InquiryStateButton(row: row)),
          const SizedBox(height: Space.xs),
          for (final (name, f) in inquiryLines(row.brief))
            InkWell(
              onTap: onEvidence == null ? null : () => onEvidence!(f.turnIdx),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(width: 104, child: Text(name, style: label)),
                    Expanded(child: Text(f.text, style: t.bodyLarge)),
                  ],
                ),
              ),
            ),
          const SizedBox(height: Space.xs),
          Text(
            onEvidence == null
                ? 'Only what was said on this call.'
                : 'Only what was said on this call. Tap a line to hear where.',
            style: t.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// The entry on the Calls tab: how many inquiries are New, and the newest.
/// Hidden when there is nothing New and nothing from the last 7 days.
class NewInquiriesEntry extends ConsumerWidget {
  const NewInquiriesEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(inquiriesProvider);
    final n = ref.watch(newInquiryCountProvider);
    if (items.isEmpty) return const SizedBox.shrink();
    final latest = items.first;
    final recent = appNow().millisecondsSinceEpoch - latest.startedAt < const Duration(days: 7).inMilliseconds;
    if (n == 0 && !recent) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    final title = n == 0 ? 'Inquiries' : '$n new ${n == 1 ? 'inquiry' : 'inquiries'}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: const Key('newInquiries'),
          onTap: () => context.push(Routes.inquiries),
          leading: Icon(Icons.storefront_outlined, color: n > 0 ? Palette.amber500 : Palette.grey500),
          title: Text(title, style: t.titleMedium),
          subtitle: Text(latest.brief.want.text, maxLines: 1, overflow: TextOverflow.ellipsis),
          trailing: const Icon(Icons.chevron_right),
        ),
      ),
    );
  }
}
