/// "Compare quotes": pick 2 to 5 calls about one purchase, then see one
/// column per supplier. Every cell opens the line it came from (and plays
/// from there when the call still has its audio). A term nobody said is a
/// question to ask. "Lowest" shows only when units and GST match.
library;

import 'package:callsathi_core/callsathi_core.dart' show CallDirection;
import 'package:callsathi_core/memory.dart'
    show QuoteCell, QuoteColumn, QuoteComparison, QuoteField, QuoteOrigin, QuoteReadResult, RowVerdict;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/providers.dart';
import '../../data/quote_compare.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import 'topic_screen.dart' show quoteSpan;

// ------------------------------------------------------------------ picker

/// Pick the calls to compare. [withCallId] starts picked and first ("Compare
/// quotes" on a call's page).
class PickQuotesScreen extends ConsumerStatefulWidget {
  const PickQuotesScreen({super.key, this.withCallId});
  final int? withCallId;

  @override
  ConsumerState<PickQuotesScreen> createState() => _PickQuotesScreenState();
}

class _PickQuotesScreenState extends ConsumerState<PickQuotesScreen> {
  late final List<int> _picked = [?widget.withCallId];

  void _toggle(int id) {
    setState(() {
      if (_picked.contains(id)) {
        _picked.remove(id);
      } else if (_picked.length >= QuoteComparison.maxCalls) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: Text('Pick up to 5 calls.')));
      } else {
        _picked.add(id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final repo = ref.watch(memoryRepoProvider);
    // Calls with something said: a missed call or one still going on has no quote.
    final calls = [
      for (final c in repo.calls(limit: 150))
        if (c.direction != CallDirection.missed && !c.inProgress) c,
    ];
    // The call this was opened from leads, however old it is.
    final from = widget.withCallId == null ? null : repo.call(widget.withCallId!);
    final ordered = [?from, ...calls.where((c) => c.id != widget.withCallId)];
    final n = _picked.length;
    final ready = n >= QuoteComparison.minCalls;

    return Scaffold(
      appBar: AppBar(title: const Text('Compare quotes')),
      body: ordered.isEmpty
          ? const EmptyState(
              icon: Icons.compare_arrows,
              title: 'No calls to compare yet',
              body: 'Call two or three suppliers about the same item, then come back here.',
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 120),
              itemCount: ordered.length + 1,
              separatorBuilder: (_, i) => i == 0 ? const SizedBox.shrink() : const Divider(indent: 16, endIndent: 16),
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
                    child: Text(
                      'Pick 2 to 5 calls about the same purchase.',
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette.grey500),
                    ),
                  );
                }
                final c = ordered[i - 1];
                return _PickTile(call: c, picked: _picked.contains(c.id), onTap: () => _toggle(c.id));
              },
            ),
      bottomNavigationBar: ordered.isEmpty
          ? null
          : SafeArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: PrimaryAction(
                  key: const Key('compareQuotesGo'),
                  label: ready ? 'Compare $n calls' : (n == 1 ? 'Pick one more call' : 'Pick 2 calls'),
                  icon: Icons.compare_arrows,
                  onPressed: ready ? () => context.pushReplacement(Routes.compareQuotes(_picked)) : null,
                ),
              ),
            ),
    );
  }
}

class _PickTile extends StatelessWidget {
  const _PickTile({required this.call, required this.picked, required this.onTap});
  final CallRow call;
  final bool picked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final line = call.summary.length > 1 ? call.summary[1] : call.summary.firstOrNull;
    return CheckboxListTile(
      key: ValueKey('pick-${call.id}'),
      value: picked,
      onChanged: (_) => onTap(),
      controlAffinity: ListTileControlAffinity.leading,
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      title: Text(call.person.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.titleSmall),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(formatWhen(call.startedAt), style: mono),
          if (line != null) Text(line, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
          if (call.isSample) const Padding(padding: EdgeInsets.only(top: 4), child: Tag.sample()),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------ table

class CompareQuotesScreen extends ConsumerStatefulWidget {
  const CompareQuotesScreen({super.key, required this.callIds});
  final List<int> callIds;

  @override
  ConsumerState<CompareQuotesScreen> createState() => _CompareQuotesScreenState();
}

class _CompareQuotesScreenState extends ConsumerState<CompareQuotesScreen> {
  bool _reading = false;

  String get _key => widget.callIds.join(',');

  Future<void> _read(QuoteComparison c) async {
    setState(() => _reading = true);
    QuoteReadResult r;
    try {
      r = await ref.read(readQuoteDetailsProvider)([
        for (final col in c.columns)
          if (col.canRead) col.callId,
      ]);
    } on Object {
      r = const QuoteReadResult(failed: 1);
    }
    if (!mounted) return;
    setState(() => _reading = false);
    String calls(int n) => n == 1 ? '1 call' : '$n calls';
    final text = r.offline
        ? 'No network. Nothing was sent.'
        : r.failed > 0
        ? "Couldn't read ${calls(r.failed)}. Try again."
        : r.read > 0
        ? 'Read ${calls(r.read)}. New details are marked "Read by AI".'
        : 'Nothing new to read.';
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final c = ref.watch(quoteComparisonProvider(_key));
    final t = Theme.of(context).textTheme;
    final cols = c.columns;
    final readable = [
      for (final col in cols)
        if (col.canRead) col,
    ];
    // Every quote a Sample: the title says so once, the columns do not.
    final allSample = cols.isNotEmpty && cols.every((col) => col.isSample);

    return SampleScope(
      labelled: allSample,
      child: Scaffold(
        appBar: AppBar(title: ScreenTitle('Compare quotes', sample: allSample)),
        body: cols.length < QuoteComparison.minCalls
            ? EmptyState(
                icon: Icons.compare_arrows,
                title: 'Pick at least 2 calls',
                body: c.leftOut > 0
                    ? "Some calls can't be shown: a Private person, a missed call, or a call no longer in Memory."
                    : null,
                action: TextButton(
                  onPressed: () => context.pushReplacement(Routes.pickQuotes()),
                  child: const Text('Pick calls'),
                ),
              )
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
                children: [
                  Text('Tap a value to hear where it was said.', style: t.bodySmall?.copyWith(color: Palette.grey500)),
                  if (c.leftOut > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        '${c.leftOut == 1 ? '1 call is' : '${c.leftOut} calls are'} not shown: a Private person, a missed call, or gone from Memory.',
                        style: t.bodySmall?.copyWith(color: Palette.grey500),
                      ),
                    ),
                  const SizedBox(height: Space.md),
                  // Two or three quotes fit side by side on a phone; more scroll
                  // sideways, one column each.
                  if (cols.length <= _FitTable.maxColumns)
                    _FitTable(key: const Key('quoteTable'), comparison: c)
                  else
                    Card(
                      clipBehavior: Clip.antiAlias,
                      child: SingleChildScrollView(
                        key: const Key('quoteTable'),
                        scrollDirection: Axis.horizontal,
                        child: _Table(comparison: c),
                      ),
                    ),
                  const SizedBox(height: Space.md),
                  _Verdicts(comparison: c),
                  _AskList(columns: cols),
                  if (readable.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    PrimaryAction(
                      key: const Key('readQuoteDetails'),
                      label: 'Read quote details',
                      icon: Icons.auto_awesome_outlined,
                      busy: _reading,
                      onPressed: () => _read(c),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Sends only the price lines of ${readable.length == 1 ? 'this call' : 'these ${readable.length} calls'} to the AI to fill gaps. Once per call.',
                      textAlign: TextAlign.center,
                      style: t.bodySmall?.copyWith(color: Palette.grey500),
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}

class _Table extends StatelessWidget {
  const _Table({required this.comparison});
  final QuoteComparison comparison;

  static const _labelWidth = 104.0;
  static const _colWidth = 164.0;

  @override
  Widget build(BuildContext context) {
    final cols = comparison.columns;
    final label = Theme.of(context).textTheme.bodySmall;
    Widget labelCell(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
      child: Text(text, style: label),
    );
    RowVerdict? verdictFor(QuoteField f) => switch (f) {
      QuoteField.unitPrice => comparison.unitPrice,
      QuoteField.total => comparison.total,
      _ => null,
    };
    return Table(
      defaultColumnWidth: const FixedColumnWidth(_colWidth),
      columnWidths: const {0: FixedColumnWidth(_labelWidth)},
      defaultVerticalAlignment: TableCellVerticalAlignment.top,
      border: const TableBorder(
        horizontalInside: BorderSide(color: Palette.separator),
        verticalInside: BorderSide(color: Palette.separator),
      ),
      children: [
        TableRow(
          decoration: const BoxDecoration(color: Palette.ink2),
          children: [
            const SizedBox.shrink(),
            for (final col in cols) _Header(column: col),
          ],
        ),
        for (final f in QuoteField.values)
          TableRow(
            children: [
              labelCell(f.label),
              for (final col in cols)
                _Cell(
                  key: ValueKey('cell-${col.callId}-${f.wire}'),
                  field: f,
                  column: col,
                  cell: col[f],
                  lowest: verdictFor(f)?.lowest.contains(col.callId) ?? false,
                ),
            ],
          ),
      ],
    );
  }
}

/// The comparison for two or three quotes, with no sideways scrolling: the
/// suppliers across the top once, then for each term its name and the
/// values side by side under it.
class _FitTable extends StatelessWidget {
  const _FitTable({super.key, required this.comparison});
  final QuoteComparison comparison;

  static const maxColumns = 3;

  @override
  Widget build(BuildContext context) {
    final cols = comparison.columns;
    final t = Theme.of(context).textTheme;
    RowVerdict? verdictFor(QuoteField f) => switch (f) {
      QuoteField.unitPrice => comparison.unitPrice,
      QuoteField.total => comparison.total,
      _ => null,
    };
    Widget across(List<Widget> cells) => IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, w) in cells.indexed) ...[
            if (i > 0) const VerticalDivider(width: 1, thickness: 1, color: Palette.separator),
            Expanded(child: w),
          ],
        ],
      ),
    );
    return Card(
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ColoredBox(
            color: Palette.ink2,
            child: across([for (final col in cols) _Header(column: col, compact: true)]),
          ),
          for (final f in QuoteField.values) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.md, 0),
              child: Text(f.label, style: t.bodySmall),
            ),
            across([
              for (final col in cols)
                _Cell(
                  key: ValueKey('cell-${col.callId}-${f.wire}'),
                  field: f,
                  column: col,
                  cell: col[f],
                  lowest: verdictFor(f)?.lowest.contains(col.callId) ?? false,
                  compact: true,
                ),
            ]),
          ],
        ],
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.column, this.compact = false});
  final QuoteColumn column;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      onTap: () => context.push(Routes.call(column.callId)),
      child: Padding(
        padding: EdgeInsets.all(compact ? Space.sm + Space.xxs : Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(column.supplier, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleSmall),
            if (column.role != null)
              Text(column.role!, maxLines: 1, overflow: TextOverflow.ellipsis, style: t.bodySmall),
            const SizedBox(height: 2),
            Text(
              formatWhen(column.startedAt),
              style: CsType.of(context).mono.copyWith(fontSize: 11, color: Palette.grey500),
            ),
            if (column.isSample) const Padding(padding: EdgeInsets.only(top: 4), child: Tag.sample()),
          ],
        ),
      ),
    );
  }
}

class _Cell extends StatelessWidget {
  const _Cell({
    super.key,
    required this.field,
    required this.column,
    required this.cell,
    required this.lowest,
    this.compact = false,
  });
  final QuoteField field;

  /// In [_FitTable]: tighter, beside two other cells.
  final bool compact;
  final QuoteColumn column;
  final QuoteCell? cell;
  final bool lowest;

  static const _numeric = {QuoteField.quantity, QuoteField.unitPrice, QuoteField.total, QuoteField.freight};

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final small = t.bodySmall?.copyWith(color: Palette.grey500, fontSize: 11);
    final c = cell;
    if (c == null) {
      return Semantics(
        container: true,
        label: field.question,
        excludeSemantics: true,
        child: Padding(
          padding: EdgeInsets.all(compact ? Space.sm + Space.xxs : Space.md),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 1),
                child: Icon(Icons.help_outline, size: 14, color: Palette.grey500),
              ),
              const SizedBox(width: 6),
              // The row already names the term; a screen reader hears it whole.
              Expanded(
                child: Text('Not said: ask', style: t.bodySmall?.copyWith(color: Palette.grey500)),
              ),
            ],
          ),
        ),
      );
    }
    final src = c.source;
    final at = src?.tMs;
    final from = switch (c.origin) {
      QuoteOrigin.said => at == null ? 'Said on the call' : 'Said at ${formatOffset(at)}',
      QuoteOrigin.recap => at == null ? 'From the recap' : 'From the recap, ${formatOffset(at)}',
      QuoteOrigin.worked => 'Worked out',
      QuoteOrigin.ai => at == null ? 'Read by AI' : 'Read by AI, ${formatOffset(at)}',
    };
    final plays = column.hasAudio && at != null;
    final money = c.paise != null && {QuoteField.unitPrice, QuoteField.total, QuoteField.freight}.contains(field);
    // Mono only for numbers: "Free delivery" is words.
    final value = _numeric.contains(field) && c.text.contains(RegExp(r'\d'))
        ? CsType.of(context).mono.copyWith(fontSize: 14)
        : t.bodyMedium;
    return Semantics(
      button: src != null,
      label: '${field.label}: ${c.text}. $from',
      excludeSemantics: true,
      child: InkWell(
        onTap: src == null ? null : () => context.push(Routes.call(src.callId, atMs: at)),
        child: Padding(
          padding: EdgeInsets.all(compact ? Space.sm + Space.xxs : Space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // A price reads large, in mono, with its unit in words after it.
              if (money)
                // Large text shrinks a price to its column: never a broken number.
                largeText(context)
                    ? FittedBox(fit: BoxFit.scaleDown, child: Text.rich(quoteSpan(context, c, size: 17)))
                    : Text.rich(quoteSpan(context, c, size: 17))
              else
                Text(c.text, style: value),
              if (lowest)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Tag('Lowest', icon: Icons.south, color: Palette.mint400),
                ),
              if (c.note != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(c.note!, style: small),
                ),
              const SizedBox(height: 4),
              Row(
                children: [
                  if (src != null) ...[
                    Icon(plays ? Icons.play_arrow_rounded : Icons.subject, size: 13, color: Palette.amber500),
                    const SizedBox(width: 3),
                  ],
                  Flexible(
                    child: Text(from, style: small?.copyWith(color: src == null ? Palette.grey500 : Palette.amber500)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Why a row has no "lowest", or the caveat beside it.
class _Verdicts extends StatelessWidget {
  const _Verdicts({required this.comparison});
  final QuoteComparison comparison;

  @override
  Widget build(BuildContext context) {
    final lines = [
      if (comparison.unitPrice.note case final n?) ('Unit price', n),
      if (comparison.total.note case final n?) ('Total', n),
    ];
    if (lines.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Before you decide', style: t.titleSmall),
          for (final (row, note) in lines)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '$row: ', style: t.titleSmall),
                    TextSpan(text: note),
                  ],
                ),
                style: t.bodyMedium,
              ),
            ),
        ],
      ),
    );
  }
}

/// What to ask each supplier on the next call.
class _AskList extends StatelessWidget {
  const _AskList({required this.columns});
  final List<QuoteColumn> columns;

  static String _short(QuoteField f) => switch (f) {
    QuoteField.gst => 'GST',
    _ => f.label.toLowerCase(),
  };

  @override
  Widget build(BuildContext context) {
    final asks = [
      for (final c in columns)
        if (c.missing.isNotEmpty) c,
    ];
    if (asks.isEmpty) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: SectionCard(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Ask on your next call', style: t.titleSmall),
            for (final c in asks)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: '${c.supplier}: ', style: t.titleSmall),
                      TextSpan(text: c.missing.map(_short).join(', ')),
                    ],
                  ),
                  style: t.bodyMedium,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
