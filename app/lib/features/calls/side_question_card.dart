import 'package:callsathi_core/memory.dart' show SideQuestion;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/side_question.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';

/// "Did you say this?" on the page of a call recorded with call audio, once
/// per phone: the answer tells the app which side of the sound is the User.
class SideQuestionCard extends ConsumerWidget {
  const SideQuestionCard({super.key, required this.question});
  final SideQuestion question;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final actions = ref.read(callerSideActionsProvider);
    final messenger = ScaffoldMessenger.of(context);
    Future<void> answer(bool saidByUser) async {
      final undo = await actions.answer(question, saidByUser: saidByUser);
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: const Text('Got it. CallSathi now knows which voice is yours.'),
            action: SnackBarAction(label: 'Undo', onPressed: undo),
          ),
        );
    }

    return SectionCard(
      key: const Key('sideQuestion'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(header: true, child: Text('Did you say this?', style: t.titleMedium)),
          const SizedBox(height: Space.xs),
          Text('“${question.text}”', style: t.bodyLarge),
          const SizedBox(height: Space.sm),
          Text(
            "Your answer tells CallSathi which voice is yours. Until then it can't check the other person's voice.",
            style: t.bodyMedium,
          ),
          const SizedBox(height: Space.md),
          Wrap(
            spacing: Space.sm,
            runSpacing: Space.xs,
            children: [
              FilledButton(key: const Key('sideMe'), onPressed: () => answer(true), child: const Text('Yes, I did')),
              FilledButton.tonal(
                key: const Key('sideThem'),
                onPressed: () => answer(false),
                child: const Text('No, they did'),
              ),
              TextButton(
                key: const Key('sideNotSure'),
                onPressed: () => actions.skip(question.callId),
                child: const Text('Not sure'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
