/// Voice models: one card per VoiceGuard model, with what it is good at, the
/// one in use and why, and our internal test numbers as bars.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/platform_api.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart' show isNpuProvider;
import '../../ui/segment_bar.dart';
import 'on_phone_ai_screen.dart' show onPhoneAiFactsProvider;
import 'voice_models.dart';

/// One colour per model, the same on every chart.
Color seriesColor(String key) => switch (key) {
  'pair' => Palette.amber500,
  'xlsr' => Palette.paper,
  _ => Palette.grey500,
};

class VoiceModelsScreen extends ConsumerStatefulWidget {
  const VoiceModelsScreen({super.key, this.focusId});

  /// A model id to show first and open (from a call's "Checked by").
  final String? focusId;

  @override
  ConsumerState<VoiceModelsScreen> createState() => _VoiceModelsScreenState();
}

class _VoiceModelsScreenState extends ConsumerState<VoiceModelsScreen> {
  late final Set<String> _open = {?lookupVoiceModel(widget.focusId)?.model.key};

  @override
  Widget build(BuildContext context) {
    final facts = ref.watch(onPhoneAiFactsProvider).value;
    final active = lookupVoiceModel(facts?.modelId);
    final first = lookupVoiceModel(widget.focusId)?.model ?? active?.model;
    final ordered = [?first, ...voiceModels.where((m) => m != first)];
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Voice models')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, 40),
        children: [
          Text(
            'VoiceGuard listens for signs that the voice on a call is AI-made. '
            'The app runs one of these models, picked for this phone.',
            style: t.bodyMedium?.copyWith(color: Palette.grey500),
          ),
          if (facts != null && facts.modelId == OnPhoneAiFacts.notChecked) ...[
            const SizedBox(height: Space.md),
            Text('No voice model has been checked on this phone yet.', style: t.bodySmall),
          ] else if (facts != null && active == null) ...[
            const SizedBox(height: Space.md),
            Text('This phone reports ${facts.modelId}, a model not listed here.', style: t.bodySmall),
          ],
          for (final (i, m) in ordered.indexed) ...[
            // The model in use leads under its own heading; the rest follow.
            if (i == 0 && active?.model == m)
              const SectionTitle('In use', top: Space.xl)
            else if (i == 0)
              const SizedBox(height: Space.lg)
            else if (i == 1 && active?.model == ordered.first)
              const SectionTitle('Other models', top: Space.lg),
            VoiceModelCard(
              model: m,
              active: active?.model == m ? active : null,
              facts: facts,
              open: _open.contains(m.key),
              onToggle: () => setState(() => _open.contains(m.key) ? _open.remove(m.key) : _open.add(m.key)),
            ),
            const SizedBox(height: Space.md),
          ],
          const SizedBox(height: Space.xs),
          const _Caveat(),
        ],
      ),
    );
  }
}

class VoiceModelCard extends StatelessWidget {
  const VoiceModelCard({
    super.key,
    required this.model,
    required this.active,
    required this.facts,
    required this.open,
    required this.onToggle,
  });
  final VoiceModel model;

  /// Set when this model runs on the phone (with the NPU variant, if so).
  final ({VoiceModel model, ModelVariant? variant})? active;
  final OnPhoneAiFacts? facts;
  final bool open;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final inUse = active != null;
    final variant = active?.variant;
    final f = facts;
    final measured = inUse && f != null ? f.msPerWindow : null;
    final npuHere = variant != null || (inUse && f != null && isNpuProvider(f.executionProvider));
    final details = open
        ? _Details(model: model, measuredMs: measured, npuHere: npuHere)
        : const SizedBox(width: double.infinity);
    return PressScale(
      child: Card(
        key: Key('voiceModel.${model.key}'),
        clipBehavior: Clip.antiAlias,
        shape: inUse
            ? RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(Shape.radius),
                side: BorderSide(color: Palette.amber500.withValues(alpha: 0.55)),
              )
            : null,
        child: InkWell(
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.all(Space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: Space.sm,
                    runSpacing: Space.xs,
                    children: [
                      Text(model.name, style: t.titleLarge),
                      if (inUse)
                        Tag(
                          variant == null ? 'In use' : 'In use, NPU',
                          key: const Key('inUseBadge'),
                          color: Palette.amber500,
                          icon: Icons.check,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: Space.xs),
                Text(model.description, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
                const SizedBox(height: Space.lg),
                _FactStrip(model: model, variant: variant, inUse: inUse, npuHere: npuHere, measuredMs: measured),
                if (inUse) ...[
                  const SizedBox(height: Space.md),
                  _Reason(inUseReason(modelId: f!.modelId, msPerWindow: f.msPerWindow, xlsrTooSlowMs: f.xlsrTooSlowMs)),
                ],
                const SizedBox(height: Space.lg),
                _Headline(model: model),
                // AnimatedSize with a zero duration trips a layout assert,
                // so reduced motion skips it.
                if (reduce)
                  details
                else
                  AnimatedSize(
                    duration: Motion.step,
                    curve: Curves.easeOutCubic,
                    alignment: Alignment.topCenter,
                    child: details,
                  ),
                const SizedBox(height: Space.sm),
                _Toggle(open: open),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// SIZE / RUNS ON / SPEED, side by side.
class _FactStrip extends StatelessWidget {
  const _FactStrip({
    required this.model,
    required this.variant,
    required this.inUse,
    required this.npuHere,
    required this.measuredMs,
  });
  final VoiceModel model;
  final ModelVariant? variant;
  final bool inUse;
  final bool npuHere;
  final int? measuredMs;

  @override
  Widget build(BuildContext context) {
    final v = variant;
    final size = v?.size ?? model.size;
    final (where, whereNote) = switch (model) {
      _ when npuHere => ('NPU', 'FP16'),
      VoiceModel(bundled: true) => ('CPU', 'any phone'),
      VoiceModel(:final variants) when variants.isNotEmpty && !inUse => ('CPU or NPU', 'NPU on iQOO 16'),
      _ => ('CPU', 'int8'),
    };
    final ref = (v?.speeds ?? model.speeds).first;
    final (speed, speedNote) = measuredMs != null
        ? (formatCheckTime(measuredMs!), 'on this phone')
        : (formatCheckTime(ref.ms), ref.short ?? (v != null ? 'iQOO 16' : 'Snapdragon 768G'));
    final all = [
      _Fact('Size', size, model.bundled ? 'inside the app' : 'download'),
      _Fact('Runs on', where, whereNote),
      _Fact('Per check', speed, speedNote, highlight: measuredMs != null),
    ];
    if (largeText(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: Space.sm, children: all);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (final f in all) Expanded(child: f)],
    );
  }
}

class _Fact extends StatelessWidget {
  const _Fact(this.label, this.value, this.note, {this.highlight = false});
  final String label;
  final String value;
  final String note;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final type = CsType.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label.toUpperCase(), style: type.label.copyWith(fontSize: 10)),
        const SizedBox(height: Space.xs),
        Text(value, style: type.mono.copyWith(fontSize: 16, color: highlight ? Palette.amber500 : Palette.paper)),
        Text(note, style: Theme.of(context).textTheme.bodySmall),
      ],
    );
  }
}

/// Why this model runs here.
class _Reason extends StatelessWidget {
  const _Reason(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    // A line on the card, not a box inside it.
    return SizedBox(
      key: const Key('inUseReason'),
      width: double.infinity,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(Icons.bolt_outlined, size: 16, color: Palette.amber500),
          ),
          const SizedBox(width: Space.sm),
          Expanded(
            child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette.paper)),
          ),
        ],
      ),
    );
  }
}

/// The card's one headline number, always visible.
class _Headline extends StatelessWidget {
  const _Headline({required this.model});
  final VoiceModel model;

  @override
  Widget build(BuildContext context) {
    if (!model.inTest) return const _NotInTest();
    // The first fully tested condition, else the first partly tested one.
    final all = [
      for (final g in benchGroups)
        for (final b in g.rows)
          if (model.scores[b] case final s?) (g, b, s),
    ];
    final pick = all.where((x) => !x.$3.partly).firstOrNull ?? all.firstOrNull;
    if (pick == null) return const _NotInTest();
    final (g, b, s) = pick;
    return _BenchRow(
      label: '${g.title}: ${b.label}',
      series: [(name: model.name, color: seriesColor(model.key), score: s)],
      big: true,
    );
  }
}

class _NotInTest extends StatelessWidget {
  const _NotInTest();

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        const Icon(Icons.hourglass_empty, size: 16, color: Palette.grey500),
        const SizedBox(width: Space.sm),
        Expanded(
          child: Text(
            'Not in this test yet',
            key: const Key('notInTest'),
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ),
      ],
    );
  }
}

class _Toggle extends StatelessWidget {
  const _Toggle({required this.open});
  final bool open;

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final style = Theme.of(context).textTheme.labelMedium?.copyWith(color: Palette.amber500);
    return Row(
      children: [
        Text(open ? 'Hide details' : 'Show details', style: style),
        const SizedBox(width: Space.xs),
        AnimatedRotation(
          turns: open ? 0.5 : 0,
          duration: reduce ? Duration.zero : Motion.quick,
          child: const Icon(Icons.expand_more, size: 18, color: Palette.amber500),
        ),
      ],
    );
  }
}

typedef _Series = ({String name, Color color, Score? score});

/// A condition: its name, then one bar per model. A missing score reads
/// "Not tested", never zero.
class _BenchRow extends StatelessWidget {
  const _BenchRow({required this.label, required this.series, this.big = false});
  final String label;
  final List<_Series> series;
  final bool big;

  String _say(_Series s) => switch (s.score) {
    null => '${s.name}: not tested',
    Score(:final percent, :final partly) =>
      '${s.name}: ${percent.toStringAsFixed(1)} percent${partly ? ', partly tested' : ''}',
  };

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: big ? 15 : 12.5);
    return Semantics(
      container: true,
      label: '$label. ${series.map(_say).join('. ')}',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: Space.xs + 1),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: (big ? t.bodyMedium : t.bodySmall)?.copyWith(color: Palette.paper)),
            const SizedBox(height: Space.xs + 2),
            for (final s in series)
              Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: Row(
                  children: [
                    Expanded(
                      child: switch (s.score) {
                        null => Text(
                          series.length > 1 ? '${s.name}: not tested' : 'Not tested',
                          style: CsType.of(context).label.copyWith(fontSize: 10),
                        ),
                        final score => SegmentBar(fraction: score.percent / 100, color: s.color, height: big ? 10 : 7),
                      },
                    ),
                    const SizedBox(width: Space.sm + 2),
                    SizedBox(
                      width: MediaQuery.textScalerOf(context).scale(big ? 64 : 54),
                      child: Text(
                        switch (s.score) {
                          null => '',
                          Score(:final percent, :final partly) => '${percent.toStringAsFixed(1)}%${partly ? '*' : ''}',
                        },
                        textAlign: TextAlign.right,
                        style: mono.copyWith(color: s.color == Palette.grey700 ? Palette.grey500 : s.color),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Coloured squares naming each bar.
class _Legend extends StatelessWidget {
  const _Legend(this.items, {this.partly = false, this.extra});
  final List<({String name, Color color})> items;
  final bool partly;
  final String? extra;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: Space.lg,
          runSpacing: Space.xs,
          children: [
            for (final i in items)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(color: i.color, borderRadius: BorderRadius.circular(2)),
                  ),
                  const SizedBox(width: 6),
                  Text(i.name, style: t.bodySmall?.copyWith(color: Palette.paper)),
                ],
              ),
          ],
        ),
        if (extra != null) ...[const SizedBox(height: Space.xs), Text(extra!, style: t.bodySmall)],
        if (partly) ...[
          const SizedBox(height: Space.xs),
          Text('* Partly tested: only some of the clips were scored.', style: t.bodySmall),
        ],
      ],
    );
  }
}

class _Caveat extends StatelessWidget {
  const _Caveat();

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 1),
          child: Icon(Icons.info_outline, size: 14, color: Palette.grey500),
        ),
        const SizedBox(width: Space.xs + 2),
        Expanded(child: Text(benchCaveat, style: Theme.of(context).textTheme.bodySmall)),
      ],
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.title, this.children);
  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Space.xl),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Eyebrow(title),
        const SizedBox(height: Space.sm),
        ...children,
      ],
    ),
  );
}

class _Details extends StatelessWidget {
  const _Details({required this.model, required this.measuredMs, required this.npuHere});
  final VoiceModel model;
  final int? measuredMs;
  final bool npuHere;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final group = Theme.of(context).textTheme.labelMedium?.copyWith(color: Palette.grey500);
    // The pair is shown against XLS-R; the others alone.
    final against = model.key == 'pair' ? voiceXlsr : null;
    final partly = [model, ?against].any((m) => m.scores.values.any((s) => s.partly));
    return Column(
      key: Key('voiceModelDetails.${model.key}'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: Space.md),
        const Divider(),
        _Section('How well it catches AI-made voices', [
          Text(benchMetric, style: t.bodySmall?.copyWith(color: Palette.paper)),
          const SizedBox(height: Space.md),
          if (!model.inTest)
            const _NotInTest()
          else ...[
            _Legend(
              [
                (name: model.name, color: seriesColor(model.key)),
                if (against != null) (name: against.name, color: seriesColor(against.key)),
              ],
              partly: partly,
              extra: against != null ? '${voiceLite.name} is not in this test yet.' : null,
            ),
            for (final g in benchGroups) ...[
              const SizedBox(height: Space.md),
              Text(g.title, style: group),
              for (final b in g.rows)
                _BenchRow(
                  label: b.label,
                  series: [
                    (name: model.name, color: seriesColor(model.key), score: model.scores[b]),
                    if (against != null)
                      (name: against.name, color: seriesColor(against.key), score: against.scores[b]),
                  ],
                ),
            ],
          ],
          const SizedBox(height: Space.sm),
          const _Caveat(),
        ]),
        if (model.noise.isNotEmpty)
          _Section('New background noise, by kind', [
            for (final MapEntry(key: name, value: p) in model.noise.entries)
              _CompactBar(name, p, seriesColor(model.key)),
            const SizedBox(height: Space.sm),
            const _Caveat(),
          ]),
        if (model.parts.isNotEmpty) _Section('Its two parts', [_PartsTable(model)]),
        _Section('Speed per check', [_Speeds(model: model, measuredMs: measuredMs, npuHere: npuHere)]),
        _Section('About', [_About(model)]),
      ],
    );
  }
}

/// One line: name, bar, value. For short names.
class _CompactBar extends StatelessWidget {
  const _CompactBar(this.name, this.percent, this.color);
  final String name;
  final double percent;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: '$name: ${percent.toStringAsFixed(1)} percent',
      excludeSemantics: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          children: [
            SizedBox(
              width: MediaQuery.textScalerOf(context).scale(96),
              child: Text(name, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.paper)),
            ),
            Expanded(
              child: SegmentBar(fraction: percent / 100, color: color, height: 7),
            ),
            SizedBox(
              width: MediaQuery.textScalerOf(context).scale(54),
              child: Text(
                '${percent.toStringAsFixed(1)}%',
                textAlign: TextAlign.right,
                style: CsType.of(context).mono.copyWith(fontSize: 12.5, color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The pair against each of its parts, as a small table.
class _PartsTable extends StatelessWidget {
  const _PartsTable(this.pair);
  final VoiceModel pair;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12.5);
    final head = CsType.of(context).label.copyWith(fontSize: 10);
    Widget cell(String s, TextStyle style) => Padding(
      padding: const EdgeInsets.only(top: 5, bottom: 5, left: Space.md),
      child: Text(s, textAlign: TextAlign.right, style: style),
    );
    final groupOf = {
      for (final g in benchGroups)
        for (final b in g.rows) b: g.title,
    };
    String rowLabel(Bench b) => switch (groupOf[b]) {
      'Hard set' => 'Hard set, ${b.label.toLowerCase()}',
      _ => b.label,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'The pair averages the scores of its two models. Together they beat each part alone in every condition.',
          style: t.bodySmall?.copyWith(color: Palette.paper),
        ),
        const SizedBox(height: Space.sm),
        Table(
          columnWidths: const {
            0: FlexColumnWidth(),
            1: IntrinsicColumnWidth(),
            2: IntrinsicColumnWidth(),
            3: IntrinsicColumnWidth(),
          },
          defaultVerticalAlignment: TableCellVerticalAlignment.middle,
          children: [
            TableRow(
              decoration: const BoxDecoration(
                border: Border(bottom: BorderSide(color: Palette.separator)),
              ),
              children: [
                cell('', head),
                cell('PAIR', head.copyWith(color: Palette.amber500)),
                for (final p in pair.parts) cell(p.name.replaceAll(' part', '').toUpperCase(), head),
              ],
            ),
            for (final g in benchGroups)
              for (final b in g.rows)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 5),
                      child: Text(rowLabel(b), style: t.bodySmall),
                    ),
                    cell(_pct(pair.scores[b]), mono.copyWith(color: Palette.amber500)),
                    for (final p in pair.parts) cell(_pct(p.scores[b]), mono.copyWith(color: Palette.grey500)),
                  ],
                ),
          ],
        ),
      ],
    );
  }

  static String _pct(Score? s) => s == null ? 'Not tested' : s.percent.toStringAsFixed(1);
}

class _Speeds extends StatelessWidget {
  const _Speeds({required this.model, required this.measuredMs, required this.npuHere});
  final VoiceModel model;
  final int? measuredMs;
  final bool npuHere;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono;
    Widget row(String where, String value, {bool here = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(
            child: Text(where, style: t.bodySmall?.copyWith(color: here ? Palette.paper : null)),
          ),
          const SizedBox(width: Space.sm),
          Text(value, style: mono.copyWith(color: here ? Palette.amber500 : Palette.paper)),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (measuredMs != null)
          row('On this phone, ${npuHere ? 'NPU' : 'CPU'}', formatCheckTime(measuredMs!), here: true),
        for (final s in model.speeds) row(s.where, formatCheckTime(s.ms)),
        for (final v in model.variants)
          for (final s in v.speeds) row('${v.label}: ${s.where}', formatCheckTime(s.ms)),
        if (model.limitMs case final limit?) ...[
          const SizedBox(height: Space.xs),
          Text(
            'If one check takes longer than ${formatCheckTime(limit)} on a phone, the app switches to ${voiceLite.name}.',
            style: t.bodySmall,
          ),
        ],
      ],
    );
  }
}

class _About extends StatelessWidget {
  const _About(this.model);
  final VoiceModel model;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12);
    Widget kv(String k, Widget v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: MediaQuery.textScalerOf(context).scale(88),
            child: Text(k, style: t.bodySmall),
          ),
          Expanded(child: v),
        ],
      ),
    );
    Text body(String s) => Text(s, style: t.bodySmall?.copyWith(color: Palette.paper));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        kv('Model id', Text(model.id, style: mono)),
        kv('Size', body('${model.size}${model.bundled ? ', inside the app' : ' download'}')),
        kv('Runs on', body(model.runsOn)),
        for (final v in model.variants) ...[
          kv(
            v.label,
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                body('${v.runsOn}. ${v.size} download.'),
                const SizedBox(height: 2),
                Text(v.id, style: mono),
              ],
            ),
          ),
        ],
        kv('Built from', body(model.baseModels)),
        kv('Licence', body(model.licence)),
      ],
    );
  }
}
