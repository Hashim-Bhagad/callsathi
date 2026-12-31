/// One latest [LiveCallView] and a dirty flag in front of the [OverlaySink]:
/// `show` once, updates at most every 200 ms, `dismiss` and the OTP shield
/// at once. Effects run in order, so a slow `show` can never reopen an
/// overlay that was dismissed after it.
library;

import '../dto/live.dart';
import '../ports/ports.dart';
import 'ports.dart';

class OverlayThrottle {
  OverlayThrottle(this._sink, this._scheduler, {this.log = const NullLog()});

  static const minIntervalMs = 200;
  static const _tag = 'overlay';

  final OverlaySink _sink;
  final BrainScheduler _scheduler;
  final Log log;

  Future<void> _chain = Future.value();

  /// Bumped by [dismiss]; queued show/update effects of an older generation skip.
  int _generation = 0;
  bool _open = false;
  LiveCallView? _pending;
  int _lastSentAt = -minIntervalMs;
  void Function()? _timer;

  bool get isOpen => _open;

  /// Opens the overlay for a new call with its first frame.
  void show(LiveCallView view) {
    _cancelTimer();
    _pending = null;
    final gen = ++_generation;
    _open = true;
    _lastSentAt = _scheduler.elapsedMs();
    _enqueue(gen, () => _sink.show(view));
  }

  /// The newest frame wins; sent at most every 200 ms.
  void update(LiveCallView view) {
    if (!_open) return;
    _pending = view;
    if (_timer != null) return;
    final wait = _lastSentAt + minIntervalMs - _scheduler.elapsedMs();
    if (wait <= 0) {
      _flush();
    } else {
      _timer = _scheduler.schedule(Duration(milliseconds: wait), () {
        _timer = null;
        _flush();
      });
    }
  }

  void _flush() {
    final v = _pending;
    _pending = null;
    if (v == null || !_open) return;
    _lastSentAt = _scheduler.elapsedMs();
    _enqueue(_generation, () => _sink.update(v));
  }

  void dismiss() {
    _cancelTimer();
    _pending = null;
    if (!_open) return;
    _open = false;
    ++_generation;
    _chain = _chain.then((_) => _guard(_sink.dismiss));
  }

  /// Independent of the call view: [dismiss] does not cancel it. It still
  /// queues behind earlier effects, so it never races a window that a
  /// [dismiss] is closing (H5). [onFailed]: the shield did not open.
  void showOtpShield({required void Function() onFailed}) => _chain = _chain.then(
    (_) => _guard(() async {
      try {
        await _sink.showOtpShield();
      } catch (_) {
        onFailed();
        rethrow;
      }
    }),
  );

  /// Any other window effect (the User's Dismiss on an OTP shield): it runs
  /// after every earlier effect and before later ones, so it cannot race a
  /// shield or call view that is opening (N3). Not cancelled by [dismiss].
  void runInOrder(Future<void> Function() op) => _chain = _chain.then((_) => _guard(op));

  void _enqueue(int gen, Future<void> Function() op) {
    _chain = _chain.then((_) => gen == _generation ? _guard(op) : null);
  }

  Future<void> _guard(Future<void> Function() op) async {
    try {
      await op();
    } catch (e) {
      log.log(_tag, LogLevel.warn, 'overlay effect failed: ${e.runtimeType}');
    }
  }

  void _cancelTimer() {
    _timer?.call();
    _timer = null;
  }

  /// Completes when every queued effect has run (tests, dispose).
  Future<void> get idle => _chain;
}
