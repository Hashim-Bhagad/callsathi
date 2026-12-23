import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/providers.dart';
import 'features/start/keys_error_screen.dart';
import 'overlay/overlay_entry.dart';
import 'platform/android_platform_api.dart' show AndroidPlatformApi;
import 'platform/bootstrap.dart';
import 'platform/deep_links.dart';
import 'ui/pixel/launch_intro.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(await buildRoot(prefs, platform: platformOverrides, onKeysFailed: keysErrorOverrides, launchIntro: true));
}

/// The app, or the key error screen when [platform] throws
/// [KeysUnavailable]. `runApp` is always reached, so the User never sits on
/// the launch screen with no message. [launchIntro] lets the pixel launch
/// moment play (the real start only; tests leave it off): full length on the
/// very first launch, short after that, never when a link opened the app.
Future<Widget> buildRoot(
  SharedPreferences prefs, {
  required Future<List<Override>> Function() platform,
  required List<Override> Function() onKeysFailed,
  bool launchIntro = false,
}) async {
  final shared = sharedPrefsProvider.overrideWithValue(prefs);
  try {
    final overrides = await platform();
    // After the platform start, which has read the notification or widget
    // link the app was opened with.
    final intro = launchIntro
        ? await LaunchIntro.coldStartMode(
            prefs,
            linked:
                DeepLinks.launchedByLink || WidgetsBinding.instance.platformDispatcher.defaultRouteName != '/',
            powerSave: AndroidPlatformApi.readPowerSaveMode,
          )
        : LaunchIntroMode.none;
    return ProviderScope(
      overrides: [shared, launchIntroProvider.overrideWithValue(intro), ...overrides],
      child: const CallSathiApp(),
    );
  } on KeysUnavailable {
    return ProviderScope(overrides: [shared, ...onKeysFailed()], child: const KeysErrorApp());
  }
}

/// Entry point of the overlay engine (flutter_overlay_window).
@pragma('vm:entry-point')
void overlayMain() => runOverlay();

/// A fresh renderer owned by CallMicService for the duration of one window.
@pragma('vm:entry-point')
void accessibilityOverlayMain() => runOverlay(accessibility: true);
