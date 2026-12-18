import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'data/providers.dart';
import 'platform/deep_links.dart';
import 'platform/platform_api.dart';
import 'router/router.dart';
import 'theme/theme.dart';
import 'ui/motion_gate.dart';
import 'ui/pixel/launch_intro.dart';
import 'ui/pixel/tap_burst.dart';

const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: '1.0.0+1');

class CallSathiApp extends ConsumerStatefulWidget {
  const CallSathiApp({super.key});

  @override
  ConsumerState<CallSathiApp> createState() => _CallSathiAppState();
}

class _CallSathiAppState extends ConsumerState<CallSathiApp> {
  StreamSubscription<String>? _links;
  StreamSubscription<void>? _memory;

  @override
  void initState() {
    super.initState();
    // Notification and widget taps: `/promises`, `/calls`, `/calls/<id>`.
    _links = DeepLinks.stream.listen(_open);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _open(DeepLinks.takeInitial());
      ref.read(profileProvider.notifier).syncMemoryProfile();
    });
    // The Guard wrote to Memory: every list re-reads right away.
    _memory = ref.read(platformApiProvider).memoryChanged.listen((_) => ref.read(memoryActionsProvider).refresh());
  }

  void _open(String? raw) {
    final location = DeepLinks.route(raw);
    if (location == null || !mounted) return;
    // The router's redirect still sends a User who has not finished onboarding there.
    ref.read(routerProvider).go(location);
  }

  @override
  void dispose() {
    _links?.cancel();
    _memory?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = buildCallSathiTheme();
    return MaterialApp.router(
      title: 'CallSathi',
      debugShowCheckedModeBanner: false,
      theme: theme,
      darkTheme: theme,
      themeMode: ThemeMode.dark,
      routerConfig: ref.watch(routerProvider),
      // Above every route and dialog: the motion gate every pixel effect
      // reads, the burst of a commitment tap, and on a cold start the launch
      // intro (only main() turns it on).
      builder: (context, child) => MotionGate(
        child: TapBurst(
          child: LaunchIntro(
            mode: ref.watch(launchIntroProvider),
            onFullShown: () => unawaited(ref.read(sharedPrefsProvider).setBool(LaunchIntro.seenKey, true)),
            child: child ?? const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }
}
