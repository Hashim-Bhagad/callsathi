/// Home: whether calls are protected, what needs the User, and the way to
/// the lists. The history of calls is on its own tab.
library;

import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show InquiryState;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/chats.dart' show chatPromisesProvider;
import '../../data/clock.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/providers.dart' show widgetRefresherProvider;
import '../../research/handoff.dart' show ResearchSuggestionsList;
import '../../research/providers.dart' show researchClockProvider, researchJobsProvider, researchQueueProvider;
import '../../research/research_action.dart' show openResearch, openResearchForm, researchSummary;
import '../../research/store.dart' show ResearchJob, ResearchJobState;
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/pixel/pixel_field.dart';
import '../calls/calls_screen.dart' show CallerBriefCard, SampleLine, overlayMissingProvider;
import '../memory/notes_screen.dart' show userNotesProvider;
import '../shell.dart';
import 'protection_strip.dart';
import 'to_do.dart';

/// Lets a test open Home as a fresh app run, so the home-screen widget is
/// filled again.
@visibleForTesting
void resetHomeWidgetFill() => _HomeScreenState._widgetFilled = false;

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  /// To do rows shown here; "See all" opens the rest.
  static const shown = 4;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  /// Once per app run: the home-screen widget gets the counts of real
  /// Memory when the app opens, so a widget placed before anything else
  /// refreshed it shows the real numbers, not zeros. A new User with no
  /// calls (the screens show the sample) still gets 0, 0 and "No open
  /// Promises": the fill reads real Memory, never the sample.
  static bool _widgetFilled = false;
  static const _researchPollEvery = Duration(seconds: 2);
  Timer? _researchPoll;
  bool _pollingResearch = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fillWidget());
    ref.listenManual<AsyncValue<List<ResearchJob>>>(
      researchJobsProvider,
      (_, next) {
        if (!next.isLoading) _syncResearchPoll(next.value ?? const []);
      },
      fireImmediately: true,
    );
  }

  void _syncResearchPoll(List<ResearchJob> jobs) {
    _researchPoll?.cancel();
    _researchPoll = null;
    final active = jobs.where((j) => j.active).firstOrNull;
    if (active == null || !mounted) return;
    var delay = _researchPollEvery;
    if (active.state == ResearchJobState.retrying && active.nextRunAt != null) {
      final wait = active.nextRunAt!.difference(ref.read(researchClockProvider)());
      if (wait > delay) delay = wait;
    }
    _researchPoll = Timer(delay, _pollResearch);
  }

  Future<void> _pollResearch() async {
    if (!mounted || _pollingResearch) return;
    // ResearchScreen polls while open on top of Home.
    if (ModalRoute.of(context)?.isCurrent == false) {
      _researchPoll = Timer(_researchPollEvery, _pollResearch);
      return;
    }
    _pollingResearch = true;
    try {
      await ref.read(researchQueueProvider).resumeDue();
    } on Object {
      // Shown from the stored state on the next read.
    } finally {
      _pollingResearch = false;
      if (mounted) ref.invalidate(researchJobsProvider);
    }
  }

  @override
  void dispose() {
    _researchPoll?.cancel();
    super.dispose();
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
    final t = Theme.of(context).textTheme;
    final missing = ref.watch(overlayMissingProvider).value ?? const <String>[];
    // Without the overlay, the Caller brief of a call going on (or just
    // ended) shows here instead (story 16). Older calls have their brief on
    // the call and the Person page.
    final latest = missing.isEmpty ? null : ref.watch(latestBriefProvider);
    final brief = latest != null && _showsBrief(latest.$2) ? latest : null;
    // The Person in the Caller brief is not listed to call back as well. What
    // the brief does not say (a scam warning, New terms) stays.
    final items = [
      for (final it in ref.watch(toDoProvider))
        if (it.kind != ToDoKind.person || it.personId != brief?.$2.person.id) it,
    ];

    final sample = ref.watch(usingSampleProvider);
    // The line under the strip says these are Sample calls.
    return SampleScope(
      labelled: sample,
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: Space.lg,
          title: const CallSathiLogo(size: 24, withWordmark: true),
          actions: const [SettingsAction(), SizedBox(width: 4)],
        ),
        body: PixelField(child: RefreshIndicator(
          color: Palette.amber500,
          backgroundColor: Palette.ink2,
          onRefresh: () async {
            ref.read(memoryActionsProvider).refresh();
            ref.invalidate(researchJobsProvider);
          },
          child: ListView(
            // Always scrolls, so pulling down works on a short page too.
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
            children: [
              ProtectionStrip(work: _workLines(ref)),
              if (sample) const SampleLine(),
              if (brief != null) ...[
                const SizedBox(height: Space.sm),
                CallerBriefCard(brief: brief.$1, call: brief.$2, missing: missing),
              ],
              SectionTitle(
                'To do',
                top: Space.lg,
                action: items.length > HomeScreen.shown
                    ? TextButton(
                        key: const Key('toDoAll'),
                        onPressed: () => context.push(Routes.toDo),
                        child: Text('See all ${items.length}'),
                      )
                    : null,
              ),
              if (items.isEmpty)
                SectionCard(
                  key: const Key('toDoEmpty'),
                  child: Text('Nothing needs you right now.', style: t.bodyMedium),
                )
              else
                ToDoCard(key: const Key('toDoCard'), items: items.take(HomeScreen.shown).toList()),
              // Any "Look this up?" said on a call today (never a replay).
              const ResearchSuggestionsList(),
              const SectionTitle('Your lists'),
              const _Lists(),
            ],
          ),
        )),
      ),
    );
  }
}

/// The way to every list that is not a tab, always in the same place: two
/// by two, each with its own count, so all four show without scrolling.
class _Lists extends ConsumerWidget {
  const _Lists();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The same rule as the counts on the Promises page: firm ones from calls
    // (PromiseRow.isFirm), and the ones made in messages.
    final firm = ref.watch(openPromisesProvider).where((p) => p.isFirm).toList();
    final chats = ref.watch(chatPromisesProvider);
    final open = firm.length + chats.length;
    final owe = firm.where((p) => p.owedBy == OwedBy.user).length + chats.where((f) => f.owedBy == OwedBy.user).length;
    final owed = open - owe;
    final inquiries = ref.watch(inquiriesProvider);
    final fresh = ref.watch(newInquiryCountProvider);
    // The list is newest first, whatever its state: the tile names a New one.
    final newest = inquiries.where((i) => i.state == InquiryState.newLead).firstOrNull;
    final notes = ref.watch(userNotesProvider).length;
    final jobs = ref.watch(researchJobsProvider).value ?? const [];
    final tiles = [
      _ListTileCard(
        key: const Key('homePromises'),
        icon: Icons.handshake_outlined,
        title: 'Promises',
        count: open,
        subtitle: open == 0 ? 'None open' : 'You owe $owe · Owed to you $owed',
        onTap: () => context.push(Routes.promises),
      ),
      _ListTileCard(
        key: const Key('homeInquiries'),
        icon: Icons.storefront_outlined,
        title: 'Inquiries',
        count: inquiries.length,
        fresh: fresh > 0,
        subtitle: fresh > 0
            ? ['$fresh new', ?newest?.brief.want.text].join(' · ')
            : inquiries.isEmpty
            ? 'People who call to ask about your work'
            : 'No new ones',
        onTap: () => context.push(Routes.inquiries),
      ),
      _ListTileCard(
        key: const Key('homeNotes'),
        icon: Icons.sticky_note_2_outlined,
        title: 'Notes',
        count: notes,
        subtitle: notes == 0 ? 'Your rates and offers, shown during calls' : 'Shown during calls in Pitch mode',
        onTap: () => context.push(Routes.notes),
      ),
      _ListTileCard(
        key: const Key('homeResearch'),
        icon: Icons.travel_explore,
        title: 'Research',
        count: jobs.length,
        subtitle: researchSummary(jobs),
        onTap: () => openResearch(context),
        corner: IconButton(
          tooltip: 'New search',
          icon: const Icon(Icons.add),
          onPressed: () => openResearchForm(context),
        ),
      ),
    ];
    // Side by side while the words fit; one under the other with large text.
    final large = largeText(context);
    if (large) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, tile) in tiles.indexed) ...[if (i > 0) const SizedBox(height: Space.sm), tile],
        ],
      );
    }
    Widget pair(Widget a, Widget b) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: a),
          const SizedBox(width: Space.sm),
          Expanded(child: b),
        ],
      ),
    );
    return Column(
      children: [
        pair(tiles[0], tiles[1]),
        const SizedBox(height: Space.sm),
        pair(tiles[2], tiles[3]),
      ],
    );
  }
}

class _ListTileCard extends StatelessWidget {
  const _ListTileCard({
    super.key,
    required this.icon,
    required this.title,
    required this.count,
    required this.subtitle,
    required this.onTap,
    this.fresh = false,
    this.corner,
  });
  final IconData icon;
  final String title;
  final int count;
  final String subtitle;
  final VoidCallback onTap;

  /// Something new inside: the count turns amber (the words say "new" too).
  final bool fresh;

  /// A button in the corner, on top of the tile's own tap.
  final Widget? corner;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      onTap: onTap,
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: Shape.minTouch,
            child: Row(
              children: [
                const SizedBox(width: 14),
                Icon(icon, size: 20, color: Palette.grey500),
                const Spacer(),
                if (count > 0)
                  Text(
                    count > 99 ? '99+' : '$count',
                    textScaler: TextScaler.noScaling,
                    style: CsType.of(context).readout
                        .copyWith(fontSize: 24, color: fresh ? Palette.amber500 : Palette.paper),
                  ),
                corner ?? const SizedBox(width: 14),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: t.titleSmall),
                const SizedBox(height: Space.xxs),
                Text(subtitle, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A call going on now, or one that ended in the last 15 minutes. After a
/// Likely scam call its warning in To do shows instead.
bool _showsBrief(CallRow c) {
  if (c.isSample) return false;
  if (c.inProgress) return true;
  if (c.trustLevel == TrustLevel.likelyScam && !c.trustMistake) return false;
  final ended = c.startedAt + c.durationS * 1000;
  return appNow().millisecondsSinceEpoch - ended < const Duration(minutes: 15).inMilliseconds;
}

/// Background work the call rows cannot explain, one short line each,
/// under the status strip: calls that wait for the network (or for cloud
/// keys this build lacks), and calls waiting for a newer summary. A call
/// being turned into text or waiting for its recording says so on its own
/// row; calls that need the User are in To do.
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
