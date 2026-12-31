import 'package:callsathi_core/calendar.dart' show CalendarChangeKind, CalendarSync;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart' show DealRef;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/chats.dart';
import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../data/clock.dart';
import '../calendar/calendar_flow.dart';
import '../chats/chat_cards.dart' show sourceIcon;
import '../chats/promise_history.dart' show HistoryChip;
import 'on_time_sheet.dart';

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

/// The calendar entry's text, the right way round for who owes it. A name
/// inferred from the call is not stated as fact, and the "Probably: " label
/// never lands mid-sentence:
/// "Promised on a call with Raju (not confirmed) on 3 Dec."
String calendarDescription(String personName, int callStartedAtMs, {required OwedBy owedBy}) {
  const probably = 'Probably: ';
  final day = formatDayMonth(callStartedAtMs);
  if (personName.startsWith(probably)) {
    return 'Promised on a call with ${personName.substring(probably.length)} (not confirmed) on $day.';
  }
  return owedBy == OwedBy.user
      ? 'Promised to $personName on a call on $day.'
      : 'Promised by $personName on a call on $day.';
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

  /// "Add to Google Calendar": written straight into the phone's calendar
  /// after one confirm card (title, time, reminder, free or busy), once per
  /// Promise. Sample Promises, and a phone without calendar permission, get
  /// the calendar app's own draft instead.
  Future<void> _addToCalendar(BuildContext context, WidgetRef ref) async {
    final p = promise;
    if (p.isSample) return _addToCalendarDraft(context, ref);
    final sync = ref.read(calendarSyncProvider);
    final actions = ref.read(memoryActionsProvider);
    final spec = sync.specForPromise(p.id);
    if (spec == null) return _addToCalendarDraft(context, ref);
    await addToGoogleCalendar(
      context,
      ref,
      spec: spec,
      write: (c) => sync.addPromise(p.id, title: c.title, startMs: c.startMs, endMs: c.endMs),
      fallbackDraft: () => _addToCalendarDraft(context, ref),
      onAdded: () {
        // The core already marked its Task; this also lifts a Possible one
        // and refreshes the Caller brief.
        if (p.owedBy == OwedBy.user) actions.run((r) => r.confirmTask(p.id, toCalendar: true));
      },
    );
  }

  /// A dated Task goes to the calendar, which leaves the app, so what will
  /// be added is shown again first (user story 75).
  Future<void> _addToCalendarDraft(BuildContext context, WidgetRef ref) async {
    final p = promise;
    // Read before the dialog: this tile may be gone when it closes.
    final actions = ref.read(memoryActionsProvider);
    final api = ref.read(platformApiProvider);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add to your calendar?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(p.what, style: Theme.of(ctx).textTheme.titleMedium),
            const SizedBox(height: 6),
            Text(
              isDateOnlyDue(p.dueAt!)
                  ? 'Due ${formatDueDay(p.dueAt!)}'
                  : 'Due ${formatDueDay(p.dueAt!)} ${formatClock(p.dueAt!)}',
              style: CsType.of(ctx).mono,
            ),
            const SizedBox(height: 10),
            Text(
              p.isSample
                  ? 'This is a Sample. Your calendar opens with it filled in, and nothing is added unless you save it there.'
                  : 'Your calendar opens with this filled in. You save it there.',
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Open calendar')),
        ],
      ),
    );
    if (ok != true) return;
    // One owed to the User has no Task: it goes on the calendar as a
    // follow-up, as the direct add writes it.
    final userOwes = p.owedBy == OwedBy.user;
    // The Task is saved here first; it counts as on the calendar only once
    // the calendar actually opened with it.
    actions.run((r) => r.confirmTask(p.id, toCalendar: false));
    final slot = calendarSlot(p.dueAt!);
    final opened = await api.openCalendarDraft(
      title: userOwes ? p.what : CalendarSync.eventTitle(p.what, null, userOwes: false),
      start: slot.start,
      end: slot.end,
      description: calendarDescription(p.personName, p.callStartedAt, owedBy: p.owedBy),
    );
    if (opened) {
      actions.run((r) => r.confirmTask(p.id, toCalendar: true));
    } else if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            userOwes ? "Couldn't open your calendar. The Task is still saved here." : "Couldn't open your calendar.",
          ),
        ),
      );
    }
  }

  /// Runs a one-tap change and offers Undo, which puts the Promise and its
  /// Task back exactly as they were.
  void _withUndo(BuildContext context, WidgetRef ref, String message, void Function(MemoryRepo r) change) {
    final actions = ref.read(memoryActionsProvider);
    final before = ref.read(memoryRepoProvider).promiseUndo(promise.id);
    actions.run(change);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          action: before == null
              ? null
              : SnackBarAction(label: 'Undo', onPressed: () => actions.run((r) => r.undoPromise(before))),
        ),
      );
  }

  /// An undated Task stays in the app: nothing leaves the phone, so one tap
  /// and an Undo instead of a re-check.
  void _addToTasks(BuildContext context, WidgetRef ref) =>
      _withUndo(context, ref, 'Added to your Tasks.', (r) => r.confirmTask(promise.id, toCalendar: false));

  /// "Yes, this was agreed" on a Possible Promise or one whose side was
  /// unclear: it joins the firm ones. One the User owes then offers its
  /// Task actions.
  void _keep(BuildContext context, WidgetRef ref) => _withUndo(
    context,
    ref,
    promise.owedBy == OwedBy.user ? 'Kept. It is in You owe.' : 'Kept. It is in Owed to you.',
    (r) => r.confirmPromise(promise.id),
  );

  /// "This was never agreed": cancelled, its draft Task removed.
  void _notAgreed(BuildContext context, WidgetRef ref) =>
      _withUndo(context, ref, 'Removed. It was not agreed.', (r) => r.setPromiseStatus(promise.id, 'cancelled'));

  /// One tap, never blocked. A dated Promise owed to the User that was past
  /// its due day then asks "Did it come on time?"; the Undo comes after the
  /// sheet, so it is not hidden under it.
  Future<void> _markDone(BuildContext context, WidgetRef ref) async {
    final actions = ref.read(memoryActionsProvider);
    final messenger = ScaffoldMessenger.of(context);
    final id = promise.id;
    final dueAt = promise.dueAt;
    final overdue = actions.run((r) => r.setPromiseStatus(id, 'done'));
    // Opened before this frame ends, while the row is still there: it may
    // leave the list once Memory is read again.
    if (overdue && dueAt != null && promise.owedBy == OwedBy.other) {
      await askOnTime(context, actions, promiseId: id, dueAt: dueAt);
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Marked done.'),
          action: SnackBarAction(label: 'Undo', onPressed: () => actions.run((r) => r.setPromiseStatus(id, 'open'))),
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
    final overdue = p.isOpen && p.due != null && p.due! < now;
    final done = p.status == 'done';
    final cancelled = p.status == 'cancelled';
    final confirmed = p.taskState == 'confirmed' || p.taskState == 'done' || (p.taskState == null && p.userConfirmed);
    // Not known to be agreed yet (Possible), or who owes it is unclear:
    // the User settles it with Keep or Not agreed before anything else.
    final unsettled = p.isOpen && (p.isPossible || p.needsCheck);
    // A firm Task the User owes that is not on a list yet: it can go to the
    // calendar (dated) or the Tasks here, or simply be marked done.
    final draftTask = p.isTask && p.isOpen && !unsettled && !confirmed;
    // Said in words, not only by the arrow: "You owe" on a call or Person
    // page, where the name is already in the header.
    final who = p.owedBy == OwedBy.user
        ? (showPerson ? 'You owe ${p.personName}' : 'You owe')
        : '${p.personName} owes you';
    // On the User's calendar already (their own Memory only, never a Sample).
    ref.watch(memoryRevisionProvider);
    final link = p.isSample ? null : ref.read(calendarSyncProvider).linkFor('promise:${p.id}');
    final moved = link != null && p.isOpen && p.dueAt != null && p.dueAt != link.sourceDueAt;
    final closed = link != null && !p.isOpen && !link.kept;
    // One owed to the User can go on the calendar too, as a follow-up.
    final addOwed =
        !p.isSample && p.owedBy == OwedBy.other && p.isOpen && p.dueAt != null && link == null && !unsettled;

    final origin = p.isSample ? null : ref.watch(promiseOriginsProvider)[p.id];
    final dueSoon = p.isOpen && p.due != null && formatDueDay(p.due!) == 'today';
    final Widget tick = unsettled
        // Its actions sit under the text: nothing to tick off yet.
        ? const SizedBox(width: Space.lg)
        : p.isOpen
        ? CommitBurst(
            child: PressScale(
              child: IconButton(
                key: ValueKey('done-${p.id}'),
                tooltip: 'Mark done',
                icon: const Icon(Icons.radio_button_unchecked, color: Palette.grey500),
                onPressed: () => _markDone(context, ref),
              ),
            ),
          )
        : cancelled
        ? const Padding(
            padding: EdgeInsets.all(12),
            child: Icon(Icons.cancel_outlined, size: 20, color: Palette.grey500, semanticLabel: 'Cancelled'),
          )
        : PressScale(
            child: IconButton(
              // A done Promise can be opened again after the Undo is gone.
              key: ValueKey('reopen-${p.id}'),
              tooltip: 'Done. Tap to open it again',
              icon: const Icon(Icons.check_circle, size: 20, color: Palette.grey500),
              onPressed: () => _reopen(context, ref),
            ),
          );
    // One line of small actions: hear it, then put it somewhere.
    final actions = [
      if (showCitation && p.tStartMs != null)
        // The row already names the Person, so the chip keeps the room for
        // when: "14 Dec · 00:27" still fits with large text.
        CitationChip(
          label: '${formatDayMonth(p.callStartedAt)} · ${formatOffset(p.tStartMs!)}',
          tooltip: 'Open the call with ${p.personName} at ${formatOffset(p.tStartMs!)}',
          callId: p.callId,
          tStartMs: p.tStartMs!,
        ),
      if (unsettled) ...[
        CommitBurst(
          child: PressScale(
            child: OutlinedButton(
              key: ValueKey('keep-${p.id}'),
              // As tall as the chip beside it; the touch area stays 48.
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 36),
                tapTargetSize: MaterialTapTargetSize.padded,
              ),
              onPressed: () => _keep(context, ref),
              child: const Text('Keep'),
            ),
          ),
        ),
        PressScale(
          child: TextButton(
            key: ValueKey('notAgreed-${p.id}'),
            // The quieter of the two: amber is for "act here".
            style: TextButton.styleFrom(foregroundColor: Palette.grey500),
            onPressed: () => _notAgreed(context, ref),
            child: const Text('Not agreed'),
          ),
        ),
      ] else if (draftTask || addOwed)
        CommitBurst(
          child: ActionChip(
            key: ValueKey(p.dueAt != null ? 'addToCalendar-${p.id}' : 'addToTasks-${p.id}'),
            avatar: Icon(p.dueAt != null ? Icons.event_outlined : Icons.playlist_add, size: 16, color: Palette.grey500),
            label: Text(
              p.dueAt != null ? 'Add to calendar' : 'Add to Tasks',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: () => p.dueAt != null ? _addToCalendar(context, ref) : _addToTasks(context, ref),
          ),
        ),
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.xs, Space.xs),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 6),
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
                child: Padding(
                  padding: const EdgeInsets.only(top: Space.xs),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        p.what,
                        style: t.titleMedium?.copyWith(
                          fontSize: 15,
                          decoration: done || cancelled ? TextDecoration.lineThrough : null,
                          color: done || cancelled ? Palette.grey500 : Palette.paper,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Wrap(
                        spacing: 10,
                        runSpacing: Space.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              // The chip below says it when there is more than the call.
                              if (origin == null) ...[
                                const Icon(Icons.call_outlined, size: 12, color: Palette.grey500, semanticLabel: 'From a call'),
                                const SizedBox(width: 4),
                              ],
                              Flexible(child: Text(who, style: t.bodySmall)),
                            ],
                          ),
                          if (p.amountPaise != null) Text(formatPaise(p.amountPaise!), style: mono),
                          if (p.due != null)
                            Text(
                              dueLabel(p.due!, p.dueAt == null ? null : p.duePhrase, overdue: overdue),
                              style: t.bodySmall?.copyWith(color: overdue || dueSoon ? Palette.paper : Palette.grey500),
                            ),
                          if (p.dueAt == null && p.duePhrase != null)
                            Text('"${p.duePhrase}"', style: t.bodySmall),
                          if (markPossible && p.isPossible) const Tag('Possible'),
                          // Speakers were unsure on this call: who owes it may be swapped.
                          // A Possible one already says it needs checking.
                          if (p.isOpen && p.needsCheck && !p.isPossible) const Tag('Check who owes'),
                          if (p.isSample) const Tag.sample(),
                          if (link != null && p.isOpen && !moved) const Tag('On calendar', icon: Icons.event_available),
                        ],
                      ),
                      // A message or a later call said more about it: where its
                      // terms come from now, and every version behind it.
                      if (origin != null) ...[
                        const SizedBox(height: 6),
                        HistoryChip(
                          key: ValueKey('origin-${p.id}'),
                          deal: DealRef.call(p.id),
                          what: p.what,
                          personName: p.personName,
                          icon: sourceIcon(origin.app),
                          label: [
                            if (origin.changed) 'Changed',
                            '${origin.app?.label ?? 'Call'} ${formatDayMonth(origin.atMs)}',
                          ].join(' · '),
                        ),
                      ],
                      if (moved || closed) _CalendarChangeRow(promiseId: p.id, moved: moved, status: p.status),
                    ],
                  ),
                ),
              ),
              tick,
            ],
          ),
          if (actions.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 26),
              child: Wrap(spacing: Space.sm, crossAxisAlignment: WrapCrossAlignment.center, children: actions),
            )
          else
            const SizedBox(height: Space.sm),
        ],
      ),
    );
  }
}

/// "The date changed. Update the calendar event?" or "Done. Remove it from
/// your calendar?" under a Promise whose event CallSathi wrote.
class _CalendarChangeRow extends ConsumerWidget {
  const _CalendarChangeRow({required this.promiseId, required this.moved, required this.status});
  final int promiseId;
  final bool moved;
  final String status;

  Future<void> _act(BuildContext context, WidgetRef ref, {required bool apply}) async {
    final sync = ref.read(calendarSyncProvider);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final source = 'promise:$promiseId';
    final change = await sync.changeFor(promiseId);
    String? said;
    if (change == null) {
      // Nothing left to ask about.
    } else if (!apply) {
      change.kind == CalendarChangeKind.moved ? sync.dismissMove(change) : sync.keep(source);
    } else if (change.kind == CalendarChangeKind.moved) {
      said = await sync.applyMove(change)
          ? 'Calendar event moved.'
          : "Couldn't change the event. Allow Calendar in Settings.";
    } else {
      said = await sync.remove(source)
          ? 'Removed from your calendar.'
          : "Couldn't remove it. Allow Calendar in Settings.";
    }
    ref.read(memoryActionsProvider).refresh();
    if (said != null) messenger?.showSnackBar(SnackBar(content: Text(said)));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final text = moved
        ? 'The date changed. Update the calendar event?'
        : status == 'done'
        ? 'Done. Remove it from your calendar?'
        : 'Not agreed. Remove it from your calendar?';
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 4,
        children: [
          Text(text, style: t.bodySmall),
          TextButton(
            key: ValueKey('calendarApply-$promiseId'),
            onPressed: () => _act(context, ref, apply: true),
            child: Text(moved ? 'Update' : 'Remove'),
          ),
          TextButton(
            key: ValueKey('calendarKeep-$promiseId'),
            style: TextButton.styleFrom(foregroundColor: Palette.grey500),
            onPressed: () => _act(context, ref, apply: false),
            child: const Text('Keep'),
          ),
        ],
      ),
    );
  }
}
