/// Every version of a Promise, from calls and messages, with the exact words.
library;

import 'package:callsathi_core/chat.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/chats.dart';
import '../../router/router.dart';
import '../../slack/slack_service.dart' show openLinkProvider;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import 'chat_cards.dart' show sourceIcon, termsLabel;

/// Opens the versions of [deal].
class HistoryChip extends StatelessWidget {
  const HistoryChip({
    super.key,
    required this.deal,
    required this.what,
    required this.personName,
    required this.label,
    this.icon = Icons.history,
  });
  final DealRef deal;
  final String what;
  final String personName;
  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) => ActionChip(
    avatar: Icon(icon, size: 16, color: Palette.amber500),
    label: Text(label, style: CsType.of(context).mono.copyWith(fontSize: 12), maxLines: 1, overflow: TextOverflow.ellipsis),
    tooltip: 'See every version, with the exact words',
    onPressed: () => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => PromiseHistorySheet(deal: deal, what: what, personName: personName),
    ),
  );
}

class PromiseHistorySheet extends ConsumerWidget {
  const PromiseHistorySheet({super.key, required this.deal, required this.what, required this.personName});
  final DealRef deal;
  final String what;
  final String personName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final versions = ref.watch(promiseHistoryProvider(deal));
    final t = Theme.of(context).textTheme;
    // The change that counts now, when a message made it and it still affects
    // this Promise: the User can take it back.
    final lastIndex = versions.lastIndexWhere((v) => v.effect == VersionEffect.first || v.effect == VersionEffect.changed);
    final last = lastIndex < 0 ? null : versions[lastIndex];
    final laterCalls = lastIndex < 0 ? const <PromiseVersion>[] : [for (final v in versions.skip(lastIndex + 1)) if (v.callId != null) v];
    final carried = last != null &&
        last.effect == VersionEffect.changed &&
        last.factId != null &&
        (laterCalls.isEmpty ||
            (last.amountChanged && laterCalls.every((c) => c.amountPaise == null)) ||
            (last.dueChanged && laterCalls.every((c) => c.dueAt == null)));
    final takeBack = carried ? last.factId : null;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.all(16),
        children: [
          Text(what, style: t.titleLarge),
          const SizedBox(height: 4),
          Text('Newest first. Tap a call to hear it.', style: t.bodySmall),
          const SizedBox(height: 12),
          for (final (i, v) in versions.reversed.indexed) ...[
            if (i > 0) const Divider(height: 24),
            _Version(version: v, personName: personName),
          ],
          if (takeBack != null) ...[
            const SizedBox(height: 16),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton(
                key: const Key('takeBack'),
                onPressed: () {
                  final actions = ref.read(chatActionsProvider);
                  final messenger = ScaffoldMessenger.of(context);
                  final previous = actions.decline(takeBack);
                  Navigator.pop(context);
                  messenger
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        content: const Text('Taken back. The message no longer counts.'),
                        action: SnackBarAction(
                          label: 'Undo',
                          onPressed: () async => switch (await previous) {
                            'use_chat' => actions.accept(takeBack),
                            'superseded' => actions.keep(takeBack),
                            _ => actions.undo(takeBack),
                          },
                        ),
                      ),
                    );
                },
                child: const Text('Take this change back'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Version extends ConsumerWidget {
  const _Version({required this.version, required this.personName});
  final PromiseVersion version;
  final String personName;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final v = version;
    final t = Theme.of(context).textTheme;
    final terms = termsLabel(v.amountPaise, v.dueAt);
    final where = v.app == null ? 'On a call' : '${v.byUser ? 'You' : personName} on ${v.app!.label}';
    final (label, color) = switch (v.effect) {
      VersionEffect.first => ('First said', Palette.grey500),
      VersionEffect.changed => ('Changed', Palette.amber500),
      VersionEffect.same => ('Same again', Palette.grey500),
      VersionEffect.offered when v.waits => ('Waits for you', Palette.yellow400),
      VersionEffect.offered => ('Not used', Palette.grey500),
    };
    final open = v.callId != null
        ? () {
            final router = GoRouter.of(context);
            Navigator.pop(context);
            router.push(Routes.call(v.callId!, atMs: v.quoteAtMs ?? 0));
          }
        : v.permalink != null
        ? () => ref.read(openLinkProvider)(v.permalink!)
        : null;
    return InkWell(
      onTap: open,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(sourceIcon(v.app), size: 16, color: Palette.grey500)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [Text('$where, ${formatWhen(v.atMs)}', style: t.bodySmall), Tag(label, color: color)],
                ),
                if (terms.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(terms, style: CsType.of(context).mono.copyWith(fontSize: 15, color: Palette.paper)),
                ],
                const SizedBox(height: 4),
                Text(
                  v.quote != null
                      ? '"${v.quote}"'
                      : v.messageDeleted
                      ? 'Message deleted'
                      : 'The exact words are not saved.',
                  style: v.quote == null ? t.bodySmall : t.bodyMedium,
                ),
              ],
            ),
          ),
          if (open != null) const Icon(Icons.chevron_right, size: 18, color: Palette.grey500),
        ],
      ),
    );
  }
}
