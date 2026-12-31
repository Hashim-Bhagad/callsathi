/// The Overview of a Person: up to five short lines from calls and WhatsApp.
/// Each opens where it came from, and the User's own words win.
library;

import 'dart:async';

import 'package:callsathi_core/chat.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../platform/build_variant.dart';
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../whatsapp/whatsapp_service.dart';
import '../chats/chat_cards.dart' show sourceIcon;

class OverviewSection extends ConsumerStatefulWidget {
  const OverviewSection({super.key, required this.personId});
  final int personId;

  @override
  ConsumerState<OverviewSection> createState() => _OverviewSectionState();
}

class _OverviewSectionState extends ConsumerState<OverviewSection> {
  @override
  void initState() {
    super.initState();
    // Their page opened: what they wrote is read now, not at the next group.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ref.read(usingSampleProvider) || ref.read(buildVariantProvider).isDownload) return;
      unawaited(ref.read(whatsAppProvider.notifier).check(personId: widget.personId));
    });
  }

  @override
  Widget build(BuildContext context) {
    final lines = ref.watch(overviewProvider(widget.personId));
    final writing = ref.watch(whatsAppProvider.select((s) => s.checking && s.readingPerson == widget.personId));
    if (lines.isEmpty && !writing) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionTitle('Overview', action: writing ? const BusyMark(semanticsLabel: 'Updating the Overview') : null),
        if (lines.isEmpty)
          Text('Writing it from your calls and messages.', style: Theme.of(context).textTheme.bodySmall)
        else
          Card(
            key: const Key('overview'),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final (i, l) in lines.indexed) ...[if (i > 0) const Divider(), _Line(key: ValueKey('overview-${l.id}'), line: l)],
              ],
            ),
          ),
      ],
    );
  }
}

class _Line extends ConsumerWidget {
  const _Line({super.key, required this.line});
  final OverviewLine line;

  void _openSource(BuildContext context) {
    if (line.callId case final id?) {
      context.push(Routes.call(id));
      return;
    }
    if (line.app == null || line.sourceAtMs == null) return;
    final t = Theme.of(context).textTheme;
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (_) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(line.text, style: t.titleMedium),
            const SizedBox(height: 12),
            Text('${line.app!.label}, ${formatWhen(line.sourceAtMs!)}', style: t.bodySmall),
            const SizedBox(height: 4),
            Text(
              line.sourceQuote == null || line.sourceQuote!.isEmpty ? 'Message deleted' : '"${line.sourceQuote}"',
              style: t.bodyMedium,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    final whatsApp = ref.read(whatsAppProvider.notifier);
    final text = TextEditingController(text: line.text);
    final said = await showDialog<String>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [text],
        child: AlertDialog(
          title: const Text('Edit this line'),
          content: TextField(
            key: const Key('overviewEdit'),
            controller: text,
            autofocus: true,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(helperText: 'Your words stay until you change them.'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, text.text), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (said == null || said.trim().isEmpty || said.trim() == line.text) return;
    whatsApp.editLine(line, said);
  }

  void _remove(BuildContext context, WidgetRef ref) {
    final whatsApp = ref.read(whatsAppProvider.notifier);
    final removedId = whatsApp.removeLine(line);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('Removed. CallSathi will not say it again.'),
          action: removedId == null ? null : SnackBarAction(label: 'Undo', onPressed: () => whatsApp.undoRemoveLine(removedId)),
        ),
      );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final hasSource = line.callId != null || (line.app != null && line.sourceAtMs != null);
    return InkWell(
      onTap: hasSource ? () => _openSource(context) : null,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, 0, Space.xs),
        child: Row(
          children: [
            Icon(
              hasSource ? sourceIcon(line.callId != null ? null : line.app) : Icons.edit_outlined,
              size: 16,
              color: Palette.grey500,
              semanticLabel: line.callId != null ? 'From a call' : line.app == null ? null : 'From ${line.app!.label}',
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(line.text, style: t.bodyMedium),
                  if (line.byUser) Text('Edited by you', style: t.bodySmall),
                ],
              ),
            ),
            PopupMenuButton<String>(
              tooltip: 'Edit or remove this line',
              iconSize: 18,
              onSelected: (v) => v == 'edit' ? _edit(context, ref) : _remove(context, ref),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('Edit')),
                PopupMenuItem(value: 'remove', child: Text('Remove')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
