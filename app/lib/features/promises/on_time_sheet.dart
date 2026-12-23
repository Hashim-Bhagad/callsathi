/// "Did it come on time?": asked once, after the User marks done a dated
/// Promise owed to them that was past its due day. One tap answers it;
/// closing the sheet answers nothing. The answers feed the Person's "Kept 4
/// of the last 5 dates" line.
library;

import 'package:callsathi_core/memory.dart' show daysLate, istDate;
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/providers.dart' show MemoryActions;
import '../../theme/tokens.dart';

/// Shows the sheet over [context] and stores the answer through [actions].
/// Returns once it closes.
Future<void> askOnTime(BuildContext context, MemoryActions actions, {required int promiseId, required int dueAt}) async {
  final answer = await showModalBottomSheet<int>(
    context: context,
    // Over the whole app, clear of the see-through navigation bar.
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => OnTimeSheet(dueAt: dueAt),
  );
  if (answer == null) return;
  actions.run((r) => r.recordPromiseOutcome(promiseId, late: answer));
}

/// Pops with the days late (0: on time), or nothing when dismissed.
class OnTimeSheet extends StatelessWidget {
  const OnTimeSheet({super.key, required this.dueAt});
  final int dueAt;

  Future<void> _pickDay(BuildContext context) async {
    final now = appNow();
    final today = DateTime(now.year, now.month, now.day);
    final d = istDate(dueAt);
    var first = DateTime(d.year, d.month, d.day);
    if (first.isAfter(today)) first = today;
    final day = await showDatePicker(
      context: context,
      initialDate: today,
      firstDate: first,
      lastDate: today,
      helpText: 'It came on',
    );
    if (day == null || !context.mounted) return;
    // Midday, so the day is the same in India whatever the phone's zone.
    Navigator.of(context).pop(daysLate(dueAt, DateTime(day.year, day.month, day.day, 12).millisecondsSinceEpoch));
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final lateNow = daysLate(dueAt, appNow().millisecondsSinceEpoch);
    final days = lateNow == 1 ? '1 day' : '$lateNow days';
    return SafeArea(
      child: SingleChildScrollView(
        key: const Key('onTimeSheet'),
        padding: const EdgeInsets.fromLTRB(Space.gutter, 0, Space.gutter, Space.xl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Did it come on time?', style: t.titleLarge),
            const SizedBox(height: Space.xs),
            Text('It was due $days ago.', style: t.bodyMedium),
            const SizedBox(height: Space.lg),
            OutlinedButton(
              key: const Key('onTimeYes'),
              onPressed: () => Navigator.of(context).pop(0),
              child: const Text('On time'),
            ),
            const SizedBox(height: Space.sm),
            OutlinedButton(
              key: const Key('onTimeToday'),
              onPressed: () => Navigator.of(context).pop(lateNow),
              child: Text('Came today, $days late'),
            ),
            const SizedBox(height: Space.sm),
            TextButton(
              key: const Key('onTimePick'),
              onPressed: () => _pickDay(context),
              child: const Text('Pick the day'),
            ),
          ],
        ),
      ),
    );
  }
}
