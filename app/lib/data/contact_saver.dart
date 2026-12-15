import 'package:android_intent_plus/android_intent.dart';
import 'package:flutter/foundation.dart';

/// Opens the system "new contact" screen with a suggested name and number.
/// The User saves it there; CallSathi never writes contacts itself.
///
/// Lives here until the platform layer adds `PlatformApi.saveContact`.
Future<bool> openSaveContact({required String name, required String e164}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return false;
  try {
    await AndroidIntent(
      action: 'android.intent.action.INSERT',
      type: 'vnd.android.cursor.dir/contact',
      arguments: {'name': name, 'phone': e164},
    ).launch();
    return true;
  } on Object {
    return false;
  }
}
