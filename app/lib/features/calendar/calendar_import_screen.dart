/// "Add upcoming to Google Calendar": every dated open Promise and Task not
/// on the calendar yet, with tick boxes, added in one go (once each).
library;

import 'package:callsathi_core/calendar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import 'calendar_flow.dart';

class CalendarImportScreen extends ConsumerStatefulWidget {
  const CalendarImportScreen({super.key, required this.target});

  /// The calendar the events go to ([CalendarSync.targetCalendar]).
  final DeviceCalendarInfo target;

  @override
  ConsumerState<CalendarImportScreen> createState() => _CalendarImportScreenState();
}

class _CalendarImportScreenState extends ConsumerState<CalendarImportScreen> {
  late List<CalendarCandidate> _items;
  late Set<int> _picked;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final sync = ref.read(calendarSyncProvider);
    final now = sync.clock.nowMs();
    _items = sync.upcoming();
    _picked = {
      for (final c in _items)
        if (c.spec.startMs > now) c.promiseId,
    };
  }

  Future<void> _add() async {
    setState(() => _busy = true);
    final sync = ref.read(calendarSyncProvider);
    final ids = [
      for (final c in _items)
        if (_picked.contains(c.promiseId)) c.promiseId,
    ];
    final r = await sync.addAll(ids);
    ref.read(memoryActionsProvider).refresh();
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    final text = r.stoppedBy == CalendarAddStatus.needsDraft
        ? 'Allow Calendar in Settings to add them. You can still add each one from its Promise.'
        : 'Added ${r.added} to ${widget.target.isGoogle ? 'Google Calendar' : 'your calendar'}.';
    messenger.showSnackBar(SnackBar(content: Text(text)));
    Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    return Scaffold(
      appBar: AppBar(title: Text(widget.target.isGoogle ? 'Add to Google Calendar' : 'Add to your calendar')),
      body: _items.isEmpty
          ? const EmptyState(
              icon: Icons.event_available,
              title: 'Nothing left to add',
              body: 'Every dated Promise and Task is on your calendar already.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 100),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Dated Promises and Tasks not on your calendar yet. Each is added once.',
                        style: t.bodyMedium,
                      ),
                      const SizedBox(height: 4),
                      Text('Goes to ${widget.target.name}', style: t.bodySmall),
                      Text(calendarNote(widget.target), style: t.bodySmall),
                    ],
                  ),
                ),
                for (final c in _items)
                  CheckboxListTile(
                    key: ValueKey('import-${c.promiseId}'),
                    value: _picked.contains(c.promiseId),
                    onChanged: _busy
                        ? null
                        : (v) => setState(() => v == true ? _picked.add(c.promiseId) : _picked.remove(c.promiseId)),
                    title: Text(c.spec.title),
                    subtitle: Text(
                      '${slotRangeLabel(c.spec.startMs, c.spec.endMs)} · ${c.userOwes ? 'You owe' : 'Owed to you'}',
                      style: mono,
                    ),
                  ),
              ],
            ),
      bottomNavigationBar: _items.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: PrimaryAction(
                  key: const Key('importAdd'),
                  label: _picked.length == 1 ? 'Add 1 to calendar' : 'Add ${_picked.length} to calendar',
                  icon: Icons.event_available,
                  busy: _busy,
                  onPressed: _picked.isEmpty ? null : _add,
                ),
              ),
            ),
    );
  }
}

/// Opens [CalendarImportScreen] after the calendar permission (asked here
/// the first time). Without it, says how to add them one by one. With it
/// but no calendar that takes events, says that instead.
Future<void> openCalendarImport(BuildContext context, WidgetRef ref) async {
  final sync = ref.read(calendarSyncProvider);
  final ok = await ensureCalendarAccess(context, ref.read(platformApiProvider).calendar);
  if (!context.mounted) return;
  if (!ok) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Allow Calendar to add them all at once. You can still add each one from its Promise.'),
      ),
    );
    return;
  }
  final target = await sync.targetCalendar();
  if (!context.mounted) return;
  if (target == null) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('No calendar on this phone takes new events. Add your Google account in Android settings.'),
      ),
    );
    return;
  }
  if (await sync.dropMissing() > 0) ref.read(memoryActionsProvider).refresh();
  if (!context.mounted) return;
  // An old "Added" note would sit over the Add button.
  ScaffoldMessenger.of(context).removeCurrentSnackBar();
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => CalendarImportScreen(target: target)));
}

/// On the Promises screen, only when there is something to do: "Add upcoming
/// to Google Calendar (3)", and events whose Promise was closed ("Done.
/// Remove it from your calendar?"). Reads the User's own Memory only.
class CalendarPromisesStrip extends ConsumerStatefulWidget {
  const CalendarPromisesStrip({super.key});

  @override
  ConsumerState<CalendarPromisesStrip> createState() => _CalendarPromisesStripState();
}

class _CalendarPromisesStripState extends ConsumerState<CalendarPromisesStrip> {
  int? _rev;
  Future<List<CalendarChange>>? _changes;

  Future<void> _act(CalendarChange c, {required bool remove}) async {
    final sync = ref.read(calendarSyncProvider);
    final messenger = ScaffoldMessenger.of(context);
    if (remove) {
      final ok = await sync.remove(c.link.source);
      messenger.showSnackBar(
        SnackBar(content: Text(ok ? 'Removed from your calendar.' : "Couldn't remove it. Allow Calendar in Settings.")),
      );
    } else {
      sync.keep(c.link.source);
    }
    ref.read(memoryActionsProvider).refresh();
  }

  @override
  Widget build(BuildContext context) {
    final rev = ref.watch(memoryRevisionProvider);
    final sync = ref.watch(calendarSyncProvider);
    if (rev != _rev || _changes == null) {
      _rev = rev;
      _changes = sync.changes();
    }
    final upcoming = sync.upcoming().length;
    final t = Theme.of(context).textTheme;
    return FutureBuilder<List<CalendarChange>>(
      future: _changes,
      builder: (context, snap) {
        final closed = [
          for (final c in snap.data ?? const <CalendarChange>[])
            if (c.kind == CalendarChangeKind.closed) c,
        ];
        if (upcoming == 0 && closed.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (upcoming > 0)
                OutlinedButton.icon(
                  key: const Key('addUpcomingToCalendar'),
                  onPressed: () => openCalendarImport(context, ref),
                  icon: const Icon(Icons.event_available, size: 18),
                  label: Text('Add upcoming to Google Calendar ($upcoming)'),
                ),
              for (final c in closed)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    children: [
                      Text(
                        '${c.status == 'done' ? 'Done' : 'Not agreed'}: ${c.link.title}. Remove it from your calendar?',
                        style: t.bodySmall,
                      ),
                      TextButton(onPressed: () => _act(c, remove: true), child: const Text('Remove')),
                      TextButton(
                        style: TextButton.styleFrom(foregroundColor: Palette.grey500),
                        onPressed: () => _act(c, remove: false),
                        child: const Text('Keep'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
