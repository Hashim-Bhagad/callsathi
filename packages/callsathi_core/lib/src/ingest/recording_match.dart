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

/// Whether [c]'s duration is within max(5 s, 10%) of the Call's.
bool durationMatches(RecordingCandidate c, int callDurationS) {
  final callMs = callDurationS * 1000;
  final tolerance = math.max(5000, (callMs * 0.10).round());
  return (c.durationMs - callMs).abs() <= tolerance;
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

  RecordingCandidate best;
  if (fits.length == 1) {
    best = fits.single;
  } else {
    // Number digits or the Person's name in the file name break ties.
    final digits = nationalDigits(e164);
    final name = personName?.toLowerCase().replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
    bool hinted(RecordingCandidate c) {
      final fileDigits = c.displayName.replaceAll(RegExp(r'\D'), '');
      final fileLetters = c.displayName.toLowerCase().replaceAll(RegExp(r'[^\p{L}]', unicode: true), '');
      return (digits.length >= 7 && fileDigits.contains(digits)) || (name != null && name.length >= 3 && fileLetters.contains(name));
    }

    final withHint = fits.where(hinted).toList();
    if (withHint.length != 1) return PickRecording(withHint.isEmpty ? fits : withHint);
    best = withHint.single;
  }

  final stable = best.sizeBytes > 0 && previousSizes[best.uri] == best.sizeBytes;
  if (stable) return AcceptRecording(best);
  return isLastPoll ? PickRecording([best]) : WaitForRecording(sizes);
}
