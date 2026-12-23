/// The one shared research form (Today's plus, Ask's Research action, an
/// incomplete suggestion). Fixed slots only; no free text reaches the web.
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
  const ResearchFormScreen({super.key, this.initial, this.words, this.replay = false});

  final ResearchFields? initial;

  /// The Person's words when the form came from a suggestion. Shown on the
  /// confirm sheet only.
  final String? words;

  /// From a replayed call: the confirm sheet labels it.
  final bool replay;

  @override
  ConsumerState<ResearchFormScreen> createState() => _ResearchFormScreenState();
}

class _ResearchFormScreenState extends ConsumerState<ResearchFormScreen> {
  late final _item = TextEditingController(text: widget.initial?.item);
  late final _size = TextEditingController(text: widget.initial?.size);
  late final _grade = TextEditingController(text: widget.initial?.grade);
  late final _city = TextEditingController(text: widget.initial?.city);
  late ResearchUnit? _unit = widget.initial?.unit;
  late ResearchCategory _category = widget.initial?.category ?? ResearchCategory.material;
  bool _touched = false;

  ResearchFields get _fields => ResearchFields(
    item: _item.text,
    size: _size.text,
    grade: _grade.text,
    unit: _unit,
    city: _city.text,
    category: _category,
  );

  @override
  void dispose() {
    _item.dispose();
    _size.dispose();
    _grade.dispose();
    _city.dispose();
    super.dispose();
  }

  Future<void> _review() async {
    setState(() => _touched = true);
    if (!ResearchQueries.check(_fields).ok) return;
    final outcome = await showResearchConfirmSheet(context, _fields, words: widget.words, replay: widget.replay);
    if (!mounted) return;
    if (outcome is Approved) {
      await Navigator.of(context).pushReplacement(MaterialPageRoute<void>(builder: (_) => const ResearchScreen()));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final check = ResearchQueries.check(_fields);
    final text = check.request?.query;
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
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Search public prices for one item. The more you fill, the closer the match.',
            style: t.bodyMedium?.copyWith(color: Palette.grey500),
          ),
          const SizedBox(height: 16),
          input('Item', _item, ResearchField.item, hint: 'TMT bar'),
          input('Size (optional)', _size, ResearchField.size, hint: '10 mm'),
          input('Grade (optional)', _grade, ResearchField.grade, hint: 'Fe500'),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: DropdownButtonFormField<ResearchUnit>(
              key: const Key('research-unit'),
              initialValue: _unit,
              decoration: InputDecoration(labelText: 'Unit', errorText: error(ResearchField.unit)),
              items: [
                for (final u in ResearchUnit.values)
                  DropdownMenuItem(value: u, child: Text('per ${ResearchFields.unitWords(u)}')),
              ],
              onChanged: (u) => setState(() => _unit = u),
            ),
          ),
          input('City', _city, ResearchField.city, hint: 'Pune'),
          Wrap(
            spacing: 8,
            children: [
              for (final c in ResearchCategory.values)
                ChoiceChip(
                  label: Text(ResearchFields.categoryWords(c)),
                  selected: _category == c,
                  onSelected: (_) => setState(() => _category = c),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _category == ResearchCategory.produce
                ? 'Farm produce: only prices dated today count.'
                : 'Only prices dated in the last 7 days count.',
            style: t.bodySmall?.copyWith(color: Palette.grey500),
          ),
          const SizedBox(height: 16),
          const Eyebrow('Sent to web search'),
          const SizedBox(height: 6),
          Text(text ?? 'Fill in the details to see the search', style: CsType.of(context).mono),
          const SizedBox(height: 24),
          PrimaryAction(label: 'Review search', onPressed: _review),
        ],
      ),
    );
  }
}
