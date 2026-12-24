import 'package:callsathi_core/callsathi_core.dart' show MemoryDatabase;
import 'package:callsathi_core/memory.dart' show LiveHelp, LiveHelpPerson;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../guard/guard_service.dart' show GuardService;
import 'clock.dart' show appNow;
import 'providers.dart';

/// Tells the Guard a standing yes changed, so a call going on follows it at
/// once. Tests override it to count.
final liveHelpChangedProvider = Provider<void Function()>((ref) => GuardService.settingsChanged);

/// Always the User's own Memory: a Sample Person can never be helped.
LiveHelp _help(Ref ref) {
  ref.watch(memoryRevisionProvider);
  final MemoryDatabase db = ref.watch(memoryDatabaseProvider);
  return LiveHelp(db);
}

/// Who Settings lists under "Help during calls".
final liveHelpPeopleProvider = Provider<List<LiveHelpPerson>>((ref) => _help(ref).candidates());

final liveHelpOnProvider = Provider.family<bool, int>((ref, personId) => _help(ref).isOn(personId));

/// Whether the page of a real Call asks "Help me on calls with ...?".
final liveHelpAskProvider = Provider.family<bool, int>(
  (ref, callId) => _help(ref).shouldAsk(callId, nowMs: appNow().millisecondsSinceEpoch),
);

final liveHelpActionsProvider = Provider<LiveHelpActions>(LiveHelpActions.new);

class LiveHelpActions {
  LiveHelpActions(this._ref);
  final Ref _ref;

  LiveHelp get _store => LiveHelp(_ref.read(memoryDatabaseProvider));

  /// Returns the undo.
  void Function() set(int personId, {required bool on}) => _change({personId}, (h) => h.set(personId, on: on));

  void Function() setAll(Iterable<int> personIds) {
    final ids = personIds.toSet();
    return _change(ids, (h) {
      for (final id in ids) {
        h.set(id, on: true);
      }
    });
  }

  void Function() notNow(int personId) =>
      _change({personId}, (h) => h.notNow(personId, nowMs: appNow().millisecondsSinceEpoch));

  void Function() _change(Set<int> ids, void Function(LiveHelp) write) {
    final before = {for (final id in ids) id: _store.stored(id)};
    write(_store);
    _done();
    return () {
      before.forEach(_store.restore);
      _done();
    };
  }

  void _done() {
    _ref.read(memoryRevisionProvider.notifier).bump();
    _ref.read(liveHelpChangedProvider)();
  }
}
