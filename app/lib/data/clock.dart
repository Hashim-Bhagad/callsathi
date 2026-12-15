/// The app's one wall clock for what screens show ("Today 13:10", overdue,
/// the sample's timeline). Golden tests pin it so the sample and the screens
/// agree on "now" from run to run.
library;

import 'package:flutter/foundation.dart' show visibleForTesting;

DateTime Function() _now = DateTime.now;

/// The current time.
DateTime appNow() => _now();

/// Pins [appNow] to [now]; null restores the real clock.
@visibleForTesting
void pinAppClock(DateTime Function()? now) => _now = now ?? DateTime.now;
