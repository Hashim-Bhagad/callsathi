import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/memory_repo.dart' show CallFilter;
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/call_button.dart';
import '../../ui/format.dart';
import '../../ui/pixel/pixel_morph.dart';
import '../../ui/trust.dart';
import 'topics_view.dart';
import '../shell.dart';

/// What the Calls tab lists: one row of choices, All first.
enum CallsShow {
  all('All', CallFilter.all),
  topics('Topics', null),
  risky('Risky', CallFilter.risky),
  unsaved('Unsaved', CallFilter.unsaved),
  pinned('Pinned', CallFilter.pinned);

  const CallsShow(this.label, this.filter);
  final String label;

  /// Null for Topics, which groups calls instead of listing them.
  final CallFilter? filter;
}

final callsShowProvider = NotifierProvider<CallsShowNotifier, CallsShow>(CallsShowNotifier.new);

class CallsShowNotifier extends Notifier<CallsShow> {
  @override
  CallsShow build() => CallsShow.all;
  void set(CallsShow v) {
    state = v;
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
/// brief appears on Home instead (user story 16).
final overlayAvailableProvider = FutureProvider<bool>(
  (ref) async => (await ref.watch(overlayMissingProvider.future)).isEmpty,
);

class CallsScreen extends ConsumerStatefulWidget {
  const CallsScreen({super.key});

  @override
  ConsumerState<CallsScreen> createState() => _CallsScreenState();
}

class _CallsScreenState extends ConsumerState<CallsScreen> {
  final _search = TextEditingController();
  String _query = '';
  Timer? _typing;

  @override
  void dispose() {
    _typing?.cancel();
    _search.dispose();
    super.dispose();
  }

  /// Searches once typing pauses, not on every key.
  void _typed(String v) {
    _typing?.cancel();
    _typing = Timer(const Duration(milliseconds: 200), () => _find(v));
  }

  void _find(String v) {
    _typing?.cancel();
    if (!mounted || v.trim() == _query) return;
    ref.read(_shownProvider.notifier).reset();
    setState(() => _query = v.trim());
  }

  void _clear() {
    _search.clear();
    _find('');
  }

  @override
  Widget build(BuildContext context) {
    final show = ref.watch(callsShowProvider);
    final searching = _query.isNotEmpty;
    // A search looks through every call, whatever is picked below it.
    final filter = searching ? CallFilter.all : show.filter;
    final shown = ref.watch(_shownProvider);
    final repo = ref.watch(memoryRepoProvider);
    final calls = filter == null ? const <CallRow>[] : repo.calls(filter: filter, query: _query, limit: shown);
    final total = filter == null ? 0 : repo.callCount(filter: filter, query: _query);

    final sample = ref.watch(usingSampleProvider);
    return SampleScope(
      labelled: sample,
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: Space.lg,
          title: ScreenTitle('Calls', sample: sample),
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
                      SearchBar(
                        key: const Key('callsSearch'),
                        controller: _search,
                        hintText: 'Name, number or what was said',
                        leading: const Icon(Icons.search, color: Palette.grey500),
                        trailing: [
                          ListenableBuilder(
                            listenable: _search,
                            builder: (_, _) => _search.text.isEmpty
                                ? const SizedBox.shrink()
                                : IconButton(tooltip: 'Clear', icon: const Icon(Icons.close), onPressed: _clear),
                          ),
                        ],
                        onChanged: _typed,
                        onSubmitted: _find,
                      ),
                      const SizedBox(height: Space.sm),
                      if (!searching)
                        // One line that slides, so large text never makes it two.
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          clipBehavior: Clip.none,
                          child: Row(
                            children: [
                              for (final v in CallsShow.values)
                                Padding(
                                  padding: const EdgeInsets.only(right: Space.sm),
                                  child: ChoiceChip(
                                    key: Key('callsShow-${v.name}'),
                                    label: Text(v.label),
                                    showCheckmark: false,
                                    selected: v == show,
                                    onSelected: (_) => ref.read(callsShowProvider.notifier).set(v),
                                  ),
                                ),
                            ],
                          ),
                        )
                      else
                        Text(
                          total == 1 ? '1 call' : '$total calls',
                          key: const Key('callsFound'),
                          style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500),
                        ),
                      // Topics find quotes for the same thing; this picks the
                      // calls by hand.
                      if (filter == null)
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            key: const Key('compareQuotes'),
                            style: TextButton.styleFrom(padding: const EdgeInsets.only(right: Space.sm)),
                            onPressed: () => context.push(Routes.pickQuotes()),
                            icon: const Icon(Icons.compare_arrows, size: 18),
                            label: const Text('Compare quotes from any calls'),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (filter == null)
                const TopicsSliver()
              else if (calls.isEmpty && searching)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 96),
                    child: EmptyState(
                      icon: Icons.search_off,
                      title: 'No call matches "$_query"',
                      body: 'Try one word, or ask a question in Ask.',
                    ),
                  ),
                )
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
                        CallFilter.all =>
                          'Your calls show up here a few minutes after they end. Pull down to check again.',
                        CallFilter.pinned => 'Pin a call to keep its audio past 30 days.',
                        CallFilter.risky => 'Calls that get Be careful or Likely scam show up here.',
                        CallFilter.unsaved => null,
                      },
                      action: filter == CallFilter.all
                          ? null
                          : TextButton(
                              onPressed: () => ref.read(callsShowProvider.notifier).set(CallsShow.all),
                              child: const Text('Show all calls'),
                            ),
                    ),
                  ),
                )
              else ...[
                // One group a day; its heading stays at the top while its calls
                // scroll, so a row only has to say the time.
                for (final day in _byDay(calls))
                  SliverMainAxisGroup(
                    slivers: [
                      PinnedHeaderSliver(child: _DayHeading(day.heading)),
                      SliverList.builder(
                        itemCount: day.calls.length,
                        itemBuilder: (_, i) => CallTile(call: day.calls[i]),
                      ),
                    ],
                  ),
                if (calls.length >= total) const SliverPadding(padding: EdgeInsets.only(bottom: 96)),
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
      ),
    );
  }
}

/// [calls] (newest first) split into days.
List<({String heading, List<CallRow> calls})> _byDay(List<CallRow> calls) {
  final days = <({String heading, List<CallRow> calls})>[];
  for (final c in calls) {
    final heading = formatDayHeading(c.startedAt);
    if (days.isEmpty || days.last.heading != heading) days.add((heading: heading, calls: []));
    days.last.calls.add(c);
  }
  return days;
}

class _DayHeading extends StatelessWidget {
  const _DayHeading(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Palette.ink0,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.xs),
      child: Semantics(
        header: true,
        child: Text(text, style: Theme.of(context).textTheme.titleSmall?.copyWith(color: Palette.grey500)),
      ),
    ),
  );
}

/// One quiet line while the feed shows the Sample, instead of a banner.
class SampleLine extends StatelessWidget {
  const SampleLine({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xs),
      child: Row(
        children: [
          // Said here for the whole screen, so always shown.
          const Tag('Sample'),
          const SizedBox(width: Space.sm),
          Expanded(child: Text('Sample calls until your first call.', style: Theme.of(context).textTheme.bodySmall)),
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
    final length = call.inProgress
        ? 'On a call now'
        : missed
        ? 'Missed'
        : formatDuration(call.durationS);
    final risky = isRisky(call.trustLevel) || call.scamSignsUnchecked;
    // The line that says the most: the summary's first real point.
    final said = call.summary.isEmpty ? null : call.summary[call.summary.length > 1 ? 1 : 0];
    final marks = [if (call.isReplay) const Tag.replay(), if (call.isSample) const Tag.sample()];
    // Loud for a warning, quiet words for everything else.
    final Widget? trust = missed
        ? null
        : call.scamSignsUnchecked
        ? const Tag('Scam signs', icon: Icons.warning_amber_rounded, color: Palette.red500)
        : risky
        ? TrustBadge.of(call.trustState, compact: true)
        : QuietTrust(call.trustState);
    final meta = Wrap(
      spacing: 10,
      runSpacing: Space.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showPerson) ...[
              Icon(dirIcon, size: 14, color: missed ? Palette.paper : Palette.grey500, semanticLabel: dirLabel),
              const SizedBox(width: Space.xs),
            ],
            Flexible(
              child: Text(
                length,
                style: missed || call.inProgress ? t.bodySmall?.copyWith(color: Palette.paper) : mono,
              ),
            ),
          ],
        ),
        ?trust,
        if (processing) IngestLabel(state: call.ingestState),
        ...marks,
      ],
    );
    final pin = call.pinned
        ? const Icon(Icons.push_pin, size: 13, color: Palette.grey500, semanticLabel: 'Pinned')
        : null;
    return EntryRow(
      key: ValueKey('call-${call.id}'),
      onTap: () => context.push(Routes.call(call.id)),
      leading: showPerson
          ? PersonAvatar(person: p)
          : Icon(dirIcon, size: 18, color: Palette.grey500, semanticLabel: dirLabel),
      title: showPerson ? p.label : formatWhen(call.startedAt),
      titleMark: pin,
      time: showPerson ? formatClock(call.startedAt) : null,
      line: said == null ? null : TextSpan(text: said),
      meta: meta,
      action: missed && showPerson ? CallButton(person: p, e164: call.e164) : null,
    );
  }
}

/// The trust words of a call that needs no warning, as plain quiet text with
/// their icon ("Looks real", "Not checked").
class QuietTrust extends StatelessWidget {
  const QuietTrust(this.state, {super.key});
  final TrustState state;

  @override
  Widget build(BuildContext context) {
    final color = TrustColors.of(context).forLevel(state.level);
    return Semantics(
      label: 'Trust level: ${state.level.label}',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(trustIcon(state.level), size: 14, color: color),
          const SizedBox(width: Space.xs),
          Flexible(
            child: Text(
              state.level.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
            ),
          ),
        ],
      ),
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
                ? Wrap(
                    spacing: 6,
                    children: [if (call.isReplay) const Tag.replay(), if (call.isSample) const Tag.sample()],
                  )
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
  const BriefBody({super.key, required this.brief, this.e164, this.showTitle = true, this.showLast = true});
  final CallerBrief brief;
  final String? e164;

  /// Off on a Person page, whose header names them and whose call list
  /// already says how often and when ("2 calls, last on 14 Dec").
  final bool showTitle;

  /// Off where the Overview beside it already says that line.
  final bool showLast;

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
        if (showLast && brief.lastCallLine != null) line(Icons.history, brief.lastCallLine!),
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
