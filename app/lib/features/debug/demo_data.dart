/// Debug only: the demo workday and the local Slack sample in the User's
/// Memory, for a mentor demo on a test phone with no calls of its own.
library;

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/memory.dart' show MemoryStore;
import 'package:callsathi_core/testing.dart' as fixtures
    show
        DemoWorkdayStatus,
        FakeLlmClient,
        clearSampleSlackComparison,
        demoWorkdayContactPrefix,
        demoWorkdaySourcePrefix,
        seedDemoWorkday,
        seedSampleSlackComparison;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/cloud_clients.dart' show CloudClients;
import '../../data/core_services.dart' show fireworksClientProvider, personLifecycleProvider;
import '../../data/providers.dart';
import '../../data/sample_data.dart' show addSamplePendingInquiry, addSampleSupplierExamples, removeSamplePendingInquiry;
import '../../platform/providers.dart' show privateGateProvider;

export 'package:callsathi_core/testing.dart' show DemoWorkdayStatus, sampleSlackSourceName;

class DemoData {
  DemoData(this._ref);
  final Ref _ref;

  MemoryDatabase get _db => _ref.read(memoryDatabaseProvider);

  Future<MemoryStore> _store() async => MemoryStore(_db, gate: await _ref.read(privateGateProvider.future));

  /// Debug "Load demo workday". Refuses when Memory has the User's own
  /// calls. The digests are canned and nothing is sent anywhere. The Calls
  /// are stamped with the Guard's processing version, so it never sends
  /// their text to be embedded. Redraws the home-screen widget.
  Future<fixtures.DemoWorkdayStatus> loadWorkday() async {
    final store = await _store();
    return _ref.read(memoryActionsProvider).runRealAsync((_) async {
      final r = await fixtures.seedDemoWorkday(store, llm: fixtures.FakeLlmClient());
      final fireworks = _ref.read(fireworksClientProvider);
      if (r.status == fixtures.DemoWorkdayStatus.added && fireworks != null) {
        _db.db.execute("UPDATE call SET proc_version = ? WHERE source_key LIKE '${fixtures.demoWorkdaySourcePrefix}%'", [
          MemoryActions.guardProcVersion(CloudClients.embeddings(fireworks).modelId),
        ]);
      }
      return r.status;
    });
  }

  /// Debug "Add sample Slack comparison". False without the demo workday.
  Future<bool> addSlackSample() async {
    final store = await _store();
    return _ref.read(memoryActionsProvider).runRealAsync((_) async => fixtures.seedSampleSlackComparison(store));
  }

  /// Debug "Remove demo workday": erases the demo People the normal way
  /// (their Calls, Promises and Tasks go with them) and the Slack sample.
  /// The User's own calls are untouched. Returns the People removed.
  Future<int> removeWorkday() async {
    final lifecycle = await _ref.read(personLifecycleProvider.future);
    return _ref.read(memoryActionsProvider).runRealAsync((_) async {
      fixtures.clearSampleSlackComparison(_db);
      final ids = [
        for (final r in _db.db.select(
          'SELECT DISTINCT p.id FROM person p LEFT JOIN call c ON c.person_id = p.id '
          "WHERE p.contact_lookup_key LIKE '${fixtures.demoWorkdayContactPrefix}%' "
          "OR c.source_key LIKE '${fixtures.demoWorkdaySourcePrefix}%'",
          // Never a Person who also has a call of the User's own.
        ))
          if (_db.db.select(
            "SELECT 1 FROM call WHERE person_id = ? AND source_key NOT LIKE '${fixtures.demoWorkdaySourcePrefix}%' LIMIT 1",
            [r['id']],
          ).isEmpty)
            r['id'] as int,
      ];
      for (final id in ids) {
        await lifecycle.deletePerson(id);
      }
      return ids.length;
    });
  }

  /// Debug "Add supplier examples": two Sample steel quotes in the
  /// throwaway sample store, never the User's Memory. [showing] is whether
  /// the screens show the Sample now (Memory has no calls of its own).
  ({int added, bool showing}) addSupplierExamples() {
    final added = addSampleSupplierExamples(_ref.read(sampleDatabaseProvider));
    _ref.read(memoryActionsProvider).refresh();
    return (added: added, showing: _ref.read(usingSampleProvider));
  }

  /// Debug "Preview pending inquiry": Vikram's Sample inquiry as it looks
  /// while still being processed (live text, no transcript), in the
  /// throwaway sample store only. Null when the Sample has no Vikram call.
  ({int? callId, bool showing}) addPendingInquiry() {
    final id = addSamplePendingInquiry(_ref.read(sampleDatabaseProvider));
    _ref.read(memoryActionsProvider).refresh();
    return (callId: id, showing: _ref.read(usingSampleProvider));
  }

  /// Takes the pending copy away. True when there was one.
  bool removePendingInquiry() {
    final removed = removeSamplePendingInquiry(_ref.read(sampleDatabaseProvider));
    _ref.read(memoryActionsProvider).refresh();
    return removed;
  }
}

final demoDataProvider = Provider<DemoData>(DemoData.new);
