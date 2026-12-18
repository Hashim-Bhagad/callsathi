/// One answer to "may a decorative pixel effect move right now?":
/// [reducedEffects]. It is true when the User asked for less motion
/// (animations off, or a screen reader), when Android's battery saver is on,
/// or while a call is under way (the phone is busy with the call and the
/// User's attention is on it).
///
/// [MotionGate] sits above every route (app.dart) and passes the last two
/// down; the effects in `ui/pixel/` read [reducedEffects] and then draw a
/// still frame or nothing. Outside a [MotionGate] (widget tests, the overlay
/// engine) only the User's own settings count.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/providers.dart' show memoryRepoProvider;
import '../platform/platform_api.dart';

/// True when the pixel effects should hold still (see the library comment).
bool reducedEffects(BuildContext context) =>
    (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ||
    (MediaQuery.maybeAccessibleNavigationOf(context) ?? false) ||
    (context.dependOnInheritedWidgetOfExactType<_MotionGateScope>()?.reduced ?? false);

/// Battery saver, read when the app starts and each time it comes back.
/// False until read, and when it cannot be read.
final powerSaveProvider = NotifierProvider<PowerSave, bool>(PowerSave.new);

class PowerSave extends Notifier<bool> {
  @override
  bool build() {
    final api = ref.watch(platformApiProvider);
    Future<void> read() async {
      bool on;
      try {
        on = await api.isPowerSaveMode();
      } on Exception {
        on = false;
      }
      if (ref.mounted) state = on;
    }

    // A plain observer, not an AppLifecycleListener: the listener asserts on
    // state jumps (paused straight to resumed) that tests and some OEMs send.
    final life = _OnResume(read);
    WidgetsBinding.instance.addObserver(life);
    ref.onDispose(() => WidgetsBinding.instance.removeObserver(life));
    read();
    return false;
  }
}

class _OnResume with WidgetsBindingObserver {
  _OnResume(this.onResume);
  final Future<void> Function() onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) onResume();
  }
}

/// A call is ringing or under way: the Guard's provisional row has no end
/// yet. The newest rows are enough, since a live call is always the newest.
final callUnderWayProvider = Provider<bool>(
  (ref) => ref.watch(memoryRepoProvider).calls(limit: 3).any((c) => c.inProgress),
);

/// Passes battery saver and a call under way down to [reducedEffects].
class MotionGate extends ConsumerWidget {
  const MotionGate({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      _MotionGateScope(reduced: ref.watch(powerSaveProvider) || ref.watch(callUnderWayProvider), child: child);
}

class _MotionGateScope extends InheritedWidget {
  const _MotionGateScope({required this.reduced, required super.child});
  final bool reduced;

  @override
  bool updateShouldNotify(_MotionGateScope old) => old.reduced != reduced;
}

/// Wraps [child] in a gate that holds the effects still, for tests and
/// previews that have no [ProviderScope].
@visibleForTesting
Widget motionGateForTest({required bool reduced, required Widget child}) =>
    _MotionGateScope(reduced: reduced, child: child);
