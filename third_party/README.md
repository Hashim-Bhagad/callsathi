# Vendored plugins

Two Flutter plugins are copied here with small Android fixes. `app/pubspec.yaml` uses them as path dependencies. The copies match the pub.dev releases, minus their `example/`, `test/` and `documentation/` folders, plus the patches listed below. Each patch is marked with a `CallSathi patch` comment in the code. The plugins' own MIT licences are kept in each folder.

To update a plugin, copy the new pub.dev release over its folder, apply the patches again, and update this file.

## flutter_overlay_window 1.0.2

File: `android/src/main/java/flutter/overlay/window/flutter_overlay_window/OverlayService.java`

The original service returned `START_STICKY`. If the process died while the in-call card was up (a native fault in the NPU path, the low-memory killer, or Android 17's per-app memory limit), Android restarted the service with a null intent. `intent.getBooleanExtra` then threw a `NullPointerException`, and the crash repeated with back-off ("CallSathi keeps stopping"). Round 3 Android review, H1.

- A null intent stops the service: `cleanupAndStopSelf()`, then `START_NOT_STICKY`.
- Every return is `START_NOT_STICKY`. The card is valid only while the Guard drives it, so a restart has nothing to show.
- A missing cached engine stops the service instead of crashing. The plugin used `assert`, which is off on Android.

The service also read the screen size once, when the window opened, and never again. After the phone was turned during a call, a pill placed low sat below the edge, and a full-width card or the OTP shield kept the old screen's width and height.

- `onConfigurationChanged` reads the screen size again and lays the window out again. The reading is the plugin's own code, moved from `onStartCommand` to `readScreenSize()`.
- `onStartCommand` remembers the size as asked for (-1 fills the screen) before it is clamped to pixels, as `resizeOverlay` already did. The new layout starts from that size.

## flutter_foreground_task 11.0.3

File: `android/src/main/kotlin/com/pravera/flutter_foreground_task/service/ForegroundService.kt`

`onTaskRemoved` always set a restart alarm when `stopWithTask` was false, even with `allowAutoRestart: false` (the setting CallSathi uses). When swiping the app away killed the process, the alarm started the service from the background. Android 14 and later do not allow a microphone service to start from the background, so the start failed and could crash the process. Round 3 Android review, M2.

- `onTaskRemoved` sets the alarm only when `allowAutoRestart` is true, the same check `onDestroy` already makes.
- The app tells the User to turn protection back on instead: the "Tap to turn on call protection" notice.
