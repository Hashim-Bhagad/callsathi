import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' as core;
import 'package:connectivity_plus/connectivity_plus.dart';

/// [core.Connectivity] over connectivity_plus. "Online" means some network
/// interface is up; the job queue still treats timeouts as offline.
class DeviceConnectivity implements core.Connectivity {
  DeviceConnectivity({Connectivity? plugin}) : _plugin = plugin ?? Connectivity() {
    _sub = _plugin.onConnectivityChanged.listen(_set);
    unawaited(_plugin.checkConnectivity().then(_set, onError: (_) {}));
  }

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
    if (online == _online) return;
    _online = online;
    _changes.add(online);
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    await _changes.close();
  }
}
