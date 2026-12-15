/// Dart side of CallSathi's own accessibility service
/// (`android/app/src/main/kotlin/com/callsathi/app/a11y/`). It replaces
/// flutter_accessibility_service's service, which crashed the app at boot.
library;

import 'package:flutter/services.dart';

class AccessibilityChannel {
  AccessibilityChannel._();

  static const _methods = MethodChannel('callsathi/accessibility');

  /// Whether the User turned CallSathi's accessibility service on.
  static Future<bool> isEnabled() async {
    try {
      return await _methods.invokeMethod<bool>('isEnabled') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  /// A service can be enabled before Android has bound its window token.
  static Future<bool> isConnected() async {
    try {
      return await _methods.invokeMethod<bool>('isConnected') ?? false;
    } on Exception {
      return false;
    }
  }

  /// Opens Settings > Accessibility. Returns at once; the caller rechecks
  /// when the app comes back to the front.
  static Future<void> openSettings() async {
    try {
      await _methods.invokeMethod<bool>('openSettings');
    } on MissingPluginException {
      // Not on Android.
    }
  }
}
