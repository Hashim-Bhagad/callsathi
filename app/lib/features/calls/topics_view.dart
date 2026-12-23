/// The Topics view of the Calls tab: one card per topic, calls about the
/// same thing across People ("TMT steel · Baner"). Worked out on the phone
/// from what Memory already holds.
library;

import 'package:callsathi_core/memory.dart' show Topic, TopicBit;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart' show peopleProvider;
import '../../data/topics.dart';
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';

/// "4 calls · 3 people · 12 Dec".
String topicMeta(Topic t) {
  final calls = t.callIds.length, people = t.people;
  return '${calls == 1 ? '1 call' : '$calls calls'} · ${people == 1 ? '1 person' : '$people people'} · '
      '${formatDayMonth(t.lastAt)}';
}

/// The topic list, as slivers under the Calls header.
class TopicsSliver extends ConsumerWidget {
  const TopicsSliver({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final topics = ref.watch(topicsProvider);
    if (topics.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        // Clear of the see-through navigation bar under it.
        child: Padding(
          padding: EdgeInsets.only(bottom: 96),
          child: EmptyState(
            key: Key('topicsEmpty'),
            icon: Icons.layers_outlined,
            title: 'No topics yet',
            body: 'Topics appear once two calls are about the same thing.',
          ),
        ),
      );
    }
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, 112),
      sliver: SliverList.separated(
        itemCount: topics.length,
        separatorBuilder: (_, _) => const SizedBox(height: Space.sm),
        itemBuilder: (_, i) => TopicCard(topic: topics[i]),
      ),
    );
  }
}

class TopicCard extends ConsumerWidget {
  const TopicCard({super.key, required this.topic});
  final Topic topic;

  /// The first line of each of the two newest calls.
  static List<TopicBit> latestLines(Topic t) {
    final seen = <int>{};
    return [
      for (final b in t.bits)
        if (seen.add(b.callId)) b,
    ].take(2).toList();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final people = {for (final p in ref.watch(peopleProvider)) p.id: p};
    return Semantics(
      button: true,
      child: SectionCard(
        key: ValueKey('topic-${topic.key}'),
        onTap: () => context.push(Routes.topic(topic.key)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(topic.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: t.titleMedium)),
                if (topic.hasQuotes || topic.isSample) ...[
                  const SizedBox(width: Space.sm),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (topic.hasQuotes) const Tag('Quotes', icon: Icons.compare_arrows),
                      if (topic.isSample) const Tag.sample(),
                    ],
                  ),
                ],
              ],
            ),
            const SizedBox(height: Space.xxs),
            Text(topicMeta(topic), style: t.bodySmall),
            // Who said what, newest first, each with their face.
            for (final b in latestLines(topic)) ...[
              const SizedBox(height: Space.md),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (people[b.personId] case final p?)
                    PersonAvatar(person: p, size: 24)
                  else
                    const SizedBox.square(dimension: 24),
                  const SizedBox(width: Space.sm),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: '${b.person}\u2002', style: t.titleSmall),
                          TextSpan(text: b.line),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.bodyMedium,
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
