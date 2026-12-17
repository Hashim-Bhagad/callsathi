import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../slack/slack_service.dart' show slackConfirmedProvider;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../data/clock.dart';
import '../slack/slack_cards.dart' show SlackChip;

/// "Raju · 3 Dec · 02:14": opens the Call at that moment.
class CitationChip extends StatelessWidget {
  const CitationChip({super.key, required this.label, required this.callId, required this.tStartMs, this.tooltip});
  final String label;
  final int callId;
  final int tStartMs;

  /// The full words when [label] leaves out what the row already says.
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: const Icon(Icons.play_circle_outline, size: 16, color: Palette.amber500),
      // A chip is one line: with large text it ends in "…", never a hard cut.
      label: Text(
        label,
        style: CsType.of(context).mono.copyWith(fontSize: 12),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      tooltip: tooltip,
      // Standard density: compact shrank the touch area to 40 dp, under
      // Android's 48 dp minimum (test/accessibility_test.dart).
      onPressed: () => context.push(Routes.call(callId, atMs: tStartMs)),
    );
  }
}

/// True for a due time the core stores for a date with no time said: the
/// last millisecond of that day in India (23:59:59.999 IST), so the
/// Promise is not overdue until the day is over.
bool isDateOnlyDue(int dueAtMs) {
  final ist = DateTime.fromMillisecondsSinceEpoch(dueAtMs, isUtc: true).add(const Duration(hours: 5, minutes: 30));
  return ist.hour == 23 && ist.minute == 59 && ist.second == 59 && ist.millisecond == 999;
}

/// The calendar slot for a Task: the time that was said, or for a date-only
/// Promise 09:00 to 09:30 on that day, not a 23:59 slot that runs past
/// midnight.
({DateTime start, DateTime end}) calendarSlot(int dueAtMs) {
  final due = DateTime.fromMillisecondsSinceEpoch(dueAtMs);
  final start = isDateOnlyDue(dueAtMs) ? DateTime(due.year, due.month, due.day, 9) : due;
  return (start: start, end: start.add(const Duration(minutes: 30)));
}

/// The calendar entry's text. A name inferred from the call is not stated
/// as fact, and the "Probably: " label never lands mid-sentence:
/// "Promised on a call with Raju (not confirmed) on 3 Dec."
String calendarDescription(String personName, int callStartedAtMs) {
  const probably = 'Probably: ';
  final day = formatDayMonth(callStartedAtMs);
  return personName.startsWith(probably)
      ? 'Promised on a call with ${personName.substring(probably.length)} (not confirmed) on $day.'
      : 'Promised to $personName on a call on $day.';
}

/// "Due 16 Dec", "Due 16 Dec 12:00" or "Was due 16 Dec", with the words
/// that were said after it: `Due 16 Dec 12:00 · "kal dopahar 12 baje tak"`.
String dueLabel(int dueAtMs, String? duePhrase, {required bool overdue}) {
  final day = formatDueDay(dueAtMs);
  final when = isDateOnlyDue(dueAtMs) ? day : '$day ${formatClock(dueAtMs)}';
  final phrase = duePhrase == null || duePhrase.trim().isEmpty ? '' : ' · "${duePhrase.trim()}"';
  return '${overdue ? 'Was due' : 'Due'} $when$phrase';
}

class PromiseTile extends ConsumerWidget {
  const PromiseTile({
    super.key,
    required this.promise,
    this.showCitation = true,
    this.showPerson = false,
    this.markPossible = true,
  });
  final PromiseRow promise;
  final bool showCitation;
  final bool showPerson;

  /// A "Possible" tag on a Promise that may not have been agreed. Off where
  /// a "Possible Promises" heading already says so.
  final bool markPossible;

  Future<void> _confirm(BuildContext context, WidgetRef ref) async {
    final p = promise;
    final toCalendar = p.dueAt != null;
    // Read before the dialog: this tile may be gone when it closes.
    final actions = ref.read(memoryActionsProvider);
    final api = ref.read(platformApiProvider);
    // Re-check what will be added before anything happens (user story 75).
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirm this Task?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.what, style: Theme.of(ctx).textTheme.titleMedium),
            if (p.dueAt != null) ...[
              const SizedBox(height: 6),
              Text(
                isDateOnlyDue(p.dueAt!)
                    ? 'Due ${formatDueDay(p.dueAt!)}'
                    : 'Due ${formatDueDay(p.dueAt!)} ${formatClock(p.dueAt!)}',
                style: CsType.of(ctx).mono,
              ),
            ],
            const SizedBox(height: 10),
            Text(
              toCalendar
                  ? p.isSample
                        ? 'This is a Sample. Your calendar opens with it filled in, and nothing is added unless you save it there.'
                        : 'Your calendar opens with this filled in. You save it there.'
                  : 'It is added to your Tasks here.',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: Text(toCalendar ? 'Open calendar' : 'Add Task')),
        ],
      ),
    );
    if (ok != true) return;
    // The Task is saved here first; it counts as on the calendar only once
    // the calendar actually opened with it.
    actions.run((r) => r.confirmTask(p.id, toCalendar: false));
    if (!toCalendar) {
      if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Task added.')));
      }
      return;
    }
    final slot = calendarSlot(p.dueAt!);
    final opened = await api.openCalendarDraft(
      title: p.what,
      start: slot.start,
      end: slot.end,
      description: calendarDescription(p.personName, p.callStartedAt),
    );
    if (opened) {
      actions.run((r) => r.confirmTask(p.id, toCalendar: true));
    } else if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text("Couldn't open your calendar. The Task is still saved here.")));
    }
  }

  /// "Yes, they agreed": a Possible Promise the Other party owes joins
  /// "Owed to you".
  void _confirmOwed(BuildContext context, WidgetRef ref) {
    ref.read(memoryActionsProvider).run((r) => r.confirmPromise(promise.id));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Confirmed. It is in Owed to you.')));
  }

  void _markDone(BuildContext context, WidgetRef ref) {
    final actions = ref.read(memoryActionsProvider);
    actions.run((r) => r.setPromiseStatus(promise.id, 'done'));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Marked done.'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => actions.run((r) => r.setPromiseStatus(promise.id, 'open')),
          ),
        ),
      );
  }

  void _reopen(BuildContext context, WidgetRef ref) {
    final actions = ref.read(memoryActionsProvider);
    actions.run((r) => r.setPromiseStatus(promise.id, 'open'));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Open again.'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => actions.run((r) => r.setPromiseStatus(promise.id, 'done')),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = promise;
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12);
    final now = appNow().millisecondsSinceEpoch;
    final overdue = p.isOpen && p.dueAt != null && p.dueAt! < now;
    final done = p.status == 'done';
    final cancelled = p.status == 'cancelled';
    final confirmed = p.taskState == 'confirmed' || p.taskState == 'done' || p.userConfirmed;
    // Said in words, not only by the arrow: "You owe" on a call or Person
    // page, where the name is already in the header.
    final who = p.owedBy == OwedBy.user
        ? (showPerson ? 'You owe ${p.personName}' : 'You owe')
        : '${p.personName} owes you';

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: ExcludeSemantics(
              child: Icon(
                p.owedBy == OwedBy.user ? Icons.arrow_outward : Icons.south_west,
                size: 16,
                color: Palette.grey500,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  p.what,
                  style: t.titleSmall?.copyWith(
                    decoration: done || cancelled ? TextDecoration.lineThrough : null,
                    color: done || cancelled ? Palette.grey500 : Palette.paper,
                  ),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(who, style: t.bodySmall),
                    if (p.amountPaise != null) Text(formatPaise(p.amountPaise!), style: mono),
                    if (p.dueAt != null)
                      Text(
                        dueLabel(p.dueAt!, p.duePhrase, overdue: overdue),
                        style: mono.copyWith(color: overdue ? Palette.paper : Palette.grey500),
                      )
                    else if (p.duePhrase != null)
                      Text('"${p.duePhrase}"', style: t.bodySmall),
                    if (markPossible && p.isPossible) const Tag('Possible'),
                    // Speakers were unsure on this call: who owes it may be swapped.
                    // A Possible one already says it needs checking.
                    if (p.isOpen && p.needsCheck && !p.isPossible) const Tag('Check who owes'),
                    if (p.isSample) const Tag.sample(),
                  ],
                ),
                // A Slack message says the same, or the User took its terms.
                if (ref.watch(slackConfirmedProvider)[p.id] case final fact?) ...[
                  const SizedBox(height: 6),
                  SlackChip(fact: fact, label: 'Also on Slack · ${formatDayMonth(fact.sentAt)}'),
                ],
                if (showCitation && p.tStartMs != null) ...[
                  const SizedBox(height: 6),
                  // The row already names the Person, so the chip keeps the room
                  // for when: "14 Dec · 00:27" still fits with large text.
                  CitationChip(
                    label: '${formatDayMonth(p.callStartedAt)} · ${formatOffset(p.tStartMs!)}',
                    tooltip: 'Open the call with ${p.personName} at ${formatOffset(p.tStartMs!)}',
                    callId: p.callId,
                    tStartMs: p.tStartMs!,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (p.isTask && p.isOpen && !confirmed)
            OutlinedButton(onPressed: () => _confirm(context, ref), child: const Text('Confirm'))
          else if (p.isOpen && (p.isPossible || p.needsCheck))
            OutlinedButton(onPressed: () => _confirmOwed(context, ref), child: const Text('Confirm'))
          else if (p.isOpen)
            IconButton(
              tooltip: 'Mark done',
              icon: const Icon(Icons.check_circle_outline),
              onPressed: () => _markDone(context, ref),
            )
          else if (cancelled)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Icon(Icons.cancel_outlined, size: 20, color: Palette.grey500, semanticLabel: 'Cancelled'),
            )
          else
            IconButton(
              // A done Promise can be opened again after the Undo is gone.
              key: ValueKey('reopen-${p.id}'),
              tooltip: 'Done. Tap to open it again',
              icon: const Icon(Icons.check_circle, size: 20, color: Palette.grey500),
              onPressed: () => _reopen(context, ref),
            ),
        ],
      ),
    );
  }
}
