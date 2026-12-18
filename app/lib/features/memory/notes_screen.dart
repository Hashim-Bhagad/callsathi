import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart' show InfoBanner;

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
  const NotesScreen({super.key, this.focusSectionId});

  /// A Note section an Ask answer cited: its Note is scrolled to and marked.
  final int? focusSectionId;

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

  Future<void> _add() async {
    // Read before the dialog: the screen may be gone when it closes.
    final repo = ref.read(realMemoryRepoProvider);
    final actions = ref.read(memoryActionsProvider);
    final draft = await showNoteEditor(context);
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
    final showsSample = notes.any((n) => n.isSample);

    return Scaffold(
      appBar: AppBar(title: const Text('Notes')),
      floatingActionButton: notes.isEmpty
          ? null
          : FloatingActionButton.extended(
              tooltip: 'New Note',
              onPressed: _add,
              icon: const Icon(Icons.add),
              label: const Text('New Note'),
            ),
      body: notes.isEmpty
          ? EmptyState(
              sonar: true,
              icon: Icons.sticky_note_2_outlined,
              title: 'No Notes yet',
              body: 'Notes are part of Memory, so Ask can find them. A Pitch Note can show during calls.',
              action: PrimaryAction(label: 'Write a Note', icon: Icons.add, expand: false, onPressed: _add),
            )
          : ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
              itemCount: notes.length + (showsSample ? 1 : 0),
              itemBuilder: (context, i) {
                if (showsSample && i == 0) {
                  return const Padding(
                    padding: EdgeInsets.only(bottom: 12),
                    child: InfoBanner(
                      icon: Icons.science_outlined,
                      text: 'Notes tagged Sample are examples. Notes you write are saved in your own Memory.',
                    ),
                  );
                }
                final n = notes[i - (showsSample ? 1 : 0)];
                final isFocus = focused(n);
                return Padding(
                  key: isFocus ? _focusKey : ValueKey('note-${n.isSample ? 's' : 'u'}${n.id}'),
                  padding: const EdgeInsets.only(bottom: 10),
                  child: SectionCard(
                    key: isFocus ? const Key('notesFocused') : null,
                    color: isFocus ? Palette.ink2 : null,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Eyebrow(
                                n.kind == 'pitch' ? 'Pitch Note' : 'Note',
                                trailing: isFocus
                                    ? const Tag('Cited in Ask', icon: Icons.format_quote, color: Palette.amber500)
                                    : n.isSample
                                    ? const Tag.sample()
                                    : Text(formatDayMonth(n.updatedAt), style: CsType.of(context).label),
                              ),
                            ),
                            if (!n.isSample)
                              PopupMenuButton<String>(
                                key: ValueKey('noteMenu-${n.id}'),
                                tooltip: 'Note actions',
                                icon: const Icon(Icons.more_vert, size: 20),
                                onSelected: (v) => v == 'edit' ? _edit(n) : _delete(n),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                                ],
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (n.title != null) Text(n.title!, style: t.titleSmall),
                        const SizedBox(height: 4),
                        Text(n.body, style: t.bodyMedium),
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}

/// What the Note editor returns: trimmed text, and the Pitch choice (a new
/// Note only).
typedef NoteDraft = ({String? title, String body, bool pitch});

/// The New Note / Edit Note dialog. It scrolls, so the 8-line body, the title
/// and the Pitch choice stay reachable with the keyboard open or at large
/// text sizes. Returns null on Cancel.
Future<NoteDraft?> showNoteEditor(BuildContext context, {NoteRow? note}) async {
  final title = TextEditingController(text: note?.title ?? '');
  final body = TextEditingController(text: note?.body ?? '');
  var pitch = note?.kind == 'pitch';
  final editing = note != null;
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
                decoration: const InputDecoration(labelText: 'Note', hintText: 'Tiles: 5% off on 50 boxes or more'),
              ),
              if (!editing)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: pitch,
                  onChanged: (v) => setState(() => pitch = v ?? false),
                  title: const Text('Pitch Note'),
                  subtitle: const Text('Shown during calls when it fits'),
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
