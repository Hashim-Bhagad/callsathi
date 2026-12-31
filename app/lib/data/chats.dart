/// What was found in chats (Slack and WhatsApp), beside the calls: New terms,
/// Promises made in a message, and where a Promise's terms come from.
library;

import 'package:callsathi_core/callsathi_core.dart' show Clock;
import 'package:callsathi_core/chat.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ui/format.dart' show formatDayMonth;
import 'clock.dart';
import 'providers.dart';

/// The clock tests can pin.
class AppClock implements Clock {
  const AppClock();
  @override
  int nowMs() => appNow().millisecondsSinceEpoch;
}

/// Always the User's own Memory, never the sample.
final chatStoreProvider = Provider<ChatStore>((ref) {
  ref.watch(memoryRevisionProvider);
  return ChatStore(ref.watch(memoryDatabaseProvider), clock: const AppClock());
});

final newTermsProvider = Provider<List<NewTerms>>(
  (ref) => ref.watch(usingSampleProvider) ? const [] : ref.watch(chatStoreProvider).newTerms(),
);
final chatPromisesProvider = Provider<List<ChatFactRow>>(
  (ref) => ref.watch(usingSampleProvider) ? const [] : ref.watch(chatStoreProvider).openPromises(),
);

/// Things the User and a Person will do together. Nobody owes them, so no
/// count has them.
final chatPlansProvider = Provider<List<ChatFactRow>>(
  (ref) => ref.watch(usingSampleProvider) ? const [] : ref.watch(chatStoreProvider).openPlans(),
);

/// Call Promises a message, or a later call, touched. Promise ids of the
/// sample are another database's, so it is empty while the sample shows.
final promiseOriginsProvider = Provider<Map<int, PromiseOrigin>>(
  (ref) => ref.watch(usingSampleProvider) ? const {} : ref.watch(chatStoreProvider).origins(),
);

final chatFactProvider = Provider.family<ChatFactRow?, int>((ref, id) => ref.watch(chatStoreProvider).fact(id));
final promiseOriginProvider = Provider.family<PromiseOrigin?, DealRef>((ref, deal) => ref.watch(chatStoreProvider).origin(deal));
final promiseHistoryProvider = Provider.family<List<PromiseVersion>, DealRef>(
  (ref, deal) => ref.watch(chatStoreProvider).history(deal),
);

final personChatFactsProvider = Provider.family<List<ChatFactRow>, int>(
  (ref, personId) => ref.watch(usingSampleProvider) ? const [] : ref.watch(chatStoreProvider).forPerson(personId),
);

/// Open Promises the other side moved in a message in the last 24 hours.
final movedPromisesProvider = Provider<List<MovedPromise>>(
  (ref) => ref.watch(chatStoreProvider).movedSince(appNow().subtract(const Duration(hours: 24)).millisecondsSinceEpoch),
);

/// What a call changed from what was last written in a chat.
final callChangesProvider = Provider.family<List<CallChange>, int>(
  (ref, callId) => ref.watch(usingSampleProvider) ? const [] : callChanges(ref.watch(chatStoreProvider), callId, day: formatDayMonth),
);

final chatActionsProvider = Provider<ChatActions>(ChatActions.new);

/// What the User decides about a message. Through MemoryActions, so the
/// home-screen widget follows a changed Promise.
class ChatActions {
  ChatActions(this._ref);
  final Ref _ref;

  Future<void> _write(void Function(ChatStore store) action) =>
      _ref.read(memoryActionsProvider).runRealAsync((_) async => action(_ref.read(chatStoreProvider)));

  /// The Promise takes the terms this message states.
  Future<void> accept(int factId) => _write((s) => s.accept(factId));

  /// The New terms are not used; what else the message changed stays.
  Future<void> keep(int factId) => _write((s) => s.keep(factId));

  /// The Promise stays, or goes back to, what it was without this message.
  Future<void> decline(int factId) => _write((s) => s.decline(factId));
  Future<void> undo(int factId) => _write((s) => s.undo(factId));
  Future<void> setStatus(int factId, String status) => _write((s) => s.setStatus(factId, status));
}
