import 'package:callsathi_core/callsathi_core.dart' show SavedContactInfo;
import 'package:callsathi_core/memory.dart' show WordRecord;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/providers.dart';
import '../../data/topics.dart' show wordRecordProvider;
import '../../guard/guard_service.dart' show GuardService;
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../data/chats.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/pixel/pixel_field.dart';
import '../../ui/format.dart';
import '../calendar/calendar_flow.dart' show suggestTimeFor;
import '../calls/calls_screen.dart';
import '../live_help/live_help_ui.dart' show LiveHelpPersonTile;
import '../promises/promise_tile.dart';
import '../chats/chat_cards.dart';
import '../../whatsapp/whatsapp_service.dart' show overviewProvider;
import 'overview_card.dart';
import 'ask_controller.dart' show askControllerProvider, askPersonProvider;

class PersonScreen extends ConsumerWidget {
  const PersonScreen({super.key, required this.personId});
  final int personId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = ref.watch(personDetailProvider(personId));
    if (d == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const EmptyState(
          icon: Icons.person_off_outlined,
          title: 'This Person is no longer in Memory',
          body: 'They were deleted or marked Private.',
        ),
      );
    }
    final p = d.person;
    final messages = ref.watch(personChatFactsProvider(personId));
    final sample = ref.watch(usingSampleProvider);
    // The brief's first line is the Overview's: not twice on one page.
    final inOverview = !p.isSample && ref.watch(overviewProvider(personId)).any((l) => l.text == p.brief?.lastCallLine);
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono;
    return SampleScope(
      labelled: p.isSample && sample,
      child: _TitleOnScroll(
        title: p.label,
        actions: [
          IconButton(
            tooltip: 'Edit name or role',
            icon: const Icon(Icons.edit_outlined),
            onPressed: () => _edit(context, ref, p),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) => v == 'private' ? _markPrivate(context, ref, p) : _delete(context, ref, p),
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'private', child: Text('Mark as Private')),
              PopupMenuItem(value: 'delete', child: Text('Delete this Person')),
            ],
          ),
        ],
        children: [
          Row(
            children: [
              PersonAvatar(person: p, size: 64),
              const SizedBox(width: Space.lg),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(container: true, header: true, child: Text(p.label, style: t.headlineSmall)),
                    const SizedBox(height: Space.xxs),
                    // With no name the title already is the number; don't repeat it.
                    for (final n in p.numbers)
                      if (formatPhone(n) != p.name) Text(formatPhone(n), style: mono.copyWith(color: Palette.grey500)),
                    Text(
                      [
                        p.isSaved ? 'Saved contact' : 'Unsaved person',
                        if (p.nameSource == 'user') 'Edited by you',
                      ].join(' · '),
                      style: t.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: Space.lg),
          ActionRow(
            items: [
              if (p.numbers.isNotEmpty)
                ActionItem(
                  key: const Key('personCall'),
                  icon: Icons.call_outlined,
                  label: 'Call',
                  primary: true,
                  onTap: () => ref.read(platformApiProvider).dial(p.numbers.first),
                ),
              // Opens Ask bound to this Person (FINAL_PLAN 5.x "Ask about this
              // Person"), on top of this page: Back returns to them.
              ActionItem(
                key: const Key('askAboutPerson'),
                icon: Icons.forum_outlined,
                label: 'Ask',
                // "Ask about +91 98111 22233" only repeats the title.
                tooltip: p.name == p.displayName ? 'Ask about ${p.name}' : 'Ask about this number',
                onTap: () => context.push(Routes.askAbout(p.id)),
              ),
              // Free times from the phone's calendar, ready to send. Not on
              // the sample.
              if (!p.isSample)
                ActionItem(
                  key: const Key('suggestTime'),
                  icon: Icons.event_available_outlined,
                  label: 'Suggest a time',
                  onTap: () => suggestTimeFor(context, ref, e164: p.numbers.firstOrNull),
                ),
            ],
          ),
          if (!p.isSample) OverviewSection(key: ValueKey('overview-of-$personId'), personId: personId),
          // Only the lines the header and the call list do not already say.
          if (p.brief case final b?
              when (b.lastCallLine != null && !inOverview) ||
                  b.youOwe.isNotEmpty ||
                  b.owedToYou.isNotEmpty ||
                  b.lastAmountLine != null) ...[
            const SizedBox(height: 16),
            SectionCard(child: BriefBody(brief: b, showTitle: false, showLast: !inOverview)),
          ],
          if (p.isSaved && !p.isSample) ...[const SizedBox(height: 16), LiveHelpPersonTile(person: p)],
          if (!sample)
            for (final x in ref.watch(newTermsProvider))
              if (x.fact.personId == personId) ...[const SizedBox(height: 16), NewTermsCard(terms: x)],
          if (d.promises.isNotEmpty) ...[
            SectionTitle('Promises', count: d.promises.length),
            Card(
              child: Column(
                children: [
                  // Firm ones first; a Possible one says so on its row.
                  for (final (i, pr) in [
                    ...d.promises.where((p) => !p.isPossible),
                    ...d.promises.where((p) => p.isPossible),
                  ].indexed) ...[if (i > 0) const Divider(), PromiseTile(promise: pr)],
                ],
              ),
            ),
            if (ref.watch(wordRecordProvider(personId)) case final record?) ...[
              const SizedBox(height: 10),
              _WordRecordLine(record: record),
            ],
          ],
          if (messages.isNotEmpty) ...[
            SectionTitle('Messages', count: messages.length),
            ChatFactsCard(facts: messages),
          ],
          SectionTitle('Calls', count: d.calls.length),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, c) in d.calls.indexed) ...[
                  if (i > 0) const Divider(),
                  CallTile(call: c, showPerson: false),
                ],
              ],
            ),
          ),
          if (d.notes.isNotEmpty) ...[
            const SectionTitle('Notes'),
            for (final n in d.notes)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: SectionCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (p.isSample) ...[const Tag.sample(), const SizedBox(height: 6)],
                      if (n.title != null) Text(n.title!, style: t.titleSmall),
                      Text(n.body, style: t.bodyMedium),
                    ],
                  ),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, PersonRow p) async {
    // Read before the dialog: this page may be gone when it closes.
    final preview = ref.read(usingSampleProvider);
    final actions = ref.read(memoryActionsProvider);
    final name = TextEditingController(text: p.displayName ?? '');
    final role = TextEditingController(text: p.role ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [name, role],
        child: AlertDialog(
          scrollable: true,
          title: const Text('Edit Person'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Name',
                  helperText: p.displayName == null ? 'Optional. You can save a role on its own.' : null,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: role,
                textInputAction: TextInputAction.done,
                decoration: const InputDecoration(labelText: 'Role (optional)', hintText: 'courier, tile supplier'),
              ),
              const SizedBox(height: 10),
              Text('Your edit always wins over what CallSathi worked out.', style: Theme.of(ctx).textTheme.bodySmall),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            // Save once anything changed. A name can't be cleared (a Person
            // keeps one once given), but a role alone can be set on an
            // Unsaved person with no name.
            ListenableBuilder(
              listenable: Listenable.merge([name, role]),
              builder: (_, _) => CommitBurst(
                child: TextButton(
                  onPressed: canSavePersonEdit(p, name.text, role.text) ? () => Navigator.pop(ctx, true) : null,
                  child: const Text('Save'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !canSavePersonEdit(p, name.text, role.text)) return;
    // As in _markPrivate: the same id may now be someone else.
    if (context.mounted && preview != ref.read(usingSampleProvider)) return;
    // Only what changed: saving an untouched inferred role would lock it as the User's.
    final newName = name.text.trim();
    final newRole = role.text.trim();
    actions.run(
      (r) => r.editPerson(
        p.id,
        name: newName.isEmpty || newName == (p.displayName ?? '') ? null : newName,
        role: newRole == (p.role ?? '') ? null : newRole,
      ),
    );
  }

  Future<bool> _confirmErase(
    BuildContext context,
    WidgetRef ref, {
    required String title,
    required String body,
    required String action,
  }) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(body),
            const SizedBox(height: 12),
            Text(
              'Your dialer keeps its own copy of call recordings. Delete those there too.',
              style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: Palette.paper),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () => ref.read(platformApiProvider).openDialerRecordingsFolder(),
              icon: const Icon(Icons.folder_open_outlined, size: 18),
              label: const Text("Open the dialer's recordings"),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Palette.red500),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return ok == true;
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, PersonRow p) async {
    final preview = ref.read(usingSampleProvider);
    final ok = await _confirmErase(
      context,
      ref,
      title: 'Delete ${p.name}?',
      body: 'This erases their audio, transcripts, Promises, Tasks, Notes and Proof clips from Memory. It cannot be undone.',
      action: 'Delete',
    );
    if (!ok || !context.mounted) return;
    // As in _markPrivate: the same id may now be someone else.
    if (preview != ref.read(usingSampleProvider)) return;
    // Read before the await: this page may be gone when the erase ends.
    final actions = ref.read(memoryActionsProvider);
    final endAsk = _endAskAboutLater(ref, p.id);
    await actions.runAsync((r) => r.deletePerson(p.id));
    GuardService.privacyChanged(); // the Guard drops any live session or late result for them
    endAsk();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Deleted. Everything about them is erased from Memory.')));
    context.pop();
  }

  Future<void> _markPrivate(BuildContext context, WidgetRef ref, PersonRow p) async {
    final preview = ref.read(usingSampleProvider);
    final sample = p.isSample || preview;
    final ok = await _confirmErase(
      context,
      ref,
      title: 'Mark ${p.name} as Private?',
      body: sample
          ? 'This removes the Sample person. Your real Private people stay the same.'
          : 'From now on their calls are not recorded or stored, only checked for an AI voice on this phone. '
                'Everything already in Memory about them is erased.',
      action: 'Mark as Private',
    );
    if (!ok || !context.mounted) return;
    final actions = ref.read(memoryActionsProvider);
    // Debug can seed Sample people into real Memory. Never gate their numbers.
    if (sample) {
      // A first real call may have arrived while the dialog was open.
      // The same id in the other store can belong to someone else.
      if (preview != ref.read(usingSampleProvider)) return;
      final endAsk = _endAskAboutLater(ref, p.id);
      await actions.runAsync((r) => r.deletePerson(p.id));
      if (!preview) GuardService.privacyChanged();
      endAsk();
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            preview
                ? 'Sample person removed from the preview. Your real Private people are unchanged.'
                : 'Sample person removed. Your real Private people are unchanged.',
          ),
        ),
      );
      context.pop();
      return;
    }
    final profile = ref.read(profileProvider.notifier);
    final keys = ref.read(profileProvider).privateKeys;
    final api = ref.read(platformApiProvider);
    var erased = const <int>[];
    if (p.contactLookupKey != null) {
      // Every number of the Saved contact is gated, not only the ones
      // Memory has seen, and anyone else in Memory on those numbers is erased too.
      final contact = await _savedContact(api, p);
      erased = await profile.setPrivateKeys({...keys, p.contactLookupKey!}.toList(), contacts: [contact]);
    }
    // On the real store even if the step above emptied it (the screens then
    // switch to the sample, which must not be touched). Erased already: a no-op.
    await actions.runRealAsync((r) => r.markPrivate(p.id));
    GuardService.privacyChanged();
    if (!context.mounted) return;
    for (final id in {p.id, ...erased}) {
      _endAskAbout(ref, id);
    }
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Marked as Private. Their calls stay out of Memory.')));
    context.pop();
  }

  /// The phone's Saved contact for [p], with every number it has. Falls back
  /// to the numbers Memory knows when Contacts can't be read.
  Future<SavedContactInfo> _savedContact(PlatformApi api, PersonRow p) async {
    var numbers = <String>{...p.numbers};
    var name = p.name;
    try {
      for (final c in await api.savedContacts()) {
        if (c.lookupKey == p.contactLookupKey) {
          numbers = {...numbers, ...c.numbersE164};
          name = c.displayName;
          break;
        }
      }
    } on Object {
      // Memory's numbers still gate the calls already seen.
    }
    return SavedContactInfo(lookupKey: p.contactLookupKey!, displayName: name, numbersE164: numbers.toList());
  }
}

/// An Ask session about a Person who was just deleted or marked Private ends
/// with them (the core also drops their earlier answers from any session and
/// deletes their saved Ask turns; the Ask screen then drops those turns).
void _endAskAbout(WidgetRef ref, int personId) {
  if (ref.read(askPersonProvider) == personId) ref.read(askControllerProvider.notifier).newConversation();
}

/// [_endAskAbout] with the providers read now, for after an await, when
/// this page (and its [WidgetRef]) may already be gone.
void Function() _endAskAboutLater(WidgetRef ref, int personId) {
  final bound = ref.read(askPersonProvider) == personId;
  if (!bound) return () {};
  final ask = ref.read(askControllerProvider.notifier);
  return ask.newConversation;
}

/// Whether the Edit Person dialog may save: something changed, and the name
/// is not being cleared from a Person who has one.
@visibleForTesting
bool canSavePersonEdit(PersonRow p, String name, String role) {
  final n = name.trim();
  final r = role.trim();
  final nameChanged = n.isNotEmpty && n != (p.displayName ?? '');
  final roleChanged = r != (p.role ?? '');
  if (n.isEmpty && (p.displayName ?? '').isNotEmpty) return false;
  return nameChanged || roleChanged;
}

/// The Person page: its header already shows the name, so the app bar shows
/// it only once that header has scrolled under the bar.
class _TitleOnScroll extends StatefulWidget {
  const _TitleOnScroll({required this.title, required this.actions, required this.children});
  final String title;
  final List<Widget> actions;
  final List<Widget> children;

  @override
  State<_TitleOnScroll> createState() => _TitleOnScrollState();
}

class _TitleOnScrollState extends State<_TitleOnScroll> {
  final _under = ValueNotifier(false);

  @override
  void dispose() {
    _under.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return Scaffold(
      appBar: AppBar(
        title: ValueListenableBuilder<bool>(
          valueListenable: _under,
          // Hidden from TalkBack too while it is hidden on screen, so the name
          // is read once, from the page header.
          builder: (_, under, child) => ExcludeSemantics(
            excluding: !under,
            child: AnimatedOpacity(
              opacity: under ? 1 : 0,
              duration: still ? Duration.zero : Motion.quick,
              child: child,
            ),
          ),
          child: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        actions: widget.actions,
      ),
      body: PixelField(child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) {
          if (n.depth == 0) _under.value = n.metrics.pixels > 36;
          return false;
        },
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 40), children: widget.children),
      )),
    );
  }
}

/// "Kept 4 of the last 5 dates": a plain count of what the User marked, never
/// a score or a colour.
class _WordRecordLine extends StatelessWidget {
  const _WordRecordLine({required this.record});
  final WordRecord record;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Semantics(
      container: true,
      child: Padding(
        key: const Key('wordRecord'),
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(record.line, style: t.bodyMedium),
            const SizedBox(height: 2),
            Text('Counts only dated Promises to you that you marked done.', style: t.bodySmall),
          ],
        ),
      ),
    );
  }
}
