/// One topic: what each Person said about it, newest call first, each line
/// opening that moment of its call. When two or more suppliers gave a price,
/// a short comparison sits on top, built from those calls without the User
/// picking anything.
library;

import 'package:callsathi_core/memory.dart'
    show QuoteCell, QuoteColumn, QuoteComparison, QuoteField, RowVerdict, Topic, TopicBit, removeFromTopic, renameTopic, restoreToTopic;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../data/topics.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import 'topics_view.dart' show topicMeta;

class TopicScreen extends ConsumerStatefulWidget {
  const TopicScreen({super.key, required this.topicKey});

  /// `Topic.key`, or any line's key the topic still holds.
  final String topicKey;

  @override
  ConsumerState<TopicScreen> createState() => _TopicScreenState();
}

class _TopicScreenState extends ConsumerState<TopicScreen> {
  /// Follows the topic when the call its key came from is taken out.
  late String _key = widget.topicKey;

  int get _now => appNow().millisecondsSinceEpoch;

  Future<void> _rename(Topic topic) async {
    // Read before the dialog: this page may be gone when it closes.
    final actions = ref.read(memoryActionsProvider);
    final title = TextEditingController(text: topic.title);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [title],
        child: AlertDialog(
          scrollable: true,
          title: const Text('Rename topic'),
          content: TextField(
            key: const Key('topicTitleField'),
            controller: title,
            autofocus: true,
            maxLength: 60,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.done,
            decoration: const InputDecoration(
              labelText: 'Title',
              helperText: 'Give two topics the same title to join them.',
              helperMaxLines: 3,
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ListenableBuilder(
              listenable: title,
              builder: (_, _) => TextButton(
                key: const Key('topicRenameSave'),
                onPressed: title.text.trim().isEmpty ? null : () => Navigator.pop(ctx, true),
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
    final text = title.text.trim();
    if (ok != true || text.isEmpty || text == topic.title) return;
    actions.run((r) => renameTopic(r.memory, topic, text, nowMs: _now));
  }

  void _remove(Topic topic, int callId) {
    final actions = ref.read(memoryActionsProvider);
    final messenger = ScaffoldMessenger.of(context);
    final rest = topic.bits.where((b) => b.callId != callId).firstOrNull;
    if (rest != null) setState(() => _key = '${rest.callId}-${rest.passageIdx}');
    actions.run((r) => removeFromTopic(r.memory, topic, callId, nowMs: _now));
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Taken out of this topic.'),
          action: SnackBarAction(
            label: 'Undo',
            onPressed: () => actions.run((r) => restoreToTopic(r.memory, topic, callId, nowMs: appNow().millisecondsSinceEpoch)),
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final topic = ref.watch(topicProvider(_key));
    if (topic == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const EmptyState(
          key: Key('topicGone'),
          icon: Icons.layers_clear_outlined,
          title: 'This topic is no longer here',
          body: 'Its calls were taken out of it or are no longer in Memory.',
        ),
      );
    }
    final t = Theme.of(context).textTheme;
    final calls = <int, List<TopicBit>>{};
    for (final b in topic.bits) {
      calls.putIfAbsent(b.callId, () => []).add(b);
    }
    final people = {for (final p in ref.watch(peopleProvider)) p.id: p};
    // Who said what, newest call first, under a heading for each day.
    final timeline = <Widget>[];
    String? day;
    for (final MapEntry(key: callId, value: bits) in calls.entries) {
      final d = formatDayHeading(bits.first.startedAt);
      if (d != day) {
        day = d;
        timeline.add(
          Padding(
            padding: EdgeInsets.only(top: timeline.isEmpty ? Space.xs : Space.xl, bottom: Space.xs),
            child: Text(d, style: t.labelLarge?.copyWith(color: Palette.grey500)),
          ),
        );
      }
      timeline.add(
        _CallGroup(
          bits: bits,
          person: people[bits.first.personId],
          // A topic needs at least one call.
          canRemove: calls.length > 1,
          onRemove: () => _remove(topic, callId),
        ),
      );
    }
    return SampleScope(
      labelled: topic.isSample,
      child: Scaffold(
        appBar: AppBar(
          title: topic.isSample ? const Tag('Sample', key: Key('sampleTitleTag')) : null,
          actions: [
            PopupMenuButton<String>(
              key: const Key('topicMenu'),
              tooltip: 'More',
              onSelected: (_) => _rename(topic),
              itemBuilder: (_) => const [PopupMenuItem(key: Key('topicRename'), value: 'rename', child: Text('Rename'))],
            ),
            const SizedBox(width: Space.xs),
          ],
        ),
        body: ListView(
          key: const Key('topicPage'),
          padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, 40),
          children: [
            Text(topic.title, style: t.headlineSmall?.copyWith(fontSize: 24, height: 1.2)),
            const SizedBox(height: Space.xs),
            Text(topicMeta(topic), style: t.bodyMedium?.copyWith(color: Palette.grey500)),
            if (topic.byUser) ...[const SizedBox(height: Space.sm), const Align(alignment: Alignment.centerLeft, child: Tag('Named by you'))],
            // The prices lead when there are some to compare.
            if (topic.hasQuotes) _TopicQuotes(topicKey: _key, callIds: topic.quoteCallIds, people: people),
            const SectionTitle('Who said what'),
            ...timeline,
          ],
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ quotes

/// Who quoted what, at a glance: one line per supplier with the price large,
/// the lowest said in words where the comparison can say so, and what is
/// still to ask. Hidden when fewer than two quotes have a number to compare.
class _TopicQuotes extends ConsumerWidget {
  const _TopicQuotes({required this.topicKey, required this.callIds, required this.people});
  final String topicKey;
  final List<int> callIds;
  final Map<int, PersonRow> people;

  static String _short(QuoteField f) => switch (f) {
    QuoteField.gst => 'GST',
    _ => f.label.toLowerCase(),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(topicQuotesProvider(topicKey));
    if (c == null) return const SizedBox.shrink();
    int priced(QuoteField f) => c.columns.where((col) => col[f] != null).length;
    final field = priced(QuoteField.unitPrice) >= QuoteComparison.minCalls
        ? QuoteField.unitPrice
        : priced(QuoteField.total) >= QuoteComparison.minCalls
        ? QuoteField.total
        : null;
    if (field == null) return const SizedBox.shrink();
    final RowVerdict verdict = field == QuoteField.unitPrice ? c.unitPrice : c.total;
    final t = Theme.of(context).textTheme;
    final asks = [
      for (final col in c.columns)
        if (col.missing.isNotEmpty) col,
    ];
    final lowest = [
      for (final col in c.columns)
        if (verdict.lowest.contains(col.callId) && col[field] != null) col,
    ];
    final what = field == QuoteField.unitPrice ? 'unit price' : 'total';
    return Padding(
      padding: const EdgeInsets.only(top: Space.xl),
      child: SectionCard(
        key: const Key('topicQuotes'),
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.xs),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Quotes, by $what', style: t.titleSmall),
            // The answer in words first: who is lowest, or why no one is.
            if (lowest.isNotEmpty) ...[
              const SizedBox(height: Space.xs),
              Text(
                lowest.length == 1
                    ? '${lowest.single.supplier} is lowest, at ${lowest.single[field]!.text}.'
                    : '${lowest.map((l) => l.supplier).join(' and ')} are lowest, at ${lowest.first[field]!.text}.',
                key: const Key('topicLowestWords'),
                style: t.bodyLarge,
              ),
            ] else if (verdict.note case final note?) ...[
              const SizedBox(height: Space.xs),
              Text(note, key: const Key('topicQuoteNote'), style: t.bodyMedium?.copyWith(color: Palette.grey500)),
            ],
            const SizedBox(height: Space.xs),
            for (final (i, col) in c.columns.indexed) ...[
              if (i > 0) const Divider(height: 1),
              _QuoteLine(
                column: col,
                field: field,
                person: people[col.personId],
                lowest: verdict.lowest.contains(col.callId),
              ),
            ],
            if (lowest.isNotEmpty && verdict.note != null) ...[
              const SizedBox(height: Space.xs),
              Text(verdict.note!, key: const Key('topicQuoteNote'), style: t.bodySmall),
            ],
            if (asks.isNotEmpty) ...[
              const SizedBox(height: Space.sm),
              for (final col in asks)
                Padding(
                  padding: const EdgeInsets.only(top: Space.xs),
                  child: Text(
                    'Ask ${col.supplier}: ${col.missing.map(_short).join(', ')}?',
                    style: t.bodySmall,
                  ),
                ),
            ],
            const SizedBox(height: Space.xs),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('openFullComparison'),
                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: Space.xs)),
                onPressed: () => context.push(Routes.compareQuotes(callIds)),
                icon: const Icon(Icons.table_chart_outlined, size: 18),
                label: const Text('Open full comparison'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The price said, split into the amount (large, in mono) and the rest of
/// the words ("per kg"). The whole text stays one line of words for
/// TalkBack and for search.
TextSpan quoteSpan(BuildContext context, QuoteCell cell, {double size = 20}) {
  final paise = cell.paise;
  final amount = paise == null ? null : formatPaise(paise);
  final mono = CsType.of(context).mono;
  if (amount == null || !cell.text.startsWith(amount)) {
    return TextSpan(text: cell.text, style: mono.copyWith(fontSize: size * 0.75));
  }
  return TextSpan(
    children: [
      TextSpan(text: amount, style: mono.copyWith(fontSize: size, fontWeight: FontWeight.w500, height: 1.2)),
      TextSpan(
        text: cell.text.substring(amount.length),
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.grey500),
      ),
    ],
  );
}

/// "[R] Ramesh, Mon 14 Dec   ₹600 per box  LOWEST": taps open the line it
/// was said on.
class _QuoteLine extends StatelessWidget {
  const _QuoteLine({required this.column, required this.field, required this.lowest, this.person});
  final QuoteColumn column;
  final QuoteField field;
  final PersonRow? person;
  final bool lowest;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cell = column[field];
    final src = cell?.source;
    final value = cell?.text ?? field.question;
    final p = person;
    return Semantics(
      button: src != null,
      label: '${column.supplier}: $value${lowest ? '. Lowest' : ''}',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('topicQuote-${column.callId}'),
        onTap: src == null ? null : () => context.push(Routes.call(src.callId, atMs: src.tMs)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Shape.minTouch),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Row(
              children: [
                if (p != null) ...[PersonAvatar(person: p, size: 32), const SizedBox(width: Space.md)],
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(column.supplier, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleSmall),
                      Text(formatDayHeading(column.startedAt), style: t.bodySmall),
                    ],
                  ),
                ),
                const SizedBox(width: Space.sm),
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (cell == null)
                        Text(value, textAlign: TextAlign.end, style: t.bodySmall)
                      else
                        Text.rich(quoteSpan(context, cell), textAlign: TextAlign.end),
                      if (lowest) ...[
                        const SizedBox(height: Space.xs),
                        const Tag('Lowest', icon: Icons.south, color: Palette.mint400),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ------------------------------------------------------------------ lines

/// One call on the timeline: the Person's face and name, the time, then
/// each line said about the topic.
class _CallGroup extends StatelessWidget {
  const _CallGroup({required this.bits, required this.canRemove, required this.onRemove, this.person});
  final List<TopicBit> bits;
  final PersonRow? person;
  final bool canRemove;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final first = bits.first;
    final p = person;
    return Padding(
      key: ValueKey('topicCall-${first.callId}'),
      padding: const EdgeInsets.only(top: Space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: Space.xs),
            child: p == null ? const SizedBox.square(dimension: 36) : PersonAvatar(person: p, size: 36),
          ),
          const SizedBox(width: Space.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: first.person, style: t.titleSmall),
                            TextSpan(text: '\u2002${formatClock(first.startedAt)}', style: mono),
                          ],
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (canRemove)
                      PopupMenuButton<String>(
                        key: ValueKey('topicCallMenu-${first.callId}'),
                        tooltip: 'More for this call',
                        icon: const Icon(Icons.more_horiz, color: Palette.grey500),
                        onSelected: (_) => onRemove(),
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            key: ValueKey('notPartOf-${first.callId}'),
                            value: 'remove',
                            child: const Text('Not part of this'),
                          ),
                        ],
                      )
                    else
                      const SizedBox(height: Shape.minTouch),
                  ],
                ),
                for (final b in bits) _Line(bit: b),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.bit});
  final TopicBit bit;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final at = formatOffset(bit.atMs);
    return Semantics(
      button: true,
      label: '${bit.line}. Open the call at $at',
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('topicLine-${bit.callId}-${bit.passageIdx}'),
        borderRadius: BorderRadius.circular(Shape.radiusSmall),
        onTap: () => context.push(Routes.call(bit.callId, atMs: bit.atMs)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Shape.minTouch),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.xs + Space.xxs),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(bit.line, style: t.bodyLarge)),
                const SizedBox(width: Space.sm),
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.play_arrow_rounded, size: 16, color: Palette.amber500),
                      Text(at, style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.amber500)),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
