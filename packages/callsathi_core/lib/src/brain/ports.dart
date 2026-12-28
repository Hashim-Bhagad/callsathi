/// Brain-owned ports and plain values: capture control, the deterministic
/// scheduler, capture files, commands, settings and the phone snapshot.
///
/// These are new boundaries owned by the brain (not the frozen `ports.dart`).
/// The app's foreground service implements [CaptureControl] and
/// [CaptureFiles]; tests use the fakes in `src/testing/brain_fakes.dart`.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../ports/ports.dart';
import '../trust/policy.dart';

/// Starts and stops the one microphone stream. The adapter forwards every
/// PCM chunk to `CallBrain.onPcm` with the [token] and [audioEpoch] it was
/// started with, so a late chunk from an old stream is dropped.
abstract interface class CaptureControl {
  /// Throws [CaptureDeclined] when the User has call audio off; any other
  /// error means the microphone could not start.
  Future<void> start({required String token, required int audioEpoch});
  Future<void> stop({required String token, required int audioEpoch});
}

/// The User has not allowed call audio, so the Guard does not listen. The
/// Trust check then says "Call audio is off", not "Speaker is off".
class CaptureDeclined implements Exception {
  const CaptureDeclined();
}

/// Monotonic time and one-shot timers. The brain measures every live
/// deadline (4 s, 5 s, 30 s, 120 s) here, never on the wall clock.
abstract interface class BrainScheduler {
  /// Monotonic milliseconds since an arbitrary origin.
  int elapsedMs();

  /// Runs [callback] once after [delay]. Returns a cancel function.
  void Function() schedule(Duration delay, void Function() callback);
}

/// [BrainScheduler] on a [Stopwatch] and dart:async timers.
class SystemScheduler implements BrainScheduler {
  SystemScheduler() : _watch = Stopwatch()..start();
  final Stopwatch _watch;

  @override
  int elapsedMs() => _watch.elapsedMilliseconds;

  @override
  void Function() schedule(Duration delay, void Function() callback) {
    final t = Timer(delay, callback);
    return t.cancel;
  }
}

/// The temporary whole-call WAV for one session. Opaque names only
/// (`capture/<token>.wav.part`), never a number or a name.
abstract interface class CaptureSink {
  void add(Uint8List pcm16le);

  /// Finalises the header, renames `.part` to `.wav` and returns the path.
  Future<String> close();

  /// Closes and unlinks (privacy revocation, ambiguity, no speaker coverage).
  Future<void> discard();
}

abstract interface class CaptureFiles {
  Future<CaptureSink> open(String token);

  /// Deletes temporary captures not in [keepPaths]. Returns how many.
  Future<int> sweep({required Set<String> keepPaths});

  /// Deletes one finished capture (a no-op if it is gone).
  Future<void> delete(String path);
}

/// Creates a fresh [RealtimeTranscriber] for each stream.
typedef RealtimeFactory = RealtimeTranscriber Function();

/// The phone's state when the Guard starts (after a kill or reboot).
@immutable
class PhoneSnapshot {
  const PhoneSnapshot({required this.offHook, this.ringing = false, this.atMs});
  static const idle = PhoneSnapshot(offHook: false);
  final bool offHook;
  final bool ringing;

  /// Wall time the reading was taken. A hang-up the detector buffered while
  /// the Guard was still starting is at or after it, so it still ends the call.
  final int? atMs;
  bool get active => offHook || ringing;
}

/// What the brain needs from Settings. Change it with [SettingsChanged].
@immutable
class BrainSettings {
  const BrainSettings({
    required this.userName,
    this.emergencyContactE164,
    this.languageCode = 'hi-IN',
    this.livenessLanguage = 'hi',
    this.keyterms = const [],
    this.policy = TrustPolicy.seed,
    this.alertRequiresAttribution = true,
    this.periodicConfirm = false,
    this.allowSavedOptIn = false,
    this.liveCheckAllCalls = false,
    this.pitchMode = false,
    this.correlationMs = 3000,
    this.identityWaitMs = 5000,
    this.callLogOverlapMs = 5 * 60 * 1000,
  });

  final String userName;
  final String? emergencyContactE164;

  /// Sarvam `language_code`, e.g. `hi-IN`.
  final String languageCode;

  /// The liveness colour-word language, e.g. `hi`.
  final String livenessLanguage;

  /// Up to 50 Sarvam keyterms (never Private people's names).
  final List<String> keyterms;
  final TrustPolicy policy;

  /// Send the automatic Emergency SMS only for a Likely scam that tier 2
  /// attributed to the Other party (default on).
  final bool alertRequiresAttribution;
  final bool periodicConfirm;
  final bool allowSavedOptIn;

  /// Check what is said on every call, Saved contacts too, as if the User
  /// tapped "Check what they're saying" at the start (needs [allowSavedOptIn]).
  final bool liveCheckAllCalls;

  /// Stream eligible live calls with pitch Notes and highlight matching sections.
  final bool pitchMode;

  /// Screening and phone-state detections within this are one attempt.
  final int correlationMs;

  /// How long an unidentified OFFHOOK waits for a number before suppression.
  final int identityWaitMs;

  /// The call-log rescan starts this far before the watermark.
  final int callLogOverlapMs;

  BrainSettings copyWith({
    String? emergencyContactE164,
    bool clearEmergencyContact = false,
    TrustPolicy? policy,
    bool? pitchMode,
    bool? liveCheckAllCalls,
  }) =>
      BrainSettings(
        userName: userName,
        emergencyContactE164: clearEmergencyContact ? null : (emergencyContactE164 ?? this.emergencyContactE164),
        languageCode: languageCode,
        livenessLanguage: livenessLanguage,
        keyterms: keyterms,
        policy: policy ?? this.policy,
        alertRequiresAttribution: alertRequiresAttribution,
        periodicConfirm: periodicConfirm,
        allowSavedOptIn: allowSavedOptIn,
        liveCheckAllCalls: liveCheckAllCalls ?? this.liveCheckAllCalls,
        pitchMode: pitchMode ?? this.pitchMode,
        correlationMs: correlationMs,
        identityWaitMs: identityWaitMs,
        callLogOverlapMs: callLogOverlapMs,
      );
}

/// UI and app commands. Every call-specific command carries the session
/// token, so a tap on an old overlay never acts on a different call.
sealed class BrainCommand {
  const BrainCommand();
}

final class StartLiveCheck extends BrainCommand {
  const StartLiveCheck(this.token);
  final String token;
}

final class SubmitManualLiveness extends BrainCommand {
  const SubmitManualLiveness(this.token, {required this.challengeId, required this.repeated});
  final String token;
  final int challengeId;
  final bool repeated;
}

/// "Check what they're saying" (ADR-0007): stream a Saved contact's call.
final class CheckWhatTheyAreSaying extends BrainCommand {
  const CheckWhatTheyAreSaying(this.token);
  final String token;
}

/// "Do this on every call with ...": the User's standing yes for the Saved
/// contact on this call (ADR-0007). Only after a tap for live text on it.
final class HelpOnEveryCall extends BrainCommand {
  const HelpOnEveryCall(this.token);
  final String token;
}

/// The app changed the Private list or deleted a Person. The database is
/// authoritative; the brain re-checks the current call and its windows.
final class PrivacyChanged extends BrainCommand {
  const PrivacyChanged();
}

/// The app opened: run call-log catch-up.
final class AppOpened extends BrainCommand {
  const AppOpened();
}

final class SettingsChanged extends BrainCommand {
  const SettingsChanged(this.settings);
  final BrainSettings settings;
}
