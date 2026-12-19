import '../ports/ports.dart';

/// What a call notification is, so the platform can choose its channel,
/// lock-screen visibility and sound.
enum CallNotificationKind {
  /// "Ramesh: 2 Promises, recap ready". Names people and quotes the call,
  /// so it never shows on a secure lock screen.
  recap,

  /// "Scam signs on a call". A safety alert: it stays visible on the lock
  /// screen, so its text holds no name, number, amount or words from the call.
  scamWarning,

  /// "A call summary didn't finish": processing stopped for good after its
  /// retries. Fixed text with no name or words from the call.
  failed,
}

/// A recap posted this long after its call ended is part of a backlog
/// (calls queued offline, processed at night): it posts without sound.
const lateRecapAfter = Duration(minutes: 30);

/// The after-call warning for speaker-off Calls whose digest found scam signs.
const String scamAfterCallWarning = 'This call had scam signs. If you shared a code, call your bank now.';

/// Only the fixed warning can be public. A recap may contain call details.
///
/// Ids: `callId * 10 +` 1 (recap), 2 (scam warning), 3 (failure notice);
/// [idsFor] lists them all, so an erased Call takes every one off the screen.
final class CallNotificationSpec extends NotificationSpec {
  static int recapId(int callId) => callId * 10 + 1;
  static int scamWarningId(int callId) => callId * 10 + 2;
  static int failedId(int callId) => callId * 10 + 3;

  /// Every notification a Call can have.
  static List<int> idsFor(int callId) => [recapId(callId), scamWarningId(callId), failedId(callId)];

  CallNotificationSpec.recap({required int callId, required super.title, required super.body, this.late = false})
    : kind = CallNotificationKind.recap,
      callId = callId,
      super(id: recapId(callId), deepLink: '/calls/$callId');

  CallNotificationSpec.scamWarning({required int callId, required bool replay})
    : kind = CallNotificationKind.scamWarning,
      late = false,
      callId = callId,
      super(
        id: scamWarningId(callId),
        title: replay ? 'REPLAY · Scam signs on a call' : 'Scam signs on a call',
        body: scamAfterCallWarning,
        deepLink: '/calls/$callId',
      );

  /// The after-call steps gave up on a Call. [canTryAgain]: it has audio or
  /// saved words to try again from, so the notice says to tap Try again.
  /// Fixed text only, so it is safe on a lock screen.
  CallNotificationSpec.failed({required int callId, bool replay = false, bool canTryAgain = true})
    : kind = CallNotificationKind.failed,
      late = false,
      callId = callId,
      super(
        id: failedId(callId),
        title: replay ? "REPLAY · A call summary didn't finish" : "A call summary didn't finish",
        body: canTryAgain ? 'Open the call and tap Try again.' : 'Open the call to see what was kept.',
        deepLink: '/calls/$callId',
      );

  final CallNotificationKind kind;

  /// The Call this notification is about.
  final int callId;

  /// The call ended more than [lateRecapAfter] ago: post silently.
  final bool late;
}
