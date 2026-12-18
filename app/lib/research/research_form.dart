/// The one shared research form (Today's plus, Ask's Research action, an
/// incomplete suggestion). Four slots only; no free text reaches the web.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../ui/common.dart';
import 'confirm_sheet.dart';
import 'contract.dart';
import 'query.dart';
import 'research_screen.dart';

class ResearchFormScreen extends ConsumerStatefulWidget {
  const ResearchFormScreen({super.key, this.initial, this.words});

  final ResearchQuery? initial;

  /// The Person's words when the form came from a suggestion. Shown on the
  /// confirm sheet only.
  final String? words;

  @override
  ConsumerState<ResearchFormScreen> createState() => _ResearchFormScreenState();
}

class _ResearchFormScreenState extends ConsumerState<ResearchFormScreen> {
  late final _item = TextEditingController(text: widget.initial?.item);
  late final _grade = TextEditingController(text: widget.initial?.grade);
  late final _city = TextEditingController(text: widget.initial?.city);
  late String? _unit = ResearchQueries.units.contains(widget.initial?.unit.toLowerCase())
      ? widget.initial!.unit.toLowerCase()
      : null;
  bool _touched = false;

  ResearchQuery get _query => ResearchQuery(item: _item.text, grade: _grade.text, unit: _unit ?? '', city: _city.text);

  @override
  void dispose() {
    _item.dispose();
    _grade.dispose();
    _city.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    setState(() => _touched = true);
    if (!ResearchQueries.check(_query).ok) return;
    final outcome = await showResearchConfirmSheet(context, _query, words: widget.words);
    if (!mounted) return;
    if (outcome is Approved) {
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const ResearchScreen()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final check = ResearchQueries.check(_query);
    final text = ResearchQueries.publicText(_query);
    String? error(ResearchField f) => _touched ? check.problems[f] : null;

    Widget input(String label, TextEditingController c, ResearchField f, {String? hint}) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        key: Key('research-${f.name}'),
        controller: c,
        textCapitalization: TextCapitalization.words,
        onChanged: (_) => setState(() {}),
        decoration: InputDecoration(labelText: label, hintText: hint, errorText: error(f)),
      ),
    );

    return Scaffold(
      appBar: AppBar(title: const Text('Check a rate')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(
          'Search public prices for one item. Fill all four so the results compare like with like.',
          style: t.bodyMedium?.copyWith(color: Palette.grey500),
        ),
        const SizedBox(height: 16),
        input('Item', _item, ResearchField.item, hint: 'TMT bar 10 mm'),
        input('Grade', _grade, ResearchField.grade, hint: 'Fe500, or Any'),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: DropdownButtonFormField<String>(
            key: const Key('research-unit'),
            initialValue: _unit,
            decoration: InputDecoration(labelText: 'Unit', errorText: error(ResearchField.unit)),
            items: [for (final u in ResearchQueries.units) DropdownMenuItem(value: u, child: Text('per $u'))],
            onChanged: (u) => setState(() => _unit = u),
          ),
        ),
        input('City', _city, ResearchField.city, hint: 'Pune'),
        const SizedBox(height: 4),
        const Eyebrow('Sent to web search'),
        const SizedBox(height: 6),
        Text(text ?? 'Fill in the details to see the search', style: CsType.of(context).mono),
        const SizedBox(height: 24),
        PrimaryAction(label: 'Review search', onPressed: _review),
      ]),
    );
  }
}
