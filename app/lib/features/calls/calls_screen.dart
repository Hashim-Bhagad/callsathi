import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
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
import '../../research/research_action.dart' show openResearch;
import '../../ui/format.dart';
import '../../ui/pixel/pixel_morph.dart';
import '../../ui/trust.dart';
import 'needs_you.dart';
import '../today/today_screen.dart' show TodayEntry;
import 'protection_strip.dart';
import 'topics_view.dart';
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

/// Calls by time (the feed, the default) or by topic.
enum CallsView { time, topics }

final _viewProvider = NotifierProvider<_View, CallsView>(_View.new);

class _View extends Notifier<CallsView> {
  @override
  CallsView build() => CallsView.time;
  void set(CallsView v) => state = v;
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
    final view = ref.watch(_viewProvider);
    final byTime = view == CallsView.time;
    final filter = ref.watch(_filterProvider);
    final shown = ref.watch(_shownProvider);
    final repo = ref.watch(memoryRepoProvider);
    final calls = byTime ? repo.calls(filter: filter, limit: shown) : const <CallRow>[];
    final total = byTime ? repo.callCount(filter: filter) : 0;
    final sample = ref.watch(usingSampleProvider);
    final missing = ref.watch(overlayMissingProvider).value ?? const <String>[];
    // Without the overlay, the Caller brief of a call going on (or just
    // ended) shows here instead (story 16). Older calls have their brief on
    // the call and the Person page, so it does not sit on top of the feed.
    final latest = missing.isEmpty ? null : ref.watch(latestBriefProvider);
    final brief = latest != null && _isRecent(latest.$2) ? latest : null;

    return Scaffold(
      appBar: AppBar(
        title: const CallSathiLogo(size: 24, withWordmark: true),
        actions: [
          // Two labelled tools in one menu, so the logo keeps its room at
          // large text sizes. Research is also on Today, beside Ask and
          // behind "Look this up" on a call; Compare also on Call detail.
          PopupMenuButton<String>(
            key: const Key('callsTools'),
            tooltip: 'More',
            onSelected: (v) => switch (v) {
              'compare' => context.push(Routes.pickQuotes()),
              _ => openResearch(context),
            },
            itemBuilder: (_) => const [
              PopupMenuItem(key: Key('compareQuotes'), value: 'compare', child: Text('Compare quotes')),
              PopupMenuItem(key: Key('checkRate'), value: 'research', child: Text('Check a rate')),
            ],
          ),
          const SettingsAction(),
          const SizedBox(width: 4),
        ],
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
                    ProtectionStrip(work: _workLines(ref)),
                    if (sample) const _SampleLine(),
                    const SizedBox(height: Space.sm),
                    if (brief != null) ...[
                      CallerBriefCard(brief: brief.$1, call: brief.$2, missing: missing),
                      const SizedBox(height: 12),
                    ],
                    // Time is the feed as it always was; Topics groups calls
                    // about the same thing.
                    SegmentedButton<CallsView>(
                      key: const Key('callsView'),
                      showSelectedIcon: false,
                      segments: const [
                        ButtonSegment(
                          value: CallsView.time,
                          icon: Icon(Icons.schedule, size: 18),
                          label: Text('Time', key: Key('callsViewTime')),
                        ),
                        ButtonSegment(
                          value: CallsView.topics,
                          icon: Icon(Icons.layers_outlined, size: 18),
                          label: Text('Topics', key: Key('callsViewTopics')),
                        ),
                      ],
                      selected: {view},
                      onSelectionChanged: (s) => ref.read(_viewProvider.notifier).set(s.first),
                    ),
                    const SizedBox(height: Space.md),
                    if (byTime && filter == CallFilter.all) const TodayEntry(),
                    if (byTime && filter == CallFilter.all)
                      NeedsYouCard(
                        onRisky: () => ref.read(_filterProvider.notifier).set(CallFilter.risky),
                        // The Person in the Caller brief is not shown twice.
                        exclude: {if (brief != null) brief.$2.person.id},
                      ),
                    if (byTime)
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
            if (!byTime)
              const TopicsSliver()
            else if (calls.isEmpty)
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

/// A call going on now, or one that ended in the last 15 minutes.
bool _isRecent(CallRow c) {
  if (c.isSample) return false;
  if (c.inProgress) return true;
  final ended = c.startedAt + c.durationS * 1000;
  return appNow().millisecondsSinceEpoch - ended < const Duration(minutes: 15).inMilliseconds;
}

/// Background work the call rows cannot explain, one short line each,
/// under the status strip: calls that wait for the network (or for cloud
/// keys this build lacks), and calls waiting for a newer summary. A call
/// being turned into text or waiting for its recording says so on its own
/// row; calls that need the User are in Needs you.
List<Widget> _workLines(WidgetRef ref) {
  String n(int count, String one, String many) => '$count ${count == 1 ? one : many}';
  // A call still going on has no after-call state yet and is left out.
  final weekAgo = appNow().subtract(const Duration(days: 7)).millisecondsSinceEpoch;
  final f = ref.watch(memoryRepoProvider).feedCounts(riskySinceMs: weekAgo);
  int of(IngestState s) => f.byState[s] ?? 0;
  // Already in words and searchable: only the summary waits for a newer model.
  final reprocess = of(IngestState.needsReprocessing);
  final offline = of(IngestState.queuedOffline);
  return [
    if (offline > 0)
      Text(
        // Without the keys the work waits as if offline; say the real reason.
        ref.watch(cloudKeysProvider)
            ? '${n(offline, 'call waits', 'calls wait')} for the network'
            : '${n(offline, 'call waits', 'calls wait')}: this build has no cloud keys',
      ),
    if (reprocess > 0)
      Text(
        '${n(reprocess, 'call waits', 'calls wait')} for a newer summary. The words are saved.',
        key: const Key('feedReprocess'),
      ),
  ];
}

/// One quiet line while the feed shows the Sample, instead of a banner.
class _SampleLine extends StatelessWidget {
  const _SampleLine();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xs),
      child: Row(
        children: [
          const Tag.sample(),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(
              'Sample calls until your first call.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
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
          : TrustBadge.of(call.trustState, compact: true),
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

  /// The state's words. The digest step reads "Summarizing": the words are
  /// already text by then.
  static String textFor(IngestState s) => s == IngestState.digesting ? 'Summarizing' : s.label;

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
            textFor(state),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
      ],
    );
  }
}
