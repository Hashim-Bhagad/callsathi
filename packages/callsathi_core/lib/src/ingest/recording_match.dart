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
final _digitPart = RegExp(r'\+?\d+');

/// The phone numbers (E.164) a recording's file name holds: a run of 7 or
/// more digits that reads as a number ("+919812345678", "09812345678",
/// "9812345678"). Dates and times ("20261215", "100116") are not numbers.
/// A run joined by spaces or dashes can hold a number and a date
/// ("9812345678-20261215100116", "+91 98123 45678 2026-12-15 10-01-16"):
/// when the whole run is not a number, its parts are read from the left,
/// taking the longest group of parts that is one, up to where a date starts.
List<String> filenamePhones(String displayName) => [
      for (final m in _digitRun.allMatches(displayName)) ..._phonesIn(m[0]!),
    ];

/// A date with its four-digit year, in parts ("2026 12 15", "15 12 2026").
final _dateParts = RegExp(
  r'^(?:20\d\d (?:0[1-9]|1[0-2]) (?:0[1-9]|[12]\d|3[01])|(?:0[1-9]|[12]\d|3[01]) (?:0[1-9]|1[0-2]) 20\d\d)(?: |$)',
);

Iterable<String> _phonesIn(String run) sync* {
  final whole = _phoneOf(run);
  if (whole != null) {
    yield whole;
    return;
  }
  final parts = [for (final m in _digitPart.allMatches(run)) m[0]!];
  var i = 0;
  while (i < parts.length) {
    String? found;
    var end = i;
    var joined = '';
    for (var j = i; j < parts.length; j++) {
      if (found != null && _dateParts.hasMatch(parts.skip(j).join(' '))) break;
      joined += parts[j];
      if (joined.replaceAll('+', '').length > 15) break;
      final phone = _phoneOf(joined);
      if (phone != null) {
        found = phone;
        end = j;
      }
    }
    if (found != null) {
      yield found;
      i = end + 1;
    } else {
      i++;
    }
  }
}

String? _phoneOf(String run) {
  final digits = run.replaceAll(RegExp(r'\D'), '');
  if (digits.length < 7) return null;
  if (run.startsWith('+')) {
    // An Indian number is +91 and ten digits; more is a date run on.
    if (digits.startsWith('91') && digits.length != 12) return null;
    return normaliseE164(run);
  }
  if (digits.startsWith('00') && digits.length > 10) return normaliseE164(digits);
  final mobile = RegExp(r'^[6-9]');
  if (digits.length == 12 && digits.startsWith('91') && mobile.hasMatch(digits.substring(2))) return '+$digits';
  if (digits.length == 11 && digits.startsWith('0')) return '+91${digits.substring(1)}';
  if (digits.length == 10 && mobile.hasMatch(digits)) return '+91$digits';
  return null;
}

/// Every phone number [displayName] could hold, for the Private check: each
/// group of neighbouring parts that reads as a number (a date after a foreign
/// number can look like more of it), plus each 10 digits in a row that start
/// with 6 to 9, read across any separator. Wider than [filenamePhones] on
/// purpose: a wrong guess only costs a hash lookup, a missed Private number
/// would attach a Private person's recording.
Set<String> filenamePhoneGuesses(String displayName) {
  final digits = displayName.replaceAll(RegExp(r'\D'), '');
  final out = {
    for (var i = 0; i + 10 <= digits.length; i++)
      if (RegExp(r'^[6-9]').hasMatch(digits.substring(i))) '+91${digits.substring(i, i + 10)}',
  };
  for (final run in _digitRun.allMatches(displayName)) {
    final parts = [for (final p in _digitPart.allMatches(run[0]!)) p[0]!];
    for (var i = 0; i < parts.length; i++) {
      for (var j = i + 1; j <= parts.length; j++) {
        if (_phoneOf(parts.sublist(i, j).join()) case final phone?) out.add(phone);
      }
    }
  }
  return out;
}

/// Words a dialer puts in a recording's name that do not name anyone.
const _plainWords = {
  'call', 'calls', 'recording', 'recordings', 'record', 'records', 'recorded', 'recorder', 'rec',
  'callrecording', 'callrecord', 'callrec', 'voice', 'voicecall', 'audio', 'sound', 'incoming',
  'outgoing', 'in', 'out', 'inc', 'missed', 'conversation', 'phone', 'mobile', 'tel', 'sim',
  'unknown', 'number', 'file', 'new', 'track', 'am', 'pm', 'ist', 'gmt', 'utc', //
  'jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'sept', 'oct', 'nov', 'dec',
  'january', 'february', 'march', 'april', 'june', 'july', 'august', 'september', 'october',
  'november', 'december', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun',
};

final _word = RegExp(r'[\p{L}\p{M}]+', unicode: true);

List<String> _wordsOf(String text) => [for (final m in _word.allMatches(text.toLowerCase())) m[0]!];

/// The words in [displayName] (without its extension) that could be a
/// contact's name: not a dialer word, at least 2 letters, and not a word
/// of [personName].
List<String> filenameNameWords(String displayName, {String? personName}) {
  final dot = displayName.lastIndexOf('.');
  final stem = dot > 0 ? displayName.substring(0, dot) : displayName;
  final own = personName == null ? const <String>{} : _wordsOf(personName).toSet();
  return [
    for (final w in _wordsOf(stem))
      if (w.runes.length >= 2 && !_plainWords.contains(w) && !own.contains(w)) w,
  ];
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
  final personWords = personName == null ? const <String>[] : _wordsOf(personName);
  final joined = personWords.join();
  // The Person's whole name and no other word that could be a name: "Ram" is
  // not hinted by "Ramesh" or "Ram Kumar".
  bool named(RecordingCandidate c) {
    if (joined.runes.length < 3) return false;
    final words = _wordsOf(c.displayName);
    return (words.contains(joined) || personWords.every(words.contains)) &&
        filenameNameWords(c.displayName, personName: personName).every((w) => w == joined);
  }

  bool hinted(RecordingCandidate c) =>
      (digits.length >= 7 && c.displayName.replaceAll(RegExp(r'\D'), '').contains(digits)) || named(c);

  RecordingCandidate best;
  if (fits.length == 1) {
    best = fits.single;
    // A lone file whose name holds another number is someone else's call:
    // the User decides, it is never attached on its own.
    if (filenameNamesSomeoneElse(best.displayName, e164)) return PickRecording(fits);
    // A lone file named for someone ("Call recording Mom_201215_100116")
    // who is not this Call's Person may be another call's, for example a
    // Private person's, whose name the gate does not keep: the User decides.
    if (!hinted(best) && filenameNameWords(best.displayName, personName: personName).isNotEmpty) {
      return PickRecording(fits);
    }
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
