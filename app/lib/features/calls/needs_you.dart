/// "Needs you": one card at the top of Calls with what the User should act
/// on, most urgent first (review round 2, item 5). It replaces the stacked
/// status card, "Call back first" and the inquiries card. One Person is
/// never shown twice: their most urgent reason wins.
library;

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show InquiryRow, TriageItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart';

/// Why a row is in Needs you, most urgent first.
enum NeedKind {
  /// Calls whose dialer recording the User must pick.
  pickRecording,

  /// A Likely scam call in the last 24 hours.
  likelyScam,

  /// A missed call to return ("Call back first", SPEC story 86).
  callBack,

  /// A Promise the User owes, due today or overdue.
  promiseDue,

  /// New inquiries (or a recent one).
  inquiries,

  /// Calls that did not finish: open to try again.
  failed,

  /// Be careful or Likely scam calls in the last 7 days not already shown.
  risky,
}

/// One row. [personId] is set for rows about one Person (the de-duplication key).
class NeedItem {
  const NeedItem(this.kind, {this.personId, this.callId, this.triage, this.promise, this.call, this.count = 0});
  final NeedKind kind;
  final int? personId;
  final int? callId;
  final TriageItem? triage;
  final PromiseRow? promise;
  final CallRow? call;
  final int count;
}

/// The rows, most urgent first, one per Person: a Person already shown for
/// a more urgent reason (or in [exclude], e.g. the Caller brief above) is
/// left out. The inputs are already read from Memory, so this can be tested
/// on its own.
List<NeedItem> needsYouItems({
  required int pickCount,
  int? firstPick,
  required int failedCount,
  int? firstFailed,
  required int riskyWeek,
  List<CallRow> scamsToday = const [],
  List<TriageItem> callBack = const [],
  List<PromiseRow> due = const [],
  int newInquiries = 0,
  bool recentInquiry = false,
  Set<int> exclude = const {},
}) {
  final seen = {...exclude};
  bool fresh(int personId) => seen.add(personId);
  final scams = [for (final c in scamsToday) if (fresh(c.person.id)) c];
  final callBacks = [for (final t in callBack) if (fresh(t.personId)) t];
  final dues = [for (final p in due) if (fresh(p.personId)) p];
  return [
    if (pickCount > 0) NeedItem(NeedKind.pickRecording, callId: firstPick, count: pickCount),
    for (final c in scams) NeedItem(NeedKind.likelyScam, personId: c.person.id, callId: c.id, call: c),
    for (final t in callBacks) NeedItem(NeedKind.callBack, personId: t.personId, triage: t),
    for (final p in dues) NeedItem(NeedKind.promiseDue, personId: p.personId, promise: p),
    if (newInquiries > 0 || recentInquiry) NeedItem(NeedKind.inquiries, count: newInquiries),
    if (failedCount > 0) NeedItem(NeedKind.failed, callId: firstFailed, count: failedCount),
    // A Likely scam row above already points at them (and the Risky filter
    // is right below the card).
    if (riskyWeek > 0 && scams.isEmpty) NeedItem(NeedKind.risky, count: riskyWeek),
  ];
}

/// Promises the User owes that are due by the end of today (overdue too),
/// soonest first. Possible and unchecked ones are not counted (the
/// Promises screen's rule).
List<PromiseRow> duePromises(List<PromiseRow> open, {DateTime? now}) {
  final n = now ?? appNow();
  final endOfDay = DateTime(n.year, n.month, n.day + 1).millisecondsSinceEpoch;
  final due = [
    for (final p in open)
      if (p.isTask && p.isOpen && p.isFirm && p.taskState != 'done' && p.dueAt != null && p.dueAt! < endOfDay) p,
  ]..sort((a, b) => a.dueAt!.compareTo(b.dueAt!));
  return due;
}

/// The card. [onRisky] shows the Risky filter. [exclude]: People already
/// shown above it.
class NeedsYouCard extends ConsumerStatefulWidget {
  const NeedsYouCard({super.key, required this.onRisky, this.exclude = const {}});
  final VoidCallback onRisky;
  final Set<int> exclude;

  /// Rows shown before "Show more".
  static const shown = 4;

  @override
  ConsumerState<NeedsYouCard> createState() => _NeedsYouCardState();
}

class _NeedsYouCardState extends ConsumerState<NeedsYouCard> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(memoryRepoProvider);
    final now = appNow();
    // Counted over all of Memory, not only the page of the feed on screen.
    final f = repo.feedCounts(riskySinceMs: now.subtract(const Duration(days: 7)).millisecondsSinceEpoch);
    final dayAgo = now.subtract(const Duration(hours: 24)).millisecondsSinceEpoch;
    final inquiries = ref.watch(inquiriesProvider);
    final newInquiries = ref.watch(newInquiryCountProvider);
    final items = needsYouItems(
      pickCount: f.byState[IngestState.needsRecordingPick] ?? 0,
      firstPick: f.firstPick,
      failedCount: f.byState[IngestState.failed] ?? 0,
      firstFailed: f.firstFailed,
      riskyWeek: f.risky,
      scamsToday: [
        for (final c in repo.calls(filter: CallFilter.risky, limit: 5))
          if (c.trustLevel == TrustLevel.likelyScam && !c.inProgress && c.startedAt >= dayAgo) c,
      ],
      callBack: ref.watch(missedTriageProvider).take(3).toList(),
      due: duePromises(ref.watch(openPromisesProvider), now: now),
      newInquiries: newInquiries,
      recentInquiry:
          inquiries.isNotEmpty && now.millisecondsSinceEpoch - inquiries.first.startedAt < const Duration(days: 7).inMilliseconds,
      exclude: widget.exclude,
    );
    if (items.isEmpty) return const SizedBox.shrink();
    final visible = _all ? items : items.take(NeedsYouCard.shown).toList();
    final more = items.length - visible.length;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        key: const Key('needsYou'),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 4),
              child: Semantics(header: true, child: const Eyebrow('Needs you')),
            ),
            for (final (i, it) in visible.indexed) ...[
              if (i > 0) const Divider(height: 1),
              _row(context, it, repo, inquiries),
            ],
            if (more > 0 || _all && items.length > NeedsYouCard.shown) ...[
              const Divider(height: 1),
              TextButton(
                key: const Key('needsYouMore'),
                onPressed: () => setState(() => _all = !_all),
                child: Text(_all ? 'Show less' : 'Show $more more'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _row(BuildContext context, NeedItem it, MemoryRepo repo, List<InquiryRow> inquiries) {
    String n(int count, String one, String many) => '$count ${count == 1 ? one : many}';
    switch (it.kind) {
      case NeedKind.pickRecording:
        return _NeedRow(
          icon: Icons.touch_app_outlined,
          color: Palette.amber500,
          title: '${n(it.count, 'call needs', 'calls need')} you to pick the recording',
          onTap: it.callId == null ? null : () => context.push(Routes.call(it.callId!)),
        );
      case NeedKind.likelyScam:
        final c = it.call!;
        final red = TrustColors.of(context).forLevel(TrustLevel.likelyScam);
        return _NeedRow(
          key: Key('needScam-${c.id}'),
          icon: trustIcon(TrustLevel.likelyScam),
          color: red,
          title: c.person.label,
          subtitle: Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: TrustLevel.likelyScam.label,
                  style: TextStyle(color: red, fontWeight: FontWeight.w500),
                ),
                TextSpan(text: ' · ${formatWhen(c.startedAt)} · Never share an OTP'),
              ],
            ),
          ),
          onTap: () => context.push(Routes.call(c.id)),
        );
      case NeedKind.callBack:
        return _TriageRow(item: it.triage!);
      case NeedKind.promiseDue:
        final p = it.promise!;
        final overdue = p.dueAt! < DateTime(appNow().year, appNow().month, appNow().day).millisecondsSinceEpoch;
        return _NeedRow(
          key: Key('needPromise-${p.id}'),
          icon: Icons.arrow_outward,
          title: repo.person(p.personId)?.label ?? p.personName,
          // When first: a long Promise must not cut it off.
          subtitle: Text('${overdue ? 'Was due ${formatDueDay(p.dueAt!)}' : 'Due today'}: ${p.what}'),
          onTap: () => context.go(Routes.promises),
        );
      case NeedKind.inquiries:
        final title = it.count == 0 ? 'Inquiries' : n(it.count, 'new inquiry', 'new inquiries');
        return _NeedRow(
          key: const Key('newInquiries'),
          icon: Icons.storefront_outlined,
          color: it.count > 0 ? Palette.amber500 : Palette.grey500,
          title: title,
          subtitle: inquiries.isEmpty
              ? null
              : Text(inquiries.first.brief.want.text, maxLines: 1, overflow: TextOverflow.ellipsis),
          onTap: () => context.push(Routes.inquiries),
        );
      case NeedKind.failed:
        return _NeedRow(
          key: const Key('feedFailed'),
          icon: Icons.error_outline,
          title: "${n(it.count, 'call', 'calls')} didn't finish. Open to try again.",
          onTap: it.callId == null ? null : () => context.push(Routes.call(it.callId!)),
        );
      case NeedKind.risky:
        return _NeedRow(
          key: const Key('needRisky'),
          icon: Icons.shield_outlined,
          title: '${n(it.count, 'risky call', 'risky calls')} in the last 7 days',
          onTap: widget.onRisky,
        );
    }
  }
}

/// One row: icon, a title and an optional second line, a chevron when it opens something.
class _NeedRow extends StatelessWidget {
  const _NeedRow({super.key, required this.icon, required this.title, this.subtitle, this.color = Palette.grey500, this.onTap});
  final IconData icon;
  final String title;
  final Widget? subtitle;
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
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: Space.sm),
          child: Row(
            crossAxisAlignment: subtitle == null ? CrossAxisAlignment.center : CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.only(top: subtitle == null ? 0 : 1),
                child: Icon(icon, size: 18, color: color),
              ),
              const SizedBox(width: Space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall),
                    if (subtitle != null) ...[
                      const SizedBox(height: Space.xxs),
                      DefaultTextStyle.merge(style: t.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis, child: subtitle!),
                    ],
                  ],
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

/// One "Call back first" row: TalkBack reads it as one item (name, then why),
/// and the Call button stays its own stop.
class _TriageRow extends ConsumerWidget {
  const _TriageRow({required this.item});
  final TriageItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final it = item;
    final t = Theme.of(context).textTheme;
    final trust = TrustColors.of(context).forLevel(it.trustLevel);
    // Titled like the Call rows below it ("Probably: " on an inferred name),
    // and the number when there is no name to show: you call it back, so you
    // see it.
    final person = ref.watch(memoryRepoProvider).person(it.personId);
    final who = it.displayName ?? formatPhone(it.e164);
    final plain = person?.title ?? (it.role == null || it.role!.isEmpty ? who : '$who, ${it.role}');
    final title = person?.label ?? plain;
    // Risky rows lead with the Trust level in its colour, beside its icon and words.
    final reason = Text.rich(
      TextSpan(
        children: [
          if (it.risky)
            TextSpan(
              text: lastCallWords(it.trustLevel, soft: it.softVoice),
              style: TextStyle(color: trust, fontWeight: FontWeight.w500),
            ),
          if (it.risky) const TextSpan(text: ' · '),
          TextSpan(text: it.reason),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: t.bodySmall,
    );
    final why = lastCallWords(it.trustLevel, soft: it.softVoice);
    final spoken = it.risky ? '$title. ${why.endsWith('.') ? why : '$why.'} ${it.reason}' : '$title. ${it.reason}';
    return Semantics(
      container: true,
      button: true,
      label: spoken,
      child: InkWell(
        key: Key('triage-${it.personId}'),
        onTap: () => context.push(Routes.person(it.personId)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, Space.sm, Space.xs, Space.sm),
            child: Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(
                            it.risky ? lastCallIcon(it.trustLevel, soft: it.softVoice) : Icons.phone_missed_outlined,
                            size: 18,
                            color: it.risky ? trust : Palette.grey500,
                          ),
                        ),
                        const SizedBox(width: Space.md),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall),
                              const SizedBox(height: Space.xxs),
                              reason,
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: Space.xs),
                IconButton(
                  // "Call Probably: Sunita" reads badly; the row above says Probably.
                  tooltip: 'Call $plain',
                  icon: const Icon(Icons.call_outlined),
                  onPressed: () => ref.read(platformApiProvider).dial(it.e164),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
