import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';

class NotesScreen extends ConsumerWidget {
  const NotesScreen({super.key, this.focusSectionId});

  /// A Note section an Ask answer cited: its Note is scrolled to and marked.
  final int? focusSectionId;

  Future<void> _add(BuildContext context, WidgetRef ref) async {
    final title = TextEditingController();
    final body = TextEditingController();
    var pitch = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [title, body],
        child: StatefulBuilder(
          builder: (ctx, setState) => AlertDialog(
            title: const Text('New Note'),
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
                  controller: body,
                  autofocus: true,
                  minLines: 3,
                  maxLines: 8,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Note', hintText: 'Tiles: 5% off on 50 boxes or more'),
                ),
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
                builder: (_, _) => TextButton(
                  onPressed: body.text.trim().isEmpty ? null : () => Navigator.pop(ctx, true),
                  child: const Text('Save'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (ok == true && body.text.trim().isNotEmpty) {
      ref
          .read(memoryActionsProvider)
          .run(
            (r) => r.addNote(
              title: title.text.trim().isEmpty ? null : title.text.trim(),
              body: body.text.trim(),
              kind: pitch ? 'pitch' : 'general',
            ),
          );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notes = ref.watch(notesProvider);
    final t = Theme.of(context).textTheme;
    final focusId = focusSectionId == null ? null : ref.watch(memoryRepoProvider).noteIdForSection(focusSectionId!);
    return Scaffold(
      appBar: AppBar(title: const Text('Notes')),
      floatingActionButton: notes.isEmpty
          ? null
          : FloatingActionButton.extended(
              tooltip: 'New Note',
              onPressed: () => _add(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('New Note'),
            ),
      body: notes.isEmpty
          ? EmptyState(
              icon: Icons.sticky_note_2_outlined,
              title: 'No Notes yet',
              body: 'Notes are part of Memory, so Ask can find them. A Pitch Note can show during calls.',
              action: PrimaryAction(
                label: 'Write a Note',
                icon: Icons.add,
                expand: false,
                onPressed: () => _add(context, ref),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
              children: [
                for (final n in notes)
                  _ScrollIntoViewOnce(
                    enabled: n.id == focusId,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: SectionCard(
                        key: n.id == focusId ? const Key('notesFocused') : null,
                        color: n.id == focusId ? Palette.ink2 : null,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Eyebrow(
                              n.kind == 'pitch' ? 'Pitch Note' : 'Note',
                              trailing: n.id == focusId
                                  ? const Tag('Cited in Ask', icon: Icons.format_quote, color: Palette.amber500)
                                  : Text(formatDayMonth(n.updatedAt), style: CsType.of(context).label),
                            ),
                            const SizedBox(height: 6),
                            if (n.title != null) Text(n.title!, style: t.titleSmall),
                            const SizedBox(height: 4),
                            Text(n.body, style: t.bodyMedium),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Scrolls its child into view after the first frame, once.
class _ScrollIntoViewOnce extends StatefulWidget {
  const _ScrollIntoViewOnce({required this.enabled, required this.child});
  final bool enabled;
  final Widget child;

  @override
  State<_ScrollIntoViewOnce> createState() => _ScrollIntoViewOnceState();
}

class _ScrollIntoViewOnceState extends State<_ScrollIntoViewOnce> {
  @override
  void initState() {
    super.initState();
    if (!widget.enabled) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final reduce = MediaQuery.disableAnimationsOf(context);
      Scrollable.ensureVisible(
        context,
        alignment: 0.1,
        duration: reduce ? Duration.zero : const Duration(milliseconds: 240),
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
