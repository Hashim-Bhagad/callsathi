/// Home: whether calls are protected, what needs the User, and the way to
/// the lists. The history of calls is on its own tab.
library;

import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/providers.dart' show widgetRefresherProvider;
import '../../research/handoff.dart' show ResearchSuggestionsList;
import '../../research/research_action.dart' show ResearchAction;
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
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
    final t = Theme.of(context).textTheme;
    final missing = ref.watch(overlayMissingProvider).value ?? const <String>[];
    // Without the overlay, the Caller brief of a call going on (or just
    // ended) shows here instead (story 16). Older calls have their brief on
    // the call and the Person page.
    final latest = missing.isEmpty ? null : ref.watch(latestBriefProvider);
    final brief = latest != null && _isRecent(latest.$2) ? latest : null;
    // The Person in the Caller brief is not shown twice.
    final items = [
      for (final it in ref.watch(toDoProvider))
        if (it.personId == null || it.personId != brief?.$2.person.id) it,
    ];

    return Scaffold(
      appBar: AppBar(
        title: const CallSathiLogo(size: 24, withWordmark: true),
        actions: const [SettingsAction(), SizedBox(width: 4)],
      ),
      body: RefreshIndicator(
        color: Palette.amber500,
        backgroundColor: Palette.ink2,
        onRefresh: () async => ref.read(memoryActionsProvider).refresh(),
        child: ListView(
          // Always scrolls, so pulling down works on a short page too.
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
          children: [
            ProtectionStrip(work: _workLines(ref)),
            if (ref.watch(usingSampleProvider)) const SampleLine(),
            if (brief != null) ...[
              const SizedBox(height: Space.sm),
              CallerBriefCard(brief: brief.$1, call: brief.$2, missing: missing),
            ],
            const SizedBox(height: Space.md),
            Row(
              children: [
                Expanded(child: Semantics(header: true, child: Text('To do', style: t.titleLarge))),
                if (items.length > HomeScreen.shown)
                  TextButton(
                    key: const Key('toDoAll'),
                    onPressed: () => context.push(Routes.toDo),
                    child: Text('See all ${items.length}'),
                  ),
              ],
            ),
            const SizedBox(height: Space.sm),
            if (items.isEmpty)
              SectionCard(
                key: const Key('toDoEmpty'),
                child: Text('Nothing needs you right now.', style: t.bodyMedium),
              )
            else
              ToDoCard(key: const Key('toDoCard'), items: items.take(HomeScreen.shown).toList()),
            // Any "Look this up?" said on a call today (never a replay).
            const ResearchSuggestionsList(),
            const SizedBox(height: Space.xxl),
            Semantics(header: true, child: Text('Your lists', style: t.titleLarge)),
            const SizedBox(height: Space.md),
            const _ListsCard(),
          ],
        ),
      ),
    );
  }
}

/// The way to every list that is not a tab, always in the same place.
class _ListsCard extends ConsumerWidget {
  const _ListsCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The same rule as the counts on the Promises page (PromiseRow.isFirm).
    final firm = ref.watch(openPromisesProvider).where((p) => p.isFirm).toList();
    final owe = firm.where((p) => p.owedBy == OwedBy.user).length;
    final owed = firm.length - owe;
    final inquiries = ref.watch(inquiriesProvider);
    final fresh = ref.watch(newInquiryCountProvider);
    final notes = ref.watch(userNotesProvider).length;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _row(
            key: const Key('homePromises'),
            icon: Icons.handshake_outlined,
            title: 'Promises',
            subtitle: firm.isEmpty ? 'None open' : 'You owe $owe · Owed to you $owed',
            onTap: () => context.push(Routes.promises),
          ),
          const Divider(height: 1),
          _row(
            key: const Key('homeInquiries'),
            icon: Icons.storefront_outlined,
            color: fresh > 0 ? Palette.amber500 : Palette.grey500,
            title: 'Inquiries',
            subtitle: fresh > 0
                ? '$fresh new · ${inquiries.first.brief.want.text}'
                : inquiries.isEmpty
                ? 'People who call to ask about your work'
                : 'No new ones',
            onTap: () => context.push(Routes.inquiries),
          ),
          const Divider(height: 1),
          _row(
            key: const Key('homeNotes'),
            icon: Icons.sticky_note_2_outlined,
            title: 'Notes',
            subtitle: notes == 0 ? 'Your rates and offers, shown during calls' : '$notes saved · Pitch mode',
            onTap: () => context.push(Routes.notes),
          ),
          const Divider(height: 1),
          // How many searches; the plus opens the form.
          const ResearchAction.row(key: Key('homeResearch')),
        ],
      ),
    );
  }

  Widget _row({
    required Key key,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
    Color color = Palette.grey500,
  }) => ListTile(
    key: key,
    onTap: onTap,
    leading: Icon(icon, color: color),
    title: Text(title),
    subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
    trailing: const Icon(Icons.chevron_right, color: Palette.grey500),
  );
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
