/// Settings > Calendar: which calendar CallSathi writes to, and the working
/// hours used for "Free" slot suggestions.
library;

import 'package:callsathi_core/calendar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/platform_api.dart';
import 'calendar_flow.dart';

String _hm(int minutes) => '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

/// "Calendar for CallSathi events". Asks for the calendar permission only
/// when tapped.
class CalendarTargetTile extends ConsumerStatefulWidget {
  const CalendarTargetTile({super.key});

  @override
  ConsumerState<CalendarTargetTile> createState() => _CalendarTargetTileState();
}

class _CalendarTargetTileState extends ConsumerState<CalendarTargetTile> {
  Future<DeviceCalendarInfo?>? _target;

  Future<void> _choose() async {
    final sync = ref.read(calendarSyncProvider);
    final calendar = ref.read(platformApiProvider).calendar;
    final ok = await ensureCalendarAccess(context, calendar);
    if (!mounted) return;
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Allow Calendar to choose one. Until then events open in your calendar app.')),
      );
      return;
    }
    final all = sortCalendars(await calendar.calendars());
    final current = (await sync.targetCalendar())?.id;
    if (!mounted) return;
    if (all.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No calendar on this phone takes new events. Add your Google account in Android settings.'),
        ),
      );
      return;
    }
    final picked = await showDialog<DeviceCalendarInfo>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Calendar for CallSathi events'),
        children: [
          for (final c in all)
            SimpleDialogOption(
              key: ValueKey('calendarOption-${c.id}'),
              onPressed: () => Navigator.pop(ctx, c),
              child: Row(
                children: [
                  Icon(c.id == current ? Icons.radio_button_checked : Icons.radio_button_unchecked, size: 20),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.name),
                        Text(
                          c.isGoogle
                              ? 'Google · ${c.accountName}'
                              : c.isLocal
                              ? 'On this phone only'
                              : c.accountName.isEmpty
                              ? 'Syncs with this account'
                              : '${c.accountName} · Syncs with this account',
                          style: Theme.of(ctx).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (picked == null) return;
    sync.saveSettings(CalendarSettings(calendarId: picked.id, hours: sync.settings.hours));
    setState(() => _target = null);
  }

  @override
  Widget build(BuildContext context) {
    final sync = ref.watch(calendarSyncProvider);
    _target ??= sync.targetCalendar();
    return FutureBuilder<DeviceCalendarInfo?>(
      future: _target,
      builder: (context, snap) {
        final c = snap.data;
        return ListTile(
          key: const Key('calendarTargetTile'),
          leading: const Icon(Icons.event_outlined),
          title: const Text('Calendar for CallSathi events'),
          subtitle: Text(
            c == null
                ? 'Your main Google calendar. Tap to choose.'
                : c.isGoogle
                ? '${c.name}. Syncs to Google Calendar.'
                : c.isLocal
                ? '${c.name}. Stays on this phone.'
                : c.accountName.isEmpty || c.accountName == c.name
                ? '${c.name}. Syncs with this account.'
                : '${c.name} (${c.accountName}). Syncs with this account.',
          ),
          onTap: _choose,
        );
      },
    );
  }
}

/// "Working hours for suggestions": the window Free slots come from.
class WorkHoursTile extends ConsumerStatefulWidget {
  const WorkHoursTile({super.key});

  @override
  ConsumerState<WorkHoursTile> createState() => _WorkHoursTileState();
}

class _WorkHoursTileState extends ConsumerState<WorkHoursTile> {
  Future<void> _edit() async {
    final sync = ref.read(calendarSyncProvider);
    final h = sync.settings.hours;
    final start = await showTimePicker(
      context: context,
      helpText: 'Start of your working day',
      initialTime: TimeOfDay(hour: h.startMinutes ~/ 60, minute: h.startMinutes % 60),
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      helpText: 'End of your working day',
      initialTime: TimeOfDay(hour: h.endMinutes ~/ 60, minute: h.endMinutes % 60),
    );
    if (end == null || !mounted) return;
    final next = h.copyWith(startMinutes: start.hour * 60 + start.minute, endMinutes: end.hour * 60 + end.minute);
    if (!next.isValid) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The end has to be after the start.')));
      return;
    }
    sync.saveSettings(CalendarSettings(calendarId: sync.settings.calendarId, hours: next));
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final h = ref.watch(calendarSyncProvider).settings.hours;
    final sunday = h.workDays.contains(DateTime.sunday);
    return ListTile(
      key: const Key('workHoursTile'),
      leading: const Icon(Icons.schedule_outlined),
      title: const Text('Working hours for suggestions'),
      subtitle: Text(
        '${_hm(h.startMinutes)} to ${_hm(h.endMinutes)}, ${sunday ? 'every day' : 'Monday to Saturday'}. '
        'Free times are picked from these.',
      ),
      onTap: _edit,
    );
  }
}
