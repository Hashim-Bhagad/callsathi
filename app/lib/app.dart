import 'dart:async';

import 'package:callsathi_core/callsathi_core.dart' show LogLevel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'data/providers.dart';
import 'features/calendar/calendar_flow.dart' show calendarSyncProvider;
import 'platform/deep_links.dart';
import 'platform/platform_api.dart';
import 'platform/providers.dart' show logProvider;
import 'research/handoff.dart';
import 'research/providers.dart' show researchJobsProvider, researchQueueProvider;
import 'research/research_action.dart' show researchRoute;
import 'router/router.dart';
import 'theme/theme.dart';
import 'theme/tokens.dart';
import 'ui/kit.dart' show largeText;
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
  StreamSubscription<Map<String, Object?>>? _guard;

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
    // In-call research: suggestions wait on Home; "Look this up" opens the
    // confirm sheet (the Guard's launch link may bring the same one).
    _guard = ref.read(platformApiProvider).guardMessages.listen((m) {
      final link = ref.read(researchHandoffProvider).onGuardMessage(m);
      if (link != null) _open(link);
    });
    // Research jobs a killed app left due or mid-run (best effort).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_resumeResearch());
      unawaited(_tidyCalendar());
    });
    // After any erase or Private change: their meeting, call-back and
    // Promise events come off the calendar, and the links that name them go.
    ref.listenManual(memoryRevisionProvider, (_, _) => unawaited(_tidyCalendar()));
  }

  bool _tidying = false, _tidyAgain = false;

  Future<void> _tidyCalendar() async {
    if (_tidying) {
      _tidyAgain = true;
      return;
    }
    _tidying = true;
    try {
      do {
        _tidyAgain = false;
        if (!mounted) return;
        await ref.read(calendarSyncProvider).removeOrphans();
      } while (_tidyAgain);
    } on Object catch (e) {
      if (mounted) ref.read(logProvider).log('Calendar', LogLevel.warn, 'tidy failed: ${e.runtimeType}');
    } finally {
      _tidying = false;
    }
  }

  Future<void> _resumeResearch() async {
    try {
      await ref.read(researchQueueProvider).resumeDue();
    } on Object catch (e) {
      ref.read(logProvider).log('Research', LogLevel.warn, 'resume failed: ${e.runtimeType}');
    } finally {
      if (mounted) ref.invalidate(researchJobsProvider);
    }
  }

  void _open(String? raw) {
    final location = DeepLinks.route(raw);
    if (location == null || !mounted) return;
    final router = ref.read(routerProvider);
    if (location.startsWith(researchRoute)) {
      // Over the current screen, so Back returns to it; once per suggestion.
      if (ref.read(researchHandoffProvider).route(location)) unawaited(router.push(location));
      return;
    }
    // The router's redirect still sends a User who has not finished onboarding there.
    router.go(location);
  }

  @override
  void dispose() {
    _links?.cancel();
    _memory?.cancel();
    _guard?.cancel();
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
            child: _RoomForLargeText(child: child ?? const SizedBox.shrink()),
          ),
        ),
      ),
    );
  }
}

/// With clearly larger text, list rows give their side space to the words.
class _RoomForLargeText extends StatelessWidget {
  const _RoomForLargeText({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => largeText(context)
      ? ListTileTheme.merge(
          contentPadding: const EdgeInsets.symmetric(horizontal: Space.md),
          horizontalTitleGap: Space.sm,
          minLeadingWidth: 0,
          child: child,
        )
      : child;
}
