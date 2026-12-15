/// Finding the dialer's recording of a Call (SPEC "After the call",
/// FINAL_PLAN 2.3). Pure decision logic; the pipeline does the polling.
library;

import 'dart:math' as math;

import '../memory/values.dart';
import '../ports/ports.dart';

/// Polls happen this long after hang-up.
const List<Duration> recordingPollOffsets = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 15),
  Duration(seconds: 45),
];

/// A poll that runs late still waits this long before the next one, so the
/// size check compares two reads some time apart.
const Duration minRecordingPollGap = Duration(seconds: 2);

/// Files created in [call start - 5 s, call end + 90 s] are candidates.
const Duration recordingWindowBefore = Duration(seconds: 5);
const Duration recordingWindowAfter = Duration(seconds: 90);

sealed class RecordingDecision {
  const RecordingDecision();
}

/// The single best match, with a size that held across two polls.
class AcceptRecording extends RecordingDecision {
  const AcceptRecording(this.candidate);
  final RecordingCandidate candidate;
}

/// Poll again later; [sizes] are this poll's sizes by uri.
class WaitForRecording extends RecordingDecision {
  const WaitForRecording(this.sizes);
  final Map<String, int> sizes;
}

/// More than one file fits, or the only one never settled: "Pick the recording".
class PickRecording extends RecordingDecision {
  const PickRecording(this.candidates);
  final List<RecordingCandidate> candidates;
}

/// Nothing fits at the last poll: use the live capture or keep metadata only.
class NoRecording extends RecordingDecision {
  const NoRecording();
}

/// Whether [c]'s duration is within max(5 s, 10%) of the Call's. A duration
/// of 0 (or less) is unknown (a file from a picked folder that was not
/// decoded), never a mismatch; [decideRecording] does not accept such a file
/// on its own unless its name names the caller.
bool durationMatches(RecordingCandidate c, int callDurationS) {
  if (c.durationMs <= 0) return true;
  final callMs = callDurationS * 1000;
  final tolerance = math.max(5000, (callMs * 0.10).round());
  return (c.durationMs - callMs).abs() <= tolerance;
}

final _digitRun = RegExp(r'\+?\d(?:[\d \-]*\d)?');

/// The phone numbers (E.164) a recording's file name holds: a run of 7 or
/// more digits that reads as a number ("+919812345678", "09812345678",
/// "9812345678"). Dates and times ("20261215", "100116") are not numbers.
List<String> filenamePhones(String displayName) => [
      for (final m in _digitRun.allMatches(displayName)) ?_phoneOf(m[0]!),
    ];

String? _phoneOf(String run) {
  final digits = run.replaceAll(RegExp(r'\D'), '');
  if (digits.length < 7) return null;
  if (run.startsWith('+')) return normaliseE164(run);
  if (digits.startsWith('00') && digits.length > 10) return normaliseE164(digits);
  final mobile = RegExp(r'^[6-9]');
  if (digits.length == 12 && digits.startsWith('91') && mobile.hasMatch(digits.substring(2))) return '+$digits';
  if (digits.length == 11 && digits.startsWith('0')) return '+91${digits.substring(1)}';
  if (digits.length == 10 && mobile.hasMatch(digits)) return '+91$digits';
  return null;
}

/// [displayName] names a phone number, and none of them is [e164].
bool filenameNamesSomeoneElse(String displayName, String e164) {
  final phones = filenamePhones(displayName);
  final mine = nationalDigits(e164);
  return phones.isNotEmpty && !phones.any((p) => nationalDigits(p) == mine);
}

RecordingDecision decideRecording({
  required int callStartMs,
  required int callEndMs,
  required int callDurationS,
  required String e164,
  required List<RecordingCandidate> candidates,
  required Map<String, int> previousSizes,
  required bool isLastPoll,
  String? personName,
}) {
  final from = callStartMs - recordingWindowBefore.inMilliseconds;
  final to = callEndMs + recordingWindowAfter.inMilliseconds;
  final fits = [
    for (final c in candidates)
      if (c.createdAtMs >= from && c.createdAtMs <= to && durationMatches(c, callDurationS)) c
  ];
  final sizes = {for (final c in candidates) c.uri: c.sizeBytes};
  if (fits.isEmpty) return isLastPoll ? const NoRecording() : WaitForRecording(sizes);

  // Number digits or the Person's name in the file name break ties.
  final digits = nationalDigits(e164);
  final name = personName?.toLowerCase().replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
  bool hinted(RecordingCandidate c) {
    final fileDigits = c.displayName.replaceAll(RegExp(r'\D'), '');
    final fileLetters = c.displayName.toLowerCase().replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
    return (digits.length >= 7 && fileDigits.contains(digits)) || (name != null && name.length >= 3 && fileLetters.contains(name));
  }

  RecordingCandidate best;
  if (fits.length == 1) {
    best = fits.single;
    // A lone file whose name holds another number is someone else's call:
    // the User decides, it is never attached on its own.
    if (filenameNamesSomeoneElse(best.displayName, e164)) return PickRecording(fits);
  } else {
    final withHint = fits.where(hinted).toList();
    if (withHint.length != 1) return PickRecording(withHint.isEmpty ? fits : withHint);
    best = withHint.single;
  }

  // Unknown length and nothing in its name ties it to this Call: only the
  // User can say it is the one.
  if (best.durationMs <= 0 && !hinted(best)) return isLastPoll ? PickRecording([best]) : WaitForRecording(sizes);

  final stable = best.sizeBytes > 0 && previousSizes[best.uri] == best.sizeBytes;
  if (stable) return AcceptRecording(best);
  return isLastPoll ? PickRecording([best]) : WaitForRecording(sizes);
}
