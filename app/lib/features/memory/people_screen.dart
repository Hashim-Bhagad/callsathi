import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/providers.dart';
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';

class PeopleScreen extends ConsumerStatefulWidget {
  const PeopleScreen({super.key});

  @override
  ConsumerState<PeopleScreen> createState() => _PeopleScreenState();
}

class _PeopleScreenState extends ConsumerState<PeopleScreen> {
  final _search = TextEditingController();
  String _q = '';

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(peopleProvider);
    final q = _q.toLowerCase();
    final people = q.isEmpty
        ? all
        : all.where((p) => '${p.title} ${p.org ?? ''} ${p.numbers.join(' ')}'.toLowerCase().contains(q)).toList();
    return Scaffold(
      appBar: AppBar(title: const Text('People')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        children: [
          SearchBar(
            controller: _search,
            hintText: 'Name, role or number',
            leading: const Icon(Icons.search, color: Palette.grey500),
            trailing: [
              if (_q.isNotEmpty)
                IconButton(tooltip: 'Clear', icon: const Icon(Icons.close), onPressed: () {
                  _search.clear();
                  setState(() => _q = '');
                }),
            ],
            onChanged: (v) => setState(() => _q = v),
          ),
          const SizedBox(height: 12),
          if (all.isEmpty)
            const EmptyState(
              sonar: true,
              icon: Icons.people_outline,
              title: 'No People yet',
              body: 'Everyone you talk to on a call shows up here, saved in your contacts or not.',
            )
          else if (people.isEmpty)
            EmptyState(
              icon: Icons.search_off,
              title: 'No one matches "$_q"',
              body: 'Try a role like courier or tile, or ask Memory instead.',
            )
          else
            Card(
              child: Column(children: [
                for (final (i, p) in people.indexed) ...[
                  if (i > 0) const Divider(),
                  PersonTile(person: p),
                ],
              ]),
            ),
        ],
      ),
    );
  }
}

class PersonTile extends StatelessWidget {
  const PersonTile({super.key, required this.person});
  final PersonRow person;

  @override
  Widget build(BuildContext context) {
    final p = person;
    return ListTile(
      leading: Icon(p.isSaved ? Icons.person : Icons.person_outline, color: Palette.grey500),
      title: Text(p.label),
      // The count and the date never split across lines ("last 15 / Dec");
      // "Unsaved person" may, or large text would break it mid-word.
      subtitle: Text([
        p.isSaved ? 'Saved contact' : 'Unsaved person',
        '${p.callCount}\u00a0${p.callCount == 1 ? 'call' : 'calls'}',
        if (p.lastCallAt != null) 'last\u00a0${formatDayMonth(p.lastCallAt!).replaceAll(' ', '\u00a0')}',
      ].join(' · ')),
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        if (p.isSample) ...[const Tag.sample(), const SizedBox(width: 4)],
        const Icon(Icons.chevron_right, color: Palette.grey500),
      ]),
      onTap: () => context.push(Routes.person(p.id)),
    );
  }
}
