/// Entry points other screens insert: Home's Research row, Ask's Research
/// action beside the composer, and the live suggestion's "Look this up?".
/// They all open the same form or confirm sheet; none of them searches.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'confirm_sheet.dart';
import 'contract.dart';
import 'providers.dart';
import 'query.dart';
import 'research_form.dart';
import 'research_screen.dart';
import 'store.dart';

/// go_router location of [ResearchScreen] (deep links, notifications).
const researchRoute = '/research';

/// Opens Research: the current search and its result.
Future<void> openResearch(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute<void>(builder: (_) => const ResearchScreen()));

/// Opens the one shared form, optionally prefilled.
Future<void> openResearchForm(BuildContext context, {ResearchFields? initial, String? words, bool replay = false}) =>
    Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        builder: (_) => ResearchFormScreen(initial: initial, words: words, replay: replay),
      ),
    );

/// The route callback for a suggestion from a Call: the confirm sheet when
/// the fields are complete, the form when the item, unit or city is missing.
/// Nothing is searched until the User taps "Search web". [showResult] off
/// when Research is already the screen underneath.
Future<void> reviewSuggestion(BuildContext context, ResearchPrefill suggestion, {bool showResult = true}) async {
  final fields = suggestion.toFields();
  final words = suggestion.words, replay = suggestion.replay;
  if (!ResearchQueries.check(fields).ok) {
    return openResearchForm(context, initial: fields, words: words, replay: replay);
  }
  final outcome = await showResearchConfirmSheet(context, fields, words: words, replay: replay);
  if (!context.mounted) return;
  switch (outcome) {
    case Approved():
      if (showResult) await openResearch(context);
    case EditRequested(:final fields):
      await openResearchForm(context, initial: fields, words: words, replay: replay);
    case Dismissed():
      break;
  }
}

/// One line for all the stored searches, under "Research" on Home. A search
/// that stopped for good is never a result.
String researchSummary(List<ResearchJob> jobs) {
  if (jobs.isEmpty) return 'Check a public rate before you reply';
  if (jobs.any((j) => j.state == ResearchJobState.ready)) return 'Result ready';
  return jobs.any((j) => j.active) ? 'Searching' : 'Search did not finish';
}

/// One widget for every host.
///
/// - `ResearchAction()` an icon button (an app bar or beside Ask's composer).
/// - `ResearchAction.row()` Home's row: "Research", how many searches are
///   stored, and a plus that opens the form.
/// - `ResearchAction.suggestion(s)` "Look this up?" for a live suggestion.
class ResearchAction extends ConsumerWidget {
  const ResearchAction({super.key}) : _kind = _Kind.icon, suggestion = null;
  const ResearchAction.row({super.key}) : _kind = _Kind.row, suggestion = null;
  const ResearchAction.suggestion(ResearchPrefill this.suggestion, {super.key}) : _kind = _Kind.suggestion;

  final _Kind _kind;
  final ResearchPrefill? suggestion;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (_kind) {
      case _Kind.icon:
        return IconButton(
          tooltip: 'Check a rate',
          icon: const Icon(Icons.travel_explore),
          onPressed: () => openResearch(context),
        );
      case _Kind.suggestion:
        return TextButton.icon(
          icon: const Icon(Icons.travel_explore, size: 18),
          label: const Text('Look this up?'),
          onPressed: () => reviewSuggestion(context, suggestion!),
        );
      case _Kind.row:
        final jobs = ref.watch(researchJobsProvider).value ?? const [];
        return ListTile(
          leading: const Icon(Icons.travel_explore, color: Palette.grey500),
          title: const Text('Research'),
          subtitle: Text(researchSummary(jobs)),
          onTap: () => openResearch(context),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (jobs.isNotEmpty) Text('${jobs.length}'),
              IconButton(
                tooltip: 'New search',
                icon: const Icon(Icons.add),
                onPressed: () => openResearchForm(context),
              ),
            ],
          ),
        );
    }
  }
}

enum _Kind { icon, row, suggestion }
