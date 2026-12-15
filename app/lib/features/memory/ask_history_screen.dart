/// Past Ask conversations, newest first (Ask history in Memory). Tapping one
/// opens its questions and answers read-only; each can be deleted.
library;

import 'package:callsathi_core/memory.dart' show AskConversationSummary;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/ask_history.dart';
import '../../data/providers.dart';
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/format.dart';
import 'ask_controller.dart';
import 'ask_screen.dart' show AskTurnView;

String _when(int ms) => '${formatDayMonth(ms)}, ${formatClock(ms)}';

String _questions(int n) => n == 1 ? '1 question' : '$n questions';

class AskHistoryScreen extends ConsumerWidget {
  const AskHistoryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(askConversationsProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Past questions')),
      body: list.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'No saved questions yet. Questions you ask in Memory show up here.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette.grey500),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.symmetric(vertical: 8),
              itemCount: list.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final c = list[i];
                return ListTile(
                  key: Key('askConversation_${c.id}'),
                  title: Text(c.firstQuestion, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('${_when(c.startedAt)} · ${_questions(c.count)}'),
                  onTap: () => context.push(Routes.askConversation(c.id)),
                  trailing: IconButton(
                    tooltip: 'Delete conversation',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => deleteAskConversation(context, ref, c),
                  ),
                );
              },
            ),
    );
  }
}

/// Asks first, then deletes [c]. Returns true when it was deleted.
Future<bool> deleteAskConversation(BuildContext context, WidgetRef ref, AskConversationSummary c) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Delete this conversation?'),
      content: Text('Its ${_questions(c.count)} and answers are deleted. Your calls stay in Memory.'),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
        TextButton(
          key: const Key('confirmDeleteAskConversation'),
          onPressed: () => Navigator.of(ctx).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (ok != true) return false;
  ref.read(askHistoryProvider).deleteConversation(c.id);
  ref.read(askHistoryRevisionProvider.notifier).bump();
  ref.read(askControllerProvider.notifier).historyDeleted(c.id);
  if (context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Conversation deleted')));
  }
  return true;
}

/// One past conversation, read-only. Every answer is checked against Memory
/// as it is now: a source that was deleted or changed is not shown.
class AskConversationScreen extends ConsumerWidget {
  const AskConversationScreen({super.key, required this.conversationId});
  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(askHistoryRevisionProvider);
    ref.watch(memoryRevisionProvider);
    final history = ref.watch(askHistoryProvider);
    final repo = ref.watch(memoryRepoProvider);
    final records = history.conversation(conversationId);
    final summary = ref.watch(askConversationsProvider).where((c) => c.id == conversationId).firstOrNull;
    final turns = [for (final (i, r) in records.indexed) askTurnOf(i, history.resolve(r), repo)];
    return Scaffold(
      appBar: AppBar(
        title: Text(records.isEmpty ? 'Past questions' : _when(records.first.createdAt)),
        actions: [
          if (summary != null)
            IconButton(
              key: const Key('deleteAskConversation'),
              tooltip: 'Delete conversation',
              icon: const Icon(Icons.delete_outline),
              onPressed: () async {
                if (await deleteAskConversation(context, ref, summary) && context.mounted) context.pop();
              },
            ),
        ],
      ),
      body: turns.isEmpty
          ? Padding(
              padding: const EdgeInsets.all(20),
              child: Text(
                'This conversation is no longer saved.',
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette.grey500),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              children: [for (final t in turns) AskTurnView(turn: t, readOnly: true)],
            ),
    );
  }
}
