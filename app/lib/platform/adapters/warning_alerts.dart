/// Warnings the User feels with the phone at their ear.
///
/// Call audio now works with the speaker off, so most calls are held at the
/// ear and the overlay is out of sight. When a call's Trust level rises to
/// Be careful or Likely scam the phone vibrates in that level's own pattern
/// and a heads-up notification waits until the User looks.
///
/// The soft voice level ("Voice sounds unusual. Check who this is.") is
/// quieter on purpose: one short light tap ([BuzzPatterns.softVoice]) and no
/// heads-up notice. A later strong warning on the same call still alerts.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/trust.dart' show ScamTactic, ScamTaxonomy, SoftVoice, WarningStrength;
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'buzzer.dart';
import 'notifier.dart';

/// Which warning a rise asks for.
enum WarningAlert {
  /// The soft voice level: a light tap only, never a notice.
  softVoice(BuzzPatterns.softVoice),
  beCareful(BuzzPatterns.beCareful),
  likelyScam(BuzzPatterns.likelyScam);

  const WarningAlert(this.pattern);
  final List<int> pattern;
}

/// Rise-only: one alert each time a call's warning goes up a step: the soft
/// voice level, Be careful, Likely scam. Nothing while it holds, nothing when
/// it falls, never for Looks real. A new call (a new token) starts from
/// nothing. [soft]: the Be careful is the soft voice level
/// ([WarningStrength.soft]), one step below a strong Be careful.
class WarningRise {
  String? _token;
  int _last = 0;

  WarningAlert? next(String? token, TrustLevel level, {bool soft = false}) {
    if (token != _token) {
      _token = token;
      _last = 0;
    }
    final before = _last;
    final alert = switch (level) {
      TrustLevel.beCareful => soft ? WarningAlert.softVoice : WarningAlert.beCareful,
      TrustLevel.likelyScam => WarningAlert.likelyScam,
      _ => null,
    };
    _last = alert == null ? 0 : alert.index + 1;
    if (alert == null || before >= _last) return null;
    return alert;
  }

  /// [next] for a whole [TrustState].
  WarningAlert? nextState(String? token, TrustState s) =>
      next(token, s.level, soft: WarningStrength.of(s) == WarningStrength.soft);
}

/// The heads-up notice. Fixed words only: the level and one short plain
/// reason. Never transcript text, a quote, a code, a name or a number.
abstract final class WarningNotice {
  /// One live warning at a time: a later rise or call replaces it.
  static const id = 4400;

  static String title(WarningAlert a) => switch (a) {
    WarningAlert.likelyScam => 'Likely scam on this call',
    WarningAlert.beCareful => 'Be careful on this call',
    // Never posted (the soft level has no notice); kept for completeness.
    WarningAlert.softVoice => SoftVoice.title,
  };

  static const _fallback = 'Look at CallSathi before you pay or share anything';

  /// The first reason that has fixed words of its own. Model-written lines,
  /// quotes and names never reach the notice.
  static String body(List<TrustReason> reasons) {
    for (final r in reasons) {
      final text = fixedText(r.code);
      if (text != null) return _clean(text);
    }
    return _fallback;
  }

  /// The fixed words for a reason code, or null.
  static String? fixedText(String code) {
    final sign = ScamTaxonomy.signText(code);
    if (sign != null) return sign;
    if (code.startsWith('tactic_')) return ScamTactic.fromCode(code.substring(7))?.reasonText;
    return switch (code) {
      'ai_voice' => 'The voice sounds AI-made',
      'voice_unsure' => SoftVoice.words,
      'liveness_failed' => 'Did not pass the live check',
      // The reason itself names the contact: keep the name off the notice.
      'saved_contact_voice' => 'This may not be their real voice',
      _ => null,
    };
  }

  /// A belt for the braces: no digits or quote marks, whatever the source.
  static String _clean(String s) {
    final out = s.replaceAll(RegExp(r'\p{Nd}', unicode: true), '').replaceAll(RegExp('["\'‘’“”]'), '').trim();
    return out.isEmpty ? _fallback : out;
  }
}

/// Posts [WarningNotice]s.
abstract interface class WarningNotices {
  Future<void> show({required String title, required String body});
  Future<void> cancel();
}

/// [WarningNotices] over flutter_local_notifications, from the Guard engine.
class LocalWarningNotices implements WarningNotices {
  const LocalWarningNotices();

  @override
  Future<void> show({required String title, required String body}) async {
    try {
      await LocalNotifications.init();
      await LocalNotifications.plugin.show(
        id: WarningNotice.id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            NotificationChannels.liveWarningChannelId,
            NotificationChannels.liveWarningChannelName,
            channelDescription: 'Shown during a call that needs care, so you see it after the phone leaves your ear',
            // Heads-up.
            importance: Importance.max,
            priority: Priority.max,
            icon: 'ic_stat_guard',
            // Fixed words only, so it may show on the lock screen.
            visibility: NotificationVisibility.public,
            // The Guard buzzes in the level's own pattern (and only when
            // "Vibrate on warnings" is on); the notice adds no second buzz.
            enableVibration: false,
            playSound: false,
            // Stays until the User taps or swipes it.
            autoCancel: true,
            ongoing: false,
          ),
        ),
        payload: '/calls',
      );
    } on Object {
      // No plugin (tests) or notifications off: the buzz and the overlay remain.
    }
  }

  @override
  Future<void> cancel() async {
    try {
      await LocalNotifications.init();
      await LocalNotifications.plugin.cancel(id: WarningNotice.id);
    } on Object {
      // No plugin (tests) or notifications off.
    }
  }
}

/// Decides and fires the alerts for each frame of a call.
class WarningAlerter {
  WarningAlerter({
    this.buzzer = const ChannelBuzzer(),
    this.notices = const LocalWarningNotices(),
    Future<bool> Function()? vibrateOnWarnings,
  }) : _vibrate = vibrateOnWarnings ?? WarningSettings.read;

  final Buzzer buzzer;
  final WarningNotices notices;
  final Future<bool> Function() _vibrate;
  final _rise = WarningRise();
  String? _token;
  bool _noticeShown = false;
  Future<void> _op = Future<void>.value();

  /// [shieldUp]: the OTP shield already buzzed, so a rise only posts the
  /// notice. Returns the alert fired, for tests.
  WarningAlert? onFrame(String? token, LiveCallView view, {bool shieldUp = false}) {
    if (view.replay) return null;
    final newCall = token != _token;
    _token = token;
    final alert = _rise.nextState(token, view.trust);
    final strongWarning =
        view.trust.level == TrustLevel.likelyScam ||
        (view.trust.level == TrustLevel.beCareful && WarningStrength.of(view.trust) != WarningStrength.soft);
    if (alert != null) {
      final postsNotice = alert != WarningAlert.softVoice;
      if (_noticeShown && newCall && !postsNotice) {
        _noticeShown = false;
        _enqueue(notices.cancel);
      }
      if (postsNotice) _noticeShown = true;
      _enqueue(() => _fire(alert, view.trust.reasons, buzz: !shieldUp));
      return alert;
    }
    if (_noticeShown && (newCall || !strongWarning)) {
      _noticeShown = false;
      _enqueue(notices.cancel);
    }
    return null;
  }

  void _enqueue(Future<void> Function() task) {
    _op = _op.then((_) => task(), onError: (Object _) => task());
  }

  Future<void> _fire(WarningAlert alert, List<TrustReason> reasons, {required bool buzz}) async {
    if (buzz) {
      var on = true;
      try {
        on = await _vibrate();
      } on Object {
        // Unreadable setting: keep the default (on).
      }
      if (on) await buzzer.buzz(pattern: alert.pattern);
    }
    // The soft level asks the User to check; it never posts a warning notice.
    if (alert == WarningAlert.softVoice) return;
    await notices.show(title: WarningNotice.title(alert), body: WarningNotice.body(reasons));
  }
}

/// "Vibrate on warnings" (Settings, During calls). On by default. The app
/// writes it; the Guard reads it at each warning.
abstract final class WarningSettings {
  static const vibratePrefKey = 'warning_vibrate_enabled';

  static Future<bool> read() async => await SharedPreferencesAsync().getBool(vibratePrefKey) ?? true;
}

/// The Settings switch for [WarningSettings].
class VibrateOnWarningsSetting extends AsyncNotifier<bool> {
  @override
  Future<bool> build() => WarningSettings.read();

  Future<void> set(bool on) async {
    state = AsyncData(on);
    await SharedPreferencesAsync().setBool(WarningSettings.vibratePrefKey, on);
  }
}

final vibrateOnWarningsProvider = AsyncNotifierProvider<VibrateOnWarningsSetting, bool>(VibrateOnWarningsSetting.new);

@visibleForTesting
String warningNoticeText(WarningAlert a, List<TrustReason> reasons) =>
    '${WarningNotice.title(a)}\n${WarningNotice.body(reasons)}';
