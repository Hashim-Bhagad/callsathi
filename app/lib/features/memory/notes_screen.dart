import 'package:callsathi_core/memory.dart' show splitNoteSections;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/overlay/overlay_widgets.dart' show OverlaySurface, PitchSectionInset;
import '../../ui/trust.dart' show InfoBanner;
import '../shell.dart' show SettingsAction;

/// The Notes list: the User's own Notes, always from real Memory, and while
/// Memory has no calls yet, the labelled sample Notes after them.
///
/// Notes are written to real Memory even before the first call (the screens
/// show the sample until then), so a Note or Pitch Note written on day one
/// is kept, and Pitch mode, which reads real Memory, can show it.
final userNotesProvider = Provider<List<NoteRow>>((ref) {
  ref.watch(memoryRevisionProvider);
  final own = ref.watch(realMemoryRepoProvider).notes();
  if (!ref.watch(usingSampleProvider)) return own;
  final sample = MemoryRepo(ref.watch(sampleDatabaseProvider)).notes();
  return [...own, for (final n in sample) n.asSample()];
});

class NotesScreen extends ConsumerStatefulWidget {
  const NotesScreen({super.key, this.focusSectionId, this.asTab = false});

  /// A Note section an Ask answer cited: its Note is scrolled to and marked.
  final int? focusSectionId;

  /// Shown as the Notes tab (with Settings in the app bar, as every tab has),
  /// not pushed over Ask.
  final bool asTab;

  @override
  ConsumerState<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends ConsumerState<NotesScreen> {
  final _scroll = ScrollController();
  final _focusKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.focusSectionId != null) _revealFocus();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The list builds lazily, so a cited Note far down has no context yet:
  /// step down a screen at a time until it is built, then bring it into view.
  /// Stops at the end of the list.
  void _revealFocus([int tries = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _focusKey.currentContext;
      if (ctx != null) {
        final reduce = MediaQuery.disableAnimationsOf(context);
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.1,
          duration: reduce ? Duration.zero : const Duration(milliseconds: 240),
        );
        return;
      }
      if (tries >= 60 || !_scroll.hasClients) return;
      final p = _scroll.position;
      if (p.pixels >= p.maxScrollExtent) return;
      _scroll.jumpTo((p.pixels + p.viewportDimension).clamp(0, p.maxScrollExtent));
      _revealFocus(tries + 1);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _snack(String text, {VoidCallback? undo}) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(text),
          action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
        ),
      );
  }

  Future<void> _add({bool pitch = false}) async {
    // Read before the dialog: the screen may be gone when it closes.
    final repo = ref.read(realMemoryRepoProvider);
    final actions = ref.read(memoryActionsProvider);
    final draft = await showNoteEditor(context, pitch: pitch);
    if (draft == null) return;
    repo.addNote(title: draft.title, body: draft.body, kind: draft.pitch ? 'pitch' : 'general');
    actions.refresh();
    if (mounted) _snack(draft.pitch ? 'Pitch Note saved.' : 'Note saved.');
  }

  Future<void> _edit(NoteRow n) async {
    final repo = ref.read(realMemoryRepoProvider);
    final actions = ref.read(memoryActionsProvider);
    final draft = await showNoteEditor(context, note: n);
    if (draft == null) return;
    repo.updateNote(n.id, title: draft.title, body: draft.body);
    actions.refresh();
    if (mounted) _snack('Note saved.');
  }

  void _delete(NoteRow n) {
    final repo = ref.read(realMemoryRepoProvider);
    final actions = ref.read(memoryActionsProvider);
    repo.deleteNote(n.id);
    actions.refresh();
    // Undo writes it again, still tied to its Person and call (Ask and Pitch
    // mode index it again too).
    _snack(
      n.kind == 'pitch' ? 'Pitch Note deleted.' : 'Note deleted.',
      undo: () {
        repo.addNote(title: n.title, body: n.body, personId: n.personId, callId: n.callId, kind: n.kind);
        actions.refresh();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final notes = ref.watch(userNotesProvider);
    final sample = ref.watch(usingSampleProvider);
    final t = Theme.of(context).textTheme;
    // The cited section belongs to the store Ask read: the sample while
    // Memory has no calls, else the User's own Memory.
    final focusId = widget.focusSectionId == null
        ? null
        : ref.watch(memoryRepoProvider).noteIdForSection(widget.focusSectionId!);
    bool focused(NoteRow n) => n.id == focusId && n.isSample == sample;
    final pitch = [for (final n in notes) if (n.kind == 'pitch') n];
    final other = [for (final n in notes) if (n.kind != 'pitch') n];

    Widget card(NoteRow n) {
      final isFocus = focused(n);
      return Padding(
        key: isFocus ? _focusKey : ValueKey('note-${n.isSample ? 's' : 'u'}${n.id}'),
        padding: const EdgeInsets.only(bottom: Space.md),
        child: _NoteCard(
          note: n,
          focused: isFocus,
          onEdit: () => _edit(n),
          onDelete: () => _delete(n),
        ),
      );
    }

    Widget heading(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(Space.xs, Space.xxl, Space.xs, Space.md),
      child: Semantics(header: true, child: Text(text, style: t.titleMedium)),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notes'),
        actions: widget.asTab ? const [SettingsAction(), SizedBox(width: 4)] : null,
      ),
      floatingActionButton: notes.isEmpty
          ? null
          : Padding(
              // As a tab the page runs under the glass bar, which pads the
              // body but not the system inset the button already clears.
              padding: EdgeInsets.only(
                bottom: widget.asTab
                    ? (MediaQuery.paddingOf(context).bottom - MediaQuery.viewPaddingOf(context).bottom)
                        .clamp(0.0, double.infinity)
                    : 0,
              ),
              child: FloatingActionButton.extended(
                key: const Key('notesNew'),
                onPressed: _add,
                icon: const Icon(Icons.add),
                label: const Text('New Note'),
              ),
            ),
      body: notes.isEmpty
          ? EmptyState(
              sonar: true,
              icon: Icons.sticky_note_2_outlined,
              title: 'Write your pitch',
              body:
                  'Put your rates, offers and answers here. With Pitch mode on, the part that fits shows on your screen during a call. Ask can find every Note.',
              action: PrimaryAction(
                label: 'New Pitch Note',
                icon: Icons.add,
                expand: false,
                onPressed: () => _add(pitch: true),
              ),
            )
          : ListView(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, 112),
              children: [
                const _PitchModeCard(),
                if (notes.any((n) => n.isSample)) ...[
                  const SizedBox(height: Space.md),
                  const InfoBanner(
                    icon: Icons.science_outlined,
                    text: 'Notes tagged Sample are examples. Notes you write are saved in your own Memory.',
                  ),
                ],
                heading('Pitch Notes'),
                if (pitch.isEmpty)
                  SectionCard(
                    key: const Key('notesNoPitch'),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'No Pitch Notes yet. Write your rates and offers so they can show during a call.',
                          style: t.bodyMedium,
                        ),
                        const SizedBox(height: Space.sm),
                        TextButton.icon(
                          onPressed: () => _add(pitch: true),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('New Pitch Note'),
                        ),
                      ],
                    ),
                  ),
                for (final n in pitch) card(n),
                if (other.isNotEmpty) ...[
                  heading('Other Notes'),
                  for (final n in other) card(n),
                ],
              ],
            ),
    );
  }
}

/// Pitch mode, right where the Pitch Notes are: one switch, the same setting
/// as in Settings, with the same line about where call audio goes.
class _PitchModeCard extends ConsumerWidget {
  const _PitchModeCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(profileProvider.select((p) => p.pitchMode));
    return Card(
      clipBehavior: Clip.antiAlias,
      child: SwitchListTile(
        key: const Key('notesPitchModeSwitch'),
        value: on,
        contentPadding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: Space.xs),
        secondary: Icon(Icons.record_voice_over_outlined, color: on ? Palette.amber500 : Palette.grey500),
        title: Text(on ? 'Pitch mode is on' : 'Pitch mode is off'),
        subtitle: Text(
          on
              ? 'The part that fits what they say shows during a call. Call audio goes to Sarvam for live text while the call lasts.'
              : 'Turn on to see the part that fits what they say during a call. Call audio then goes to Sarvam for live text while the call lasts.',
        ),
        onChanged: (v) => ref.read(profileProvider.notifier).setPitchMode(v),
      ),
    );
  }
}

/// One Note. A Pitch Note lists its parts one under another, as the call
/// card shows them one at a time, with "See it on a call" to check the cut.
class _NoteCard extends StatelessWidget {
  const _NoteCard({required this.note, required this.focused, required this.onEdit, required this.onDelete});
  final NoteRow note;
  final bool focused;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final n = note;
    final t = Theme.of(context).textTheme;
    final label = CsType.of(context).label;
    final isPitch = n.kind == 'pitch';
    final parts = isPitch ? splitNoteSections(n.body) : const <({String? heading, String body})>[];
    final meta = [
      if (isPitch) '${parts.length} ${parts.length == 1 ? 'part' : 'parts'}',
      if (n.kind == 'chip') 'Saved on a call',
      if (!n.isSample) formatDayMonth(n.updatedAt),
    ].join(' · ');
    return SectionCard(
      key: focused ? const Key('notesFocused') : null,
      color: focused ? Palette.ink2 : null,
      padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.xs, Space.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: Space.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(n.title ?? (isPitch ? 'Pitch Note' : 'Note'), style: t.titleMedium),
                      if (meta.isNotEmpty || n.isSample || focused) ...[
                        const SizedBox(height: Space.xs),
                        Wrap(
                          spacing: Space.sm,
                          runSpacing: Space.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            if (focused) const Tag('Cited in Ask', icon: Icons.format_quote, color: Palette.amber500),
                            if (n.isSample) const Tag.sample(),
                            if (meta.isNotEmpty) Text(meta, style: label),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              if (!n.isSample)
                PopupMenuButton<String>(
                  key: ValueKey('noteMenu-${n.id}'),
                  tooltip: 'Note actions',
                  icon: const Icon(Icons.more_vert, size: 20),
                  onSelected: (v) => v == 'edit' ? onEdit() : onDelete(),
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'edit', child: Text('Edit')),
                    PopupMenuItem(value: 'delete', child: Text('Delete')),
                  ],
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(right: Space.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isPitch) ...[
                  const SizedBox(height: Space.sm),
                  Text(n.body, style: t.bodyMedium),
                ] else ...[
                  for (final (i, p) in parts.indexed) ...[
                    if (i > 0) const Divider(height: Space.xxl),
                    if (i == 0) const SizedBox(height: Space.md),
                    if (p.heading != null && p.heading!.isNotEmpty) ...[
                      Text(p.heading!, style: t.titleSmall),
                      const SizedBox(height: Space.xxs),
                    ],
                    if (p.body.isNotEmpty) Text(p.body, style: t.bodyMedium),
                  ],
                  const SizedBox(height: Space.sm),
                  Transform.translate(
                    // Lines the label up with the text; the button keeps its 48 dp target.
                    offset: const Offset(-Space.md, 0),
                    child: TextButton.icon(
                      key: ValueKey('notePreview-${n.isSample ? 's' : 'u'}${n.id}'),
                      onPressed: () => showPitchPreview(context, n),
                      icon: const Icon(Icons.visibility_outlined, size: 18),
                      label: const Text('See it on a call'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// How each part of a Pitch Note shows on the call card: the same widget the
/// overlay draws, cut to the same 240 characters and three lines.
Future<void> showPitchPreview(BuildContext context, NoteRow note) => showModalBottomSheet<void>(
  context: context,
  // Over the bottom bar, so nothing hides behind it.
  useRootNavigator: true,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (ctx) {
    final t = Theme.of(ctx).textTheme;
    final parts = splitNoteSections(note.body);
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (ctx, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.xxl),
        children: [
          Semantics(header: true, child: Text('On a call', style: t.titleLarge)),
          const SizedBox(height: Space.sm),
          Text(
            'When they say something that fits, one part shows on your screen like this. Only 3 lines fit, so put the key words first.',
            style: t.bodyMedium?.copyWith(color: Palette.grey500),
          ),
          const SizedBox(height: Space.lg),
          for (final p in parts) ...[
            OverlaySurface(
              padding: const EdgeInsets.all(Space.md),
              child: PitchSectionInset(
                heading: (p.heading != null && p.heading!.isNotEmpty) ? p.heading : note.title,
                body: p.body.isEmpty ? null : PitchSectionInset.excerpt(p.body),
              ),
            ),
            const SizedBox(height: Space.md),
          ],
        ],
      ),
    );
  },
);

/// What the Note editor returns: trimmed text, and the Pitch choice (a new
/// Note only).
typedef NoteDraft = ({String? title, String body, bool pitch});

/// The New Note / Edit Note dialog. It scrolls, so the 8-line body, the title
/// and the Pitch choice stay reachable with the keyboard open or at large
/// text sizes. Returns null on Cancel.
Future<NoteDraft?> showNoteEditor(BuildContext context, {NoteRow? note, bool pitch = false}) async {
  final title = TextEditingController(text: note?.title ?? '');
  final body = TextEditingController(text: note?.body ?? '');
  final editing = note != null;
  if (editing) pitch = note.kind == 'pitch';
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => DisposeWith(
      controllers: [title, body],
      child: StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          scrollable: true,
          title: Text(editing ? 'Edit Note' : 'New Note'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: title,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Title (optional)'),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('noteBody'),
                controller: body,
                autofocus: !editing,
                minLines: 3,
                maxLines: 8,
                textCapitalization: TextCapitalization.sentences,
                decoration: InputDecoration(
                  labelText: 'Note',
                  hintText: 'Tiles: 5% off on 50 boxes or more',
                  // The parts are what the call card shows, one at a time.
                  helperText: pitch ? 'Start a line with # to name a part, like # Rates. One part shows at a time on a call.' : null,
                  helperMaxLines: 3,
                ),
              ),
              if (!editing)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: pitch,
                  onChanged: (v) => setState(() => pitch = v ?? false),
                  title: const Text('Pitch Note'),
                  subtitle: const Text('Shows during a call when it fits what they say'),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ListenableBuilder(
              listenable: body,
              builder: (_, _) => CommitBurst(
                child: TextButton(
                  onPressed: body.text.trim().isEmpty ? null : () => Navigator.pop(ctx, true),
                  child: const Text('Save'),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (ok != true || body.text.trim().isEmpty) return null;
  final t = title.text.trim();
  return (title: t.isEmpty ? null : t, body: body.text.trim(), pitch: pitch);
}
