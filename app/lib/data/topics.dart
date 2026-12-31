/// Topics over the Memory the screens show (core `readTopics`): calls about
/// the same thing, across People. Read again whenever Memory changes.
library;

import 'dart:convert';

import 'package:callsathi_core/memory.dart'
    show QuoteComparison, Topic, TopicBit, WordRecord, compareQuotes, readTopics, wordRecordFor;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/providers.dart' show privateGateProvider;
import 'providers.dart' show memoryRepoProvider, memoryRevisionProvider;

/// Every topic, latest activity first. A Private person's calls are left
/// out even while their erase is under way, as Compare quotes does.
final topicsProvider = Provider<List<Topic>>((ref) {
  ref.watch(memoryRevisionProvider);
  final memory = ref.watch(memoryRepoProvider).memory;
  final gate = ref.watch(privateGateProvider).value;
  final topics = readTopics(memory);
  if (gate == null || topics.isEmpty) return topics;
  final ids = {for (final t in topics) ...t.callIds};
  final hidden = <int>{
    for (final r in memory.db.select('SELECT id, e164 FROM call WHERE id IN (SELECT value FROM json_each(?))', [
      jsonEncode(ids.toList()),
    ]))
      if (gate.isPrivate(r['e164'] as String)) r['id'] as int,
  };
  return withoutCalls(topics, hidden);
});

/// [topics] with the calls in [hidden] taken out. A topic left with one call
/// goes too, unless the User named it.
List<Topic> withoutCalls(List<Topic> topics, Set<int> hidden) {
  if (hidden.isEmpty) return topics;
  return [for (final t in topics) ?_without(t, hidden)];
}

Topic? _without(Topic t, Set<int> hidden) {
  if (!t.callIds.any(hidden.contains)) return t;
  final bits = <TopicBit>[
    for (final b in t.bits)
      if (!hidden.contains(b.callId)) b,
  ];
  final calls = {for (final b in bits) b.callId};
  if (bits.isEmpty || (calls.length < 2 && !t.byUser)) return null;
  return Topic(
    title: t.title,
    byUser: t.byUser,
    bits: bits,
    quoteCallIds: [
      for (final id in t.quoteCallIds)
        if (!hidden.contains(id)) id,
    ],
    quoteTurnRanges: t.quoteTurnRanges,
    isSample: t.isSample,
  );
}

/// The topic [key] names, or null when it is no longer there.
final topicProvider = Provider.family<Topic?, String>(
  (ref, key) => ref.watch(topicsProvider).where((t) => t.holds(key)).firstOrNull,
);

/// The quotes on topic [key], or null when it is no longer there.
final topicQuotesProvider = Provider.family<QuoteComparison?, String>((ref, key) {
  final topic = ref.watch(topicProvider(key));
  if (topic == null) return null;
  final gate = ref.watch(privateGateProvider).value;
  return compareQuotes(
    ref.watch(memoryRepoProvider).memory,
    topic.quoteCallIds,
    isPrivate: gate?.isPrivate,
    turnRanges: topic.quoteTurnRanges,
  );
});

/// "Kept 4 of the last 5 dates" for a Person; null until enough is known.
final wordRecordProvider = Provider.family<WordRecord?, int>((ref, personId) {
  final r = wordRecordFor(ref.watch(memoryRepoProvider).memory, personId);
  return r != null && r.enough ? r : null;
});
