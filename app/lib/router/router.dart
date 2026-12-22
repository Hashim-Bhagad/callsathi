import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../data/providers.dart';
import '../data/quote_compare.dart' show parseCallIds;
import '../features/calls/call_back_screen.dart';
import '../features/calls/call_detail_screen.dart';
import '../features/calls/calls_screen.dart';
import '../features/calls/compare_quotes_screen.dart';
import '../features/calls/topic_screen.dart';
import '../features/debug/debug_screen.dart';
import '../features/inquiries/inquiries_screen.dart';
import '../features/today/today_screen.dart';
import '../features/memory/ask_history_screen.dart';
import '../features/memory/ask_screen.dart';
import '../features/memory/notes_screen.dart';
import '../features/memory/people_screen.dart';
import '../features/memory/person_screen.dart';
import '../features/onboarding/onboarding_screen.dart';
import '../features/promises/promises_screen.dart';
import '../features/settings/on_phone_ai_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/settings/voice_models_screen.dart';
import '../features/shell.dart';
import '../features/slack/slack_screen.dart';
import '../research/research_action.dart' show researchRoute;
import '../research/handoff.dart' show ResearchLinkScreen;
import '../ui/common.dart';

abstract final class Routes {
  static const onboarding = '/onboarding';
  static const calls = '/calls';
  static String call(int id, {int? atMs}) => atMs == null ? '/calls/$id' : '/calls/$id?t=$atMs';
  static const inquiries = '/calls/inquiries';

  /// Today: the People to call back today.
  static const today = '/calls/today';
  /// The quote comparison of 2 to 5 calls.
  static String compareQuotes(List<int> callIds) => '/calls/compare?ids=${callIds.join(',')}';

  /// One topic: calls about the same thing, across People.
  static String topic(String key) => '/calls/topic/${Uri.encodeComponent(key)}';

  /// Pick the calls to compare, [withCall] already picked.
  static String pickQuotes({int? withCall}) => withCall == null ? '/calls/compare/pick' : '/calls/compare/pick?with=$withCall';
  static const memory = '/memory';
  static const people = '/memory/people';
  static String person(int id) => '/memory/people/$id';
  /// The Notes tab: Pitch Notes, Pitch mode and other Notes.
  static const notes = '/notes';

  /// A Note section an Ask answer cited, opened over Ask so Back returns to
  /// the answer. `/memory/notes` alone (older links) opens the same list.
  static String noteSection(int sectionId) => '/memory/notes?section=$sectionId';
  static const askHistory = '/memory/history';
  static String askConversation(String id) => '/memory/history/${Uri.encodeComponent(id)}';
  static const promises = '/promises';

  /// Promises on one side ("You owe" or "Owed to you"), with [promiseId]'s
  /// row pointed out (the home-screen widget's rows and counts).
  static String promisesSide({required bool youOwe, int? promiseId}) =>
      '/promises?side=${youOwe ? 'owe' : 'owed'}${promiseId == null ? '' : '&promise=$promiseId'}';
  static const settings = '/settings';
  static const onPhoneAi = '/settings/on-phone-ai';
  static const slack = '/settings/slack';

  static const voiceModels = '/settings/on-phone-ai/voice-models';

  /// The Voice models screen with [modelId]'s card first and open.
  static String voiceModel(String modelId) => '$voiceModels?model=${Uri.encodeQueryComponent(modelId)}';
  static const debug = '/debug';

  /// The contact picker, then the dialer, after a call-back warning.
  static const callBack = '/call-back';
}

final _rootKey = GlobalKey<NavigatorState>(debugLabel: 'root');

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    navigatorKey: _rootKey,
    initialLocation: Routes.calls,
    // A link to a page that isn't here (an old widget or notification link).
    errorBuilder: (context, state) => const _NotFound(),
    redirect: (context, state) {
      // Read, not watch: the router must survive onboarding finishing.
      final onboarded = ref.read(profileProvider).onboarded;
      final atOnboarding = state.matchedLocation == Routes.onboarding;
      if (!onboarded && !atOnboarding) return Routes.onboarding;
      if (onboarded && atOnboarding) return Routes.calls;
      return null;
    },
    routes: [
      GoRoute(path: Routes.onboarding, builder: (_, _) => const OnboardingScreen()),
      StatefulShellRoute.indexedStack(
        builder: (context, state, shell) => AppShell(shell: shell),
        branches: [
          StatefulShellBranch(routes: [
            GoRoute(
              path: Routes.calls,
              builder: (_, _) => const CallsScreen(),
              routes: [
                // Before ':id', which would read "inquiries" as a bad call id.
                GoRoute(path: 'inquiries', parentNavigatorKey: _rootKey, builder: (_, _) => const InquiriesScreen()),
                GoRoute(path: 'today', parentNavigatorKey: _rootKey, builder: (_, _) => const TodayScreen()),
                GoRoute(
                  path: 'compare',
                  parentNavigatorKey: _rootKey,
                  builder: (_, s) => CompareQuotesScreen(callIds: parseCallIds(s.uri.queryParameters['ids'])),
                  routes: [
                    GoRoute(
                      path: 'pick',
                      parentNavigatorKey: _rootKey,
                      builder: (_, s) => PickQuotesScreen(withCallId: int.tryParse(s.uri.queryParameters['with'] ?? '')),
                    ),
                  ],
                ),
                GoRoute(
                  path: 'topic/:key',
                  parentNavigatorKey: _rootKey,
                  builder: (_, s) => TopicScreen(topicKey: s.pathParameters['key']!),
                ),
                GoRoute(
                  path: ':id',
                  parentNavigatorKey: _rootKey,
                  builder: (_, s) => CallDetailScreen(
                    // A bad id shows the "no longer in Memory" state instead of crashing.
                    callId: int.tryParse(s.pathParameters['id']!) ?? -1,
                    // `t` plays from that moment; `at` only shows it.
                    seekToMs: int.tryParse(s.uri.queryParameters['t'] ?? s.uri.queryParameters['at'] ?? ''),
                    autoplay: s.uri.queryParameters.containsKey('t'),
                  ),
                ),
              ],
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: Routes.memory,
              builder: (_, state) => AskScreen(personId: int.tryParse(state.uri.queryParameters['person'] ?? '')),
              routes: [
                GoRoute(
                  path: 'people',
                  parentNavigatorKey: _rootKey,
                  builder: (_, _) => const PeopleScreen(),
                  routes: [
                    GoRoute(
                      path: ':id',
                      parentNavigatorKey: _rootKey,
                      builder: (_, s) => PersonScreen(personId: int.tryParse(s.pathParameters['id']!) ?? -1),
                    ),
                  ],
                ),
                GoRoute(
                  path: 'history',
                  parentNavigatorKey: _rootKey,
                  builder: (_, _) => const AskHistoryScreen(),
                  routes: [
                    GoRoute(
                      path: ':id',
                      parentNavigatorKey: _rootKey,
                      builder: (_, s) => AskConversationScreen(conversationId: s.pathParameters['id']!),
                    ),
                  ],
                ),
                GoRoute(
                  path: 'notes',
                  parentNavigatorKey: _rootKey,
                  builder: (_, s) => NotesScreen(focusSectionId: int.tryParse(s.uri.queryParameters['section'] ?? '')),
                ),
              ],
            ),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(path: Routes.notes, builder: (_, _) => const NotesScreen(asTab: true)),
          ]),
          StatefulShellBranch(routes: [
            GoRoute(
              path: Routes.promises,
              builder: (_, s) => PromisesScreen(
                // A new link (a widget tap) starts the screen on its side again.
                key: ValueKey('promises?${s.uri.query}'),
                showOwedToYou: s.uri.queryParameters['side'] == 'owed',
                focusPromiseId: int.tryParse(s.uri.queryParameters['promise'] ?? ''),
              ),
            ),
          ]),
        ],
      ),
      GoRoute(
        path: Routes.settings,
        builder: (_, _) => const SettingsScreen(),
        routes: [
          GoRoute(path: 'slack', builder: (_, _) => const SlackScreen()),
          GoRoute(
            path: 'on-phone-ai',
            builder: (_, _) => const OnPhoneAiScreen(),
            routes: [
              GoRoute(
                path: 'voice-models',
                builder: (_, state) => VoiceModelsScreen(focusId: state.uri.queryParameters['model']),
              ),
            ],
          ),
        ],
      ),
      GoRoute(path: Routes.debug, builder: (_, _) => const DebugScreen()),
      GoRoute(path: Routes.callBack, builder: (_, _) => const CallBackScreen()),
      // A "Look this up" link opens the confirm sheet over Research.
      GoRoute(path: researchRoute, builder: (_, state) => ResearchLinkScreen(uri: state.uri)),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});

class _NotFound extends StatelessWidget {
  const _NotFound();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Icons.link_off,
          title: "This page isn't here",
          body: 'The link may be from an older version of CallSathi.',
          action: TextButton(onPressed: () => context.go(Routes.calls), child: const Text('Go to Calls')),
        ),
      );
}
