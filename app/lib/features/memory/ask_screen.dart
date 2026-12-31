import 'dart:async';

import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:callsathi_core/calendar.dart' show CalendarAccess, CalendarAddStatus, CalendarEventSpec;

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
import '../shell.dart';
import 'ask_controller.dart';
import 'ask_source_quote.dart';

/// Ask's own places, in the app bar beside Settings: start over (only when
/// there is something to clear) and Past questions. Icons with tooltips, so
/// they never wrap into a row of buttons above the conversation.
List<Widget> _askActions(BuildContext context, {required bool canStartOver, required VoidCallback onNewQuestion}) => [
  if (canStartOver)
    IconButton(
      key: const Key('askNewConversation'),
      tooltip: 'New question',
      icon: const Icon(Icons.add_comment_outlined),
      onPressed: onNewQuestion,
    ),
  IconButton(
    key: const Key('askHistory'),
    tooltip: 'Past questions',
    icon: const Icon(Icons.history),
    onPressed: () => context.push(Routes.askHistory),
  ),
];

class AskScreen extends ConsumerStatefulWidget {
  const AskScreen({super.key, this.personId});

  /// From "Ask about this Person" (a page over the one it was opened from)
  /// or `/memory?person=<id>` (a notification): starts a session bound to
  /// that Person.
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
    // so the shell also calls this when the Ask tab is picked).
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
    if (config == null || config.isEmpty) return;
    if (!_isTab(config)) {
      // Another tab or a page on top: nobody is asking here any more.
      if (ref.read(voiceAskAvailableProvider)) unawaited(ref.read(voiceAskProvider).cancel());
      return;
    }
    scheduleMicrotask(() {
      if (mounted) ref.read(askControllerProvider.notifier).opened();
    });
  }

  /// Whether the Ask tab itself is on screen.
  static bool _isTab(RouteMatchList config) =>
      config.isNotEmpty && config.last is! ImperativeRouteMatch && config.uri.path == Routes.memory;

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
      if (!mounted) return;
      if (ref.read(askPersonProvider) != id) ref.read(askControllerProvider.notifier).newConversation(personId: id);
      // The link is used: the same one later is a new one, also after the
      // session became about someone else.
      final router = _router;
      if (router != null && _isTab(router.routerDelegate.currentConfiguration)) router.go(Routes.memory);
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
    // No magnifier: this is a question to the calls, not a search box.
    decoration: InputDecoration(hintText: hint),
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
    final boundId = ref.watch(askPersonProvider);
    final bound = boundId == null ? null : ref.watch(memoryRepoProvider).person(boundId);
    final voice = ref.watch(voiceAskAvailableProvider);
    final hint = askHint(
      sample: ref.watch(usingSampleProvider),
      language: ref.watch(profileProvider.select((p) => p.language)),
    );
    // The newest question still running: Send becomes Stop for it.
    final running = turns.lastWhere((x) => !x.done, orElse: () => const AskTurn(id: -1, question: '', stopped: true));
    // Every answer of a Sample backend is a Sample: the title says so once.
    final sampleBackend = ref.watch(askBackendProvider).isSample;
    return _ComposerScope(
      composer: _composer,
      child: SampleScope(
        labelled: sampleBackend,
        child: Scaffold(
        appBar: AppBar(
          titleSpacing: Space.lg,
          title: ScreenTitle('Ask', sample: sampleBackend),
          // Ask's own places, then Settings where it is on every tab.
          actions: [
            ..._askActions(
              context,
              canStartOver: turns.isNotEmpty || boundId != null,
              onNewQuestion: () {
                if (ref.read(voiceAskAvailableProvider)) unawaited(ref.read(voiceAskProvider).stopSpeaking());
                ref.read(askControllerProvider.notifier).newConversation();
              },
            ),
            const SettingsAction(),
            const SizedBox(width: Space.xs),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: turns.isEmpty
                  ? _AskEmpty(
                      title: bound == null ? 'Ask your calls' : 'Ask about ${bound.name}',
                      body: bound == null
                          ? 'In Hindi, English or both${voice ? ', typed or spoken' : ''}. Every answer opens the moment it was said.'
                          : 'Only calls with ${bound.name}. Every answer opens the moment it was said.',
                      suggestions: askSuggestions(
                        sample: ref.watch(usingSampleProvider),
                        bound: bound,
                        people: ref.watch(peopleProvider),
                      ),
                      onAsk: _ask,
                    )
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.lg, Space.lg),
                      itemCount: turns.length,
                      // A turn that moves up (one above it was erased) keeps its own drafts.
                      findChildIndexCallback: (key) {
                        final i = turns.indexWhere((t) => ValueKey(t.id) == key);
                        return i < 0 ? null : i;
                      },
                      itemBuilder: (_, i) => AskTurnView(key: ValueKey(turns[i].id), turn: turns[i]),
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
                          tooltip: 'Look up a public rate online',
                          icon: const Icon(Icons.travel_explore),
                          onPressed: () => openResearchForm(context),
                        ),
                        const SizedBox(width: Space.xs),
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
                        const SizedBox(width: Space.sm),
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
                                // Amber, the one place to act, once there is a question.
                                child: IconButton.filled(
                                  key: const Key('askSend'),
                                  tooltip: 'Ask',
                                  style: IconButton.styleFrom(
                                    backgroundColor: Palette.amber500,
                                    foregroundColor: Palette.amberInk,
                                    disabledBackgroundColor: Palette.ink3,
                                    disabledForegroundColor: Palette.grey500,
                                  ),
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

/// Ask before the first question: what it does at the top, the example
/// questions low on the page, next to the field and the thumb. A tap on an
/// example asks it at once, like the send arrow it carries.
class _AskEmpty extends StatelessWidget {
  const _AskEmpty({required this.title, required this.body, required this.suggestions, required this.onAsk});
  final String title;
  final String body;
  final List<String> suggestions;
  final ValueChanged<String> onAsk;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return CustomScrollView(
      slivers: [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.xxl, Space.lg, Space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(title, style: t.headlineMedium),
                const SizedBox(height: Space.sm),
                Text(body, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
                const Spacer(),
                const SizedBox(height: Space.xxl),
                Text('Tap a question to ask it', style: t.bodySmall?.copyWith(color: Palette.grey500)),
                const SizedBox(height: Space.sm),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Palette.ink1,
                    borderRadius: BorderRadius.circular(Shape.radius),
                    border: Border.all(color: Palette.hairline),
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    clipBehavior: Clip.antiAlias,
                    borderRadius: BorderRadius.circular(Shape.radius),
                    child: Column(
                      children: [
                        for (final (i, s) in suggestions.indexed) ...[
                          if (i > 0) const Divider(height: 1, thickness: 1, color: Palette.separator, indent: Space.lg),
                          _SuggestionRow(text: s, onTap: () => onAsk(s)),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: Space.sm),
                // Public rates are not in the calls: Research's own form.
                Align(
                  alignment: Alignment.centerLeft,
                  // Quiet: a way out of Ask, not its main action.
                  child: TextButton.icon(
                    key: const Key('askResearchEmpty'),
                    style: TextButton.styleFrom(foregroundColor: Palette.paper, iconColor: Palette.grey500),
                    onPressed: () => openResearchForm(context),
                    icon: const Icon(Icons.travel_explore, size: 18),
                    label: const Text('Look up a public rate online'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _SuggestionRow extends StatelessWidget {
  const _SuggestionRow({required this.text, required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    hint: 'Asks this question',
    excludeSemantics: true,
    label: text,
    onTap: onTap,
    child: InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Shape.minTouch + Space.xs),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.md, Space.md),
          child: Row(
            children: [
              Expanded(child: Text(text, style: Theme.of(context).textTheme.bodyLarge)),
              const SizedBox(width: Space.md),
              const Icon(Icons.arrow_upward, size: 18, color: Palette.amber500),
            ],
          ),
        ),
      ),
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
    final sampleTurn = isSample || (turn.answer?.fromSample ?? false) || (turn.people?.fromSample ?? false);
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.xxl),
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
          const SizedBox(height: Space.md),
          // While it works: one line of what it is doing.
          if (!turn.done) _StepTrace(turn: turn, sample: sampleTurn),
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
          // Done: how it got there, folded and quiet, after the answer.
          if (turn.done && turn.steps.isNotEmpty) _StepTrace(turn: turn, sample: sampleTurn),
        ],
      ),
    );
  }
}

/// The agent's visible steps: one live line while it works, then folded
/// under the answer.
class _StepTrace extends StatelessWidget {
  const _StepTrace({required this.turn, this.sample = false});
  final AskTurn turn;

  /// A Sample answer's steps are canned: no time is shown for them (BRAND:
  /// real numbers only).
  final bool sample;

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final small = Theme.of(context).textTheme.bodySmall;
    if (!turn.done) {
      // One line: what it is doing now, next to the logo being built.
      final current = turn.steps.isEmpty ? 'Reading your question' : turn.steps.last.label;
      return Padding(
        padding: const EdgeInsets.only(bottom: Space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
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
                    child: Text(
                      current,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Palette.paper),
                    ),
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
    final n = turn.steps.length;
    // A Sample's steps are canned: no time is shown for them (BRAND: real
    // numbers only). The Sample label itself is on the title or the answer.
    final summary = [
      '$n ${n == 1 ? 'step' : 'steps'}',
      if (turn.stopped) 'stopped' else if (!sample) '${(ms / 1000).toStringAsFixed(1)} s',
    ].join(' · ');
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: const Key('askSteps'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: Space.sm),
        dense: true,
        visualDensity: VisualDensity.compact,
        iconColor: Palette.grey500,
        collapsedIconColor: Palette.grey500,
        title: Text(summary, style: small?.copyWith(color: Palette.grey500)),
        children: [
          for (final s in turn.steps)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 3),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!sample) SizedBox(width: 64, child: Text('+${s.elapsedMs} ms', style: mono)),
                  Expanded(child: Text(s.label, style: small)),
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
    // The answer leads the turn: the largest text of it, on the page.
    final style = Theme.of(context).textTheme.bodyLarge?.copyWith(fontSize: 18, height: 1.45);
    final spans = <InlineSpan>[];
    // A live answer says it in words after the number: the tag takes their
    // place. A Sample answer only lists the numbers.
    const words = ' (unverified)';
    final text = answer.text;
    final Pattern marks = text.contains(words)
        ? words
        : RegExp('(?<=(?<![\\d.,])(?:${answer.unverified.map(RegExp.escape).join('|')}))(?!\\d|[.,]\\d)');
    var pos = 0;
    for (final m in answer.unverified.isEmpty ? const <Match>[] : marks.allMatches(text)) {
      spans.add(TextSpan(text: text.substring(pos, m.start)));
      spans.add(
        const WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 4),
            child: Tag('unverified', color: Palette.paper),
          ),
        ),
      );
      pos = m.end;
    }
    spans.add(TextSpan(text: text.substring(pos)));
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
        if (answer.citations.isNotEmpty || answer.notes.isNotEmpty || answer.messages.isNotEmpty) ...[
          const SizedBox(height: Space.md),
          if (answer.notFound) Text('Closest calls:', style: t.bodySmall),
          if (answer.notFound || answer.asSources)
            for (final c in answer.citations) _SourceCard(citation: c)
          else ...[
            for (final c in answer.citations) AskSourceRow.call(c),
            for (final m in answer.messages) AskSourceRow.message(m),
            for (final n in answer.notes) NoteChip(source: n),
          ],
        ],
        for (final d in answer.drafts) ...[const SizedBox(height: Space.md), DraftCard(key: ObjectKey(d), draft: d)],
        if (answer.canRetry && onRetry != null) ...[
          const SizedBox(height: Space.xs),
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

/// A cited Note section: a source row that opens Notes scrolled to it.
class NoteChip extends StatelessWidget {
  const NoteChip({super.key, required this.source});
  final NoteSource source;

  @override
  Widget build(BuildContext context) => AskSourceRow.note(source);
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
        for (final c in event.passages) AskSourceRow.call(c),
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

  /// The event was written to the calendar here: no other app opened.
  bool _onCalendar = false;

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
    if (status == CalendarAddStatus.added || status == CalendarAddStatus.alreadyAdded) {
      setState(() => _done = _onCalendar = true);
    }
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
      final task = (title: payload['title'] as String? ?? d.title, dueAt: payload['due_at'] as int? ?? d.dueAtMs);
      if (promiseId != null) {
        ref.read(memoryActionsProvider).run((r) => r.confirmTask(promiseId, toCalendar: false, task: task));
      }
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
      DraftKind.calendar => 'event',
      DraftKind.task => 'Task',
    };
    return SectionCard(
      color: Palette.ink2,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: Palette.grey500),
              const SizedBox(width: Space.sm),
              Expanded(child: Text('Draft $kind', style: t.bodySmall?.copyWith(color: Palette.grey500))),
            ],
          ),
          const SizedBox(height: Space.sm),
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
                    d.kind == DraftKind.task
                        ? 'Task added'
                        : _onCalendar
                        ? 'On your calendar'
                        : 'Opened. Finish it there.',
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
  StreamSubscription<void>? _idle;
  bool _started = false;

  // Kept in a field: dispose() must not touch ref (Riverpod throws there).
  late final VoiceAsk _voice;

  @override
  void initState() {
    super.initState();
    _voice = ref.read(voiceAskProvider);
    // The Ask tab's mic may be mounted under this screen and hears the limit
    // too: only the button that started listening sends the clip.
    _auto = _voice.autoStopped.listen((_) {
      if (_started && _voice.state == VoiceAskState.listening) _send();
    });
    // Cancelled when Ask was left: the next clip may be the other button's.
    _idle = _voice.states.listen((s) {
      if (s == VoiceAskState.idle) _started = false;
    });
  }

  @override
  void dispose() {
    _started = false;
    _auto?.cancel();
    _idle?.cancel();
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
        _started = true;
        try {
          await _voice.start();
          if (mounted && _voice.state == VoiceAskState.listening) {
            unawaited(HapticFeedback.lightImpact());
          } else {
            _started = false;
          }
        } on VoiceAskProblem catch (e) {
          _started = false;
          _say(e.message);
        } on Object {
          _started = false;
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
    _started = false;
    try {
      final q = await _voice.finish();
      if (!mounted) return;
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
    return const ['What did the tile guy quote?', 'What did the courier say?', 'What do I owe this week?', 'When does Mehta ji pay?'];
  }
  final recent = people.where(named).toList()..sort((a, b) => (b.lastCallAt ?? 0).compareTo(a.lastCallAt ?? 0));
  return [
    'What do I owe this week?',
    'Who owes me money?',
    if (recent.isNotEmpty) 'What did ${recent.first.name} say last time?',
  ];
}
