/// "Compare quotes" over the Memory the screens show (core `compareQuotes`),
/// and the on-demand "Read quote details" step (core `QuoteDetailsReader`:
/// Fireworks over the app engine's Memory, behind the Private gate).
library;

import 'package:callsathi_core/memory.dart' show MemoryStore, QuoteComparison, QuoteDetailsReader, QuoteReadResult, compareQuotes;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../platform/providers.dart' show connectivityProvider, logProvider, privateGateProvider, tryReadPort;
import 'core_services.dart' show fireworksClientProvider;
import 'providers.dart' show memoryActionsProvider, memoryDatabaseProvider, memoryRepoProvider, usingSampleProvider;

/// "4,9,12" to [4, 9, 12]: at most [QuoteComparison.maxCalls], each once.
List<int> parseCallIds(String? csv) => {
  for (final s in (csv ?? '').split(',')) ?int.tryParse(s.trim()),
}.take(QuoteComparison.maxCalls).toList();

/// The comparison of the calls in a "4,9,12" key. Rebuilt whenever Memory
/// changes (a stored quote read, a Person marked Private).
final quoteComparisonProvider = Provider.family<QuoteComparison, String>((ref, ids) {
  final repo = ref.watch(memoryRepoProvider);
  // Private people's calls are erased when they are marked, so they are not
  // in Memory; the gate is checked as well while an erase is under way.
  final gate = ref.watch(privateGateProvider).value;
  return compareQuotes(repo.memory, parseCallIds(ids), isPrivate: gate?.isPrivate);
});

/// "Read quote details" for the calls on a comparison. Only on the User's
/// tap; each call is sent at most once. Without the cloud key it answers
/// offline; on the Sample it sends nothing.
final readQuoteDetailsProvider = Provider<Future<QuoteReadResult> Function(List<int> callIds)>((ref) {
  final fireworks = ref.watch(fireworksClientProvider);
  final db = ref.watch(memoryDatabaseProvider);
  final connectivity = tryReadPort(ref, connectivityProvider);
  final log = ref.watch(logProvider);
  Future<QuoteDetailsReader>? reader;
  return (callIds) async {
    if (fireworks == null) return const QuoteReadResult(offline: true);
    if (ref.read(usingSampleProvider)) return QuoteReadResult(notAllowed: callIds.length);
    final QuoteDetailsReader r;
    try {
      r = await (reader ??= ref.read(privateGateProvider.future).then(
        (gate) => QuoteDetailsReader(store: MemoryStore(db, gate: gate), llm: fireworks, connectivity: connectivity, log: log),
      ));
    } on Object {
      reader = null;
      return QuoteReadResult(failed: callIds.length);
    }
    final result = await r.read(callIds);
    // The table reads the stored answers again.
    if (result.read > 0) ref.read(memoryActionsProvider).refresh();
    return result;
  };
});
