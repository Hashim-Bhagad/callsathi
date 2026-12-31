/// New inquiries: Unsaved callers who asked about the User's work, each as a
/// short card built only from what was said on the call. The list, the card
/// on Call detail, and the state the User sets (New, Followed up, Not a lead).
/// The way in is "Your lists" on Home.
library;

import 'package:callsathi_core/memory.dart' show InquiryBrief, InquiryField, InquiryRow, InquiryState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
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
    final sample = ref.watch(usingSampleProvider);
    return SampleScope(
      labelled: sample,
      child: Scaffold(
        appBar: AppBar(title: ScreenTitle('Inquiries', sample: sample)),
        body: items.isEmpty
            ? const EmptyState(
                icon: Icons.storefront_outlined,
                title: 'No inquiries yet',
                body: 'When someone you have not saved calls to ask about your work, a short card shows up here.',
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, 40),
                itemCount: items.length,
                separatorBuilder: (_, _) => const SizedBox(height: Space.sm),
                itemBuilder: (_, i) => _InquiryTile(row: items[i]),
              ),
      ),
    );
  }
}

/// One inquiry: what they want leads, then who and when, then the next
/// step with what to do about it (call them, set the state).
class _InquiryTile extends ConsumerWidget {
  const _InquiryTile({required this.row});
  final InquiryRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final person = ref.watch(memoryRepoProvider).person(row.personId);
    final who = inquiryWho(person, row.brief);
    final next = row.brief.nextStep?.text;
    final scam = ref.watch(scamPeopleProvider).contains(row.personId);
    final number = scam ? null : person?.numbers.firstOrNull;
    return SectionCard(
      key: ValueKey('inquiry-${row.callId}'),
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.sm, Space.xs),
      onTap: () => context.push(Routes.call(row.callId)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: Space.sm),
            child: Text(row.brief.want.text, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.titleMedium),
          ),
          const SizedBox(height: Space.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (person != null) ...[PersonAvatar(person: person, size: 24), const SizedBox(width: Space.sm)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(who, maxLines: largeText(context) ? 2 : 1, overflow: TextOverflow.ellipsis, style: t.bodyMedium),
                    Text(formatWhen(row.startedAt), style: mono),
                  ],
                ),
              ),
            ],
          ),
          if (next != null) ...[
            const SizedBox(height: Space.sm),
            Padding(
              padding: const EdgeInsets.only(right: Space.sm),
              child: Text(
                'Next: $next',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: t.bodyMedium?.copyWith(color: Palette.paper),
              ),
            ),
          ],
          // The next step's action, then the state, on one line.
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Space.sm,
            children: [
              // Never a one-tap call to a Person with a Likely scam call.
              if (number != null)
                TextButton.icon(
                  key: ValueKey('inquiryCall-${row.callId}'),
                  style: TextButton.styleFrom(padding: const EdgeInsets.only(right: Space.sm)),
                  onPressed: () => ref.read(platformApiProvider).dial(number),
                  icon: const Icon(Icons.call_outlined, size: 18),
                  label: const Text('Call back'),
                )
              else
                const SizedBox(height: Shape.minTouch),
              InquiryStateButton(row: row),
            ],
          ),
        ],
      ),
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
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => actions.run((r) => r.setInquiryState(row.callId, before)),
          ),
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
    final label = t.bodyMedium?.copyWith(color: Palette.grey500);
    final lines = inquiryLines(row.brief);
    Widget line(String name, InquiryField f, {bool lead = false}) => InkWell(
      onTap: onEvidence == null ? null : () => onEvidence!(f.turnIdx),
      borderRadius: BorderRadius.circular(Shape.radiusSmall),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: onEvidence == null ? 0 : Shape.minTouch - Space.sm),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: Space.xs + Space.xxs),
          // With large text the name sits over its value, never broken in two.
          child: lead || largeText(context)
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(name, style: label),
                    const SizedBox(height: Space.xxs),
                    Text(f.text, style: lead ? t.titleMedium?.copyWith(fontSize: 18, height: 1.3) : t.bodyMedium),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(flex: 2, child: Text(name, style: label)),
                    const SizedBox(width: Space.md),
                    Expanded(flex: 5, child: Text(f.text, style: t.bodyMedium)),
                  ],
                ),
        ),
      ),
    );
    return SectionCard(
      key: const Key('inquiryCard'),
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.sm, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.storefront_outlined, size: 18, color: Palette.amber500),
              const SizedBox(width: Space.sm),
              Expanded(child: Text('New inquiry', style: t.titleSmall)),
              InquiryStateButton(row: row),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: Space.sm),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // What they want leads; the rest are facts under it.
                for (final (i, (name, f)) in lines.indexed) line(name, f, lead: i == 0),
                const SizedBox(height: Space.xs),
                Text(
                  onEvidence == null
                      ? 'Only what was said on this call.'
                      : 'Only what was said on this call. Tap a line to hear where.',
                  style: t.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
