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
    // A number is found however it is written: "+91 98200 11111", "98200-11111".
    final digits = RegExp(r'^[\d\s+().-]+$').hasMatch(q) ? q.replaceAll(RegExp(r'\D'), '') : '';
    final people = q.isEmpty
        ? all
        : all
              .where(
                (p) =>
                    '${p.title} ${p.org ?? ''} ${p.numbers.join(' ')}'.toLowerCase().contains(q) ||
                    (digits.isNotEmpty && p.numbers.any((n) => n.contains(digits))),
              )
              .toList();
    final sample = ref.watch(usingSampleProvider);
    return SampleScope(
      labelled: sample,
      child: Scaffold(
        appBar: AppBar(
          titleSpacing: Space.lg,
          title: ScreenTitle('People', sample: sample),
          actions: const [SettingsAction(), SizedBox(width: 4)],
        ),
        body: ListView(
          padding: const EdgeInsets.only(top: 4, bottom: 112),
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: Space.lg),
              child: SearchBar(
                controller: _search,
                hintText: 'Name, role or number',
                leading: const Icon(Icons.search, color: Palette.grey500),
                trailing: [
                  if (_q.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _search.clear();
                        setState(() => _q = '');
                      },
                    ),
                ],
                onChanged: (v) => setState(() => _q = v),
              ),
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
              for (final p in people) PersonTile(person: p),
          ],
        ),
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
    final reason = why(p);
    final calls = '${p.callCount}\u00a0${p.callCount == 1 ? 'call' : 'calls'}';
    return EntryRow(
      onTap: () => context.push(Routes.person(p.id)),
      leading: PersonAvatar(person: p),
      title: p.label,
      time: p.lastCallAt == null ? null : formatDayMonth(p.lastCallAt!).replaceAll(' ', '\u00a0'),
      line: TextSpan(
        children: [
          TextSpan(text: p.isSaved ? '' : 'Unsaved · '),
          TextSpan(text: reason ?? calls),
        ],
      ),
      meta: p.isSample && !SampleScope.labelledIn(context) ? const Tag.sample() : null,
      // Kept wide with no button too, so the dates stay in one column.
      action: ConstrainedBox(
        constraints: const BoxConstraints(minWidth: Shape.minTouch),
        child: CallButton(person: p),
      ),
    );
  }
}
