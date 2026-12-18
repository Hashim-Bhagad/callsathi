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
final class CallNotificationSpec extends NotificationSpec {
  CallNotificationSpec.recap({required int callId, required super.title, required super.body, this.late = false})
    : kind = CallNotificationKind.recap,
      super(id: callId * 10 + 1, deepLink: '/calls/$callId');

  CallNotificationSpec.scamWarning({required int callId, required bool replay})
    : kind = CallNotificationKind.scamWarning,
      late = false,
      super(
        id: callId * 10 + 2,
        title: replay ? 'REPLAY · Scam signs on a call' : 'Scam signs on a call',
        body: scamAfterCallWarning,
        deepLink: '/calls/$callId',
      );

  /// The after-call steps gave up on a Call: the User can try again from
  /// the Call. Fixed text only, so it is safe on a lock screen.
  CallNotificationSpec.failed({required int callId})
    : kind = CallNotificationKind.failed,
      late = false,
      super(
        id: callId * 10 + 3,
        title: "A call summary didn't finish",
        body: 'Open the call and tap Try again.',
        deepLink: '/calls/$callId',
      );

  final CallNotificationKind kind;

  /// The call ended more than [lateRecapAfter] ago: post silently.
  final bool late;
}
