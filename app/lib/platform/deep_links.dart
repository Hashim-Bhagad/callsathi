/// Deep links into the app engine: notification taps (payload is a go_router
/// location such as `/calls/42`) and home-widget taps (`/promises`,
/// `/promises?side=owe&promise=42`, `/calls/inquiries`, `/memory`).
library;

import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../research/handoff.dart' show researchLocation;
import '../research/research_action.dart' show researchRoute;
import 'adapters/notifier.dart';

class DeepLinks {
  DeepLinks._();

  static final _controller = StreamController<String>.broadcast();
  static String? _initial;
  static bool _started = false;

  /// Locations to navigate to while the app is running.
  static Stream<String> get stream => _controller.stream;

  /// The app was opened by a notification or widget tap (cold start), and
  /// [takeInitial] has not read it yet. The launch intro stays away then.
  static bool get launchedByLink => _initial != null;

  /// The location the app was launched with (cold start), read once.
  static String? takeInitial() {
    final v = _initial;
    _initial = null;
    return v;
  }

  /// Routes MainActivity forwards from a warm start (the overlay's "Ask about
  /// this Person", the Guard notification).
  static const _routeChannel = MethodChannel('callsathi/route');

  /// What MainActivity's `onNewIntent` sends: `route` with a location.
  @visibleForTesting
  static Future<void> handleRouteCall(MethodCall call) async {
    if (call.method == 'route' && call.arguments is String) _push(call.arguments as String);
  }

  /// The location an Intent's `route` extra started the app with (the Guard's
  /// `launchApp`). The router ignores it, so it goes through [route] like
  /// every other link. A widget's `callsathi://` link comes from [HomeWidget].
  @visibleForTesting
  static String? fromPlatform(String defaultRoute) =>
      defaultRoute == '/' || !defaultRoute.startsWith('/') ? null : defaultRoute;

  /// App engine only. Bootstrap calls this before runApp.
  static Future<void> start() async {
    if (_started) return;
    _started = true;
    _initial = fromPlatform(PlatformDispatcher.instance.defaultRouteName);
    _routeChannel.setMethodCallHandler(handleRouteCall);
    await LocalNotifications.init(
      onTap: (r) {
        _push(r.payload);
        _tidyCallsSummary();
      },
    );
    final launch = await LocalNotifications.plugin.getNotificationAppLaunchDetails();
    if (launch?.didNotificationLaunchApp ?? false) {
      _initial = _normalise(launch!.notificationResponse?.payload) ?? _initial;
      _tidyCallsSummary();
    }
    try {
      final widgetUri = await HomeWidget.initiallyLaunchedFromHomeWidget();
      _initial ??= fromWidget(widgetUri);
      HomeWidget.widgetClicked.listen((uri) => _push(fromWidget(uri)));
    } on Exception {
      // No widget plugin in tests.
    }
  }

  /// A tapped call notification goes away, and its group's summary should
  /// not outlive the last call. Android removes the tapped one a moment
  /// after the tap.
  static void _tidyCallsSummary() =>
      unawaited(Future<void>.delayed(const Duration(seconds: 1), LocalNotifier.syncCallsSummary));

  static void _push(String? location) {
    final l = _normalise(location);
    if (l != null) _controller.add(l);
  }

  /// `callsathi://app/promises?side=owe` -> `/promises?side=owe`. [route]
  /// then keeps only the parts the app knows.
  @visibleForTesting
  static String? fromWidget(Uri? uri) {
    if (uri == null) return null;
    if (uri.path.isEmpty) return '/promises';
    return uri.query.isEmpty ? uri.path : '${uri.path}?${uri.query}';
  }

  static String? _normalise(String? location) {
    if (location == null || location.isEmpty) return null;
    return location.startsWith('/') ? location : '/$location';
  }

  /// The go_router location for a deep link, or null if the app does not
  /// route it. Accepted: `/promises`, `/promises?side=owe|owed` (with
  /// `&promise=<id>` to point at one row), `/home`, `/calls`, `/calls/inquiries`,
  /// `/calls/<id>`, `/calls/<id>?at=<ms>`, `/memory` and
  /// `/memory?person=<id>` (digits only), `/call-back` (the Guard, after
  /// the User tapped "Call back on a number you already trust") and
  /// `/research` (with the checked fields of "Look this up"). Other query
  /// strings and fragments are dropped.
  static String? route(String? raw) {
    final l = _normalise(raw?.trim());
    if (l == null) return null;
    final uri = Uri.tryParse(l);
    final path = uri?.path ?? '';
    if (path == '/home' || path == '/calls' || path == '/calls/inquiries' || path == '/call-back') return path;
    if (uri != null && path == researchRoute) return researchLocation(uri);
    if (path == '/promises') {
      final side = uri?.queryParameters['side'];
      if (side != 'owe' && side != 'owed') return path;
      final promise = uri?.queryParameters['promise'] ?? '';
      return RegExp(r'^\d{1,18}$').hasMatch(promise) ? '/promises?side=$side&promise=$promise' : '/promises?side=$side';
    }
    if (path == '/memory') {
      final person = uri?.queryParameters['person'] ?? '';
      return RegExp(r'^\d{1,18}$').hasMatch(person) ? '/memory?person=$person' : '/memory';
    }
    final m = RegExp(r'^/calls/(\d{1,18})$').firstMatch(path);
    if (m == null) return null;
    final at = uri?.queryParameters['at'] ?? '';
    return RegExp(r'^\d{1,9}$').hasMatch(at) ? '/calls/${m.group(1)}?at=$at' : '/calls/${m.group(1)}';
  }
}
