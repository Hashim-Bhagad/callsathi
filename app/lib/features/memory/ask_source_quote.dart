/// The head and quote of an Ask source card. A Passage spans both sides of
/// a call, so the card is labelled by the call ("Call with Mom · 16 Dec ·
/// 01:02"), never by one speaker, and each quoted line says who said it
/// when the call's turns know ("You:", "Mom:").
///
/// Calls are stored as spoken (Hindi, English or mixed), so the card shows
/// the Passage's English rewrite by default and "Show original" reveals the
/// words as said.
library;

import 'package:callsathi_core/chat.dart' show ChatMessageHit;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/ask_backend.dart';
import '../../data/memory_repo.dart';
import '../../data/providers.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../chats/chat_cards.dart' show sourceIcon;

/// One quoted line and who said it (null: not known).
typedef QuoteLine = ({String? who, String text});

typedef _Turn = Map<String, Object?>;

/// The call's turns in order; null when they cannot be read.
List<_Turn>? _turnsOf(MemoryRepo repo, int callId) {
  try {
    return [
      for (final r in repo.memory.db.select(
        'SELECT speaker, speaker_id, text_original FROM turn WHERE call_id = ? ORDER BY idx',
        [callId],
      ))
        r,
    ];
  } on Object {
    return null;
  }
}

/// Who said a turn of [c]'s call. The User is "You". The Other party is
/// named only by a name that may be shown (not a "Probably:" guess), else
/// "Other party". A turn whose speaker is unsure is "Speaker 1" or
/// "Speaker 2" by its voice, as on the call screen.
String Function(_Turn) _whoOf(List<_Turn> turns, Citation c) {
  final voices = <String>{
    for (final t in turns)
      if (t['speaker_id'] case final String id) id,
  }.toList()..sort();
  final name = c.personName.trim();
  final other = name.isEmpty || name.startsWith('Probably') || name == 'Unsaved person' || name == 'New number'
      ? 'Other party'
      : name;
  return (t) {
    switch (t['speaker']) {
      case 'user':
        return 'You';
      case 'other':
        return other;
    }
    final i = t['speaker_id'] is String ? voices.indexOf(t['speaker_id']! as String) : -1;
    return i < 0 || voices.length < 2 ? 'Speaker' : 'Speaker ${i + 1}';
  };
}

/// The lines of [c]'s quote with their speakers, read from its call's
/// turns: [c.quote] is its turns' text joined in order. Empty
/// when they cannot be matched (an older call without turns, the call gone,
/// a quote cut from inside a turn): the card then shows the quote as it is.
List<QuoteLine> quoteLines(MemoryRepo repo, Citation c) {
  final quote = c.quote;
  if (quote.trim().isEmpty) return const [];
  final turns = _turnsOf(repo, c.callId);
  if (turns == null) return const [];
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
  final who = _whoOf(turns, c);
  final (from, to) = run;
  return [
    for (var k = from; k <= to; k++) (who: who(turns[k]), text: turns[k]['text_original']! as String),
  ];
}

/// "SPEAKER_00: " in an English rewrite: the digest writes the voices' ids.
final _voiceLabel = RegExp(r'\b(SPEAKER_\w+)\s*:\s*');

/// The English of [c]'s quote: the `rewrite_en` of the Passage the quote is
/// (or sits inside). Null when there is none (an older call, the call gone):
/// the card then shows the quote as said.
///
/// A rewrite with voice labels ("SPEAKER_01: ...") is split into lines with
/// who said each, when every voice is one of the call's turns. Otherwise the
/// English is one block with no speaker (who is null), never a guessed one.
List<QuoteLine>? quoteEnglish(MemoryRepo repo, Citation c) {
  final quote = c.quote.trim();
  if (quote.isEmpty) return null;
  String? en;
  try {
    final rows = repo.memory.db.select(
      "SELECT text_original, rewrite_en FROM passage WHERE call_id = ? AND trim(coalesce(rewrite_en, '')) != '' ORDER BY idx",
      [c.callId],
    );
    final row = rows.where((r) => (r['text_original'] as String).trim() == quote).firstOrNull ??
        rows.where((r) => (r['text_original'] as String).contains(quote)).firstOrNull;
    en = (row?['rewrite_en'] as String?)?.trim();
  } on Object {
    return null;
  }
  if (en == null || en.isEmpty) return null;
  final marks = _voiceLabel.allMatches(en).toList();
  if (marks.isEmpty) return [(who: null, text: en)];
  final lead = en.substring(0, marks.first.start).trim();
  final parts = [
    for (final (i, m) in marks.indexed)
      (voice: m.group(1)!, text: en.substring(m.end, i + 1 < marks.length ? marks[i + 1].start : en.length).trim()),
  ].where((p) => p.text.isNotEmpty).toList();
  final turns = _turnsOf(repo, c.callId) ?? const [];
  final who = _whoOf(turns, c);
  final byVoice = <String, String>{
    for (final t in turns)
      if (t['speaker_id'] case final String id) id: who(t),
  };
  if (lead.isEmpty && parts.isNotEmpty && parts.every((p) => byVoice.containsKey(p.voice))) {
    return [for (final p in parts) (who: byVoice[p.voice], text: p.text)];
  }
  return [(who: null, text: [lead, for (final p in parts) p.text].where((x) => x.isNotEmpty).join(' '))];
}

/// The call label and the quote: in English by default, line by line with
/// who said each when known; "Show original" gives the words as said.
class SourceQuote extends ConsumerStatefulWidget {
  const SourceQuote({super.key, required this.citation, this.maxLines});
  final Citation citation;
  final int? maxLines;

  @override
  ConsumerState<SourceQuote> createState() => _SourceQuoteState();
}

class _SourceQuoteState extends ConsumerState<SourceQuote> {
  var _original = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.citation;
    final maxLines = widget.maxLines;
    final body = Theme.of(context).textTheme.bodyMedium;
    final repo = ref.watch(memoryRepoProvider);
    // A call said in English needs no second version.
    final rewrite = quoteEnglish(repo, c);
    final english = rewrite != null && rewrite.map((l) => l.text).join(' ') == c.quote.trim() ? null : rewrite;
    final showOriginal = english == null || _original;
    final List<QuoteLine> lines;
    if (showOriginal) {
      final said = quoteLines(repo, c);
      // As said: in quote marks, since these are the exact words.
      lines = [
        if (said.isEmpty) (who: null, text: '"${c.quote}"') else
          for (final l in said) (who: l.who, text: '"${l.text}"'),
      ];
    } else {
      lines = english;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(c.callLabel, style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.amber500)),
        const SizedBox(height: 4),
        Text.rich(
          TextSpan(
            style: body,
            children: [
              for (final (i, l) in lines.indexed) ...[
                if (i > 0) const TextSpan(text: '\n'),
                if (l.who != null) TextSpan(text: '${l.who}: ', style: body?.copyWith(color: Palette.grey500)),
                TextSpan(text: l.text),
              ],
            ],
          ),
          maxLines: maxLines,
          overflow: maxLines == null ? null : TextOverflow.ellipsis,
        ),
        if (english != null)
          TextButton(
            onPressed: () => setState(() => _original = !_original),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 36),
              visualDensity: VisualDensity.compact,
              textStyle: Theme.of(context).textTheme.bodySmall,
            ),
            child: Text(_original ? 'Show English' : 'Show original'),
          ),
      ],
    );
  }
}

/// A source under an answer, as one tidy row: the call and the moment
/// ("Ramesh · 14 Dec · 00:09"), or a Note section. A tap opens the call at
/// that moment, or the Note scrolled to that section.
class AskSourceRow extends StatelessWidget {
  const AskSourceRow({super.key, required this.icon, required this.label, required this.hint, required this.onTap});

  /// A cited call: opens it at the cited moment.
  AskSourceRow.call(Citation c, {Key? key})
    : this(
        key: key,
        icon: Icons.play_circle_outline,
        label: c.label,
        hint: 'Opens the call at this moment',
        onTap: (context) => context.push(Routes.call(c.callId, atMs: c.tStartMs)),
      );

  /// A cited Note section: opens Notes scrolled to it.
  AskSourceRow.note(NoteSource n, {Key? key})
    : this(
        key: key,
        icon: Icons.sticky_note_2_outlined,
        label: n.label,
        hint: 'Opens the Note',
        onTap: (context) => context.push(Routes.noteSection(n.noteSectionId)),
      );

  /// A cited message: shows its exact words.
  AskSourceRow.message(ChatMessageHit m, {Key? key})
    : this(
        key: key,
        icon: sourceIcon(m.app),
        label: m.label,
        hint: 'Shows the message',
        onTap: (context) => showMessageSource(context, m),
      );

  final IconData icon;
  final String label;
  final String hint;
  final void Function(BuildContext context) onTap;

  @override
  Widget build(BuildContext context) {
    final body = Theme.of(context).textTheme.bodyMedium;
    return Semantics(
      button: true,
      hint: hint,
      child: InkWell(
        onTap: () => onTap(context),
        borderRadius: BorderRadius.circular(Shape.radiusSmall),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Shape.minTouch),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Row(
              children: [
                Icon(icon, size: 20, color: Palette.amber500),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: body?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
                  ),
                ),
                const SizedBox(width: Space.sm),
                const Icon(Icons.chevron_right, size: 20, color: Palette.grey500),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The exact words of a message an answer is from, and the way to its writer.
Future<void> showMessageSource(BuildContext context, ChatMessageHit m) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (ctx) {
    final t = Theme.of(ctx).textTheme;
    return SingleChildScrollView(
      key: const Key('messageSource'),
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(sourceIcon(m.app), size: 18, color: Palette.amber500),
              const SizedBox(width: Space.sm),
              Expanded(child: Text(m.label, style: t.titleSmall)),
            ],
          ),
          const SizedBox(height: Space.md),
          Text(m.byUser ? 'You wrote' : '${m.personName} wrote', style: t.bodySmall),
          const SizedBox(height: 4),
          Text('"${m.text}"', style: t.bodyMedium),
          const SizedBox(height: Space.lg),
          OutlinedButton(
            onPressed: () {
              Navigator.pop(ctx);
              context.push(Routes.person(m.personId));
            },
            child: Text("Open ${m.personName}'s page"),
          ),
        ],
      ),
    );
  },
);
