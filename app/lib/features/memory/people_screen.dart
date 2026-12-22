import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/providers.dart';
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/call_button.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../shell.dart';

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
      appBar: AppBar(title: const Text('People'), actions: const [SettingsAction(), SizedBox(width: 4)]),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 112),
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
              body: 'Try a role like courier or tile, or ask a question in Ask.',
            )
          else
            Card(
              clipBehavior: Clip.antiAlias,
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

  /// Why this Person matters now: what is open between you, else what the
  /// last call was about. Null when the brief says neither.
  static String? why(PersonRow p) {
    final b = p.brief;
    if (b == null) return null;
    if (b.youOwe.isNotEmpty) return 'You owe: ${b.youOwe.first}';
    if (b.owedToYou.isNotEmpty) return 'Owed to you: ${b.owedToYou.first}';
    return b.lastCallLine;
  }

  @override
  Widget build(BuildContext context) {
    final p = person;
    final t = Theme.of(context).textTheme;
    final reason = why(p);
    // The count and the date never split across lines ("last 15 / Dec").
    final calls = [
      '${p.callCount}\u00a0${p.callCount == 1 ? 'call' : 'calls'}',
      if (p.lastCallAt != null) 'last\u00a0${formatDayMonth(p.lastCallAt!).replaceAll(' ', '\u00a0')}',
    ].join(' · ');
    return ListTile(
      contentPadding: const EdgeInsets.only(left: Space.lg, right: Space.xs),
      leading: Icon(
        p.isSaved ? Icons.person : Icons.person_outline,
        color: Palette.grey500,
        semanticLabel: p.isSaved ? 'Saved contact' : 'Unsaved person',
      ),
      title: Text(p.label),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (reason != null) Text(reason, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: Space.xxs),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [Text(calls, style: t.bodySmall), if (p.isSample) const Tag.sample()],
          ),
        ],
      ),
      trailing: CallButton(person: p),
      onTap: () => context.push(Routes.person(p.id)),
    );
  }
}
