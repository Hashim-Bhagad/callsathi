/// One topic: what each Person said about it, newest call first, each line
/// opening that moment of its call. When two or more suppliers gave a price,
/// a short comparison sits on top, built from those calls without the User
/// picking anything.
library;

import 'package:callsathi_core/memory.dart'
    show QuoteColumn, QuoteComparison, QuoteField, RowVerdict, Topic, TopicBit, removeFromTopic, renameTopic, restoreToTopic;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/clock.dart';
import '../../data/providers.dart';
import '../../data/quote_compare.dart' show quoteComparisonProvider;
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
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final calls = <int, List<TopicBit>>{};
    for (final b in topic.bits) {
      calls.putIfAbsent(b.callId, () => []).add(b);
    }
    return Scaffold(
      appBar: AppBar(
        actions: [
          PopupMenuButton<String>(
            key: const Key('topicMenu'),
            tooltip: 'More',
            onSelected: (_) => _rename(topic),
            itemBuilder: (_) => const [PopupMenuItem(key: Key('topicRename'), value: 'rename', child: Text('Rename'))],
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: ListView(
        key: const Key('topicPage'),
        padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, 40),
        children: [
          Text(topic.title, style: t.headlineSmall),
          const SizedBox(height: Space.xs),
          Text(topicMeta(topic), style: mono),
          if (topic.isSample || topic.byUser) ...[
            const SizedBox(height: Space.sm),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [if (topic.byUser) const Tag('Named by you'), if (topic.isSample) const Tag.sample()],
            ),
          ],
          if (topic.hasQuotes) _TopicQuotes(callIds: topic.quoteCallIds),
          const SizedBox(height: Space.lg),
          const Eyebrow('Who said what'),
          const SizedBox(height: Space.xs),
          for (final MapEntry(key: callId, value: bits) in calls.entries)
            _CallGroup(
              bits: bits,
              // A topic needs at least one call.
              canRemove: calls.length > 1,
              onRemove: () => _remove(topic, callId),
            ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ quotes

/// Who quoted what, at a glance: the unit price (or the total), "Lowest"
/// only where the comparison can say so, and what is still to ask. Hidden
/// when fewer than two quotes have a number to compare.
class _TopicQuotes extends ConsumerWidget {
  const _TopicQuotes({required this.callIds});
  final List<int> callIds;

  static String _short(QuoteField f) => switch (f) {
    QuoteField.gst => 'GST',
    _ => f.label.toLowerCase(),
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(quoteComparisonProvider(callIds.join(',')));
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
    return Padding(
      padding: const EdgeInsets.only(top: Space.lg),
      child: SectionCard(
        key: const Key('topicQuotes'),
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.lg, Space.sm),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Eyebrow(field == QuoteField.unitPrice ? 'Quotes · unit price' : 'Quotes · total'),
            const SizedBox(height: Space.xs),
            for (final col in c.columns)
              _QuoteLine(column: col, field: field, lowest: verdict.lowest.contains(col.callId)),
            if (verdict.note case final note?) ...[
              const SizedBox(height: Space.xs),
              Text(note, key: const Key('topicQuoteNote'), style: t.bodySmall),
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

/// "Ramesh  ₹600 per box  LOWEST": taps open the line it was said on.
class _QuoteLine extends StatelessWidget {
  const _QuoteLine({required this.column, required this.field, required this.lowest});
  final QuoteColumn column;
  final QuoteField field;
  final bool lowest;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cell = column[field];
    final src = cell?.source;
    final value = cell?.text ?? field.question;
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
            padding: const EdgeInsets.symmetric(vertical: Space.xs),
            child: Row(
              children: [
                Expanded(child: Text(column.supplier, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleSmall)),
                const SizedBox(width: Space.sm),
                Flexible(
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      Text(
                        value,
                        textAlign: TextAlign.end,
                        style: cell == null
                            ? t.bodySmall?.copyWith(color: Palette.grey500)
                            : CsType.of(context).mono.copyWith(fontSize: 14),
                      ),
                      if (lowest) const Tag('Lowest', icon: Icons.south, color: Palette.mint400),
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

/// One call: who and when, then each line said about the topic.
class _CallGroup extends StatelessWidget {
  const _CallGroup({required this.bits, required this.canRemove, required this.onRemove});
  final List<TopicBit> bits;
  final bool canRemove;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final first = bits.first;
    return Padding(
      padding: const EdgeInsets.only(top: Space.sm),
      child: Card(
        key: ValueKey('topicCall-${first.callId}'),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.xs, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(first.person, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleSmall),
                        Text(formatWhen(first.startedAt), style: mono),
                      ],
                    ),
                  ),
                  if (canRemove)
                    PopupMenuButton<String>(
                      key: ValueKey('topicCallMenu-${first.callId}'),
                      tooltip: 'More for this call',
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
            ),
            for (final b in bits) _Line(bit: b),
            const SizedBox(height: Space.xs),
          ],
        ),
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
        onTap: () => context.push(Routes.call(bit.callId, atMs: bit.atMs)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Shape.minTouch),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Icon(Icons.play_arrow_rounded, size: 16, color: Palette.amber500),
                ),
                const SizedBox(width: Space.xs),
                Text(at, style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.amber500)),
                const SizedBox(width: Space.sm),
                Expanded(child: Text(bit.line, style: t.bodyMedium)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
