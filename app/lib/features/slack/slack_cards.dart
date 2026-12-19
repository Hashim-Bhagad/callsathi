/// Slack beside the calls: the "Doesn't match" card, Slack promises, and
/// "Is this the same Amit?".
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/testing.dart' show sampleSlackSourceName;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../slack/slack_service.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../promises/promise_tile.dart' show CitationChip, dueLabel;

/// "₹4,50,000 · by 17 Dec"
String termsLabel(int? amountPaise, int? dueAtMs) => [
  if (amountPaise != null) formatPaise(amountPaise),
  if (dueAtMs != null) 'by ${formatDayMonth(dueAtMs)}',
].join(' · ');

void _snack(BuildContext context, String text, {SnackBarAction? action}) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text), action: action));

/// "Slack · 17 Dec": opens the original message in Slack.
class SlackChip extends ConsumerWidget {
  const SlackChip({super.key, required this.fact, this.label});
  final ChatFactRow fact;
  final String? label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final where = fact.sourceType == SlackChannelType.dm ? 'the direct message' : fact.sourceName;
    return ActionChip(
      avatar: const Icon(Icons.tag, size: 16, color: Palette.amber500),
      label: Text(
        label ?? 'Slack · ${formatDayMonth(fact.sentAt)}',
        style: CsType.of(context).mono.copyWith(fontSize: 12),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      tooltip: 'Open the message in Slack ($where)',
      onPressed: fact.permalink == null
          ? null
          : () async {
              final ok = await ref.read(openLinkProvider)(fact.permalink!);
              if (!ok && context.mounted) _snack(context, "Couldn't open Slack.");
            },
    );
  }
}

/// A call and a later Slack message that say different things. Both quotes,
/// always, and the User decides.
class MismatchCard extends ConsumerWidget {
  const MismatchCard({super.key, required this.mismatch});
  final ChatMismatch mismatch;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final x = mismatch, f = x.fact, d = x.difference;
    final t = Theme.of(context).textTheme;
    final slack = ref.read(slackProvider.notifier);
    void decide(void Function(int id) action, String said) {
      action(x.matchId);
      _snack(context, said, action: SnackBarAction(label: 'Undo', onPressed: () => slack.undo(x.matchId)));
    }

    Widget side({
      required IconData icon,
      required String who,
      required String terms,
      required String? quote,
      required Widget chip,
    }) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14, color: Palette.grey500),
            const SizedBox(width: 6),
            Expanded(child: Text(who, style: t.bodySmall)),
          ],
        ),
        const SizedBox(height: 4),
        Text(terms, style: CsType.of(context).mono.copyWith(fontSize: 15, color: Palette.paper)),
        if (quote != null) ...[const SizedBox(height: 4), Text('"$quote"', style: t.bodyMedium)],
        const SizedBox(height: 4),
        chip,
      ],
    );

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              const Tag("Doesn't match", color: Palette.yellow400, icon: Icons.compare_arrows),
              // Debug demo: a local message, not one read from Slack.
              if (f.sourceName == sampleSlackSourceName)
                const Tag(sampleSlackSourceName, key: Key('sampleSlackTag'), icon: Icons.science_outlined),
            ],
          ),
          const SizedBox(height: 8),
          Text(x.what, style: t.titleSmall),
          Text(
            f.owedBy == OwedBy.user ? 'You owe ${f.personName}' : '${f.personName} owes you',
            style: t.bodySmall,
          ),
          const SizedBox(height: 12),
          side(
            icon: Icons.call_outlined,
            who: 'On the call, ${formatDayMonth(x.callStartedAt)}',
            terms: termsLabel(d.amount ? x.callAmountPaise : null, d.due ? x.callDueAt : null),
            quote: x.callQuote,
            chip: CitationChip(
              label: x.callQuoteAtMs == null ? 'Open the call' : 'Call · ${formatOffset(x.callQuoteAtMs!)}',
              callId: x.callId,
              tStartMs: x.callQuoteAtMs ?? 0,
            ),
          ),
          const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider()),
          side(
            icon: Icons.tag,
            who: '${f.byUser ? 'You' : f.personName} on Slack, ${formatDayMonth(f.sentAt)}',
            terms: termsLabel(d.amount ? f.amountPaise : null, d.due ? f.dueAt : null),
            quote: f.quote,
            chip: SlackChip(fact: f, label: 'Open in Slack'),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton(
                key: Key('useCall-${x.matchId}'),
                onPressed: () => decide(slack.useCall, 'Kept as said on the call.'),
                child: const Text('Use call'),
              ),
              OutlinedButton(
                key: Key('useSlack-${x.matchId}'),
                onPressed: () => decide(slack.useSlack, 'Changed to what Slack says.'),
                child: const Text('Use Slack'),
              ),
              TextButton(
                key: Key('ask-${x.matchId}'),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => _AskSheet(mismatch: x),
                ),
                child: Text('Ask ${_firstName(f.personName)}'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _firstName(String name) => name.trim().split(RegExp(r'\s+')).first;

/// The message the User can send; CallSathi never sends it itself.
String askDraft(ChatMismatch x) {
  final f = x.fact, d = x.difference;
  String said(int? amount, int? due) =>
      [if (d.amount && amount != null) formatPaise(amount), if (d.due && due != null) 'by ${formatDayMonth(due)}'].join(' ');
  return 'Hi ${_firstName(f.personName)}, on our call on ${formatDayMonth(x.callStartedAt)} we said '
      '${said(x.callAmountPaise, x.callDueAt)}. ${f.byUser ? 'My' : 'Your'} Slack message on ${formatDayMonth(f.sentAt)} says '
      '${said(f.amountPaise, f.dueAt)}. Which one is right?';
}

class _AskSheet extends ConsumerStatefulWidget {
  const _AskSheet({required this.mismatch});
  final ChatMismatch mismatch;

  @override
  ConsumerState<_AskSheet> createState() => _AskSheetState();
}

class _AskSheetState extends ConsumerState<_AskSheet> {
  late final _text = TextEditingController(text: askDraft(widget.mismatch));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.mismatch.fact;
    final numbers = f.personId == null ? null : ref.read(personDetailProvider(f.personId!))?.person.numbers;
    final e164 = numbers?.firstOrNull;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Ask ${_firstName(f.personName)}', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          TextField(key: const Key('askDraft'), controller: _text, minLines: 3, maxLines: 6),
          const SizedBox(height: 12),
          PrimaryAction(
            label: 'Copy and open Slack',
            icon: Icons.tag,
            onPressed: () async {
              final open = ref.read(openLinkProvider);
              await Clipboard.setData(ClipboardData(text: _text.text));
              final ok = f.permalink != null && await open(f.permalink!);
              if (!context.mounted) return;
              Navigator.pop(context);
              _snack(context, ok ? 'Copied. Paste it in Slack.' : "Copied. Couldn't open Slack.");
            },
          ),
          if (e164 != null)
            TextButton.icon(
              onPressed: () async {
                final ok = await ref.read(platformApiProvider).openWhatsApp(e164: e164, text: _text.text);
                if (!context.mounted) return;
                ok ? Navigator.pop(context) : _snack(context, "Couldn't open WhatsApp.");
              },
              icon: const Icon(Icons.chat_outlined, size: 18),
              label: const Text('Send on WhatsApp instead'),
            ),
          Text('You send it yourself. CallSathi never sends messages on Slack.', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// A promise or new terms found in Slack.
class SlackFactTile extends ConsumerWidget {
  const SlackFactTile({super.key, required this.fact, this.showPerson = true});
  final ChatFactRow fact;
  final bool showPerson;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final f = fact;
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12);
    final open = f.status == 'open';
    final overdue = open && f.dueAt != null && f.dueAt! < appNow().millisecondsSinceEpoch;
    final who = f.owedBy == OwedBy.user ? (showPerson ? 'You owe ${f.personName}' : 'You owe') : '${f.personName} owes you';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(padding: EdgeInsets.only(top: 2), child: Icon(Icons.tag, size: 16, color: Palette.grey500, semanticLabel: 'Slack')),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  f.what,
                  style: t.titleSmall?.copyWith(
                    decoration: open ? null : TextDecoration.lineThrough,
                    color: open ? Palette.paper : Palette.grey500,
                  ),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 10,
                  runSpacing: 4,
                  children: [
                    Text(who, style: t.bodySmall),
                    if (f.amountPaise != null) Text(formatPaise(f.amountPaise!), style: mono),
                    if (f.dueAt != null)
                      Text(dueLabel(f.dueAt!, f.duePhrase, overdue: overdue), style: mono.copyWith(color: overdue ? Palette.paper : Palette.grey500)),
                  ],
                ),
                const SizedBox(height: 4),
                Text('"${f.quote}"', style: t.bodySmall, maxLines: 4, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                SlackChip(fact: f),
              ],
            ),
          ),
          if (f.kind == 'promise')
            IconButton(
              tooltip: open ? 'Mark done' : 'Done. Tap to open it again',
              icon: Icon(open ? Icons.check_circle_outline : Icons.check_circle, color: open ? null : Palette.grey500),
              onPressed: () {
                final slack = ref.read(slackProvider.notifier);
                slack.setFactStatus(f.id, open ? 'done' : 'open');
                if (open) {
                  _snack(
                    context,
                    'Marked done.',
                    action: SnackBarAction(label: 'Undo', onPressed: () => slack.setFactStatus(f.id, 'open')),
                  );
                }
              },
            ),
        ],
      ),
    );
  }
}

/// A card of Slack rows with dividers.
class SlackFactsCard extends StatelessWidget {
  const SlackFactsCard({super.key, required this.facts, this.showPerson = true});
  final List<ChatFactRow> facts;
  final bool showPerson;

  @override
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Column(
        children: [
          for (final (i, f) in facts.indexed) ...[
            if (i > 0) const Divider(),
            SlackFactTile(key: ValueKey('slack-${f.id}'), fact: f, showPerson: showPerson),
          ],
        ],
      ),
    ),
  );
}

/// "Is this the same Amit?" A name alone never matches two people silently.
class SamePersonCard extends ConsumerWidget {
  const SamePersonCard({super.key, required this.question});
  final ChatPersonQuestion question;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = question;
    final t = Theme.of(context).textTheme;
    final slack = ref.read(slackProvider.notifier);
    String label(int id, String name) {
      final number = ref.watch(personDetailProvider(id))?.person.numbers.firstOrNull;
      return number == null ? name : '$name, ${formatPhone(number)}';
    }

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Is ${q.person.name} on Slack someone you talk to on calls?', style: t.titleSmall),
          const SizedBox(height: 4),
          Text('CallSathi compares their messages with their calls only if you say yes.', style: t.bodySmall),
          const SizedBox(height: 8),
          for (final c in q.candidates)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                key: Key('same-${q.person.id}-${c.id}'),
                onPressed: () => slack.answerPerson(q.person.id, c.id),
                child: Text('Yes, ${label(c.id, c.name)}'),
              ),
            ),
          TextButton(
            key: Key('same-${q.person.id}-no'),
            onPressed: () => slack.answerPerson(q.person.id, null),
            child: const Text('No, someone else'),
          ),
        ],
      ),
    );
  }
}
