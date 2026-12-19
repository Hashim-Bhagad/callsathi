import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:callsathi_core/calendar.dart' show CalendarAccess, CalendarAddStatus, CalendarEventSpec;
import 'package:callsathi_core/callsathi_core.dart' show AgentStep;

import '../../data/ask_backend.dart';
import '../../data/clock.dart';
import '../../data/models.dart' show PersonRow;
import '../../data/providers.dart';
import '../../platform/platform_api.dart';
import '../../platform/voice_ask.dart';
import '../../research/research_action.dart' show openResearchForm;
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/pixel/pixel_morph.dart';
import '../../ui/pixel_voice_bars.dart';
import '../calendar/calendar_flow.dart' show addToGoogleCalendar, calendarSyncProvider;
import '../promises/promise_tile.dart';
import '../shell.dart';
import 'ask_controller.dart';
import 'ask_source_quote.dart';

/// Memory's own places, named in words: start over, People, and Past
/// questions.
class _MemoryShortcuts extends StatelessWidget {
  const _MemoryShortcuts({required this.canStartOver, required this.onNewQuestion});

  /// A conversation (or a Person filter) is open, so there is something to clear.
  final bool canStartOver;
  final VoidCallback onNewQuestion;

  /// Quieter than the composer and the answer: 40 dp to the eye, the full
  /// 48 dp to the finger.
  static final _style = OutlinedButton.styleFrom(
    minimumSize: const Size(0, 40),
    tapTargetSize: MaterialTapTargetSize.padded,
    padding: const EdgeInsets.fromLTRB(Space.sm, 0, Space.md, 0),
    // Not compact: that would shrink the padded target below 48 dp.
  );

  @override
  Widget build(BuildContext context) => Padding(
    // The outlines sit a little outside the text edge so all three fit one
    // line on a 412 dp phone; their labels line up with the content.
    padding: const EdgeInsets.symmetric(horizontal: Space.sm),
    child: SizedBox(
      width: double.infinity,
      // Wraps rather than scrolls, so no place hides past the edge on a
      // narrow phone or at large text. The 48 dp targets give the line gap.
      child: Wrap(
        spacing: Space.sm,
        children: [
          if (canStartOver)
            OutlinedButton.icon(
              key: const Key('askNewConversation'),
              style: _style,
              onPressed: onNewQuestion,
              icon: const Icon(Icons.add, size: 18, color: Palette.amber500),
              label: const Text('New question'),
            ),
          OutlinedButton.icon(
            key: const Key('askPeople'),
            style: _style,
            onPressed: () => context.push(Routes.people),
            icon: const Icon(Icons.people_outline, size: 18),
            label: const Text('People'),
          ),
          OutlinedButton.icon(
            key: const Key('askHistory'),
            style: _style,
            onPressed: () => context.push(Routes.askHistory),
            icon: const Icon(Icons.history, size: 18),
            label: const Text('Past questions'),
          ),
        ],
      ),
    ),
  );
}

class AskScreen extends ConsumerStatefulWidget {
  const AskScreen({super.key, this.personId});

  /// From `/memory?person=<id>` ("Ask about this Person"): starts a session
  /// bound to that Person.
  final int? personId;

  @override
  ConsumerState<AskScreen> createState() => _AskScreenState();
}

class _AskScreenState extends ConsumerState<AskScreen> {
  final _ctrl = TextEditingController();
  final _scroll = ScrollController();
  final _composer = GlobalKey(debugLabel: 'askComposer');

  @override
  void initState() {
    super.initState();
    // An idle session ends when Ask is shown again (the tab is kept alive,
    // so the shell also calls this when the Memory tab is picked).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(askControllerProvider.notifier).opened();
    });
    _bindPerson();
  }

  GoRouter? _router;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = GoRouter.maybeOf(context);
    if (identical(r, _router)) return;
    _router?.routerDelegate.removeListener(_routeChanged);
    _router = r?..routerDelegate.addListener(_routeChanged);
  }

  /// The tab stays mounted under pushed screens, so Back from one, or a link
  /// to `/memory` (even for the Person already bound), does not run
  /// [initState] again: Ask is shown again, and an idle session ends.
  /// A screen pushed on top (Settings, a Person, a call) keeps `/memory` as
  /// the location, so only a route list whose top is Memory itself counts.
  void _routeChanged() {
    final config = _router?.routerDelegate.currentConfiguration;
    if (config == null || config.isEmpty || config.last is ImperativeRouteMatch || config.uri.path != Routes.memory) return;
    scheduleMicrotask(() {
      if (mounted) ref.read(askControllerProvider.notifier).opened();
    });
  }

  @override
  void didUpdateWidget(AskScreen old) {
    super.didUpdateWidget(old);
    if (old.personId != widget.personId) _bindPerson();
  }

  /// A new "Ask about this Person" starts a fresh session about them.
  void _bindPerson() {
    final id = widget.personId;
    if (id == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ref.read(askPersonProvider) == id) return;
      ref.read(askControllerProvider.notifier).newConversation(personId: id);
    });
  }

  @override
  void dispose() {
    _router?.routerDelegate.removeListener(_routeChanged);
    _ctrl.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _askEveryone(int personId) {
    final person = ref.read(askPersonProvider.notifier)..set(null, keepUndo: true);
    _snack(
      context,
      'Now asking about everyone.',
      action: SnackBarAction(label: 'Undo', onPressed: () => person.restore(personId)),
    );
  }

  Widget _field(String hint) => TextField(
    key: const Key('askField'),
    controller: _ctrl,
    textInputAction: TextInputAction.search,
    // A question is one line that wraps: Enter on a hardware keyboard asks
    // it. (With maxLines over 1 the default is multiline, where Enter only
    // adds a new line.)
    keyboardType: TextInputType.text,
    textCapitalization: TextCapitalization.sentences,
    minLines: 1,
    maxLines: 3,
    onSubmitted: _ask,
    decoration: InputDecoration(hintText: hint, prefixIcon: const Icon(Icons.search)),
  );

  void _ask(String q, {bool byVoice = false}) {
    if (q.trim().isEmpty) return;
    ref.read(askControllerProvider.notifier).ask(q, byVoice: byVoice);
    _ctrl.clear();
  }

  /// Keeps the newest step or answer in view while it streams in.
  void _followNewest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      final end = _scroll.position.maxScrollExtent;
      if (reduce) {
        _scroll.jumpTo(end);
      } else {
        _scroll.animateTo(end, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final turns = ref.watch(askControllerProvider);
    ref.listen(askControllerProvider, (_, _) => _followNewest());
    final t = Theme.of(context).textTheme;
    final boundId = ref.watch(askPersonProvider);
    final bound = boundId == null ? null : ref.watch(memoryRepoProvider).person(boundId);
    final voice = ref.watch(voiceAskAvailableProvider);
    final hint = askHint(
      sample: ref.watch(usingSampleProvider),
      language: ref.watch(profileProvider.select((p) => p.language)),
    );
    // The newest question still running: Send becomes Stop for it.
    final running = turns.lastWhere((x) => !x.done, orElse: () => const AskTurn(id: -1, question: '', stopped: true));
    return _ComposerScope(
      composer: _composer,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Memory'),
          // Settings sits where it does on every tab; Memory's own places
          // are the labelled row below.
          actions: const [SettingsAction(), SizedBox(width: 4)],
        ),
        body: Column(
          children: [
            _MemoryShortcuts(
              canStartOver: turns.isNotEmpty || boundId != null,
              onNewQuestion: () {
                if (ref.read(voiceAskAvailableProvider)) unawaited(ref.read(voiceAskProvider).stopSpeaking());
                ref.read(askControllerProvider.notifier).newConversation();
              },
            ),
            Expanded(
              child: turns.isEmpty
                  ? ListView(
                      padding: const EdgeInsets.all(20),
                      children: [
                        const SizedBox(height: 24),
                        Text(bound == null ? 'Ask your calls' : 'Ask about ${bound.name}', style: t.headlineMedium),
                        const SizedBox(height: 8),
                        Text(
                          bound == null
                              ? 'In Hindi, English or both${voice ? ', typed or spoken' : ''}. Every answer shows the call and the moment it was said.'
                              : 'Questions here search only calls with ${bound.name}. Ask in Hindi, English or both. Every answer shows the moment it was said.',
                          style: t.bodyMedium?.copyWith(color: Palette.grey500),
                        ),
                        const SizedBox(height: 28),
                        const Eyebrow('Try'),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final s in askSuggestions(
                              sample: ref.watch(usingSampleProvider),
                              bound: bound,
                              people: ref.watch(peopleProvider),
                            ))
                              ActionChip(
                                avatar: const Icon(Icons.north_east, size: 16),
                                label: Text(s, maxLines: 1, overflow: TextOverflow.ellipsis),
                                tooltip: s,
                                onPressed: () => _ask(s),
                              ),
                          ],
                        ),
                      ],
                    )
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                      itemCount: turns.length,
                      itemBuilder: (_, i) => AskTurnView(turn: turns[i]),
                    ),
            ),
            Column(
              key: _composer,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (bound != null)
                  Padding(
                    // Lines up with the field below; the chip's own 48 dp tap area gives the gap.
                    padding: const EdgeInsets.fromLTRB(Space.md, Space.xs, Space.md, 0),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: InputChip(
                        key: const Key('askBoundPerson'),
                        avatar: const Icon(Icons.person_outline, size: 18, color: Palette.grey500),
                        label: Text('About ${bound.title}', maxLines: 1, overflow: TextOverflow.ellipsis),
                        tooltip: 'Questions search only calls with ${bound.name}',
                        deleteButtonTooltipMessage: 'Ask about everyone',
                        // Removing the filter widens the search; the conversation stays.
                        onDeleted: () => _askEveryone(bound.id),
                      ),
                    ),
                  ),
                SafeArea(
                  top: false,
                  child: Container(
                    decoration: const BoxDecoration(
                      border: Border(top: BorderSide(color: Palette.separator)),
                    ),
                    padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                    child: Row(
                      children: [
                        // Public rates go through Research's own form and
                        // confirm sheet, never through Ask or its tools.
                        IconButton(
                          key: const Key('askResearch'),
                          tooltip: 'Check a rate on the web',
                          icon: const Icon(Icons.travel_explore),
                          onPressed: () => openResearchForm(context),
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: voice
                              // While the mic is on, the hint says what to do next.
                              ? StreamBuilder<VoiceAskState>(
                                  stream: ref.read(voiceAskProvider).states,
                                  initialData: ref.read(voiceAskProvider).state,
                                  builder: (_, snap) => _field(switch (snap.data) {
                                    VoiceAskState.listening => 'Listening. Tap the mic to send',
                                    VoiceAskState.translating => 'Working out your question',
                                    _ => hint,
                                  }),
                                )
                              : _field(hint),
                        ),
                        const SizedBox(width: 8),
                        ListenableBuilder(
                          listenable: _ctrl,
                          builder: (_, _) {
                            if (!running.done) {
                              // Long waits offer a way out: Stop ends the run, and
                              // nothing it finds later is shown.
                              return IconButton.filled(
                                key: const Key('askStop'),
                                tooltip: 'Stop',
                                icon: const Icon(Icons.stop_rounded),
                                onPressed: () => ref.read(askControllerProvider.notifier).stop(running.id),
                              );
                            }
                            final empty = _ctrl.text.trim().isEmpty;
                            // Hands-free: the mic takes the send button's place while the field is empty.
                            if (empty && voice) return _VoiceButton(onQuestion: (q) => _ask(q, byVoice: true));
                            return PressScale(
                              enabled: !empty,
                              child: CommitBurst(
                                child: IconButton.filled(
                                  key: const Key('askSend'),
                                  tooltip: 'Ask',
                                  icon: const Icon(Icons.arrow_upward),
                                  onPressed: empty ? null : () => _ask(_ctrl.text),
                                ),
                              ),
                            );
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Lets snack bars from anywhere on the Ask screen find the composer.
class _ComposerScope extends InheritedWidget {
  const _ComposerScope({required this.composer, required super.child});
  final GlobalKey composer;

  @override
  bool updateShouldNotify(_ComposerScope old) => composer != old.composer;
}

/// Floating snack bars sit where Ask's composer is, so they would hide the
/// field and the mic the message points at. Lift them above it.
void _snack(BuildContext context, String text, {SnackBarAction? action}) {
  final box = context.getInheritedWidgetOfExactType<_ComposerScope>()?.composer.currentContext?.findRenderObject();
  final lift = box is RenderBox && box.hasSize ? box.size.height : 0.0;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(text),
        action: action,
        // Flutter's floating default is (15, 5, 15, 10).
        margin: lift == 0 ? null : EdgeInsets.fromLTRB(15, 5, 15, 10 + lift),
      ),
    );
}

/// One question and what it showed. [readOnly] (a past conversation in
/// History): no Retry, and options are shown but not picked.
class AskTurnView extends ConsumerWidget {
  const AskTurnView({super.key, required this.turn, this.readOnly = false});
  final AskTurn turn;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final isSample = ref.watch(askBackendProvider).isSample;
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // A turn stopped by an erase shows no question: it may name them.
          if (turn.question.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 300),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(color: Palette.ink3, borderRadius: BorderRadius.circular(Shape.radius)),
                child: Text(turn.question, style: t.bodyLarge),
              ),
            ),
          const SizedBox(height: 10),
          if (turn.steps.isNotEmpty || !turn.done)
            _StepTrace(
              turn: turn,
              sample: isSample || (turn.answer?.fromSample ?? false) || (turn.people?.fromSample ?? false),
            ),
          if (turn.error != null)
            _ErrorView(
              text: turn.error!,
              // "Ask again": a stopped turn has no Retry.
              onRetry: readOnly || turn.error == askMemoryChangedText
                  ? null
                  : () => ref.read(askControllerProvider.notifier).retry(turn.id),
            )
          else if (turn.answer != null)
            _AnswerView(
              answer: turn.answer!,
              isSample: isSample || turn.answer!.fromSample,
              onRetry: readOnly ? null : () => ref.read(askControllerProvider.notifier).retry(turn.id),
              onPick: readOnly ? null : (o) => ref.read(askControllerProvider.notifier).ask(optionFollowUp(o)),
            )
          else if (turn.people != null)
            _PeopleView(event: turn.people!, isSample: isSample || turn.people!.fromSample)
          else if (turn.stopped)
            _StoppedView(
              sources: turn.fallback ?? const [],
              onRetry: readOnly ? null : () => ref.read(askControllerProvider.notifier).retry(turn.id),
            )
          else if (turn.fallback != null)
            _FallbackView(
              sources: turn.fallback!,
              onRetry: readOnly ? null : () => ref.read(askControllerProvider.notifier).retry(turn.id),
            ),
        ],
      ),
    );
  }
}

/// The agent's visible steps; collapsed once there is an answer.
class _StepTrace extends StatelessWidget {
  const _StepTrace({required this.turn, this.sample = false});
  final AskTurn turn;

  /// A Sample answer's steps are canned: no time is shown for them (BRAND:
  /// real numbers only).
  final bool sample;

  @override
  Widget build(BuildContext context) {
    final label = CsType.of(context).label;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final small = Theme.of(context).textTheme.bodySmall;
    if (!turn.done) {
      // Finished steps in grey with a tick, the running one in paper next to the bars.
      final finished = turn.steps.length > 1 ? turn.steps.sublist(0, turn.steps.length - 1) : const <AgentStep>[];
      final current = turn.steps.isEmpty ? 'Reading your question' : turn.steps.last.label;
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final s in finished)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(width: 26, child: Icon(Icons.check, size: 14, color: Palette.grey500)),
                    Expanded(child: Text(s.label, style: small)),
                  ],
                ),
              ),
            Semantics(
              liveRegion: true,
              child: Row(
                children: [
                  // The loader is the logo being built: meter, shield, mark.
                  const SizedBox(
                    width: 26,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: PixelMorph(size: 18, loop: true, semanticLabel: 'Working'),
                    ),
                  ),
                  Expanded(
                    child: Text(current, style: small?.copyWith(color: Palette.paper)),
                  ),
                ],
              ),
            ),
            // Said once the wait gets long, so it never looks frozen.
            const _StillLooking(),
          ],
        ),
      );
    }
    final ms = turn.steps.isEmpty ? 0 : turn.steps.last.elapsedMs;
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        dense: true,
        visualDensity: VisualDensity.compact,
        title: Text(
          // The unit stays lower case: "2.1 s", not "2.1 S".
          '${turn.steps.length} ${turn.steps.length == 1 ? 'STEP' : 'STEPS'} · '
          '${turn.stopped ? 'STOPPED' : sample ? 'SAMPLE' : '${(ms / 1000).toStringAsFixed(1)} s'}',
          style: label,
        ),
        children: [
          for (final s in turn.steps)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: 56, child: Text('+${s.elapsedMs} ms', style: mono)),
                  Expanded(
                    child: Text(s.label, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.paper)),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _AnswerView extends StatelessWidget {
  const _AnswerView({required this.answer, required this.isSample, required this.onRetry, required this.onPick});
  final AskAnswer answer;
  final bool isSample;
  final VoidCallback? onRetry;

  /// A tapped option of "Which one do you mean?".
  final ValueChanged<Citation>? onPick;

  /// Answer text with an "unverified" tag after each number no cited Passage supports.
  InlineSpan _text(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyLarge;
    final spans = <InlineSpan>[];
    var rest = answer.text;
    while (rest.isNotEmpty) {
      int? at;
      String? hit;
      for (final u in answer.unverified) {
        final i = rest.indexOf(u);
        if (i >= 0 && (at == null || i < at)) (at, hit) = (i, u);
      }
      if (at == null) {
        spans.add(TextSpan(text: rest));
        break;
      }
      spans.add(TextSpan(text: rest.substring(0, at + hit!.length)));
      spans.add(
        const WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 4),
            child: Tag('unverified', color: Palette.paper),
          ),
        ),
      );
      rest = rest.substring(at + hit.length);
    }
    return TextSpan(style: style, children: spans);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isSample || answer.offline)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 6,
              children: [
                if (answer.offline) const Tag('Offline results', icon: Icons.cloud_off_outlined),
                if (isSample) const Tag.sample(),
              ],
            ),
          ),
        Text.rich(_text(context)),
        if (answer.options.isNotEmpty) ...[
          const SizedBox(height: 10),
          if (onPick != null) Text('Tap the one you mean.', style: t.bodySmall),
          const SizedBox(height: 6),
          for (final o in answer.options) _OptionCard(citation: o, onPick: onPick == null ? null : () => onPick!(o)),
        ],
        if (answer.citations.isNotEmpty || answer.notes.isNotEmpty) ...[
          const SizedBox(height: 10),
          if (answer.notFound) Text('Closest calls:', style: t.bodySmall),
          if (answer.notFound || answer.asSources)
            for (final c in answer.citations) _SourceCard(citation: c)
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (final c in answer.citations) CitationChip(label: c.callLabel, callId: c.callId, tStartMs: c.tStartMs),
                for (final n in answer.notes) NoteChip(source: n),
              ],
            ),
        ],
        for (final d in answer.drafts) ...[const SizedBox(height: 12), DraftCard(draft: d)],
        if (answer.canRetry && onRetry != null) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Retry'),
            ),
          ),
        ],
      ],
    );
  }
}

/// A cited Note section: opens Notes scrolled to it.
class NoteChip extends StatelessWidget {
  const NoteChip({super.key, required this.source});
  final NoteSource source;

  @override
  Widget build(BuildContext context) => ActionChip(
    avatar: const Icon(Icons.sticky_note_2_outlined, size: 16, color: Palette.amber500),
    label: Text(
      source.label,
      style: CsType.of(context).mono.copyWith(fontSize: 12),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    tooltip: 'Open Note',
    // Standard density: compact shrank the touch area to 40 dp, under
    // Android's 48 dp minimum (as CitationChip).
    onPressed: () => context.push(Routes.noteSection(source.noteSectionId)),
  );
}

/// One option of "Which one do you mean?": a tap picks it (the agent then
/// answers for that call); the play button opens the call at that moment.
class _OptionCard extends StatelessWidget {
  const _OptionCard({required this.citation, required this.onPick});
  final Citation citation;
  final VoidCallback? onPick;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Semantics(
      button: onPick != null,
      hint: onPick == null ? null : 'Picks this one',
      child: SectionCard(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        onTap: onPick,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SourceQuote(citation: citation, maxLines: 3),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Open the call',
              icon: const Icon(Icons.play_circle_outline, color: Palette.amber500),
              onPressed: () => context.push(Routes.call(citation.callId, atMs: citation.tStartMs)),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SourceCard extends StatelessWidget {
  const _SourceCard({required this.citation});
  final Citation citation;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: SectionCard(
      padding: const EdgeInsets.all(12),
      onTap: () => context.push(Routes.call(citation.callId, atMs: citation.tStartMs)),
      child: SourceQuote(citation: citation),
    ),
  );
}

/// "Still looking" under the running step, once the wait passes
/// [_StillLooking.after]. The core stops at 15 s with the closest matches.
class _StillLooking extends StatefulWidget {
  const _StillLooking();

  static const after = Duration(seconds: 8);

  @override
  State<_StillLooking> createState() => _StillLookingState();
}

class _StillLookingState extends State<_StillLooking> {
  Timer? _timer;
  bool _shown = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(_StillLooking.after, () {
      if (mounted) setState(() => _shown = true);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_shown) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 6, left: 26),
      child: Text(
        'Still looking. This one takes longer. You can stop it.',
        key: const Key('askStillLooking'),
        style: Theme.of(context).textTheme.bodySmall,
      ),
    );
  }
}

/// A question the User stopped: what was found so far (if anything) and
/// Ask again. Nothing of it was saved.
class _StoppedView extends StatelessWidget {
  const _StoppedView({required this.sources, required this.onRetry});
  final List<Citation> sources;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      key: const Key('askStopped'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Icon(Icons.stop_circle_outlined, size: 18, color: Palette.grey500),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                sources.isEmpty ? 'Stopped. Nothing was saved.' : 'Stopped. The closest matches so far:',
                style: t.bodyMedium,
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        for (final c in sources) _SourceCard(citation: c),
        if (onRetry != null)
          OutlinedButton.icon(
            key: const Key('askAgain'),
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 18),
            label: const Text('Ask again'),
          ),
      ],
    );
  }
}

class _FallbackView extends StatelessWidget {
  const _FallbackView({required this.sources, required this.onRetry});
  final List<Citation> sources;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          sources.isEmpty
              ? 'This is taking longer than usual.'
              : 'This is taking longer than usual. Here are the closest matches:',
          style: t.bodyMedium,
        ),
        const SizedBox(height: 10),
        for (final c in sources) _SourceCard(citation: c),
        if (onRetry != null)
          OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh, size: 18), label: const Text('Retry')),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.text, required this.onRetry});
  final String text;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(top: 2),
              child: Icon(Icons.error_outline, size: 18, color: Palette.grey500),
            ),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyMedium)),
          ],
        ),
        if (onRetry != null) ...[
          const SizedBox(height: 10),
          OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh, size: 18), label: const Text('Retry')),
        ],
      ],
    );
  }
}

class _PeopleView extends StatelessWidget {
  const _PeopleView({required this.event, required this.isSample});
  final AskPeopleEvent event;
  final bool isSample;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (isSample || event.offline)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Wrap(
              spacing: 6,
              children: [
                if (event.offline) const Tag('Offline results', icon: Icons.cloud_off_outlined),
                if (isSample) const Tag.sample(),
              ],
            ),
          ),
        for (final p in event.people)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SectionCard(
              onTap: () => context.push(Routes.person(p.id)),
              child: Row(
                children: [
                  const Icon(Icons.person_outline, color: Palette.grey500),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p.label, style: t.titleSmall),
                        const SizedBox(height: 2),
                        Text(
                          [
                            '${p.callCount} ${p.callCount == 1 ? 'call' : 'calls'}',
                            if (p.lastCallAt != null) 'last ${formatDayMonth(p.lastCallAt!)}',
                          ].join(', '),
                          style: t.bodySmall,
                        ),
                        if (p.brief?.lastCallLine != null) ...[
                          const SizedBox(height: 4),
                          Text(p.brief!.lastCallLine!, style: t.bodyMedium),
                        ],
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right, color: Palette.grey500),
                ],
              ),
            ),
          ),
        if (event.passages.isNotEmpty)
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final c in event.passages) CitationChip(label: c.callLabel, callId: c.callId, tStartMs: c.tStartMs),
            ],
          ),
      ],
    );
  }
}

/// A Task, calendar event or message the agent drafted. Nothing happens until
/// the User confirms, and the confirm step shows the recipient and content again.
class DraftCard extends ConsumerStatefulWidget {
  const DraftCard({super.key, required this.draft});
  final DraftAction draft;

  @override
  ConsumerState<DraftCard> createState() => _DraftCardState();
}

class _DraftCardState extends ConsumerState<DraftCard> {
  bool _done = false;

  /// The message as the User left it (FINAL_PLAN 5.6: an editable card).
  late String? _body = widget.draft.body;

  bool get _isMessage => widget.draft.kind == DraftKind.whatsapp || widget.draft.kind == DraftKind.sms;

  Future<void> _edit() async {
    final ctrl = TextEditingController(text: _body);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [ctrl],
        child: AlertDialog(
          title: const Text('Edit message'),
          content: TextField(
            key: const Key('draftBodyField'),
            controller: ctrl,
            autofocus: true,
            maxLines: 5,
            minLines: 2,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(helperText: 'Sent as you write it. Nothing is sent until you confirm.'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ListenableBuilder(
              listenable: ctrl,
              builder: (_, _) => CommitBurst(
                child: TextButton(
                  onPressed: ctrl.text.trim().isEmpty ? null : () => Navigator.pop(ctx, ctrl.text.trim()),
                  child: const Text('Save'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (text != null && text.isNotEmpty && mounted) setState(() => _body = text);
  }

  Future<void> _confirm() async {
    final d = widget.draft;
    // An event goes straight onto Google Calendar when the phone's calendar
    // can be used (asked the first time); the calendar app's draft otherwise.
    if (d.kind == DraftKind.calendar && !ref.read(usingSampleProvider)) {
      final access = await ref.read(platformApiProvider).calendar.access();
      if (!mounted) return;
      if (access != CalendarAccess.unavailable) return _confirmToCalendar();
    }
    return _confirmDraft();
  }

  /// The add_event preview card confirmed: one calendar confirm card (title,
  /// time, reminder, Free or Busy), then a direct write, once.
  Future<void> _confirmToCalendar() async {
    final d = widget.draft;
    // Re-read the event from Memory first, as for every draft.
    final check = await ref.read(askBackendProvider).confirm(d);
    if (!mounted) return;
    if (!check.ok) {
      _snack(context, check.problem ?? "Couldn't confirm this draft.");
      return;
    }
    final payload = check.payload ?? const <String, Object?>{};
    final sync = ref.read(calendarSyncProvider);
    final taskId = payload['task_id'] as int?;
    final promiseId = (taskId == null ? null : sync.promiseIdForTask(taskId)) ?? d.promiseId;
    final startMs =
        payload['start_at'] as int? ?? d.dueAtMs ?? appNow().add(const Duration(hours: 1)).millisecondsSinceEpoch;
    final endMs = payload['end_at'] as int? ?? startMs + CalendarEventSpec.defaultLength.inMilliseconds;
    final title = payload['title'] as String? ?? d.title;
    // The Promise's own plain line when there is one; never the model's text.
    final base = promiseId == null ? null : sync.specForPromise(promiseId);
    final spec = (base ?? CalendarEventSpec(title: title, startMs: startMs, endMs: endMs))
        .copyWith(title: title, startMs: startMs, endMs: endMs);
    final status = await addToGoogleCalendar(
      context,
      ref,
      spec: spec,
      write: (c) => promiseId != null
          ? sync.addPromise(promiseId, title: c.title, startMs: c.startMs, endMs: c.endMs)
          : sync.add('ask:${spec.startMs}:${spec.title.hashCode}', spec.copyWith(title: c.title, startMs: c.startMs, endMs: c.endMs)),
      fallbackDraft: _confirmDraft,
    );
    if (!mounted) return;
    if (status == CalendarAddStatus.added || status == CalendarAddStatus.alreadyAdded) setState(() => _done = true);
  }

  Future<void> _confirmDraft() async {
    final d = widget.draft;
    final edited = _isMessage && _body != d.body ? _body : null;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(switch (d.kind) {
          DraftKind.whatsapp => 'Open WhatsApp with this message?',
          DraftKind.sms => 'Open SMS with this message?',
          DraftKind.calendar => 'Open your calendar with this event?',
          DraftKind.task => 'Add this Task?',
        }),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (d.recipientName != null) Text('To: ${d.recipientName}', style: Theme.of(ctx).textTheme.titleSmall),
            if (d.e164 != null) Text(formatPhone(d.e164!), style: CsType.of(ctx).mono),
            const SizedBox(height: 8),
            Text(_body ?? d.title),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(switch (d.kind) {
              DraftKind.whatsapp => 'Open WhatsApp',
              DraftKind.sms => 'Open SMS',
              DraftKind.calendar => 'Open calendar',
              DraftKind.task => 'Add Task',
            }),
          ),
        ],
      ),
    );
    if (ok != true) return;
    // Re-read the recipient and content from Memory before anything is sent.
    final check = await ref.read(askBackendProvider).confirm(d, editedBody: edited);
    if (!mounted) return;
    if (!check.ok) {
      _snack(context, check.problem ?? "Couldn't confirm this draft.");
      return;
    }
    final payload = check.payload ?? const <String, Object?>{};
    if (d.kind == DraftKind.task) {
      // A Task lives in Memory. Putting it on the calendar is a separate
      // draft (an Event), so nothing leaves the app here.
      final promiseId = payload['promise_id'] as int? ?? d.promiseId;
      if (promiseId != null) ref.read(memoryActionsProvider).run((r) => r.confirmTask(promiseId, toCalendar: false));
      setState(() => _done = true);
      return;
    }
    final e164 = payload['e164'] as String? ?? d.e164;
    final body = payload['body'] as String? ?? _body ?? d.title;
    final title = payload['title'] as String? ?? d.title;
    final api = ref.read(platformApiProvider);
    final bool result;
    if (d.kind == DraftKind.calendar) {
      final startMs = payload['start_at'] as int? ?? d.dueAtMs;
      final endMs = payload['end_at'] as int?;
      final start = startMs == null
          ? DateTime.now().add(const Duration(hours: 1))
          : DateTime.fromMillisecondsSinceEpoch(startMs);
      result = await api.openCalendarDraft(
        title: title,
        start: start,
        end: endMs == null ? null : DateTime.fromMillisecondsSinceEpoch(endMs),
        description: d.body,
      );
      // Only a composer that actually opened puts the Task on the calendar.
      final taskId = payload['task_id'] as int?;
      if (result && taskId != null && mounted) ref.read(memoryActionsProvider).run((r) => r.markTaskOnCalendar(taskId));
    } else {
      result = d.kind == DraftKind.whatsapp
          ? await api.openWhatsApp(e164: e164!, text: body)
          : await api.openSms(e164: e164!, text: body);
    }
    if (!mounted) return;
    setState(() => _done = result);
    if (!result) {
      _snack(context, switch (d.kind) {
        DraftKind.whatsapp => "Couldn't open WhatsApp. Is it installed?",
        DraftKind.sms => "Couldn't open your SMS app.",
        DraftKind.calendar || DraftKind.task => "Couldn't open your calendar.",
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.draft;
    final t = Theme.of(context).textTheme;
    final icon = switch (d.kind) {
      DraftKind.whatsapp || DraftKind.sms => Icons.chat_outlined,
      DraftKind.calendar => Icons.event_outlined,
      DraftKind.task => Icons.task_alt,
    };
    final kind = switch (d.kind) {
      DraftKind.whatsapp => 'WhatsApp',
      DraftKind.sms => 'SMS',
      DraftKind.calendar => 'Event',
      DraftKind.task => 'Task',
    };
    return SectionCard(
      color: Palette.ink2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow(
            'Draft',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16, color: Palette.grey500),
                const SizedBox(width: 6),
                Text(kind.toUpperCase(), style: CsType.of(context).label),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(d.title, style: t.titleSmall),
          if (d.recipientName != null) ...[
            const SizedBox(height: 2),
            Text('To ${d.recipientName}', style: t.bodySmall),
          ],
          if (d.dueAtMs case final at?) ...[
            const SizedBox(height: 2),
            Text(
              d.kind == DraftKind.calendar
                  ? 'Starts ${formatDueDay(at)}, ${formatClock(at)}'
                  : 'Due ${formatDueDay(at)}',
              style: t.bodySmall,
            ),
          ],
          if (_body case final body?) ...[const SizedBox(height: 4), Text(body, style: t.bodyMedium)],
          const SizedBox(height: 12),
          if (_done)
            Row(
              children: [
                const Icon(Icons.check, size: 18, color: Palette.mint400),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    d.kind == DraftKind.task ? 'Task added' : 'Opened. Finish it there.',
                    style: t.bodyMedium,
                  ),
                ),
              ],
            )
          else ...[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                CommitBurst(child: OutlinedButton(onPressed: _confirm, child: const Text('Confirm'))),
                if (_isMessage && _body != null)
                  TextButton.icon(
                    key: const Key('draftEdit'),
                    onPressed: _edit,
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text('Nothing is sent or added until you confirm.', style: t.bodySmall),
          ],
        ],
      ),
    );
  }
}

/// Hands-free Ask: tap to speak, tap again to send (it also sends itself at
/// 30 s). While an answer is read aloud, a tap stops it.
class _VoiceButton extends ConsumerStatefulWidget {
  const _VoiceButton({required this.onQuestion});
  final void Function(String english) onQuestion;

  @override
  ConsumerState<_VoiceButton> createState() => _VoiceButtonState();
}

class _VoiceButtonState extends ConsumerState<_VoiceButton> {
  StreamSubscription<void>? _auto;

  // Kept in a field: dispose() must not touch ref (Riverpod throws there).
  late final VoiceAsk _voice;

  @override
  void initState() {
    super.initState();
    _voice = ref.read(voiceAskProvider);
    _auto = _voice.autoStopped.listen((_) => _send());
  }

  @override
  void dispose() {
    _auto?.cancel();
    unawaited(_voice.cancel());
    super.dispose();
  }

  void _say(String text) {
    if (!mounted) return;
    _snack(context, text);
  }

  Future<void> _tap() async {
    switch (_voice.state) {
      case VoiceAskState.idle:
        try {
          await _voice.start();
          unawaited(HapticFeedback.lightImpact());
        } on VoiceAskProblem catch (e) {
          _say(e.message);
        } on Object {
          _say("The microphone didn't start. Try again.");
        }
      case VoiceAskState.listening:
        unawaited(HapticFeedback.lightImpact());
        await _send();
      case VoiceAskState.speaking:
        unawaited(HapticFeedback.selectionClick());
        await _voice.stopSpeaking();
      case VoiceAskState.translating:
        break;
    }
  }

  Future<void> _send() async {
    try {
      final q = await _voice.finish();
      if (q.isEmpty) {
        _say("I didn't catch that. Tap the mic and try again.");
        return;
      }
      widget.onQuestion(q.english);
    } on Object {
      _say("Couldn't hear that. Check the network and try again.");
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<VoiceAskState>(
      stream: _voice.states,
      initialData: _voice.state,
      builder: (context, snap) {
        final state = snap.data ?? VoiceAskState.idle;
        final busy = state == VoiceAskState.translating;
        // Amber means live (BRAND): only listening fills amber. Idle and the
        // other states sit on the tonal fill so the switch reads at a glance.
        final (tip, spoken) = switch (state) {
          VoiceAskState.idle => ('Ask by voice', 'Ask by voice'),
          VoiceAskState.listening => ('Listening. Tap to send', 'Listening. Tap to send'),
          VoiceAskState.translating => ('Working out your question', 'Working out your question'),
          VoiceAskState.speaking => ('Stop reading the answer', 'Reading the answer. Tap to stop'),
        };
        final Widget icon = switch (state) {
          VoiceAskState.idle => const Icon(Icons.mic),
          // The pixel voice bars are the listening sign; still under reduced motion.
          VoiceAskState.listening => const PixelVoiceBars(
            bars: 4,
            rows: 4,
            cell: 3,
            gap: 2,
            color: Palette.amberInk,
            semanticLabel: 'Listening',
          ),
          VoiceAskState.translating => const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: Palette.amber500),
          ),
          VoiceAskState.speaking => const Icon(Icons.stop_rounded, color: Palette.amber500),
        };
        final button = state == VoiceAskState.listening
            ? IconButton.filled(tooltip: tip, icon: icon, onPressed: _tap)
            : IconButton.filledTonal(
                tooltip: tip,
                style: IconButton.styleFrom(
                  backgroundColor: Palette.ink3,
                  foregroundColor: Palette.paper,
                  disabledBackgroundColor: Palette.ink3,
                ),
                icon: icon,
                onPressed: busy ? null : _tap,
              );
        // The key sits outside the cross-fade so it names one widget even
        // while the old and new buttons overlap.
        return Semantics(
          key: const Key('askVoice'),
          container: true,
          liveRegion: true,
          button: true,
          enabled: !busy,
          label: spoken,
          onTap: busy ? null : _tap,
          excludeSemantics: true,
          child: PressScale(
            enabled: !busy,
            child: AnimatedSwitcher(
              duration: (MediaQuery.maybeDisableAnimationsOf(context) ?? false) ? Duration.zero : Motion.quick,
              switchInCurve: Curves.easeOut,
              switchOutCurve: Curves.easeIn,
              child: KeyedSubtree(key: ValueKey(state), child: button),
            ),
          ),
        );
      },
    );
  }
}

/// What the empty Ask screen offers to try. The sample questions only fit the
/// sample Memory: with the User's own calls a tap on "When does Mehta ji pay?"
/// found nothing. A session about one Person asks about them.
/// The example in Ask's field, in the User's main language on calls: an
/// English speaker sees English, a Hindi speaker the Hinglish they would
/// type. It names someone only when the sample has him.
String askHint({required bool sample, required String language}) => switch ((language, sample)) {
  ('Hindi', true) => 'Raju ne kya promise kiya?',
  ('Hindi', false) => 'Maine kya promise kiya?',
  (_, true) => 'What did Raju promise?',
  (_, false) => 'What did I promise?',
};

List<String> askSuggestions({required bool sample, PersonRow? bound, required List<PersonRow> people}) {
  bool named(PersonRow p) => p.isSaved || p.nameSource == 'user';
  if (bound != null) {
    // "they" for an Unsaved person: the session already knows who.
    final who = named(bound) ? bound.name : 'they';
    final them = named(bound) ? bound.name : 'them';
    return [
      'What did $who say last time?',
      'What do I owe $them?',
      'What ${who == 'they' ? 'do' : 'does'} $who owe me?',
    ];
  }
  if (sample) {
    return const ['What did the tile guy quote?', 'What do I owe this week?', 'mailman', 'When does Mehta ji pay?'];
  }
  final recent = people.where(named).toList()..sort((a, b) => (b.lastCallAt ?? 0).compareTo(a.lastCallAt ?? 0));
  return [
    'What do I owe this week?',
    'Who owes me money?',
    if (recent.isNotEmpty) 'What did ${recent.first.name} say last time?',
  ];
}
