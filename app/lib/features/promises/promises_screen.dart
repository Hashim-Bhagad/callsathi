import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show istWallClock;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/chats.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../slack/slack_service.dart' show slackQuestionsProvider;
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/pixel/pixel_field.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart';
import '../../whatsapp/whatsapp_service.dart' show whatsAppQuestionsProvider;
import '../calendar/calendar_import_screen.dart' show CalendarPromisesStrip;
import '../chats/chat_cards.dart';
import 'promise_tile.dart';
import '../../data/clock.dart';

enum _Side { youOwe, owedToYou }

/// Days, from today on, on which the User promised something to 2 or more
/// different People (user story 84). Returns day start ms -> Person names.
/// People are told apart by id, so two different Unsaved people (or two
/// People with the same name) count as two. A day already gone is not a
/// clash any more: what is left there is overdue, and says so on its row.
Map<int, List<String>> findClashes(List<PromiseRow> promises, {DateTime? now}) {
  final n = now ?? appNow();
  final today = DateTime(n.year, n.month, n.day).millisecondsSinceEpoch;
  final byDay = <int, Map<int, String>>{};
  for (final p in promises) {
    if (p.owedBy != OwedBy.user || !p.isOpen || p.due == null || !p.isFirm) continue;
    final d = isDateOnlyDue(p.due!) ? istWallClock(p.due!) : DateTime.fromMillisecondsSinceEpoch(p.due!);
    final day = DateTime(d.year, d.month, d.day).millisecondsSinceEpoch;
    if (day < today) continue;
    (byDay[day] ??= {})[p.personId] = p.personName;
  }
  return {
    for (final e in byDay.entries)
      if (e.value.length >= 2) e.key: e.value.values.toList()..sort(),
  };
}

class PromisesScreen extends ConsumerStatefulWidget {
  const PromisesScreen({super.key, this.showOwedToYou = false, this.focusPromiseId});

  /// Opens on "Owed to you" instead of "You owe".
  final bool showOwedToYou;

  /// A row to point out and scroll to (a tap on it in the home-screen widget).
  final int? focusPromiseId;

  @override
  ConsumerState<PromisesScreen> createState() => _PromisesScreenState();
}

class _PromisesScreenState extends ConsumerState<PromisesScreen> {
  late _Side _side = widget.showOwedToYou ? _Side.owedToYou : _Side.youOwe;
  final _focusKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.focusPromiseId == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final row = _focusKey.currentContext;
      if (row != null && row.mounted) {
        Scrollable.ensureVisible(row, alignment: 0.3, duration: const Duration(milliseconds: 250));
      }
    });
  }

  /// The row for [p], pointed out with an amber tint when it is the one the
  /// link asked for.
  Widget _tile(PromiseRow p) {
    final tile = PromiseTile(key: ValueKey('promise-${p.id}'), promise: p, showPerson: true);
    if (p.id != widget.focusPromiseId) return tile;
    return DecoratedBox(
      key: _focusKey,
      decoration: BoxDecoration(
        color: Palette.amber500.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
      ),
      child: tile,
    );
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(openPromisesProvider);
    // One rule for every count of call Promises (see PromiseRow.isFirm): the
    // switch, Home and the home-screen widget leave out Possible Promises and
    // those waiting for the User to check who owes them. Those are listed
    // below. The switch and Home add the ones made in messages; the widget
    // lists calls only.
    final youOwe = all.where((p) => p.owedBy == OwedBy.user && p.isFirm).toList();
    final owed = all.where((p) => p.owedBy == OwedBy.other && p.isFirm).toList();
    final check = all.where((p) => !p.isPossible && p.needsCheck).toList();
    final list = _side == _Side.youOwe ? youOwe : owed;
    final clashes = findClashes(all);
    final owedBy = _side == _Side.youOwe ? OwedBy.user : OwedBy.other;
    final chats = ref.watch(chatPromisesProvider);
    final chat = chats.where((f) => f.owedBy == owedBy).toList();
    final plans = ref.watch(chatPlansProvider);
    final chatYouOwe = chats.where((f) => f.owedBy == OwedBy.user).length;
    final now = appNow().millisecondsSinceEpoch;
    final overdue = list.where((p) => p.due != null && p.due! < now).length;
    final next = list
        .where((p) => p.due != null && p.due! >= now)
        .map((p) => p.due!)
        .fold<int?>(null, (a, b) => a == null || b < a ? b : a);
    final cited = [...list, ...check].any((p) => p.tStartMs != null);
    final t = Theme.of(context).textTheme;

    final sample = ref.watch(usingSampleProvider);
    final large = largeText(context);
    return SampleScope(
      labelled: sample,
      child: Scaffold(
        appBar: AppBar(title: ScreenTitle('Promises', sample: sample)),
        body: PixelField(child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
          children: [
            // The counts live on the switch itself: one place to read them, one place to tap.
            // The switch has one fixed height, so its words grow only a little.
            MediaQuery.withClampedTextScaling(
              maxScaleFactor: 1.2,
              child: SegmentedButton<_Side>(
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(
                    value: _Side.youOwe,
                    icon: large ? null : const Icon(Icons.arrow_outward, size: 16),
                    label: Text('You owe (${youOwe.length + chatYouOwe})'),
                  ),
                  ButtonSegment(
                    value: _Side.owedToYou,
                    icon: large ? null : const Icon(Icons.south_west, size: 16),
                    label: Text('Owed to you (${owed.length + chats.length - chatYouOwe})'),
                  ),
                ],
                selected: {_side},
                onSelectionChanged: (s) => setState(() => _side = s.first),
              ),
            ),
            // "Add upcoming to Google Calendar" and closed Promises' events;
            // nothing at all when there is nothing to do.
            const CalendarPromisesStrip(),
            if (_side == _Side.youOwe)
              for (final e in clashes.entries) ...[
                const SizedBox(height: 12),
                InfoBanner(
                  icon: Icons.event_busy_outlined,
                  color: Palette.yellow400,
                  text:
                      'Possible clash: ${formatWeekday(e.key)} is promised to ${e.value.length} people '
                      '(${e.value.join(', ')}).',
                ),
              ],
            if (list.isNotEmpty && (overdue > 0 || next != null)) ...[
              const SizedBox(height: 16),
              Text(
                [if (overdue > 0) '$overdue overdue', if (next != null) 'Next due ${formatDueDay(next)}'].join(' · '),
                style: t.bodyMedium?.copyWith(color: overdue > 0 ? Palette.paper : Palette.grey500),
              ),
            ],
            // On both sides: new terms that wait for the User come first.
            for (final x in ref.watch(newTermsProvider)) ...[
              const SizedBox(height: 12),
              NewTermsCard(key: ValueKey('terms-${x.factId}'), terms: x),
            ],
            for (final q in ref.watch(slackQuestionsProvider)) ...[
              const SizedBox(height: 12),
              SlackPersonQuestion(key: ValueKey('same-${q.person.id}'), question: q),
            ],
            for (final q in ref.watch(whatsAppQuestionsProvider).value ?? const []) ...[
              const SizedBox(height: 12),
              WhatsAppPersonQuestion(key: ValueKey('same-${q.chatPersonId}'), question: q),
            ],
            const SizedBox(height: 8),
            if (list.isEmpty && chat.isNotEmpty)
              const SizedBox.shrink()
            else if (list.isEmpty && check.isEmpty && plans.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _side == _Side.youOwe ? 'You owe nothing right now.' : 'Nobody owes you anything right now.',
                  style: t.bodyMedium?.copyWith(color: Palette.grey500),
                ),
              )
            else if (list.isEmpty && check.isEmpty)
              EmptyState(
                icon: Icons.handshake_outlined,
                title: _side == _Side.youOwe ? 'You owe nothing right now' : 'Nobody owes you anything right now',
                body: 'Promises from your calls and messages show up here, next due first.',
              )
            else if (list.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(
                  _side == _Side.youOwe
                      ? 'You owe nothing for sure right now.'
                      : 'Nobody owes you anything for sure right now.',
                  style: t.bodyMedium?.copyWith(color: Palette.grey500),
                ),
              )
            else
              Card(
                child: Column(
                  children: [
                    for (final (i, p) in list.indexed) ...[if (i > 0) const Divider(), _tile(p)],
                  ],
                ),
              ),
            // Who owes these is not known yet (the speakers were unsure on the
            // call), so they sit apart and in neither count, on both sides.
            if (check.isNotEmpty) ...[
              SectionTitle('Check who owes', count: check.length, bottom: Space.xxs),
              Text(
                'The speakers were unclear on these calls. Keep the ones that are right, or swap speakers on the call.',
                style: t.bodySmall,
              ),
              const SizedBox(height: 8),
              Card(
                key: const Key('checkWhoOwes'),
                child: Column(
                  children: [
                    for (final (i, p) in check.indexed) ...[if (i > 0) const Divider(), _tile(p)],
                  ],
                ),
              ),
            ],
            if (chat.isNotEmpty) ...[
              SectionTitle('From messages', count: chat.length),
              ChatFactsCard(key: const Key('fromMessages'), facts: chat),
            ],
            // On both sides, and in neither count: the two do these together.
            if (plans.isNotEmpty) ...[
              SectionTitle('Plans', count: plans.length),
              ChatFactsCard(key: const Key('plans'), facts: plans),
            ],
            if (cited) ...[
              const SizedBox(height: 10),
              Text('Tap a date to open the call where it was promised.', style: t.bodySmall),
            ],
          ],
        )),
      ),
    );
  }
}
