/// Stand-in evidence rules until core `lib/research.dart` lands
/// (feat/research-worker). It reads only the numbers the rows carry: no
/// conversions, averages or model output. At merge time replace
/// [LocalResearchEvidence] with an adapter over core's validator and reply
/// templates (see contract.dart).
library;

import 'package:intl/intl.dart';

import 'contract.dart';

class LocalResearchEvidence implements ResearchEvidence {
  const LocalResearchEvidence();

  static final _money = NumberFormat.decimalPattern('en_IN');
  static final _day = DateFormat('d MMM');

  static String money(num v) => '₹${_money.format(v)}';

  @override
  ResearchSummary summarize(ResearchQuery query, ResearchResponse response) {
    final unit = query.unit.toLowerCase();
    final comparable = [
      for (final r in response.rows)
        if (r.amount != null &&
            (r.currency == null || r.currency!.toUpperCase() == 'INR') &&
            r.unit != null &&
            r.unit!.toLowerCase() == unit)
          r,
    ];

    // One price per publisher: copied listings do not count twice.
    final byPublisher = <String, ResearchSourceRow>{};
    for (final r in comparable) {
      byPublisher.putIfAbsent(r.publisher.toLowerCase(), () => r);
    }
    final distinct = byPublisher.values.toList();

    ResearchRange? range;
    if (distinct.length >= 2) {
      final sorted = [...distinct]..sort((a, b) => a.amount!.compareTo(b.amount!));
      range = ResearchRange(
        low: sorted.first.amount!,
        high: sorted.last.amount!,
        lowRow: sorted.first,
        highRow: sorted.last,
        count: distinct.length,
      );
    }

    return ResearchSummary(comparable: distinct, range: range, draft: _draft(query, distinct, range));
  }

  String _draft(ResearchQuery q, List<ResearchSourceRow> rows, ResearchRange? range) {
    final grade = q.grade.isEmpty || q.grade.toLowerCase() == 'any' ? '' : ' ${q.grade}';
    final what = '${q.item}$grade';
    final links = [for (final r in rows) '${r.publisher} (${_dated(r)}): ${r.url}'];
    if (range != null) {
      return [
        'I found ${money(range.low)} to ${money(range.high)} per ${q.unit} in ${q.city} for $what. '
            'Can you confirm GST and delivery?',
        ...links,
      ].join('\n');
    }
    if (rows.length == 1) {
      final r = rows.single;
      return [
        'I found one listing at ${money(r.amount!)} per ${q.unit} in ${q.city} for $what. '
            'Can you confirm your rate, GST and delivery?',
        ...links,
      ].join('\n');
    }
    return 'Can you share your current rate for $what per ${q.unit} in ${q.city}, '
        'with GST and delivery?';
  }

  static String _dated(ResearchSourceRow r) =>
      r.effectiveDate == null ? 'checked ${_day.format(r.fetchedAt.toLocal())}' : _day.format(r.effectiveDate!);
}
