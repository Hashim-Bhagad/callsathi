/// Riverpod wiring for research. Every seam is a provider so tests (and the
/// lead at merge time) can swap it: storage, Worker client, scheduler,
/// evidence rules, clock and the outbox (copy, share, open link).
library;

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../guard/background_jobs.dart' show WorkmanagerResearchScheduler;
import '../platform/providers.dart';
import 'contract.dart';
import 'evidence.dart';
import 'queue.dart';
import 'store.dart';
import 'worker_client.dart';

final researchKeyValueProvider = Provider<ResearchKeyValue>((ref) => SecureResearchKeyValue());
final researchClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);
final researchStoreProvider = Provider<ResearchStore>(
  (ref) => ResearchStore(ref.watch(researchKeyValueProvider), now: ref.watch(researchClockProvider)),
);
final researchClientProvider = Provider<ResearchSearchClient>((ref) => WorkerResearchClient.fromConfig());
final researchSchedulerProvider = Provider<ResearchScheduler>((ref) => const WorkmanagerResearchScheduler());
final researchEvidenceProvider = Provider<ResearchEvidence>((ref) => const LocalResearchEvidence());

final researchQueueProvider = Provider<ResearchQueue>((ref) {
  final connectivity = tryReadPort(ref, connectivityProvider);
  return ResearchQueue(
    store: ref.watch(researchStoreProvider),
    client: ref.watch(researchClientProvider),
    scheduler: ref.watch(researchSchedulerProvider),
    log: ref.watch(logProvider),
    online: connectivity == null ? null : () async => connectivity.isOnline,
  );
});

/// The stored jobs (at most one in this slice). Invalidate after a change.
final researchJobsProvider = FutureProvider.autoDispose<List<ResearchJob>>(
  (ref) => ref.watch(researchQueueProvider).list(),
);

/// Everything that leaves the app from a result goes through here, and only
/// on a User tap: CallSathi never sends the reply itself.
class ResearchOutbox {
  const ResearchOutbox();

  Future<void> copy(String text) => Clipboard.setData(ClipboardData(text: text));

  /// Opens the share sheet; the User picks WhatsApp and the recipient.
  Future<void> share(String text) async {
    await SharePlus.instance.share(ShareParams(text: text));
  }

  Future<bool> open(Uri url) => launchUrl(url, mode: LaunchMode.externalApplication);
}

final researchOutboxProvider = Provider<ResearchOutbox>((ref) => const ResearchOutbox());
