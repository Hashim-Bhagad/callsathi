/// The in-call research hand-off: core's live [ResearchSuggestion] (Guard
/// isolate, `package:callsathi_core/brain.dart`) reaching the app's research
/// form and confirm sheet. The one mapping between the two types is
/// [prefillFromSuggestion]; everything else here calls it.
///
/// A suggestion reaches the app engine two ways:
/// - `researchSuggestion`: detected on a live call. It waits in memory
///   ([researchInboxProvider]) as "Look this up?" on Home. Replays never do.
/// - `researchOpen`: the User tapped "Look this up" on the overlay. The Guard
///   also launches [researchOpenLink], which carries the same typed fields,
///   so a cold start opens the same sheet. [ResearchHandoff] opens it once.
///
/// Nothing here searches. The sheet only opens; "Search web" is the User's.
library;

import 'package:callsathi_core/brain.dart' show ResearchSuggestion;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/providers.dart' show memoryRevisionProvider;
import '../guard/guard_protocol.dart' show GuardMsg;
import '../theme/tokens.dart';
import '../ui/format.dart' show formatDueDay;
import 'contract.dart';
import 'research_action.dart';
import 'research_screen.dart';

// ------------------------------------------------------------------ mapping

final _mmSize = RegExp(r'(?<![\d.])\d{1,3}(?:\.\d+)?\s?mm\b', caseSensitive: false);
final _steel = RegExp(r'\b(?:tmt|steel|sariya|saria|rebar|fe\s?\d{3}d?)\b', caseSensitive: false);
final _produce = RegExp(
  r'\b(?:onion|pyaz|pyaaz|tomato|tamatar|potato|aloo|wheat|gehun|rice|chawal|soybean|soyabean|cotton|kapas|chana|dal|mandi)\b',
  caseSensitive: false,
);

/// Core's suggestion as the form's prefill. Core's `location` is the city,
/// a size said with the grade ("10 mm Fe500") goes to its own slot, and
/// core carries no words, so none are shown. Fields stay as typed and
/// validated by core; the form and Worker check them again.
ResearchPrefill prefillFromSuggestion(ResearchSuggestion s) {
  final said = s.grade?.trim() ?? '';
  final size = _mmSize.firstMatch(said)?.group(0)?.replaceAll(RegExp(r'\s*mm$', caseSensitive: false), ' mm');
  final grade = said.replaceFirst(_mmSize, '').replaceAll(RegExp(r'\s+'), ' ').trim();
  final about = '${s.item ?? ''} $said';
  return ResearchPrefill(
    item: s.item,
    size: size,
    grade: grade.isEmpty ? null : grade,
    unit: s.unit,
    city: s.location,
    category: _steel.hasMatch(about)
        ? ResearchCategory.steel
        : _produce.hasMatch(about)
        ? ResearchCategory.produce
        : ResearchCategory.material,
    replay: s.replay,
  );
}

// ------------------------------------------------------------------ link

final _id = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// `/research?open=<id>&item=TMT&grade=10+mm+Fe500&city=Pune&unit=kg`: what
/// the Guard launches for "Look this up". Typed public fields only.
String researchOpenLink(ResearchSuggestion s) => Uri(
  path: researchRoute,
  queryParameters: {
    'open': s.id,
    'item': ?s.item,
    'grade': ?s.grade,
    'city': ?s.location,
    'unit': ?s.unit,
    if (s.replay) 'replay': '1',
  },
).toString();

/// The suggestion a [researchOpenLink] carries, checked again with core's
/// rules (it came through an Intent). Null for a plain `/research` or a bad
/// link.
ResearchSuggestion? suggestionFromLink(Uri uri) {
  if (uri.path != researchRoute) return null;
  final q = uri.queryParameters;
  final id = q['open'];
  if (id == null || !_id.hasMatch(id)) return null;
  return ResearchSuggestion.fromJson({
    'v': ResearchSuggestion.version,
    'id': id,
    'seq': 0,
    'call': '',
    'kind': 'price',
    'at': 0,
    'initiator': 'unknown',
    'item': q['item'],
    'grade': q['grade'],
    'location': q['city'],
    'unit': q['unit'],
    'replay': q['replay'] == '1',
  });
}

/// The deep-link form of a research location: `/research`, or a checked
/// [researchOpenLink]. Null when it is not a research link.
String? researchLocation(Uri uri) {
  if (uri.path != researchRoute) return null;
  final s = suggestionFromLink(uri);
  return s == null ? researchRoute : researchOpenLink(s);
}

// ------------------------------------------------------------------ app engine

/// Suggestions from calls this session, newest first, for Today. In memory
/// only; replays never enter, and one goes once it is reviewed.
class ResearchInbox extends Notifier<List<ResearchSuggestion>> {
  static const max = 3;

  @override
  List<ResearchSuggestion> build() => const [];

  void add(ResearchSuggestion s) {
    if (s.replay || s.item == null) return;
    final same = state.where((o) => o.id != s.id && o.query != s.query);
    state = [s, ...same].take(max).toList();
  }

  void remove(String id) => state = [
    for (final s in state)
      if (s.id != id) s,
  ];
}

final researchInboxProvider = NotifierProvider<ResearchInbox, List<ResearchSuggestion>>(ResearchInbox.new);

/// Opens each "Look this up" once, whichever of the Guard's message and its
/// launch link arrives first.
class ResearchHandoff {
  ResearchHandoff(this._ref);
  final Ref _ref;
  final _routed = <String>{};
  final _shown = <String>{};

  /// A Guard -> app message. Returns the location to open for `researchOpen`
  /// (once per suggestion), null otherwise.
  String? onGuardMessage(Map<String, Object?> msg) {
    final type = msg[GuardMsg.type];
    if (type != ResearchSuggestion.messageType && type != ResearchSuggestion.openMessageType) return null;
    final s = ResearchSuggestion.fromJson(msg['suggestion']);
    if (s == null) return null;
    if (type == ResearchSuggestion.messageType) {
      _ref.read(researchInboxProvider.notifier).add(s);
      return null;
    }
    return researchOpenLink(s);
  }

  /// Whether to navigate to [location]. A research link opens once; every
  /// other location always does.
  bool route(String location) {
    final s = suggestionFromLink(Uri.parse(location));
    return s == null || _routed.add(s.id);
  }

  /// Whether the sheet for [id] still has to open (true once).
  bool show(String id) {
    _routed.add(id);
    _ref.read(researchInboxProvider.notifier).remove(id);
    return _shown.add(id);
  }
}

final researchHandoffProvider = Provider<ResearchHandoff>(ResearchHandoff.new);

/// The `/research` route: Research, and for a [researchOpenLink] the confirm
/// sheet (or the form when details are missing) over it, once.
class ResearchLinkScreen extends ConsumerStatefulWidget {
  const ResearchLinkScreen({super.key, required this.uri});
  final Uri uri;

  @override
  ConsumerState<ResearchLinkScreen> createState() => _ResearchLinkScreenState();
}

class _ResearchLinkScreenState extends ConsumerState<ResearchLinkScreen> {
  @override
  void initState() {
    super.initState();
    final s = suggestionFromLink(widget.uri);
    if (s == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !ref.read(researchHandoffProvider).show(s.id)) return;
      reviewSuggestion(context, prefillFromSuggestion(s), showResult: false);
    });
  }

  @override
  Widget build(BuildContext context) => const ResearchScreen();
}

/// Today's "Look this up?" rows: suggestions from calls this session.
class ResearchSuggestionsList extends ConsumerWidget {
  const ResearchSuggestionsList({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Goes up when the app is opened again, maybe on a later day.
    ref.watch(memoryRevisionProvider);
    final list = ref.watch(researchInboxProvider);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final s in list)
          ListTile(
            key: Key('researchSuggestion-${s.id}'),
            contentPadding: const EdgeInsets.only(left: 56, right: 8),
            title: Text([s.item, s.grade, s.location].nonNulls.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('Said on a call ${formatDueDay(s.detectedAtMs)}', style: const TextStyle(color: Palette.grey500)),
            trailing: TextButton(
              onPressed: () {
                ref.read(researchHandoffProvider).show(s.id);
                reviewSuggestion(context, prefillFromSuggestion(s));
              },
              child: const Text('Look this up?'),
            ),
          ),
      ],
    );
  }
}
