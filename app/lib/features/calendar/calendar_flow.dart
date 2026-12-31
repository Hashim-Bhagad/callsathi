/// "Add to Google Calendar": the permission the first time, one confirm card
/// (title, time, reminder, free or busy), then a direct write into the
/// phone's calendar, which Google Calendar syncs. Without the permission the
/// calendar app's own prefilled draft opens instead.
library;

import 'package:callsathi_core/calendar.dart';
import 'package:callsathi_core/callsathi_core.dart' show Clock;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/format.dart';

class _AppClock implements Clock {
  const _AppClock();
  @override
  int nowMs() => appNow().millisecondsSinceEpoch;
}

/// Calendar links and settings always live in the User's own Memory, never
/// in the sample.
final calendarSyncProvider = Provider<CalendarSync>(
  (ref) => CalendarSync(
    ref.watch(memoryDatabaseProvider),
    ref.watch(platformApiProvider).calendar,
    clock: const _AppClock(),
  ),
);

const _noCallWords = 'CallSathi adds no call words or quotes.';

/// [calendarNote] for a Google calendar.
const calendarCloudNote = 'This event syncs to your Google account. $_noCallWords';

/// Said once in the confirm card and the bulk list: where the event is kept
/// and what is never in it. Only a Google calendar syncs to Google, and only
/// a LOCAL calendar stays on the phone. With no calendar to write to
/// ([target] is null) the calendar app's draft opens, and the User picks the
/// calendar there.
String calendarNote(DeviceCalendarInfo? target) => target == null
    ? _noCallWords
    : target.isGoogle
    ? calendarCloudNote
    : target.isLocal
    ? 'This event is saved on this phone, not to a Google account. $_noCallWords'
    : 'This event syncs with ${target.accountName.isEmpty ? 'this account' : target.accountName}. $_noCallWords';

/// Said before the calendar app opens with something from the Sample.
const sampleDraftNote =
    'This is a Sample. Your calendar opens with it filled in, and nothing is added unless you save it there.';

/// The reason shown before Android's own permission dialog.
const calendarRationale =
    'CallSathi adds the events you confirm to the calendar on this phone, and Google Calendar syncs them as it always does. '
    'It reads your calendar only to show when you are free. '
    'An event holds the short Promise line, the name and the call date, never the words said on the call.';

/// The calendar permission, asked here the first time it is needed (never
/// in onboarding), after CallSathi's own plain-word reason. False when it
/// is not given, or the phone has no calendar: the caller opens the draft.
Future<bool> ensureCalendarAccess(BuildContext context, DeviceCalendar calendar) async {
  final now = await calendar.access();
  if (now == CalendarAccess.granted) return true;
  if (now == CalendarAccess.unavailable || !context.mounted) return false;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Use your calendar?'),
      content: const Text(calendarRationale),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not now')),
        TextButton(
          key: const Key('calendarAllow'),
          onPressed: () => Navigator.pop(ctx, true),
          child: const Text('Allow'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  return await calendar.requestAccess() == CalendarAccess.granted;
}

/// What the User confirmed on the card.
typedef CalendarChoice = ({String title, int startMs, int endMs});

/// "Thu 17 Dec, 16:00 to 16:30"
String slotRangeLabel(int startMs, int endMs) =>
    '${formatWeekday(startMs)} ${formatDayMonth(startMs)}, ${formatClock(startMs)} to ${formatClock(endMs)}';

/// The confirm card. Null when the User backed out.
Future<CalendarChoice?> showCalendarConfirm(
  BuildContext context, {
  required CalendarSync sync,
  required CalendarEventSpec spec,
  required DeviceCalendarInfo? target,
  String? hint,
}) => showDialog<CalendarChoice>(
  context: context,
  builder: (ctx) => CalendarConfirmDialog(sync: sync, spec: spec, target: target, hint: hint),
);

class CalendarConfirmDialog extends StatefulWidget {
  const CalendarConfirmDialog({super.key, required this.sync, required this.spec, required this.target, this.hint});
  final CalendarSync sync;
  final CalendarEventSpec spec;

  /// The calendar the event goes to ([CalendarSync.targetCalendar]).
  final DeviceCalendarInfo? target;

  /// A line about where the time came from ("Read from 'kal 4 baje'. Check the time.").
  final String? hint;

  @override
  State<CalendarConfirmDialog> createState() => _CalendarConfirmDialogState();
}

class _CalendarConfirmDialogState extends State<CalendarConfirmDialog> {
  late final _title = TextEditingController(text: widget.spec.title);
  late int _start = widget.spec.startMs;
  late final int _length = widget.spec.endMs - widget.spec.startMs;
  int get _end => _start + _length;

  Future<SlotCheck?>? _check;
  Future<List<int>>? _alternatives;

  @override
  void initState() {
    super.initState();
    _recheck();
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _recheck() {
    _check = widget.sync.check(_start, _end);
    _alternatives = _check!.then((c) => c == null || c.free ? const <int>[] : widget.sync.alternatives(_start, _end));
  }

  void _moveTo(int startMs) => setState(() {
    _start = startMs;
    _recheck();
  });

  Future<void> _pickTime() async {
    final s = DateTime.fromMillisecondsSinceEpoch(_start);
    final day = await showDatePicker(
      context: context,
      initialDate: s,
      firstDate: DateTime(s.year - 1),
      lastDate: DateTime(s.year + 2),
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(s));
    if (time == null || !mounted) return;
    _moveTo(DateTime(day.year, day.month, day.day, time.hour, time.minute).millisecondsSinceEpoch);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono;
    final target = widget.target;
    return AlertDialog(
      title: Text(target != null && target.isGoogle ? 'Add to Google Calendar?' : 'Add to your calendar?'),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            key: const Key('calendarTitleField'),
            controller: _title,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Title'),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Icon(Icons.event_outlined, size: 18, color: Palette.grey500),
              const SizedBox(width: 8),
              Expanded(
                child: Text(slotRangeLabel(_start, _end), key: const Key('calendarSlot'), style: mono),
              ),
              TextButton(onPressed: _pickTime, child: const Text('Change')),
            ],
          ),
          if (widget.hint != null) Text(widget.hint!, style: t.bodySmall),
          Row(
            children: [
              const Icon(Icons.notifications_none, size: 18, color: Palette.grey500),
              const SizedBox(width: 8),
              Expanded(child: Text('Reminder ${widget.spec.reminderMinutes ?? 30} min before', style: t.bodyMedium)),
            ],
          ),
          const SizedBox(height: 8),
          FutureBuilder<SlotCheck?>(
            future: _check,
            builder: (context, snap) {
              final c = snap.data;
              if (c == null) return const SizedBox.shrink();
              return Row(
                children: [
                  Icon(
                    c.free ? Icons.check_circle_outline : Icons.event_busy_outlined,
                    size: 18,
                    color: c.free ? Palette.mint400 : Palette.paper,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(c.label, key: const Key('calendarFreeBusy'), style: t.bodyMedium),
                  ),
                ],
              );
            },
          ),
          FutureBuilder<List<int>>(
            future: _alternatives,
            builder: (context, snap) {
              final alts = snap.data ?? const <int>[];
              if (alts.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Free then:', style: t.bodySmall),
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final a in alts)
                          ActionChip(
                            key: ValueKey('calendarAlt-$a'),
                            label: Text(slotLabel(a), style: mono.copyWith(fontSize: 12)),
                            onPressed: () => _moveTo(a),
                          ),
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
          const SizedBox(height: 10),
          if (target != null) Text('Goes to ${target.name}', style: t.bodySmall),
          const SizedBox(height: 4),
          Text(calendarNote(target), style: t.bodySmall),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ListenableBuilder(
          listenable: _title,
          builder: (_, _) => TextButton(
            key: const Key('calendarConfirm'),
            onPressed: _title.text.trim().isEmpty
                ? null
                : () =>
                      Navigator.pop<CalendarChoice>(context, (title: _title.text.trim(), startMs: _start, endMs: _end)),
            child: const Text('Add'),
          ),
        ),
      ],
    );
  }
}

/// The whole "Add to Google Calendar" step for one item.
///
/// [write] puts the confirmed event on the calendar once (a [CalendarSync]
/// add). [fallbackDraft] runs when the calendar cannot be used (no
/// permission, or no calendar provider): the existing flow that opens the
/// calendar app's prefilled draft. Returns what happened, or null when the
/// User backed out.
Future<CalendarAddStatus?> addToGoogleCalendar(
  BuildContext context,
  WidgetRef ref, {
  required CalendarEventSpec spec,
  required Future<CalendarAddResult> Function(CalendarChoice choice) write,
  required Future<void> Function() fallbackDraft,
  String? hint,
  void Function()? onAdded,
}) async {
  final sync = ref.read(calendarSyncProvider);
  final api = ref.read(platformApiProvider);
  // Read before the card: the row that opened it may be gone when it closes.
  final actions = ref.read(memoryActionsProvider);
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (!await ensureCalendarAccess(context, api.calendar)) {
    if (context.mounted) await fallbackDraft();
    return CalendarAddStatus.needsDraft;
  }
  final target = await sync.targetCalendar();
  if (!context.mounted) return null;
  final choice = await showCalendarConfirm(context, sync: sync, spec: spec, target: target, hint: hint);
  if (choice == null) return null;
  final r = await write(choice);
  switch (r.status) {
    case CalendarAddStatus.added:
      onAdded?.call();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(target != null && target.isGoogle ? 'Added to Google Calendar.' : 'Added to your calendar.'),
        ),
      );
    case CalendarAddStatus.alreadyAdded:
      onAdded?.call();
      messenger?.showSnackBar(const SnackBar(content: Text('Already on your calendar.')));
    case CalendarAddStatus.needsDraft:
      final s = r.spec ?? spec;
      final opened = await api.openCalendarDraft(
        title: choice.title,
        start: DateTime.fromMillisecondsSinceEpoch(choice.startMs),
        end: DateTime.fromMillisecondsSinceEpoch(choice.endMs),
        description: s.description,
      );
      if (!opened) messenger?.showSnackBar(const SnackBar(content: Text("Couldn't open your calendar.")));
    case CalendarAddStatus.failed:
      messenger?.showSnackBar(const SnackBar(content: Text("Couldn't add it to your calendar. Try again.")));
  }
  actions.refresh();
  return r.status;
}

/// "Add callback to calendar", for the Today callback list: a 30-minute
/// "Call back Mehta" event at [atMs], once per Person and time. [about] is
/// a short plain line ("about tile rates"), never transcript text. Null when
/// the User backed out or the Person is not in Memory. In the Sample, only the
/// calendar app's draft opens.
Future<CalendarAddStatus?> addCallbackToCalendar(
  BuildContext context,
  WidgetRef ref, {
  required int personId,
  required int atMs,
  String? about,
}) async {
  if (ref.read(usingSampleProvider)) return _sampleCallbackDraft(context, ref, personId: personId, atMs: atMs, about: about);
  final sync = ref.read(calendarSyncProvider);
  final spec = sync.callbackSpec(personId: personId, atMs: atMs, about: about);
  if (spec == null) return null;
  return addToGoogleCalendar(
    context,
    ref,
    spec: spec,
    write: (c) => sync.addCallback(personId: personId, atMs: atMs, about: about, title: c.title, startMs: c.startMs),
    fallbackDraft: () => openDraftFor(context, ref, spec),
  );
}

/// A Sample Person is not in the User's own Memory, and nothing made up is
/// written to their calendar: say so, then open the draft.
Future<CalendarAddStatus?> _sampleCallbackDraft(
  BuildContext context,
  WidgetRef ref, {
  required int personId,
  required int atMs,
  String? about,
}) async {
  final spec = CalendarSync(
    ref.read(memoryRepoProvider).memory,
    ref.read(platformApiProvider).calendar,
    clock: const _AppClock(),
  ).callbackSpec(personId: personId, atMs: atMs, about: about);
  if (spec == null) return null;
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Add to your calendar?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(spec.title, style: Theme.of(ctx).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(slotRangeLabel(spec.startMs, spec.endMs), style: CsType.of(ctx).mono),
          const SizedBox(height: 10),
          const Text(sampleDraftNote),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Open calendar')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return null;
  await openDraftFor(context, ref, spec);
  return CalendarAddStatus.needsDraft;
}

/// The calendar app's own prefilled draft for [spec] (the fallback). Says
/// so when the phone has no calendar app to open it.
Future<void> openDraftFor(BuildContext context, WidgetRef ref, CalendarEventSpec spec) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final opened = await ref
      .read(platformApiProvider)
      .openCalendarDraft(
        title: spec.title,
        start: DateTime.fromMillisecondsSinceEpoch(spec.startMs),
        end: DateTime.fromMillisecondsSinceEpoch(spec.endMs),
        description: spec.description,
      );
  if (!opened) messenger?.showSnackBar(const SnackBar(content: Text("Couldn't open your calendar.")));
}

/// "Suggest a time": three free slots from the calendar and working hours,
/// as one line ready to send ("I'm free Tue 11:00, Tue 16:30 or Wed 10:00.").
/// With [e164] it can go straight to WhatsApp. Only times are shared, never
/// what the User is busy with.
Future<void> suggestTimeFor(BuildContext context, WidgetRef ref, {String? e164}) async {
  final api = ref.read(platformApiProvider);
  final messenger = ScaffoldMessenger.of(context);
  if (!await ensureCalendarAccess(context, api.calendar)) {
    messenger.showSnackBar(const SnackBar(content: Text('Allow Calendar so CallSathi can see when you are free.')));
    return;
  }
  final line = freeTimesLine(await ref.read(calendarSyncProvider).suggestTimes());
  if (!context.mounted) return;
  if (line == null) {
    messenger.showSnackBar(const SnackBar(content: Text('No free time in your working hours this week.')));
    return;
  }
  final send = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Suggest a time'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SelectableText(line, key: const Key('suggestedTimes'), style: Theme.of(ctx).textTheme.bodyLarge),
          const SizedBox(height: 10),
          Text(
            'From your calendar and working hours. Only the times are shared.',
            style: Theme.of(ctx).textTheme.bodySmall,
          ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Copy')),
        if (e164 != null)
          TextButton(
            key: const Key('suggestWhatsApp'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send on WhatsApp'),
          ),
      ],
    ),
  );
  if (send == null) return;
  if (send && e164 != null) {
    if (!await api.openWhatsApp(e164: e164, text: line)) {
      messenger.showSnackBar(const SnackBar(content: Text("Couldn't open WhatsApp.")));
    }
    return;
  }
  await Clipboard.setData(ClipboardData(text: line));
  messenger.showSnackBar(const SnackBar(content: Text('Copied.')));
}
