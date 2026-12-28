import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/live_help.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';

/// "Help me on calls with Ramesh?" on the page of a call where business was
/// talked. Turned on only by the User (ADR-0007).
class LiveHelpAskCard extends ConsumerWidget {
  const LiveHelpAskCard({super.key, required this.person});
  final PersonRow person;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final actions = ref.read(liveHelpActionsProvider);
    void done(String text, VoidCallback undo) => ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          action: SnackBarAction(label: 'Undo', onPressed: undo),
        ),
      );
    return SectionCard(
      key: const Key('liveHelpAsk'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text('Help me on calls with ${person.label}?', style: t.titleMedium)),
          const SizedBox(height: Space.xs),
          Text(
            "CallSathi reads the words while you talk, to catch a changed price or date. The call's audio goes to Sarvam for live text.",
            style: t.bodyMedium,
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              FilledButton(
                key: const Key('liveHelpTurnOn'),
                onPressed: () =>
                    done('On for calls with ${person.label}. Change it in Settings.', actions.set(person.id, on: true)),
                child: const Text('Turn on'),
              ),
              TextButton(
                key: const Key('liveHelpNotNow'),
                onPressed: () => done('Not turned on.', actions.notNow(person.id)),
                child: const Text('Not now'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The switch on a Saved contact's own page.
class LiveHelpPersonTile extends ConsumerWidget {
  const LiveHelpPersonTile({super.key, required this.person});
  final PersonRow person;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = ref.watch(profileProvider.select((p) => p.liveCheckAllCalls));
    return Card(
      child: SwitchListTile(
        key: const Key('liveHelpPersonSwitch'),
        secondary: const Icon(Icons.support_agent_outlined),
        value: all || ref.watch(liveHelpOnProvider(person.id)),
        title: const Text('Help during calls'),
        subtitle: Text(
          all
              ? 'On for everyone: "Check words on every call" is on in Settings.'
              : 'Catches a changed price or date while you talk. Call audio goes to Sarvam for live text.',
        ),
        onChanged: all ? null : (v) => ref.read(liveHelpActionsProvider).set(person.id, on: v),
      ),
    );
  }
}

/// One line for the Settings row.
String liveHelpSubtitle({required int on, required int found, required bool all}) {
  if (all) return 'On for everyone, with "Check words on every call"';
  if (on > 0) return 'On for $on saved ${on == 1 ? 'contact' : 'contacts'}';
  if (found > 0) return 'Off. $found saved ${found == 1 ? 'contact talks' : 'contacts talk'} business with you.';
  return 'Off. Choose saved contacts you talk business with.';
}

/// The Settings list: a switch per Saved contact business was talked with.
class LiveHelpList extends ConsumerWidget {
  const LiveHelpList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final people = ref.watch(liveHelpPeopleProvider);
    final all = ref.watch(profileProvider.select((p) => p.liveCheckAllCalls));
    final audioOff = !ref.watch(profileProvider.select((p) => p.recordingOptIn));
    final actions = ref.read(liveHelpActionsProvider);
    final off = [
      for (final p in people)
        if (!p.on) p.personId,
    ];
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'For people you choose, CallSathi reads the words while you talk and shows a changed price or date. Their call audio goes to Sarvam for live text while the call lasts. It needs the speaker on, or "Hear both voices without the speaker".',
          style: t.bodyMedium,
        ),
        if (audioOff) ...[
          const SizedBox(height: Space.md),
          Text(
            'Call audio is off, so this waits until you turn it on.',
            key: const Key('liveHelpAudioOff'),
            style: t.bodyMedium,
          ),
        ],
        if (all) ...[
          const SizedBox(height: Space.md),
          Text(
            '"Check words on every call" is on, so everyone here is already covered.',
            key: const Key('liveHelpAllOn'),
            style: t.bodyMedium,
          ),
        ],
        const SizedBox(height: Space.md),
        if (people.isEmpty)
          Text(
            'Nobody here yet. Saved contacts show up after a call with a price, a quantity or a promised day. You can also turn it on from their page in People.',
            key: const Key('liveHelpEmpty'),
            style: t.bodyMedium?.copyWith(color: Palette.grey500),
          )
        else ...[
          if (!all && off.length > 1)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                key: const Key('liveHelpAll'),
                onPressed: () => actions.setAll(off),
                child: Text('Turn on for all ${people.length}'),
              ),
            ),
          Card(
            child: Column(
              children: [
                for (final (i, p) in people.indexed) ...[
                  if (i > 0) const Divider(),
                  SwitchListTile(
                    key: Key('liveHelp:${p.personId}'),
                    value: all || p.on,
                    title: Text(p.name),
                    subtitle: p.role == null || p.role!.trim().isEmpty ? null : Text(p.role!),
                    onChanged: all ? null : (v) => actions.set(p.personId, on: v),
                  ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}
