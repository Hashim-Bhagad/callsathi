/// The live text of a streamed Call, kept at hang-up so the Call shows what
/// was said within seconds (the batch speech-to-text takes minutes on a long
/// call). It is the realtime transcriber's final segments: no speaker labels,
/// and it may mishear, so the Call labels it as the live text. Only for a
/// Call that was streamed anyway; no new audio leaves the phone for it.
///
/// It lives in `meta` under [liveTranscriptKey] until the batch transcript is
/// stored ([IngestCommitter.storeTurns] drops it), and goes with the Call
/// ([deleteCallMeta]).
library;

import 'dart:convert';

import '../memory/database.dart';

/// `meta` key of a Call's live text.
String liveTranscriptKey(int callId) => 'live_transcript:$callId';

/// One final segment, in ms from the start of talk.
class LiveLine {
  const LiveLine({required this.startMs, required this.endMs, required this.text});
  final int startMs;
  final int endMs;
  final String text;

  Map<String, Object> toJson() => {'t0': startMs, 't1': endMs, 'text': text};
}

/// Most characters kept for one Call (a 30-minute call is about 30,000).
const int maxLiveTranscriptChars = 120000;

/// [text] cut to at most [room] characters (never half a surrogate pair);
/// empty when there is no room.
String fitLiveText(String text, int room) {
  if (room <= 0) return '';
  if (text.length <= room) return text;
  var end = room;
  final last = text.codeUnitAt(end - 1);
  if (last >= 0xD800 && last <= 0xDBFF) end--;
  return text.substring(0, end);
}

/// Stores [lines] as [callId]'s live text, at most [maxLiveTranscriptChars]
/// characters of it. Call inside a transaction.
void writeLiveTranscript(MemoryDatabase m, int callId, List<LiveLine> lines) {
  final kept = <LiveLine>[];
  var room = maxLiveTranscriptChars;
  for (final l in lines) {
    final text = fitLiveText(l.text.trim(), room);
    if (text.isEmpty) continue;
    kept.add(text.length == l.text.length ? l : LiveLine(startMs: l.startMs, endMs: l.endMs, text: text));
    room -= text.length;
  }
  if (kept.isEmpty) return;
  m.setMeta(liveTranscriptKey(callId), jsonEncode([for (final l in kept) l.toJson()]));
}

/// [callId]'s live text, oldest first; empty when there is none (never
/// streamed, or the batch transcript replaced it).
List<LiveLine> readLiveTranscript(MemoryDatabase m, int callId) {
  final raw = m.getMeta(liveTranscriptKey(callId));
  if (raw == null) return const [];
  try {
    return [
      for (final e in jsonDecode(raw) as List)
        if (e is Map && e['text'] is String)
          LiveLine(startMs: (e['t0'] as num?)?.round() ?? 0, endMs: (e['t1'] as num?)?.round() ?? 0, text: e['text'] as String),
    ];
  } on Object {
    return const [];
  }
}
