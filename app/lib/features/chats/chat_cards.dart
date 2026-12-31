/// Slack and WhatsApp beside the calls: New terms, Promises made in a
/// message, and "Is this the same Amit?".
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart' show formatDay;
import 'package:callsathi_core/testing.dart' show sampleSlackSourceName;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/chats.dart';
import '../../data/clock.dart';
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../slack/slack_service.dart' show openLinkProvider, slackProvider;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/pixel/pixel_bubble.dart';
import '../../whatsapp/whatsapp_service.dart' show whatsAppProvider;
import '../promises/promise_tile.dart' show CitationChip, dueLabel, isDateOnlyDue;
import 'promise_history.dart';

/// The icon of a source: a call (null), Slack or WhatsApp.
IconData sourceIcon(ChatApp? app) => switch (app) {
  null => Icons.call_outlined,
  ChatApp.slack => Icons.tag,
  ChatApp.whatsapp => Icons.chat_outlined,
};

/// "17 Dec", or "17 Dec, 17:00" when a time was said: two terms can differ
/// only in that.
String _dueWords(int ms) => isDateOnlyDue(ms) ? formatDay(ms) : '${formatDayMonth(ms)}, ${formatClock(ms)}';

/// "₹4,50,000 · by 17 Dec"
String termsLabel(int? amountPaise, int? dueAtMs) => [
  if (amountPaise != null) formatPaise(amountPaise),
  if (dueAtMs != null) 'by ${_dueWords(dueAtMs)}',
].join(' · ');

void _snack(BuildContext context, String text, {SnackBarAction? action}) => ScaffoldMessenger.of(context)
  ..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(text), action: action));

/// "WhatsApp · 17 Dec": where a message is. Slack opens the message itself;
/// WhatsApp has no link to one message, so it opens the chat.
class ChatChip extends ConsumerWidget {
  const ChatChip({super.key, required this.fact, this.label});
  final ChatFactRow fact;
  final String? label;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slack = fact.app == ChatApp.slack;
    final e164 = slack || fact.personId == null
        ? null
        : ref.watch(personDetailProvider(fact.personId!))?.person.numbers.firstOrNull;
    final where = fact.sourceType == SlackChannelType.dm ? 'the direct message' : fact.sourceName;
    return ActionChip(
      avatar: Icon(sourceIcon(fact.app), size: 16, color: Palette.amber500),
      label: Text(
        label ?? '${fact.app.label} · ${formatDayMonth(fact.sentAt)}',
        style: CsType.of(context).mono.copyWith(fontSize: 12),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      tooltip: slack ? 'Open the message in Slack ($where)' : 'Open the chat in WhatsApp',
      onPressed: slack ? (fact.permalink == null ? null : () => _open(context, ref, null)) : (e164 == null ? null : () => _open(context, ref, e164)),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, String? e164) async {
    final ok = e164 == null
        ? await ref.read(openLinkProvider)(fact.permalink!)
        : await ref.read(platformApiProvider).openWhatsApp(e164: e164, text: '');
    if (!ok && context.mounted) _snack(context, "Couldn't open ${fact.app.label}.");
  }
}

/// New terms (GLOSSARY): a message that states another amount, or an earlier
/// date for something the User owes. Nothing changed; the User settles it,
/// best by talking to them.
class NewTermsCard extends ConsumerWidget {
  const NewTermsCard({super.key, required this.terms});
  final NewTerms terms;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final x = terms, f = x.fact, d = x.difference;
    final t = Theme.of(context).textTheme;
    final actions = ref.read(chatActionsProvider);
    final e164 = f.personId == null ? null : ref.watch(personDetailProvider(f.personId!))?.person.numbers.firstOrNull;
    final origin = ref.watch(promiseOriginProvider(x.deal));
    void decide(Future<void> Function(int id) action, String said) {
      action(x.factId);
      _snack(context, said, action: SnackBarAction(label: 'Undo', onPressed: () => actions.undo(x.factId)));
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

    String only(int? amount, int? due) => d.amount
        ? (amount == null ? '' : formatPaise(amount))
        : (due == null ? '' : _dueWords(due));
    final both = d.amount && d.due;
    final was = only(x.amountPaise, x.dueAt);
    // A message changed the Promise since: the first words are not its terms now.
    final moved = origin?.changed ?? false;
    final from = moved ? origin!.app : (x.callId == null ? f.app : null);
    final fromAt = formatDayMonth(moved ? origin!.atMs : x.saidAt);
    final now = termsLabel(d.amount ? x.amountPaise : null, d.due ? x.dueAt : null);
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              const Tag('New terms', color: Palette.yellow400, icon: Icons.compare_arrows),
              // Debug demo: a local message, not one read from Slack.
              if (f.sourceName == sampleSlackSourceName)
                const Tag(sampleSlackSourceName, key: Key('sampleSlackTag'), icon: Icons.science_outlined),
            ],
          ),
          const SizedBox(height: 8),
          Text(x.what, style: t.titleSmall),
          Text(f.owedBy == OwedBy.user ? 'You owe ${f.personName}' : '${f.personName} owes you', style: t.bodySmall),
          const SizedBox(height: 12),
          side(
            icon: sourceIcon(f.app),
            who: '${f.byUser ? 'You say' : '${_firstName(f.personName)} says'} on ${f.app.label}, ${formatDayMonth(f.sentAt)}',
            terms: termsLabel(d.amount ? f.amountPaise : null, d.due ? f.dueAt : null),
            quote: f.messageDeleted ? null : f.quote,
            chip: f.messageDeleted ? Text('Message deleted', style: t.bodySmall) : ChatChip(fact: f, label: 'Open in ${f.app.label}'),
          ),
          const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider()),
          side(
            icon: sourceIcon(from),
            who: from == null ? 'Now, from the call on $fromAt' : 'Now, from ${from.label} on $fromAt',
            terms: now.isEmpty ? 'Not said' : now,
            quote: moved ? null : x.quote,
            chip: moved || x.callId == null
                ? HistoryChip(deal: x.deal, what: x.what, personName: f.personName, label: 'All versions')
                : CitationChip(
                    label: x.quoteAtMs == null ? 'Open the call' : 'Call · ${formatOffset(x.quoteAtMs!)}',
                    callId: x.callId!,
                    tStartMs: x.quoteAtMs ?? 0,
                  ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (e164 != null)
                OutlinedButton.icon(
                  key: Key('termsCall-${x.factId}'),
                  onPressed: () => ref.read(platformApiProvider).dial(e164),
                  icon: const Icon(Icons.call_outlined, size: 18),
                  label: const Text('Call'),
                ),
              OutlinedButton.icon(
                key: Key('termsMessage-${x.factId}'),
                onPressed: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  useSafeArea: true,
                  builder: (_) => _MessageSheet(terms: x),
                ),
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Message'),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            children: [
              TextButton(
                key: Key('termsUse-${x.factId}'),
                onPressed: () => decide(actions.accept, 'Changed to the new terms.'),
                child: Text(both ? 'Use new terms' : 'Use ${only(f.amountPaise, f.dueAt)}'),
              ),
              TextButton(
                key: Key('termsKeep-${x.factId}'),
                style: TextButton.styleFrom(foregroundColor: Palette.grey500),
                onPressed: () => decide(actions.keep, 'Kept as it was.'),
                child: Text(both || was.isEmpty ? 'Keep as it was' : 'Keep $was'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _firstName(String name) {
  final t = name.trim();
  // A number is one name, spaces and all.
  return t.startsWith('+') ? t : t.split(RegExp(r'\s+')).first;
}

/// The message the User can send; CallSathi never sends it itself.
String termsDraft(NewTerms x) {
  final f = x.fact, d = x.difference;
  String said(int? amount, int? due) =>
      [if (d.amount && amount != null) formatPaise(amount), if (d.due && due != null) 'by ${_dueWords(due)}'].join(' ');
  final before = said(x.amountPaise, x.dueAt);
  ({bool onCall, int year, int month, int day}) source(int? movedAt) {
    final t = DateTime.fromMillisecondsSinceEpoch(movedAt ?? x.saidAt);
    return (onCall: x.callId != null && movedAt == null, year: t.year, month: t.month, day: t.day);
  }

  final hasAmount = d.amount && x.amountPaise != null;
  final hasDue = d.due && x.dueAt != null;
  final sources = {if (hasAmount) source(x.amountMovedAt), if (hasDue) source(x.dueMovedAt)};
  final at = (hasAmount ? x.amountMovedAt : x.dueMovedAt) ?? x.saidAt;
  final lead = switch (sources.length) {
    0 => '',
    1 => sources.single.onCall
        ? 'on our call on ${formatDayMonth(at)} we said $before. '
        : 'in our chat on ${formatDayMonth(at)} it was $before. ',
    _ => 'earlier we had $before. ',
  };
  return 'Hi ${_firstName(f.personName)}, $lead'
      '${f.byUser ? 'My' : 'Your'} ${f.app.label} message on ${formatDayMonth(f.sentAt)} says '
      '${said(f.amountPaise, f.dueAt)}. ${before.isEmpty ? 'Is that right?' : 'Which one is right?'}';
}

class _MessageSheet extends ConsumerStatefulWidget {
  const _MessageSheet({required this.terms});
  final NewTerms terms;

  @override
  ConsumerState<_MessageSheet> createState() => _MessageSheetState();
}

class _MessageSheetState extends ConsumerState<_MessageSheet> {
  late final _text = TextEditingController(text: termsDraft(widget.terms));

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _whatsApp(String e164) async {
    final ok = await ref.read(platformApiProvider).openWhatsApp(e164: e164, text: _text.text);
    if (!mounted) return;
    ok ? Navigator.pop(context) : _snack(context, "Couldn't open WhatsApp.");
  }

  Future<void> _slack(ChatFactRow f) async {
    final open = ref.read(openLinkProvider);
    await Clipboard.setData(ClipboardData(text: _text.text));
    final ok = f.permalink != null && await open(f.permalink!);
    if (!mounted) return;
    Navigator.pop(context);
    _snack(context, ok ? 'Copied. Paste it in Slack.' : "Copied. Couldn't open Slack.");
  }

  @override
  Widget build(BuildContext context) {
    final f = widget.terms.fact;
    final numbers = f.personId == null ? null : ref.read(personDetailProvider(f.personId!))?.person.numbers;
    final e164 = numbers?.firstOrNull;
    final slack = f.app == ChatApp.slack;
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Message ${_firstName(f.personName)}', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          TextField(key: const Key('termsDraft'), controller: _text, minLines: 3, maxLines: 6),
          const SizedBox(height: 12),
          if (slack)
            PrimaryAction(label: 'Copy and open Slack', icon: Icons.tag, onPressed: () => _slack(f))
          else
            PrimaryAction(
              label: 'Open in WhatsApp',
              icon: Icons.chat_outlined,
              onPressed: e164 == null ? null : () => _whatsApp(e164),
            ),
          if (slack && e164 != null)
            TextButton.icon(
              onPressed: () => _whatsApp(e164),
              icon: const Icon(Icons.chat_outlined, size: 18),
              label: const Text('Send on WhatsApp instead'),
            ),
          Text('You send it yourself. CallSathi never sends messages.', style: Theme.of(context).textTheme.bodySmall),
        ],
      ),
    );
  }
}

/// "Today · "at 7"": a Plan has a time, not a deadline.
String _planTime(ChatFactRow f) {
  final day = formatDueDay(f.dueAt!), phrase = f.duePhrase?.trim() ?? '';
  return '${day[0].toUpperCase()}${day.substring(1)}${phrase.isEmpty ? '' : ' · "$phrase"'}';
}

/// A Promise, a Plan or new terms found in a message, in a small card: one
/// sentence that says it all, who sent it, and the start of the message. A tap
/// on the message opens it word for word, with where it is and what changed.
class ChatFactTile extends ConsumerStatefulWidget {
  const ChatFactTile({super.key, required this.fact});
  final ChatFactRow fact;

  @override
  ConsumerState<ChatFactTile> createState() => _ChatFactTileState();
}

class _ChatFactTileState extends ConsumerState<ChatFactTile> {
  bool _all = false;

  @override
  Widget build(BuildContext context) {
    final f = widget.fact;
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12);
    // The Promise of a call is ticked off, and gets late, in its own tile.
    final own = f.kind == 'promise' && !f.aboutCall;
    final open = f.aboutCall || f.status == 'open';
    final origin = f.kind == 'promise' ? ref.watch(promiseOriginProvider(DealRef.chat(f.id))) : null;
    final said = origin?.factId == null || origin!.factId == f.id ? f : ref.watch(chatFactProvider(origin.factId!)) ?? f;
    final overdue = open && !f.isPlan && f.dueAt != null && f.dueAt! < appNow().millisecondsSinceEpoch;
    // Who said it matters: nobody owes a thing only because the other side
    // wrote so. The heading already says the rest.
    final side = f.kind == 'promise' && !f.isPlan && f.owedBy == OwedBy.user && !f.byUser ? 'They say you owe this' : null;
    return Card(
      child: Padding(
        padding: EdgeInsets.fromLTRB(Space.md, Space.md, own ? Space.xs : Space.md, Space.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: EdgeInsets.only(right: own ? Space.sm : 0),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          said.statement(plan: f.isPlan),
                          maxLines: _all ? null : 3,
                          overflow: _all ? null : TextOverflow.ellipsis,
                          style: t.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            decoration: open ? null : TextDecoration.lineThrough,
                            color: open ? Palette.paper : Palette.grey500,
                          ),
                        ),
                        const SizedBox(height: Space.xxs),
                        Wrap(
                          spacing: Space.sm,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (f.amountPaise != null) Text(formatPaise(f.amountPaise!), style: mono),
                            if (f.dueAt != null && !f.aboutCall) Text(f.isPlan ? _planTime(f) : dueLabel(f.dueAt!, null, overdue: overdue), style: mono),
                            if (origin?.changed ?? false) Text('Changed', style: t.bodySmall?.copyWith(color: Palette.amber500)),
                            if (side != null) Text(side, style: t.bodySmall),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: Space.md),
                  ConstrainedBox(constraints: const BoxConstraints(maxWidth: 120), child: _Sender(said)),
                ],
              ),
            ),
            const SizedBox(height: Space.xs),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: _ExactMessage(said, all: _all, onTap: () => setState(() => _all = !_all))),
                if (own)
                  CommitBurst(
                    child: IconButton(
                      tooltip: open ? 'Mark done' : 'Done. Tap to open it again',
                      icon: Icon(open ? Icons.radio_button_unchecked : Icons.check_circle, color: Palette.grey500),
                      onPressed: () {
                        final actions = ref.read(chatActionsProvider);
                        actions.setStatus(f.id, open ? 'done' : 'open');
                        if (open) {
                          _snack(
                            context,
                            'Marked done.',
                            action: SnackBarAction(label: 'Undo', onPressed: () => actions.setStatus(f.id, 'open')),
                          );
                        }
                      },
                    ),
                  ),
              ],
            ),
            if (_all)
              Wrap(
                spacing: Space.sm,
                children: [
                  ChatChip(fact: said, label: 'Open ${said.app.label}'),
                  // Another message said more about it.
                  if (origin != null && origin.versions > 1)
                    HistoryChip(
                      deal: DealRef.chat(f.id),
                      what: f.what,
                      personName: f.personName,
                      label: origin.changed ? 'What changed' : '${origin.versions} messages',
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Who sent the message, on which app and when, at the end of the heading.
class _Sender extends StatelessWidget {
  const _Sender(this.fact);
  final ChatFactRow fact;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final name = fact.byUser ? 'You' : fact.personName;
    return Semantics(
      label: 'Sent by $name on ${fact.app.label}, ${formatDayMonth(fact.sentAt)}',
      excludeSemantics: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Text(name, style: t.bodySmall?.copyWith(color: Palette.paper), maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: Space.xxs),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(sourceIcon(fact.app), size: 12, color: Palette.grey500),
              const SizedBox(width: Space.xs),
              Flexible(child: Text(formatDayMonth(fact.sentAt), style: t.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ],
      ),
    );
  }
}

/// The message word for word: its first line, or all of it once opened.
class _ExactMessage extends StatelessWidget {
  const _ExactMessage(this.fact, {required this.all, required this.onTap});
  final ChatFactRow fact;
  final bool all;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    return Material(
      color: Palette.ink3,
      shape: const PixelBubbleBorder(),
      clipBehavior: Clip.hardEdge,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.fromLTRB(Space.md, Space.sm + PixelBubbleBorder.tail, Space.sm, Space.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Text(
                  fact.messageDeleted ? 'Message deleted' : '"${fact.message}"',
                  style: fact.messageDeleted ? style : style?.copyWith(color: Palette.paper),
                  maxLines: all ? null : 1,
                  overflow: all ? null : TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: Space.sm),
              Icon(
                all ? Icons.expand_less : Icons.expand_more,
                size: 18,
                color: Palette.amber500,
                semanticLabel: all ? 'Show less' : 'Show the whole message',
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Such cards under one another.
class ChatFactsCard extends StatelessWidget {
  const ChatFactsCard({super.key, required this.facts});
  final List<ChatFactRow> facts;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      for (final (i, f) in facts.indexed) ...[
        if (i > 0) const SizedBox(height: Space.sm),
        ChatFactTile(key: ValueKey('chat-${f.id}'), fact: f),
      ],
    ],
  );
}

/// "Is this the same Amit?" Two people with one name are never mixed up
/// silently.
class SamePersonCard extends StatelessWidget {
  const SamePersonCard({
    super.key,
    required this.id,
    required this.title,
    required this.body,
    required this.candidates,
    required this.onAnswer,
  });

  /// `chat_person.id`.
  final int id;
  final String title;
  final String body;
  final List<({int id, String label})> candidates;

  /// Null: none of them.
  final void Function(int? personId) onAnswer;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: t.titleSmall),
          const SizedBox(height: 4),
          Text(body, style: t.bodySmall),
          const SizedBox(height: 8),
          for (final c in candidates)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                key: Key('same-$id-${c.id}'),
                onPressed: () => onAnswer(c.id),
                child: Text(c.label),
              ),
            ),
          TextButton(key: Key('same-$id-no'), onPressed: () => onAnswer(null), child: const Text('No, someone else')),
        ],
      ),
    );
  }
}

/// A Slack profile whose name could be someone in Memory.
class SlackPersonQuestion extends ConsumerWidget {
  const SlackPersonQuestion({super.key, required this.question});
  final ChatPersonQuestion question;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = question;
    String label(int id, String name) {
      final number = ref.watch(personDetailProvider(id))?.person.numbers.firstOrNull;
      return number == null ? 'Yes, $name' : 'Yes, $name, ${formatPhone(number)}';
    }

    return SamePersonCard(
      id: q.person.id,
      title: 'Is ${q.person.name} on Slack someone you talk to on calls?',
      body: 'CallSathi compares their messages with their calls only if you say yes.',
      candidates: [for (final c in q.candidates) (id: c.id, label: label(c.id, c.name))],
      onAnswer: (id) => ref.read(slackProvider.notifier).answerPerson(q.person.id, id),
    );
  }
}

/// Two Saved contacts have exactly the name a WhatsApp chat shows.
class WhatsAppPersonQuestion extends ConsumerWidget {
  const WhatsAppPersonQuestion({super.key, required this.question});
  final WhatsAppQuestion question;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = question;
    return SamePersonCard(
      id: q.chatPersonId,
      title: 'Which ${q.name} is writing to you on WhatsApp?',
      body: 'You have more than one contact with this name. Their messages wait on this phone until you say.',
      candidates: [
        for (final c in q.candidates) (id: c.id, label: c.number == null ? c.name : '${c.name}, ${formatPhone(c.number!)}'),
      ],
      onAnswer: (id) => ref.read(whatsAppProvider.notifier).answer(q.chatPersonId, id),
    );
  }
}
