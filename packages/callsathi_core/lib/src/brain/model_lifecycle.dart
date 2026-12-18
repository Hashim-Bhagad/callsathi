/// One VoiceGuard model shared by every call (BRAIN_DESIGN 4.3): load at
/// ring, reuse, unload 30 s after the last eligible call. `load`, `infer`
/// and `unload` never overlap on the native session.
library;

import 'dart:async';
import 'dart:typed_data';

import '../ports/ports.dart';
import '../trust/voiceguard_runner.dart' show PairVoiceGuardEngine, VoiceLogits;
import 'ports.dart';

/// Serialises every engine operation through one queue. Per-call
/// `VoiceGuardRunner`s use this wrapper, so a late inference of an old call
/// and the next call's inference never run at the same time.
class SerializedVoiceGuard implements PairVoiceGuardEngine {
  SerializedVoiceGuard(this.inner);

  final VoiceGuardEngine inner;
  int _epoch = 0;
  void invalidate() => _epoch++;
  Future<void> _chain = Future.value();

  Future<T> _run<T>(Future<T> Function() op) {
    final done = Completer<T>();
    _chain = _chain.then((_) async {
      try {
        done.complete(await op());
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  @override
  String get modelId => inner.modelId;
  @override
  String? get modelSha256 => inner.modelSha256;
  @override
  String get executionProvider => inner.executionProvider;
  @override
  bool get isLoaded => inner.isLoaded;
  @override
  bool get isWeakFallback => inner.isWeakFallback;

  @override
  Future<void> load() => _run(() async {
        if (!inner.isLoaded) await inner.load();
      });

  @override
  Future<double> infer(Float32List window) async => (await inferPair(window)).logit;

  /// The halves come back in the same queued step as the logit, so a later
  /// window can never swap them.
  @override
  Future<VoiceLogits> inferPair(Float32List window) {
    final epoch = _epoch;
    return _run(() {
      if (epoch != _epoch) {
        window.fillRange(0,window.length,0);
        throw StateError('Expired audio');
      }
      return PairVoiceGuardEngine.run(inner, window);
    });
  }

  @override
  Future<void> unload() => _run(() async {
        if (inner.isLoaded) await inner.unload();
      });
}

class ModelLifecycle {
  ModelLifecycle(VoiceGuardEngine engine, this._scheduler, {this.log = const NullLog()})
      : engine = SerializedVoiceGuard(engine);

  static const unloadAfter = Duration(seconds: 30);
  static const _tag = 'voiceguard';

  final SerializedVoiceGuard engine;
  final BrainScheduler _scheduler;
  final Log log;

  int _users = 0;
  void Function()? _unloadTimer;
  bool? _available;

  /// null until the first load finishes; false if it failed.
  bool? get available => _available;
  int get users => _users;

  /// A session needs the model (at ring, after the Private gate).
  void acquire() {
    _users++;
    _available = null;
    _unloadTimer?.call();
    _unloadTimer = null;
    // Always queue a load: it is a no-op when loaded, and it runs after any
    // unload already queued, so a new call never ends up without a model.
    unawaited(engine.load().then((_) {
      _available = true;
    }, onError: (Object e) {
      _available = false;
      log.log(_tag, LogLevel.warn, 'load failed: ${e.runtimeType}');
    }));
  }

  /// A session ended. The model unloads 30 s after the last one, unless
  /// another session acquires it first.
  void release() {
    if (_users == 0) return;
    engine.invalidate();
    _users--;
    if (_users > 0) return;
    _unloadTimer?.call();
    _unloadTimer = _scheduler.schedule(unloadAfter, () {
      _unloadTimer = null;
      if (_users > 0) return;
      unawaited(engine.unload().catchError((Object e) {
        log.log(_tag, LogLevel.warn, 'unload failed: ${e.runtimeType}');
      }));
    });
  }

  Future<void> dispose() async {
    _unloadTimer?.call();
    _unloadTimer = null;
    await engine.unload().catchError((Object _) {});
  }
}
