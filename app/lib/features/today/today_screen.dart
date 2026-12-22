/// Today: the People to call back today, in one list (the Callback queue).
/// The card on Calls, the list, the after-call outcome sheet, and the
/// "Call back today" action on Call detail. Built from what Memory already
/// holds and the times the User confirms: no model calls, no reminders.
library;

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show CallbackItem, CallbackKind, CallbackRepository, CallbackRow, callbacksToday;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/memory_repo.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../research/handoff.dart' show ResearchSuggestionsList;
import '../../research/research_action.dart' show ResearchAction;
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart';
import '../calendar/calendar_flow.dart' show addCallbackToCalendar;
import '../promises/on_time_sheet.dart' show askOnTime;

/// The app's wall clock as the core's [Clock] port.
class _AppClock implements Clock {
  const _AppClock();
  @override
  int nowMs() => appNow().millisecondsSinceEpoch;
}

/// The callback writes for the store the screens show.
CallbackRepository callbacksOf(MemoryRepo repo) => CallbackRepository(repo.memory, const _AppClock());

/// Today's rows, most pressing first.
final todayCallbacksProvider = Provider<List<CallbackRow>>(
  (ref) => callbacksToday(
    ref.watch(memoryRepoProvider).memory,
    nowMs: appNow().millisecondsSinceEpoch,
    // The sample store holds only sample rows; real Memory leaves them out.
    includeSample: ref.watch(usingSampleProvider),
  ),
);

/// Ms of [time] today on the phone's clock.
int _todayAt(TimeOfDay time) {
  final n = appNow();
  return DateTime(n.year, n.month, n.day, time.hour, time.minute).millisecondsSinceEpoch;
}

/// 10:00 tomorrow.
int _tomorrowMorning() {
  final n = appNow();
  return DateTime(n.year, n.month, n.day + 1, 10).millisecondsSinceEpoch;
}

/// An hour from now, on the next half hour.
TimeOfDay _suggestedTime() {
  final n = appNow().add(const Duration(hours: 1));
  final m = n.minute <= 30 ? 30 : 60;
  final t = DateTime(n.year, n.month, n.day, n.hour).add(Duration(minutes: m));
  return TimeOfDay(hour: t.hour, minute: t.minute);
}

/// "today at 16:00", "tomorrow at 10:00", "Sun 20 Dec at 10:00".
String _when(int ms) => '${formatDueDay(ms)} at ${formatClock(ms)}';

void _snack(BuildContext context, String text, {SnackBarAction? action}) => ScaffoldMessenger.maybeOf(context)
  ?..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text), action: action));

// ------------------------------------------------------------------ home card

/// The card on Calls: "3 to call back today". Hidden when nobody is due.
class TodayEntry extends ConsumerWidget {
  const TodayEntry({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(todayCallbacksProvider);
    if (rows.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    final overdue = rows.where((r) => r.overdue).length;
    final first = rows.first;
    final who = ref.watch(memoryRepoProvider).person(first.personId)?.label ?? first.label;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          key: const Key('todayCard'),
          onTap: () => context.push(Routes.today),
          leading: const Icon(Icons.phone_callback_outlined, color: Palette.amber500),
          title: Text('${rows.length} to call back today', style: t.titleMedium),
          subtitle: Text(
            overdue > 0 ? '$overdue overdue · $who first' : '$who first',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: const Icon(Icons.chevron_right),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ list

class TodayScreen extends ConsumerWidget {
  const TodayScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(todayCallbacksProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Call back today')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 40),
        children: [
          // Research: how many searches, the plus opens the form, and any
          // "Look this up?" said on a call today (never a replay).
          const ResearchAction.row(),
          const ResearchSuggestionsList(),
          const Divider(indent: 16, endIndent: 16),
          if (rows.isEmpty)
            const EmptyState(
              icon: Icons.phone_callback_outlined,
              title: 'Nobody to call back today',
              body: 'Callbacks you set, Promises due today, new inquiries and missed calls show up here.',
            )
          else
            for (final (i, row) in rows.indexed) ...[
              if (i > 0) const Divider(indent: 16, endIndent: 16),
              TodayRowTile(row: row),
            ],
        ],
      ),
    );
  }
}

IconData _icon(CallbackKind k) => switch (k) {
  CallbackKind.callback => Icons.schedule,
  CallbackKind.promise => Icons.arrow_outward,
  CallbackKind.inquiry => Icons.storefront_outlined,
  CallbackKind.missed => Icons.phone_missed_outlined,
};

/// One Person: why they are due, and a call button. Tap for the source line
/// and the outcome.
class TodayRowTile extends ConsumerWidget {
  const TodayRowTile({super.key, required this.row});
  final CallbackRow row;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final trust = TrustColors.of(context).forLevel(row.trustLevel);
    final title = ref.watch(memoryRepoProvider).person(row.personId)?.label ?? row.label;
    final more = row.items.length - 1;
    final it = row.primary;
    final spoken = [
      title,
      if (row.risky) lastCallWords(row.trustLevel, soft: row.softVoice).replaceFirst(RegExp(r'\.$'), ''),
      it.reason,
      if (row.overdue) 'Overdue',
    ].join('. ');
    return Semantics(
      container: true,
      button: true,
      label: spoken,
      child: InkWell(
        key: Key('today-${row.personId}'),
        onTap: () => showOutcomeSheet(context, row),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 72),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.sm, Space.sm, 0, Space.sm),
            child: Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Icon(
                            row.risky ? lastCallIcon(row.trustLevel, soft: row.softVoice) : _icon(it.kind),
                            size: 18,
                            color: row.risky ? trust : (row.overdue ? Palette.amber500 : Palette.grey500),
                          ),
                        ),
                        const SizedBox(width: Space.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall),
                                  ),
                                  if (row.overdue) ...[
                                    const SizedBox(width: Space.sm),
                                    const Tag('Overdue', color: Palette.amber500),
                                  ],
                                  if (it.isReplay) ...[const SizedBox(width: Space.sm), const Tag.replay()],
                                ],
                              ),
                              const SizedBox(height: Space.xxs),
                              if (row.risky)
                                Text(
                                  lastCallWords(row.trustLevel, soft: row.softVoice),
                                  style: t.bodySmall?.copyWith(color: trust, fontWeight: FontWeight.w500),
                                ),
                              Text(it.reason, maxLines: 3, overflow: TextOverflow.ellipsis, style: t.bodySmall),
                              if (more > 0)
                                Text('+$more more', style: t.bodySmall?.copyWith(color: Palette.grey500)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (it.kind == CallbackKind.callback && it.dueAt != null)
                  IconButton(
                    key: Key('todayCalendar-${row.personId}'),
                    tooltip: 'Add call back to calendar',
                    icon: const Icon(Icons.event_outlined, color: Palette.grey500),
                    onPressed: () => addCallbackToCalendar(context, ref, personId: row.personId, atMs: it.dueAt!),
                  ),
                if (row.canDial)
                  IconButton(
                    key: Key('todayCall-${row.personId}'),
                    tooltip: 'Call $title',
                    icon: const Icon(Icons.call_outlined, color: Palette.amber500),
                    onPressed: () => ref.read(platformApiProvider).dial(row.e164),
                  )
                else
                  const SizedBox(width: Space.lg),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ outcome

/// The sheet for one row: every reason with its call line, then what
/// happened on the call.
Future<void> showOutcomeSheet(BuildContext context, CallbackRow row) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _OutcomeSheet(row: row, host: context),
);

class _OutcomeSheet extends ConsumerWidget {
  const _OutcomeSheet({required this.row, required this.host});
  final CallbackRow row;

  /// The screen under the sheet, for the snack bar after it closes.
  final BuildContext host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final title = ref.watch(memoryRepoProvider).person(row.personId)?.label ?? row.label;
    final actions = ref.read(memoryActionsProvider);
    final anchor = row.primary.callId;

    void finish(String message, void Function(MemoryRepo r) write) {
      actions.run(write);
      Navigator.of(context).pop();
      if (host.mounted) _snack(host, message);
    }

    // One tap, never blocked. A dated Promise owed to the User that was past
    // its due day then asks "Did it come on time?" over the screen below.
    Future<void> markDone(int promiseId, int? dueAt) async {
      final overdue = actions.run((r) => r.setPromiseStatus(promiseId, 'done'));
      Navigator.of(context).pop();
      if (overdue && dueAt != null && host.mounted) {
        await askOnTime(host, actions, promiseId: promiseId, dueAt: dueAt);
      }
      if (host.mounted) {
        _snack(
          host,
          'Promise marked done',
          action: SnackBarAction(label: 'Undo', onPressed: () => actions.run((r) => r.setPromiseStatus(promiseId, 'open'))),
        );
      }
    }

    Future<void> callBackAt(int? dueAt) async {
      if (dueAt == null) return;
      finish('Call back ${_when(dueAt)}', (r) => callbacksOf(r).reschedule(row.personId, callId: anchor, dueAtMs: dueAt, talked: true));
    }

    Future<int?> pickLaterToday() async {
      final time = await showTimePicker(context: context, initialTime: _suggestedTime(), helpText: 'Call back today at');
      return time == null ? null : _todayAt(time);
    }

    Future<int?> pickDay() async {
      final n = appNow();
      final day = await showDatePicker(
        context: context,
        initialDate: n.add(const Duration(days: 1)),
        firstDate: DateTime(n.year, n.month, n.day),
        lastDate: n.add(const Duration(days: 365)),
        helpText: 'Call back on',
      );
      if (day == null || !context.mounted) return null;
      final time = await showTimePicker(context: context, initialTime: const TimeOfDay(hour: 10, minute: 0), helpText: 'At');
      if (time == null) return null;
      return DateTime(day.year, day.month, day.day, time.hour, time.minute).millisecondsSinceEpoch;
    }

    return SafeArea(
      child: SingleChildScrollView(
        key: const Key('todaySheet'),
        padding: const EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text(title, style: t.titleLarge, maxLines: 1, overflow: TextOverflow.ellipsis)),
                if (row.canDial)
                  OutlinedButton.icon(
                    key: const Key('todaySheetCall'),
                    icon: const Icon(Icons.call_outlined),
                    label: const Text('Call'),
                    onPressed: () => ref.read(platformApiProvider).dial(row.e164),
                  ),
              ],
            ),
            if (row.e164.isNotEmpty) Text(formatPhone(row.e164), style: CsType.of(context).mono.copyWith(color: Palette.grey500)),
            const SizedBox(height: Space.lg),
            const Eyebrow('Why today'),
            const SizedBox(height: Space.xs),
            for (final it in row.items)
              _ReasonLine(
                item: it,
                onDone: it.promiseId == null ? null : () => markDone(it.promiseId!, it.dueAt),
              ),
            const SizedBox(height: Space.lg),
            const Eyebrow('After the call'),
            const SizedBox(height: Space.sm),
            Text('Call back', style: t.titleSmall),
            const SizedBox(height: Space.xs),
            Wrap(
              spacing: Space.sm,
              runSpacing: Space.xs,
              children: [
                OutlinedButton(
                  key: const Key('outcomeLaterToday'),
                  onPressed: () async => callBackAt(await pickLaterToday()),
                  child: const Text('Later today'),
                ),
                OutlinedButton(
                  key: const Key('outcomeTomorrow'),
                  onPressed: () => callBackAt(_tomorrowMorning()),
                  child: const Text('Tomorrow 10:00'),
                ),
                OutlinedButton(
                  key: const Key('outcomePickDay'),
                  onPressed: () async => callBackAt(await pickDay()),
                  child: const Text('Pick a day'),
                ),
              ],
            ),
            const SizedBox(height: Space.md),
            Row(
              children: [
                Expanded(
                  child: FilledButton(
                    key: const Key('outcomeDone'),
                    onPressed: () => finish('Done. Off Today.', (r) => callbacksOf(r).done(row.personId, callId: anchor)),
                    child: const Text('Done'),
                  ),
                ),
                if (row.inquiryCallIds.isNotEmpty) ...[
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: OutlinedButton(
                      key: const Key('outcomeNotLead'),
                      onPressed: () =>
                          finish('Marked Not a lead. Off Today.', (r) => callbacksOf(r).notALead(row.personId, callId: anchor)),
                      child: const Text('Not a lead'),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: Space.xs),
            TextButton(
              key: const Key('outcomeSnooze'),
              onPressed: () => finish(
                'Snoozed until tomorrow 10:00',
                (r) => callbacksOf(r).reschedule(row.personId, callId: anchor, dueAtMs: _tomorrowMorning()),
              ),
              child: const Text('Snooze until tomorrow'),
            ),
          ],
        ),
      ),
    );
  }
}

/// One reason, with "Open call line" to the turn it came from and, for a
/// Promise, "Mark done".
class _ReasonLine extends StatelessWidget {
  const _ReasonLine({required this.item, this.onDone});
  final CallbackItem item;
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(_icon(item.kind), size: 16, color: Palette.grey500),
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.reason, style: t.bodyMedium),
                Wrap(
                  spacing: Space.xs,
                  children: [
                    TextButton.icon(
                      key: Key('sourceLine-${item.kind.name}-${item.callId}'),
                      style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: Space.xs)),
                      icon: const Icon(Icons.format_quote_outlined, size: 16),
                      label: Text(item.tStartMs == null ? 'Open call' : 'Open call line'),
                      onPressed: () {
                        Navigator.of(context).pop();
                        context.push(Routes.call(item.callId, atMs: item.tStartMs));
                      },
                    ),
                    if (onDone != null)
                      TextButton(
                        key: Key('promiseDone-${item.promiseId}'),
                        style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: Space.xs)),
                        onPressed: onDone,
                        child: const Text('Mark Promise done'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ Call detail

/// "Call back today" on Call detail: confirm a time and the Person goes on
/// Today with this Call as the reason. Once set, says when, with Change.
class CallBackTodayAction extends ConsumerWidget {
  const CallBackTodayAction({super.key, required this.callId});
  final int callId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repo = ref.watch(memoryRepoProvider);
    final mark = callbacksOf(repo).openOnCall(callId);
    final t = Theme.of(context).textTheme;
    if (mark == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: OutlinedButton.icon(
          key: const Key('callBackToday'),
          icon: const Icon(Icons.phone_callback_outlined),
          label: const Text('Call back today'),
          onPressed: () => _pick(context, ref),
        ),
      );
    }
    return SectionCard(
      key: const Key('callBackSet'),
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
      child: Row(
        children: [
          const Icon(Icons.schedule, size: 18, color: Palette.amber500),
          const SizedBox(width: Space.md),
          Expanded(child: Text('Call back ${_when(mark.dueAt)}', style: t.bodyLarge)),
          TextButton(onPressed: () => _pick(context, ref), child: const Text('Change')),
          TextButton(onPressed: () => context.push(Routes.today), child: const Text('Today')),
          // Optional, one tap: the same time on the phone's calendar.
          IconButton(
            key: const Key('callBackCalendar'),
            tooltip: 'Add call back to calendar',
            icon: const Icon(Icons.event_outlined),
            onPressed: () => addCallbackToCalendar(context, ref, personId: mark.personId, atMs: mark.dueAt),
          ),
        ],
      ),
    );
  }

  Future<void> _pick(BuildContext context, WidgetRef ref) async {
    final time = await showTimePicker(context: context, initialTime: _suggestedTime(), helpText: 'Call back today at');
    if (time == null || !context.mounted) return;
    final due = _todayAt(time);
    final actions = ref.read(memoryActionsProvider);
    final ok = actions.run((r) => callbacksOf(r).schedule(callId, due));
    if (!ok || !context.mounted) return;
    _snack(
      context,
      'Added to Today: call back at ${formatClock(due)}',
      action: SnackBarAction(label: 'Open Today', onPressed: () => context.push(Routes.today)),
    );
  }
}
