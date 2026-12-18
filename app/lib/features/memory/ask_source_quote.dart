/// The head and quote of an Ask source card. A Passage spans both sides of
/// a call, so the card is labelled by the call ("Call with Mom · 16 Dec ·
/// 01:02"), never by one speaker, and each quoted line says who said it
/// when the call's turns know ("You:", "Mom:").
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/ask_backend.dart';
import '../../data/memory_repo.dart';
import '../../data/providers.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';

/// One quoted line and who said it (null: not known).
typedef QuoteLine = ({String? who, String text});

/// The lines of [c]'s quote with their speakers, read from its call's
/// turns: [c.quote] is its turns' text joined in order. Empty
/// when they cannot be matched (an older call without turns, the call gone,
/// a quote cut from inside a turn): the card then shows the quote as it is.
///
/// The User is "You". The Other party is named only by a name that may be
/// shown (not a "Probably:" guess), else "Other party". A line whose speaker
/// is unsure is "Speaker 1" or "Speaker 2" by its voice, as on the call screen.
List<QuoteLine> quoteLines(MemoryRepo repo, Citation c) {
  final quote = c.quote;
  if (quote.trim().isEmpty) return const [];
  final List<Map<String, Object?>> turns;
  try {
    turns = [
      for (final r in repo.memory.db.select(
        'SELECT speaker, speaker_id, text_original FROM turn WHERE call_id = ? ORDER BY idx',
        [c.callId],
      ))
        r,
    ];
  } on Object {
    return const [];
  }
  // The run of turns whose text, joined by new lines (or spaces, as in the
  // sample Memory), is the quote.
  (int, int)? run;
  for (var i = 0; i < turns.length && run == null; i++) {
    final texts = <String>[];
    for (var j = i; j < turns.length; j++) {
      texts.add(turns[j]['text_original']! as String);
      final lines = texts.join('\n'), words = texts.join(' ');
      if (lines == quote || words == quote) {
        run = (i, j);
        break;
      }
      if (words.length > quote.length) break;
    }
  }
  if (run == null) return const [];
  final voices = <String>{
    for (final t in turns)
      if (t['speaker_id'] case final String id) id,
  }.toList()..sort();
  final name = c.personName.trim();
  final other = name.isEmpty || name.startsWith('Probably') || name == 'Unsaved person' || name == 'New number'
      ? 'Other party'
      : name;
  String who(Map<String, Object?> t) {
    switch (t['speaker']) {
      case 'user':
        return 'You';
      case 'other':
        return other;
    }
    final i = t['speaker_id'] is String ? voices.indexOf(t['speaker_id']! as String) : -1;
    return i < 0 || voices.length < 2 ? 'Speaker' : 'Speaker ${i + 1}';
  }

  final (from, to) = run;
  return [
    for (var k = from; k <= to; k++) (who: who(turns[k]), text: turns[k]['text_original']! as String),
  ];
}

/// The call label and the quote, line by line with who said each.
class SourceQuote extends ConsumerWidget {
  const SourceQuote({super.key, required this.citation, this.maxLines});
  final Citation citation;
  final int? maxLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final body = Theme.of(context).textTheme.bodyMedium;
    final lines = quoteLines(ref.watch(memoryRepoProvider), citation);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(citation.callLabel, style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.amber500)),
        const SizedBox(height: 4),
        if (lines.isEmpty)
          Text(
            '"${citation.quote}"',
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
            style: body,
          )
        else
          Text.rich(
            TextSpan(
              style: body,
              children: [
                for (final (i, l) in lines.indexed) ...[
                  if (i > 0) const TextSpan(text: '\n'),
                  TextSpan(text: '${l.who}: ', style: body?.copyWith(color: Palette.grey500)),
                  TextSpan(text: '"${l.text}"'),
                ],
              ],
            ),
            maxLines: maxLines,
            overflow: maxLines == null ? null : TextOverflow.ellipsis,
          ),
      ],
    );
  }
}
