import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/providers.dart';
import 'features/start/keys_error_screen.dart';
import 'overlay/overlay_entry.dart';
import 'platform/bootstrap.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  runApp(await buildRoot(prefs, platform: platformOverrides, onKeysFailed: keysErrorOverrides));
}

/// The app, or the key error screen when [platform] throws
/// [KeysUnavailable]. `runApp` is always reached, so the User never sits on
/// the launch screen with no message.
Future<Widget> buildRoot(
  SharedPreferences prefs, {
  required Future<List<Override>> Function() platform,
  required List<Override> Function() onKeysFailed,
}) async {
  final shared = sharedPrefsProvider.overrideWithValue(prefs);
  try {
    final overrides = await platform();
    return ProviderScope(overrides: [shared, ...overrides], child: const CallSathiApp());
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
