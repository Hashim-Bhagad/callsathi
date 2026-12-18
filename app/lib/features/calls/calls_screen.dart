import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show TriageItem;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../platform/providers.dart' show widgetRefresherProvider;
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/pixel/pixel_morph.dart';
import '../../ui/trust.dart';
import '../inquiries/inquiries_screen.dart' show NewInquiriesEntry;
import '../shell.dart';
import '../../data/clock.dart';

final _filterProvider = NotifierProvider<_Filter, CallFilter>(_Filter.new);

class _Filter extends Notifier<CallFilter> {
  @override
  CallFilter build() => CallFilter.all;
  void set(CallFilter f) {
    state = f;
    // A new filter starts again at its newest page.
    ref.read(_shownProvider.notifier).reset();
  }
}

/// How many calls the feed shows: one page, plus a page more each time the
/// User taps "Show older calls".
final _shownProvider = NotifierProvider<_Shown, int>(_Shown.new);

class _Shown extends Notifier<int> {
  static const page = 100;
  @override
  int build() => page;
  void more() => state += page;
  void reset() => state = page;
}

/// The permissions the in-call overlay still needs, by name, in the order
/// the User grants them. Empty when it can show.
final overlayMissingProvider = FutureProvider<List<String>>((ref) async {
  final s = await ref.watch(platformApiProvider).permissionStatuses();
  bool ok(PermissionItem p) => s[p] == PermissionStatusView.granted || s[p] == PermissionStatusView.notApplicable;
  return [
    if (!ok(PermissionItem.callScreening)) 'Call screening',
    if (!ok(PermissionItem.overlay)) '"Display over other apps"',
  ];
});

/// Whether the overlay can show during calls; when it can't, the Caller
/// brief appears in the Calls tab instead (user story 16).
final overlayAvailableProvider = FutureProvider<bool>((ref) async => (await ref.watch(overlayMissingProvider.future)).isEmpty);

/// Lets a test open the Calls screen as a fresh app run, so the home-screen
/// widget is filled again.
@visibleForTesting
void resetCallsWidgetFill() => _CallsScreenState._widgetFilled = false;

class CallsScreen extends ConsumerStatefulWidget {
  const CallsScreen({super.key});

  @override
  ConsumerState<CallsScreen> createState() => _CallsScreenState();
}

class _CallsScreenState extends ConsumerState<CallsScreen> {
  /// Once per app run: the home-screen widget gets the counts of real
  /// Memory when the app opens, so a widget placed before anything else
  /// refreshed it shows the real numbers, not zeros. A new User with no
  /// calls (the screens show the sample) still gets 0, 0 and "No open
  /// Promises": the fill reads real Memory, never the sample.
  static bool _widgetFilled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fillWidget());
  }

  void _fillWidget() {
    if (_widgetFilled || !mounted) return;
    final WidgetRefresher widget;
    try {
      widget = ref.read(widgetRefresherProvider);
    } on Object {
      return; // Not wired (tests).
    }
    _widgetFilled = true;
    unawaited(ref.read(realMemoryRepoProvider).refreshWidget(widget).catchError((Object _) {}));
  }

  @override
  Widget build(BuildContext context) {
    final filter = ref.watch(_filterProvider);
    final shown = ref.watch(_shownProvider);
    final repo = ref.watch(memoryRepoProvider);
    final calls = repo.calls(filter: filter, limit: shown);
    final total = repo.callCount(filter: filter);
    final sample = ref.watch(usingSampleProvider);
    final missing = ref.watch(overlayMissingProvider).value ?? const <String>[];
    final brief = missing.isEmpty ? null : ref.watch(latestBriefProvider);

    return Scaffold(
      appBar: AppBar(
        title: const CallSathiLogo(size: 24, withWordmark: true),
        actions: const [SettingsAction(), SizedBox(width: 4)],
      ),
      body: RefreshIndicator(
        color: Palette.amber500,
        backgroundColor: Palette.ink2,
        onRefresh: () async => ref.read(memoryActionsProvider).refresh(),
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              sliver: SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (sample) ...[
                      const InfoBanner(
                        icon: Icons.science_outlined,
                        text: 'Sample calls. Your own calls appear here after your first call.',
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (brief != null) ...[
                      CallerBriefCard(brief: brief.$1, call: brief.$2, missing: missing),
                      const SizedBox(height: 12),
                    ],
                    if (filter == CallFilter.all) ...[const _FeedStatus(), const _CallBackFirst(), const NewInquiriesEntry()],
                    SegmentedButton<CallFilter>(
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(value: CallFilter.all, label: Text('All')),
                        ButtonSegment(value: CallFilter.unsaved, label: Text('Unsaved')),
                        ButtonSegment(value: CallFilter.risky, label: Text('Risky')),
                        ButtonSegment(value: CallFilter.pinned, label: Text('Pinned')),
                      ],
                      selected: {filter},
                      onSelectionChanged: (s) => ref.read(_filterProvider.notifier).set(s.first),
                    ),
                  ],
                ),
              ),
            ),
            if (calls.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                // Clear of the see-through navigation bar under it.
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 96),
                  child: EmptyState(
                  sonar: filter == CallFilter.all,
                  icon: Icons.call_outlined,
                  title: switch (filter) {
                    CallFilter.all => 'No calls yet',
                    CallFilter.unsaved => 'No calls with Unsaved people',
                    CallFilter.risky => 'No risky calls',
                    CallFilter.pinned => 'No pinned calls',
                  },
                  body: switch (filter) {
                    CallFilter.all => 'Your calls show up here a few minutes after they end. Pull down to check again.',
                    CallFilter.pinned => 'Pin a call to keep its audio past 30 days.',
                    CallFilter.risky => 'Calls that get Be careful or Likely scam show up here.',
                    CallFilter.unsaved => null,
                  },
                  action: filter == CallFilter.all
                      ? null
                      : TextButton(
                          onPressed: () => ref.read(_filterProvider.notifier).set(CallFilter.all),
                          child: const Text('Show all calls'),
                        ),
                  ),
                ),
              )
            else ...[
              SliverPadding(
                padding: EdgeInsets.fromLTRB(8, 0, 8, calls.length < total ? 0 : 96),
                sliver: SliverList.separated(
                  itemCount: calls.length,
                  separatorBuilder: (_, _) => const Divider(indent: 16, endIndent: 16),
                  itemBuilder: (_, i) => CallTile(call: calls[i]),
                ),
              ),
              // Older calls a page at a time, so a busy phone's feed stays
              // quick and every call can still be reached.
              if (calls.length < total)
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 112),
                  sliver: SliverToBoxAdapter(
                    child: Column(
                      children: [
                        Text(
                          'Showing the newest ${calls.length} of $total calls',
                          style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          key: const Key('showOlderCalls'),
                          onPressed: () => ref.read(_shownProvider.notifier).more(),
                          icon: const Icon(Icons.expand_more, size: 18),
                          label: const Text('Show older calls'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class CallTile extends StatelessWidget {
  const CallTile({super.key, required this.call, this.showPerson = true});
  final CallRow call;

  /// Off on a Person page, where every row is the same Person: the row then
  /// leads with when it was.
  final bool showPerson;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final p = call.person;
    final dirIcon = switch (call.direction) {
      CallDirection.incoming => Icons.call_received,
      CallDirection.outgoing => Icons.call_made,
      CallDirection.missed => Icons.call_missed,
    };
    final name = p.label;
    final missed = call.direction == CallDirection.missed;
    final dirLabel = switch (call.direction) {
      CallDirection.incoming => 'Incoming call',
      CallDirection.outgoing => 'Outgoing call',
      CallDirection.missed => 'Missed call',
    };
    // A missed call has no audio to process and nothing to check.
    final processing =
        !call.inProgress &&
        call.ingestState != IngestState.indexed &&
        !(missed && call.ingestState == IngestState.metadataOnly);
    final when = call.inProgress
        ? '${formatWhen(call.startedAt)} · On a call now'
        : '${formatWhen(call.startedAt)} · ${missed ? 'Missed' : formatDuration(call.durationS)}';
    return ListTile(
      key: ValueKey('call-${call.id}'),
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      onTap: () => context.push(Routes.call(call.id)),
      title: Row(
        children: [
          if (!showPerson) ...[
            Icon(dirIcon, size: 15, color: Palette.grey500, semanticLabel: dirLabel),
            const SizedBox(width: 6),
          ],
          Flexible(
            child: Text(showPerson ? name : when, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall),
          ),
          if (call.pinned) ...[
            const SizedBox(width: 6),
            const Icon(Icons.push_pin, size: 13, color: Palette.grey500, semanticLabel: 'Pinned'),
          ],
        ],
      ),
      // No subtitle at all when it would be empty, or ListTile keeps two lines' height.
      subtitle: !(showPerson || processing || call.summary.isNotEmpty || call.isSample || call.isReplay)
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Wraps rather than cutting the time when the status needs room.
                  if (showPerson || processing)
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (showPerson)
                          Text.rich(
                            TextSpan(
                              children: [
                                WidgetSpan(
                                  alignment: PlaceholderAlignment.middle,
                                  child: Padding(
                                    padding: const EdgeInsets.only(right: 4),
                                    child: Icon(dirIcon, size: 13, color: Palette.grey500, semanticLabel: dirLabel),
                                  ),
                                ),
                                TextSpan(text: when),
                              ],
                            ),
                            style: mono,
                          ),
                        if (processing) IngestLabel(state: call.ingestState),
                      ],
                    ),
                  if (call.summary.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      call.summary.length > 1 ? call.summary[1] : call.summary.first,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodySmall,
                    ),
                  ],
                  if (call.isSample || call.isReplay) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: [if (call.isReplay) const Tag.replay(), if (call.isSample) const Tag.sample()],
                    ),
                  ],
                ],
              ),
            ),
      trailing: missed
          ? null
          : call.scamSignsUnchecked
          ? const Tag('Scam signs', icon: Icons.warning_amber_rounded, color: Palette.red500)
          : TrustBadge(call.trustLevel, compact: true),
    );
  }
}

/// The precomputed Caller brief, shown in-app when the overlay is not allowed.
class CallerBriefCard extends StatelessWidget {
  const CallerBriefCard({super.key, required this.brief, required this.call, this.missing = const []});
  final CallerBrief brief;
  final CallRow call;

  /// The permissions the overlay still needs, by name (see [overlayMissingProvider]).
  final List<String> missing;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      onTap: () => context.push(Routes.call(call.id)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow(
            'Caller brief',
            trailing: call.isSample || call.isReplay
                ? Wrap(spacing: 6, children: [if (call.isReplay) const Tag.replay(), if (call.isSample) const Tag.sample()])
                : null,
          ),
          const SizedBox(height: 8),
          BriefBody(brief: brief, e164: call.e164),
          const SizedBox(height: 10),
          Text(
            missing.isEmpty
                ? 'Allow Call screening and "Display over other apps" to see this during the call.'
                : 'Allow ${missing.join(' and ')} to see this during the call.',
            style: t.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Title, subtitle, last call, Promises both ways, last amount.
class BriefBody extends StatelessWidget {
  const BriefBody({super.key, required this.brief, this.e164, this.showTitle = true});
  final CallerBrief brief;
  final String? e164;

  /// Off on a Person page, whose header names them and whose call list
  /// already says how often and when ("2 calls, last on 14 Dec").
  final bool showTitle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono;
    // A 6 dp gap above each line, except a first line with nothing above it.
    var gap = showTitle ? 6.0 : 0.0;
    Widget line(IconData i, String s) {
      final top = gap;
      gap = 6;
      return Padding(
        padding: EdgeInsets.only(top: top),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(i, size: 15, color: Palette.grey500),
            const SizedBox(width: 8),
            Expanded(child: Text(s, style: t.bodyMedium)),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (showTitle) Text(brief.title, style: t.titleMedium),
        if (showTitle && brief.kind == BriefKind.newNumber && e164 != null) Text(formatPhone(e164!), style: mono),
        if (showTitle && brief.subtitle != null) Text(brief.subtitle!, style: t.bodySmall),
        if (brief.lastCallLine != null) line(Icons.history, brief.lastCallLine!),
        for (final s in brief.youOwe) line(Icons.arrow_outward, 'You owe: $s'),
        for (final s in brief.owedToYou) line(Icons.south_west, 'Owed to you: $s'),
        if (brief.lastAmountLine != null) line(Icons.currency_rupee, 'Last amount: ${brief.lastAmountLine!}'),
      ],
    );
  }
}

/// The ingest state of one call as icon + words. Amber only when the User
/// has to act (Pick the recording).
class IngestLabel extends StatelessWidget {
  const IngestLabel({super.key, required this.state});
  final IngestState state;

  static IconData iconFor(IngestState s) => switch (s) {
    IngestState.needsRecordingPick => Icons.touch_app_outlined,
    IngestState.queuedOffline => Icons.cloud_off_outlined,
    IngestState.failed => Icons.error_outline,
    IngestState.metadataOnly => Icons.mic_off_outlined,
    IngestState.needsReprocessing => Icons.refresh,
    _ => Icons.hourglass_top,
  };

  /// The state's icon at [size]; while a call is turned into text, the
  /// pixel loader (meter, shield, mark) instead of the hourglass.
  static Widget mark(IngestState s, {bool inProgress = false, double size = 18, Color color = Palette.paper}) {
    if (inProgress) return Icon(Icons.phone_in_talk_outlined, size: size, color: color);
    if (s == IngestState.transcribing || s == IngestState.digesting) {
      return PixelMorph(key: const Key('ingestMorph'), size: size, loop: true);
    }
    return Icon(iconFor(s), size: size, color: color);
  }

  @override
  Widget build(BuildContext context) {
    final color = state == IngestState.needsRecordingPick ? Palette.amber500 : Palette.paper;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(iconFor(state), size: 13, color: color),
        const SizedBox(width: 4),
        Flexible(
          child: Text(
            state.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}

/// One glance at what needs the User and what is still being worked on,
/// above the filters. Each line is a real count from Memory; a line that
/// needs the User opens the call or filter it is about.
class _FeedStatus extends ConsumerWidget {
  const _FeedStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    String n(int count, String one, String many) => '$count ${count == 1 ? one : many}';
    // Counted over all of Memory, not only the page of the feed on screen. A
    // call still going on has no after-call state yet and is left out.
    final weekAgo = appNow().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
    final f = ref.watch(memoryRepoProvider).feedCounts(riskySinceMs: weekAgo);
    int of(IngestState s) => f.byState[s] ?? 0;
    final pick = of(IngestState.needsRecordingPick);
    // Waiting for the dialer's recording is not yet "turning into text".
    final waiting = of(IngestState.awaitingRecording);
    final busy = of(IngestState.transcribing) + of(IngestState.digesting);
    // Already in words and searchable: only the summary waits for a newer model.
    final reprocess = of(IngestState.needsReprocessing);
    final offline = of(IngestState.queuedOffline);
    // A failed call is not tried again on its own: the User opens it and taps
    // Try again, so the row opens the newest one.
    final failed = of(IngestState.failed);

    final rows = <Widget>[
      if (pick > 0)
        _StatusRow(
          icon: Icons.touch_app_outlined,
          color: Palette.amber500,
          text: '${n(pick, 'call needs', 'calls need')} you to pick the recording',
          onTap: f.firstPick == null ? null : () => context.push(Routes.call(f.firstPick!)),
        ),
      if (f.risky > 0)
        _StatusRow(
          icon: Icons.shield_outlined,
          text: '${n(f.risky, 'risky call', 'risky calls')} in the last 7 days',
          onTap: () => ref.read(_filterProvider.notifier).set(CallFilter.risky),
        ),
      if (failed > 0)
        _StatusRow(
          key: const Key('feedFailed'),
          icon: Icons.error_outline,
          text: "${n(failed, 'call', 'calls')} didn't finish. Open to try again.",
          onTap: f.firstFailed == null ? null : () => context.push(Routes.call(f.firstFailed!)),
        ),
      if (busy > 0)
        _StatusRow(icon: Icons.hourglass_top, text: '${n(busy, 'call is', 'calls are')} still being turned into text'),
      if (reprocess > 0)
        _StatusRow(
          key: const Key('feedReprocess'),
          icon: Icons.refresh,
          text: '${n(reprocess, 'call waits', 'calls wait')} for a newer summary. The words are saved.',
        ),
      if (waiting > 0)
        _StatusRow(
          icon: Icons.hourglass_top,
          text: '${n(waiting, 'call waits', 'calls wait')} for the dialer recording',
        ),
      if (offline > 0)
        _StatusRow(
          icon: Icons.cloud_off_outlined,
          // Without the keys the work waits as if offline; say the real reason.
          text: ref.watch(cloudKeysProvider)
              ? '${n(offline, 'call waits', 'calls wait')} for the network'
              : '${n(offline, 'call waits', 'calls wait')}: this build has no cloud keys',
        ),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            for (final (i, r) in rows.indexed) ...[if (i > 0) const Divider(height: 1), r],
          ],
        ),
      ),
    );
  }
}

/// Missed calls ranked by what is pending with each Person, not by time
/// (SPEC story 86). Risky callers are never ranked up: they come last, flagged.
class _CallBackFirst extends ConsumerWidget {
  const _CallBackFirst();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(missedTriageProvider).take(3).toList();
    if (items.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: const Eyebrow('Call back first')),
          const SizedBox(height: Space.sm),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, it) in items.indexed) ...[if (i > 0) const Divider(height: 1), _TriageRow(item: it)],
              ],
            ),
          ),
        ],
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
              text: '${it.trustLevel.label} on the last call',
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
    final spoken = it.risky ? '$title. ${it.trustLevel.label} on the last call. ${it.reason}' : '$title. ${it.reason}';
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
                            it.risky ? trustIcon(it.trustLevel) : Icons.phone_missed_outlined,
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

class _StatusRow extends StatelessWidget {
  const _StatusRow({super.key, required this.icon, required this.text, this.color = Palette.grey500, this.onTap});
  final IconData icon;
  final String text;
  final Color color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(icon, size: 18, color: color),
              const SizedBox(width: 12),
              Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
              if (onTap != null) const Icon(Icons.chevron_right, size: 18, color: Palette.grey500),
            ],
          ),
        ),
      ),
    );
  }
}
