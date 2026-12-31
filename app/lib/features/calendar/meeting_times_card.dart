/// "Times said on this call": meeting times heard in the call ("kal 4 baje
/// milte hain", "Tuesday at 11"), each with Free or Busy from the phone's
/// calendar and one tap to add it.
library;

import 'package:callsathi_core/calendar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/providers.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import 'calendar_flow.dart';

/// Upcoming meeting times said in [turns]. Read on the phone only.
List<MeetingTime> upcomingMeetingTimes(Iterable<String> turns, {required int callStartedAt}) {
  final now = appNow().millisecondsSinceEpoch;
  return [
    for (final m in meetingTimesIn(turns, nowMs: callStartedAt))
      if (m.startMs > now) m,
  ];
}

class MeetingTimesCard extends ConsumerWidget {
  const MeetingTimesCard({super.key, required this.callId, required this.times});
  final int callId;
  final List<MeetingTime> times;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionTitle('Times said on this call'),
        SectionCard(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.xs),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, m) in times.indexed) ...[
                if (i > 0) const Divider(height: 1),
                // Its Free or Busy belongs to this time, not to the row's place.
                _MeetingRow(key: ValueKey(m.startMs), callId: callId, time: m),
              ],
            ],
          ),
        ),
        const SizedBox(height: Space.sm),
        Text('Read from the call. Check the time before you add it.', style: t.bodySmall),
      ],
    );
  }
}

class _MeetingRow extends ConsumerStatefulWidget {
  const _MeetingRow({super.key, required this.callId, required this.time});
  final int callId;
  final MeetingTime time;

  @override
  ConsumerState<_MeetingRow> createState() => _MeetingRowState();
}

class _MeetingRowState extends ConsumerState<_MeetingRow> {
  Future<SlotCheck?>? _check;
  int? _rev;

  String get _source => 'meeting:${widget.callId}:${widget.time.startMs}';

  String? get _hint {
    final m = widget.time;
    if (!m.halfGuessed && !m.dayGuessed) return null;
    return "Read from '${m.phrase}'. Check the ${m.dayGuessed ? 'day' : 'time'}.";
  }

  Future<void> _add() async {
    final sync = ref.read(calendarSyncProvider);
    final spec = sync.meetingSpec(callId: widget.callId, time: widget.time);
    if (spec == null) return;
    await addToGoogleCalendar(
      context,
      ref,
      spec: spec,
      hint: _hint,
      write: (c) =>
          sync.addMeeting(callId: widget.callId, time: widget.time, title: c.title, startMs: c.startMs, endMs: c.endMs),
      fallbackDraft: () => openDraftFor(context, ref, spec),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono;
    final rev = ref.watch(memoryRevisionProvider);
    final sync = ref.watch(calendarSyncProvider);
    final m = widget.time;
    if (_check == null || rev != _rev) {
      _rev = rev;
      _check = sync.check(m.startMs, m.endOrDefault, source: _source);
    }
    final added = sync.linkFor(_source) != null;
    final action = added
        ? const Tag('On calendar', icon: Icons.event_available)
        : OutlinedButton(
            key: ValueKey('meetingAdd-${m.startMs}'),
            onPressed: _add,
            child: const Text('Add to calendar'),
          );
    final info = Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(slotRangeLabel(m.startMs, m.endOrDefault), style: mono),
                const SizedBox(height: 2),
                FutureBuilder<SlotCheck?>(
                  future: _check,
                  builder: (context, snap) {
                    final c = snap.data;
                    if (c == null) return Text(_hint ?? 'Said on the call', style: t.bodySmall);
                    return Row(
                      children: [
                        Icon(
                          c.free ? Icons.check_circle_outline : Icons.event_busy_outlined,
                          size: 16,
                          color: c.free ? Palette.mint400 : Palette.grey500,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            c.label,
                            key: ValueKey('meetingFreeBusy-${m.startMs}'),
                            style: t.bodySmall,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ],
            );
    // With large text the button goes under the time, so neither is squeezed.
    final large = largeText(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.md),
      child: large
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [info, const SizedBox(height: Space.sm), action],
            )
          : Row(
              children: [Expanded(child: info), const SizedBox(width: Space.sm), action],
            ),
    );
  }
}
