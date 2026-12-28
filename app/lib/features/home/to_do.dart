/// The To do list: one list of what the User should act on, most urgent
/// first. The top of it is on Home, all of it on the To do page. Each Person
/// is on it once, with every reason they are there (missed call, Promise
/// due, New inquiry, call back time). New terms from a message have their own
/// row: they need a decision, not a call back.
library;

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/chat.dart' show MovedPromise, NewTerms;
import 'package:callsathi_core/memory.dart' show CallbackRow;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/chats.dart';
import '../../data/clock.dart';
import '../../data/memory_repo.dart' show CallFilter;
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart';
import '../calls/calls_screen.dart' show CallsShow, callsShowProvider;
import '../chats/chat_cards.dart' show sourceIcon, termsLabel;
import '../today/today_screen.dart' show TodayRowTile, todayCallbacksProvider;

/// Why a row is on the list, most urgent first.
enum ToDoKind {
  /// Calls whose dialer recording the User must pick.
  pickRecording,

  /// A Likely scam call in the last 24 hours.
  likelyScam,

  /// A message states New terms: the User settles it.
  newTerms,

  /// A Person to call back or to keep a Promise to today.
  person,

  /// The other side moved a Promise in a message in the last 24 hours.
  moved,

  /// Calls that did not finish: open to try again.
  failed,

  /// Be careful or Likely scam calls in the last 7 days not already shown.
  risky,
}

/// One row. [personId] is set for rows about one Person.
class ToDoItem {
  const ToDoItem(this.kind, {this.personId, this.callId, this.row, this.call, this.chat, this.count = 0});
  final ToDoKind kind;
  final int? personId;
  final int? callId;
  final CallbackRow? row;
  final CallRow? call;

  /// The message of [ToDoKind.newTerms] (what it states), or the Promise of
  /// [ToDoKind.moved] (its terms now).
  final MovedPromise? chat;
  final int count;
}

/// The rows, most urgent first, one per Person: a Person with a Likely scam
/// call today is shown for that only. The inputs are already read from
/// Memory, so this can be tested on its own.
List<ToDoItem> toDoItems({
  required int pickCount,
  int? firstPick,
  required int failedCount,
  int? firstFailed,
  required int riskyWeek,
  List<CallRow> scamsToday = const [],
  List<CallbackRow> today = const [],
  List<NewTerms> newTerms = const [],
  List<MovedPromise> moved = const [],
}) {
  final seen = <int>{}, asked = <int>{};
  final scams = [
    for (final c in scamsToday)
      if (seen.add(c.person.id)) c,
  ];
  return [
    if (pickCount > 0) ToDoItem(ToDoKind.pickRecording, callId: firstPick, count: pickCount),
    for (final c in scams) ToDoItem(ToDoKind.likelyScam, personId: c.person.id, callId: c.id, call: c),
    // One row per writer: their page has the rest.
    for (final t in newTerms)
      if (!seen.contains(t.fact.personId) && asked.add(t.fact.chatPersonId))
        ToDoItem(
          ToDoKind.newTerms,
          personId: t.fact.personId,
          chat: (fact: t.fact, deal: t.deal, what: t.what, amountPaise: t.fact.amountPaise, dueAt: t.fact.dueAt),
        ),
    for (final r in today)
      if (seen.add(r.personId)) ToDoItem(ToDoKind.person, personId: r.personId, row: r),
    for (final p in moved)
      if (!seen.contains(p.fact.personId) && asked.add(p.fact.chatPersonId)) ToDoItem(ToDoKind.moved, personId: p.fact.personId, chat: p),
    if (failedCount > 0) ToDoItem(ToDoKind.failed, callId: firstFailed, count: failedCount),
    // A Likely scam row above already points at them.
    if (riskyWeek > 0 && scams.isEmpty) ToDoItem(ToDoKind.risky, count: riskyWeek),
  ];
}

/// What is on the list now. Home, the To do page and the count on the Home
/// tab all read this one.
final toDoProvider = Provider<List<ToDoItem>>((ref) {
  final repo = ref.watch(memoryRepoProvider);
  final now = appNow();
  // Counted over all of Memory, not only the page of the feed on screen.
  final f = repo.feedCounts(riskySinceMs: now.subtract(const Duration(days: 7)).millisecondsSinceEpoch);
  // The sample has no messages of its own.
  final sample = ref.watch(usingSampleProvider);
  final dayAgo = now.subtract(const Duration(hours: 24)).millisecondsSinceEpoch;
  return toDoItems(
    pickCount: f.byState[IngestState.needsRecordingPick] ?? 0,
    firstPick: f.firstPick,
    failedCount: f.byState[IngestState.failed] ?? 0,
    firstFailed: f.firstFailed,
    riskyWeek: f.risky,
    scamsToday: [
      for (final c in repo.calls(filter: CallFilter.risky, limit: 5))
        if (c.trustLevel == TrustLevel.likelyScam && !c.inProgress && c.startedAt >= dayAgo) c,
    ],
    today: ref.watch(todayCallbacksProvider),
    newTerms: sample ? const [] : [for (final t in ref.watch(newTermsProvider)) if (!t.fact.byUser) t],
    moved: sample ? const [] : ref.watch(movedPromisesProvider),
  );
});

/// [items] as rows in one card.
class ToDoCard extends StatelessWidget {
  const ToDoCard({super.key, required this.items});
  final List<ToDoItem> items;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, it) in items.indexed) ...[if (i > 0) const Divider(height: 1), _ToDoRow(item: it)],
      ],
    ),
  );
}

class _ToDoRow extends ConsumerWidget {
  const _ToDoRow({required this.item});
  final ToDoItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final it = item;
    String n(String one, String many) => '${it.count} ${it.count == 1 ? one : many}';
    final open = it.callId == null ? null : () => context.push(Routes.call(it.callId!));
    switch (it.kind) {
      case ToDoKind.pickRecording:
        return _PlainRow(
          key: const Key('toDoPick'),
          icon: Icons.touch_app_outlined,
          color: Palette.amber500,
          title: '${n('call needs', 'calls need')} you to pick the recording',
          onTap: open,
        );
      case ToDoKind.likelyScam:
        final c = it.call!;
        final red = TrustColors.of(context).forLevel(TrustLevel.likelyScam);
        return EntryRow(
          key: Key('toDoScam-${c.id}'),
          leading: PersonAvatar(person: c.person, badge: trustIcon(TrustLevel.likelyScam), badgeColor: red),
          title: c.person.label,
          time: formatClock(c.startedAt),
          line: TextSpan(
            children: [
              TextSpan(
                text: TrustLevel.likelyScam.label,
                style: TextStyle(color: red, fontWeight: FontWeight.w500),
              ),
              const TextSpan(text: ' · Never share an OTP'),
            ],
          ),
          lineMaxLines: 2,
          onTap: open,
        );
      case ToDoKind.person:
        return TodayRowTile(row: it.row!);
      case ToDoKind.newTerms || ToDoKind.moved:
        final p = it.chat!;
        final person = it.personId == null ? null : ref.watch(memoryRepoProvider).person(it.personId!);
        final terms = termsLabel(p.amountPaise, p.dueAt);
        final asks = it.kind == ToDoKind.newTerms;
        final icon = sourceIcon(p.fact.app);
        return EntryRow(
          key: Key('toDo${asks ? 'Terms' : 'Moved'}-${p.fact.id}'),
          leading: person == null
              ? SizedBox(width: 40, child: Icon(icon, size: 20, color: Palette.amber500))
              : PersonAvatar(person: person, badge: icon, badgeColor: Palette.amber500),
          title: person?.label ?? p.fact.personName,
          time: _when(p.fact.sentAt),
          line: TextSpan(
            children: [
              TextSpan(
                text: asks ? 'New terms on ${p.fact.app.label}' : 'Moved on ${p.fact.app.label}',
                style: const TextStyle(color: Palette.amber500, fontWeight: FontWeight.w500),
              ),
              TextSpan(text: ' · ${p.what}${terms.isEmpty ? '' : ', $terms'}'),
            ],
          ),
          lineMaxLines: 2,
          onTap: () => context.push(it.personId == null ? Routes.promises : Routes.person(it.personId!)),
        );
      case ToDoKind.failed:
        return _PlainRow(
          key: const Key('toDoFailed'),
          icon: Icons.error_outline,
          title: "${n('call', 'calls')} didn't finish. Open to try again.",
          onTap: open,
        );
      case ToDoKind.risky:
        return _PlainRow(
          key: const Key('toDoRisky'),
          icon: Icons.shield_outlined,
          title: '${n('risky call', 'risky calls')} in the last 7 days',
          onTap: () {
            ref.read(callsShowProvider.notifier).set(CallsShow.risky);
            context.go(Routes.calls);
          },
        );
    }
  }
}

/// "16:05" today, else "17 Dec".
String _when(int ms) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms), n = appNow();
  return d.year == n.year && d.month == n.month && d.day == n.day ? formatClock(ms) : formatDayMonth(ms);
}

/// An icon and one line about several calls; a chevron when it opens something.
class _PlainRow extends StatelessWidget {
  const _PlainRow({super.key, required this.icon, required this.title, this.color = Palette.grey500, this.onTap});
  final IconData icon;
  final String title;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
          child: Row(
            children: [
              // In the middle of where the other rows have their picture.
              SizedBox(width: 40, child: Icon(icon, size: 20, color: color)),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [Text(title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleSmall)],
                ),
              ),
              if (onTap != null) const Icon(Icons.chevron_right, size: 18, color: Palette.grey500),
            ],
          ),
        ),
      ),
    );
  }
}
