import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' as core;
import 'package:connectivity_plus/connectivity_plus.dart';

/// [core.Connectivity] over connectivity_plus. "Online" means some network
/// interface is up; the job queue still treats timeouts as offline.
class DeviceConnectivity implements core.Connectivity {
  DeviceConnectivity({Connectivity? plugin}) : _plugin = plugin ?? Connectivity() {
    _sub = _plugin.onConnectivityChanged.listen(_set);
    ready = _plugin.checkConnectivity().then(_set, onError: (_) {});
  }

  /// Completes once the first reading is in. Until then [isOnline] is a
  /// guess (true), so one-shot work should await this first (L3).
  late final Future<void> ready;

  final Connectivity _plugin;
  final _changes = StreamController<bool>.broadcast();
  StreamSubscription<List<ConnectivityResult>>? _sub;
  bool _online = true;

  @override
  bool get isOnline => _online;

  @override
  Stream<bool> get changes => _changes.stream;

  void _set(List<ConnectivityResult> results) {
    final online = results.any((r) => r != ConnectivityResult.none);
    if (online == _online || _changes.isClosed) return;
    _online = online;
    _changes.add(online);
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    await _changes.close();
  }
}
