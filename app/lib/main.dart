import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app.dart';
import 'data/providers.dart';
import 'overlay/overlay_entry.dart';
import 'platform/bootstrap.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final platform = await platformOverrides();
  runApp(ProviderScope(
    overrides: [sharedPrefsProvider.overrideWithValue(prefs), ...platform],
    child: const CallSathiApp(),
  ));
}

/// Entry point of the overlay engine (flutter_overlay_window).
@pragma('vm:entry-point')
void overlayMain() => runOverlay();

/// A fresh renderer owned by CallMicService for the duration of one window.
@pragma('vm:entry-point')
void accessibilityOverlayMain() => runOverlay(accessibility: true);
