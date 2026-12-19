/// Which of the two APKs this is.
///
/// The full APK is the one built by a plain `flutter build apk`. The download
/// APK is built from the same code with
/// `--dart-define=CALLSATHI_DOWNLOAD_BUILD=true`. Gradle reads the same
/// define (android/app/build.gradle.kts) and merges
/// android/app/src/download/AndroidManifest.xml, which removes every
/// permission and service Google Play Protect blocks for apps installed from
/// a link: RECEIVE_SMS, READ_SMS, SEND_SMS (and the other SMS and MMS
/// permissions), notification listeners and accessibility services.
///
/// So the download APK has no OTP shield, no automatic SMS to the Emergency
/// contact, and no accessibility service. Live call listening there uses the
/// Shizuku route (Settings > During calls > call audio) or the microphone on
/// speaker, where Android allows it.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'platform_api.dart';

enum BuildVariant {
  full,
  download;

  /// Fixed when the APK is built.
  static const current = bool.fromEnvironment('CALLSATHI_DOWNLOAD_BUILD') ? download : full;

  bool get isDownload => this == download;

  /// Rows of the permissions list this APK cannot ask for: the permission is
  /// not in its manifest.
  Set<PermissionItem> get missingPermissions => isDownload ? downloadMissing : const {};

  static const downloadMissing = {PermissionItem.sms, PermissionItem.smsSend, PermissionItem.accessibility};
}

/// The APK's variant. Tests override it to check both.
final buildVariantProvider = Provider<BuildVariant>((_) => BuildVariant.current);

/// Settings copy for what the download APK leaves out.
abstract final class DownloadVersionCopy {
  static const otpShield = 'Not in the download version. Install the full version over USB for the OTP shield.';
  static const emergencySms =
      'Not in the download version. Install the full version over USB so CallSathi can text your Emergency contact.';
  static const accessibility =
      'Accessibility is not in the download version. To hear calls, turn on "Hear both voices without the speaker" '
      'below, or put the call on speaker.';
}
