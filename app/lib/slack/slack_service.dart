/// Slack in the app: the sign-in, the Keystore token store, and one place
/// that builds a check for the app and for the background job.
library;

import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart' show MemoryStore, PrivateGate;
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_web_auth_2/flutter_web_auth_2.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../data/api_keys.dart';
import '../data/chats.dart';
import '../data/clock.dart';
import '../data/cloud_clients.dart';
import '../data/core_services.dart' show fireworksClientProvider;
import '../data/providers.dart';
import '../platform/adapters/contacts_source.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/adapters/widget_refresher.dart';
import '../platform/chat_notice.dart';
import '../platform/providers.dart';
import '../platform/storage.dart';

abstract final class SlackPrefs {
  /// Off until the User turns it on (Settings > Slack).
  static const background = 'slack_background';

  /// Public by design: PKCE sign-in has no client secret.
  static const clientId = 'slack_client_id';

  /// Set by the release build (`--dart-define=SLACK_CLIENT_ID=...`). When it
  /// is set, connecting is one tap: no ID to paste, no setup help. Read it
  /// through [slackBuiltInClientIdProvider] so tests can set it.
  static const builtInClientId = String.fromEnvironment('SLACK_CLIENT_ID');
}

/// The client ID this build ships with, or '' when the User pastes their own.
final slackBuiltInClientIdProvider = Provider<String>((ref) => SlackPrefs.builtInClientId.trim());

/// The tokens in Android Keystore storage, apart from Memory's own keys.
class KeystoreSlackTokenStore implements SlackTokenStore {
  const KeystoreSlackTokenStore();
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(resetOnError: false, storageNamespace: 'callsathi_slack'),
  );
  static const _key = 'slack_tokens_v1';

  @override
  Future<SlackTokens?> read() async {
    final v = await _storage.read(key: _key);
    return v == null ? null : SlackTokens.fromJson((jsonDecode(v) as Map).cast());
  }

  @override
  Future<void> write(SlackTokens? t) =>
      t == null ? _storage.delete(key: _key) : _storage.write(key: _key, value: jsonEncode(t.toJson()));
}

Future<List<SavedContactInfo>> _savedContacts(ContactsSource? contacts) async {
  try {
    return await contacts?.all() ?? const [];
  } on Object {
    return const []; // No Contacts permission: phone numbers and People still count.
  }
}

/// Names of the Private Saved contacts: a Slack profile often has no number.
Future<Set<String>> _privateNames(PrivateGate gate, ContactsSource? contacts) async => {
  for (final c in await _savedContacts(contacts))
    if (gate.isPrivateContact(c.lookupKey)) c.displayName,
};

SlackSync buildSlackSync(
  MemoryDatabase db, {
  required PrivateGate gate,
  required SlackApi api,
  required SlackTokenStore tokens,
  required LlmClient llm,
  ContactsSource? contacts,
  Clock clock = const SystemClock(),
  Log log = const NullLog(),
}) => SlackSync(
  store: ChatStore(db, gate: gate, clock: clock),
  session: SlackSession(api: api, store: tokens, memory: db, clock: clock),
  extractor: ChatExtractor(llm, log: log),
  contacts: () => _savedContacts(contacts),
  clock: clock,
  log: log,
);

bool _refreshWidgetAfter(SlackSyncResult result) =>
    result.status == SlackCheck.done || result.facts > 0 || result.changed > 0;

/// The 15-minute background check, when the User turned it on. Says so only
/// when a Promise moved or someone states new terms.
Future<void> runBackgroundSlackCheck({required Log log}) async {
  if (!(await SharedPreferencesAsync().getBool(SlackPrefs.background) ?? false) || !ApiKeys.hasFireworks) return;
  final secrets = KeystoreSecretStore();
  final db = await openMemoryDatabase(secrets);
  final api = SlackApi();
  final llm = CloudClients.fireworks();
  try {
    if (ChatStore(db).account == null) return;
    final gate = await PrivateGate.open(db, secrets);
    final r = await buildSlackSync(
      db,
      gate: gate,
      api: api,
      tokens: const KeystoreSlackTokenStore(),
      llm: llm,
      contacts: DeviceContactsSource(log: log),
      log: log,
    ).run();
    log.log('CallSathiChat', LogLevel.info, 'background Slack check: ${r.status.name}, ${r.messages} new messages, ${r.newTerms} new terms');
    if (_refreshWidgetAfter(r)) {
      try {
        await MemoryStore(db, gate: gate).promises.refreshWidget(HomeScreenWidgetRefresher());
      } on Object catch (e) {
        log.log('CallSathiChat', LogLevel.warn, 'Slack widget refresh failed: ${e.runtimeType}');
      }
    }
    await showChatNotice(ChatApp.slack, changed: r.changed, newTerms: r.newTerms);
  } finally {
    api.close();
    llm.close();
    db.close();
  }
}

// ------------------------------------------------------------------ providers

final slackApiProvider = Provider<SlackApi>((ref) {
  final api = SlackApi();
  ref.onDispose(api.close);
  return api;
});

final slackTokenStoreProvider = Provider<SlackTokenStore>((ref) => const KeystoreSlackTokenStore());

/// Opens Slack's page in the browser and waits for its reply link.
final slackBrowserProvider = Provider<Future<String> Function(Uri url)>(
  (ref) =>
      (url) => FlutterWebAuth2.authenticate(url: '$url', callbackUrlScheme: SlackSignInRequest.redirectScheme),
);

/// Opens a link outside the app (a message in Slack).
final openLinkProvider = Provider<Future<bool> Function(String url)>(
  (ref) => (url) async {
    try {
      return await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } on Object {
      return false;
    }
  },
);

/// The AI for the Slack check; null when this build has no key.
final slackLlmProvider = Provider<LlmClient?>((ref) => ref.watch(fireworksClientProvider));

final slackAccountProvider = Provider<SlackAccount?>((ref) => ref.watch(chatStoreProvider).account);
final slackSourcesProvider = Provider<List<ChatSourceRow>>((ref) => ref.watch(chatStoreProvider).sources());
final slackQuestionsProvider = Provider<List<ChatPersonQuestion>>((ref) => ref.watch(chatStoreProvider).questions());

/// A conversation to tick, with the name people know it by.
typedef SlackChoice = ({SlackChannel channel, String name});

/// The User's channels and direct messages, without Private people.
final slackChoicesProvider = FutureProvider.autoDispose<List<SlackChoice>>((ref) async {
  final api = ref.watch(slackApiProvider);
  final gate = await ref.watch(privateGateProvider.future);
  final contacts = tryReadPort(ref, contactsSourceProvider);
  final session = ref.read(slackProvider.notifier).session;
  final account = ref.read(slackAccountProvider);
  if (account == null || account.signedOut) return const [];
  final store = ref.read(chatStoreProvider);
  try {
    final channels = await session.run(api.channels);
    final users = await session.run(api.users);
    final private = {for (final n in await _privateNames(gate, contacts)) normaliseName(n)};
    final out = <SlackChoice>[];
    var purged = false;
    // Past Slack's limit the rest of the big workspace is left out, not the
    // whole list. A picked one keeps the name it was picked with.
    var limited = false;
    final pickedNames = {for (final s in store.sources()) s.externalId: s.name};
    for (final c in channels) {
      if (c.type == SlackChannelType.dm) {
        final otherId = c.otherUserId;
        if (otherId == null || otherId == account.userId) continue;
        if (gate.isPrivate(ChatStore.privateKey(account.teamId, otherId))) {
          purged = store.forgetPrivate(otherId) || purged;
          continue;
        }
        var u = users[otherId];
        if (u == null) {
          if (limited) {
            if (pickedNames[c.id] case final name?) out.add((channel: c, name: name));
            continue;
          }
          try {
            final fetched = await session.run((t) => api.user(t, otherId));
            users[otherId] = fetched;
            u = fetched;
          } on SlackError catch (e) {
            if (e.code != 'user_not_found' && e.code != 'user_not_visible') rethrow;
            continue;
          } on SlackRateLimited {
            limited = true;
            if (pickedNames[c.id] case final name?) out.add((channel: c, name: name));
            continue;
          }
        }
        if (u.isBot || u.id == account.userId) continue;
        final isPriv =
            (u.phone != null && gate.isPrivate(u.phone!)) ||
            [u.name, ...u.otherNames].any((n) => private.contains(normaliseName(n)));
        if (isPriv) {
          purged = store.forgetPrivate(u.id) || purged;
          continue;
        }
        out.add((channel: c, name: u.name));
      } else {
        out.add((channel: c, name: c.type == SlackChannelType.group ? _groupName(c.name) : c.name));
      }
    }
    for (final s in store.sources()) {
      if (s.type == SlackChannelType.dm &&
          s.otherUserId != null &&
          gate.isPrivate(ChatStore.privateKey(account.teamId, s.otherUserId!))) {
        purged = store.forgetPrivate(s.otherUserId!) || purged;
      }
    }
    if (purged && ref.mounted) ref.read(memoryRevisionProvider.notifier).bump();
    int rank(SlackChoice c) => c.channel.type == SlackChannelType.dm ? 0 : 1;
    return out..sort((a, b) => rank(a) != rank(b) ? rank(a) - rank(b) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  } on SlackError catch (e) {
    if (e.signedOut || e.tokenExpired) {
      store.markSignedOut();
      if (ref.mounted) ref.read(memoryRevisionProvider.notifier).bump();
      return const [];
    }
    rethrow;
  }
}, retry: (_, _) => null);

/// "mpdm-amit--bo--me-1" is Slack's name for a group message.
String _groupName(String name) {
  final m = RegExp(r'^mpdm-(.+)-\d+$').firstMatch(name);
  return m == null ? name : m[1]!.split('--').join(', ');
}

enum SlackBusy { connecting, checking, disconnecting }

class SlackState {
  const SlackState({this.busy, this.problem});
  final SlackBusy? busy;

  /// One plain line about what went wrong last, for the User.
  final String? problem;
}

final slackProvider = NotifierProvider<SlackController, SlackState>(SlackController.new);

class SlackController extends Notifier<SlackState> {
  @override
  SlackState build() => const SlackState();

  Future<void>? _check;
  DateTime? _lastAuto;

  SlackSession get session => SlackSession(
    api: ref.read(slackApiProvider),
    store: ref.read(slackTokenStoreProvider),
    memory: ref.read(memoryDatabaseProvider),
    clock: const AppClock(),
  );

  ChatStore get _store => ref.read(chatStoreProvider);

  String get _builtIn => ref.read(slackBuiltInClientIdProvider);

  String get clientId => _builtIn.isNotEmpty ? _builtIn : ref.read(sharedPrefsProvider).getString(SlackPrefs.clientId) ?? '';

  /// Signs in with Slack in the browser. True when it is connected.
  Future<bool> connect(String clientId) async {
    if (state.busy != null) return false;
    state = const SlackState(busy: SlackBusy.connecting);
    String? problem;
    try {
      // A built-in ID always wins: the screen shows no field for it.
      final request = SlackSignInRequest(clientId: _builtIn.isNotEmpty ? _builtIn : clientId.trim());
      final reply = await ref.read(slackBrowserProvider)(request.authorizeUrl);
      final api = ref.read(slackApiProvider);
      final done = await api.finishSignIn(request, request.codeFrom(Uri.parse(reply)), nowMs: appNow().millisecondsSinceEpoch);
      final String? url;
      try {
        url = await api.workspaceUrl(done.tokens.access);
        await ref.read(slackTokenStoreProvider).write(done.tokens);
      } on Object {
        // Slack has said yes by now. Nothing is kept here, so that yes is taken back.
        await api.revoke(done.tokens.access).catchError((Object _) {});
        rethrow;
      }
      _store.connect(SlackAccount(teamId: done.teamId, teamName: done.teamName, userId: done.userId, url: url));
      if (_builtIn.isEmpty) {
        await ref.read(sharedPrefsProvider).setString(SlackPrefs.clientId, clientId.trim());
      }
    } on PlatformException catch (e) {
      if (e.code != 'CANCELED') problem = "Couldn't open Slack's sign-in page. Try again.";
    } on SlackError catch (e) {
      problem = switch (e.code) {
        'access_denied' => 'You said no in Slack, so nothing is connected.',
        'invalid_client_id' || 'bad_client_secret' when _builtIn.isNotEmpty =>
          "Slack doesn't know this version of CallSathi. Update the app and try again.",
        'invalid_client_id' || 'bad_client_secret' => "Slack doesn't know this client ID. Check it and try again.",
        _ => 'Slack did not accept the sign-in (${e.code}).',
      };
    } on SlackRateLimited {
      problem = 'Slack asked for a short pause. Try again in a minute.';
    } on SlackUnreachable {
      problem = "Couldn't reach Slack. Check your internet and try again.";
    } on Object {
      problem = "The sign-in didn't work. Try again.";
    }
    if (!ref.mounted) return false;
    final ok = problem == null && _store.account != null;
    if (ok) ref.invalidate(slackChoicesProvider);
    ref.read(memoryRevisionProvider.notifier).bump();
    state = SlackState(problem: problem);
    return ok;
  }

  /// On app open and resume: quiet, and at most every 2 minutes. New messages
  /// only, so a check with nothing new costs nothing.
  Future<void> checkOnOpen() async {
    final a = _store.account, now = appNow();
    if (a == null || a.signedOut || _store.sources().isEmpty) return;
    if (_lastAuto != null && now.difference(_lastAuto!).abs() < const Duration(minutes: 2)) return;
    _lastAuto = now;
    await check();
  }

  Future<void> check() => _check ??= _run().whenComplete(() => _check = null);

  Future<void> _run() async {
    if (state.busy != null) return;
    final llm = ref.read(slackLlmProvider);
    if (llm == null) {
      state = const SlackState(problem: 'This build has no AI key, so Slack messages cannot be read.');
      return;
    }
    state = const SlackState(busy: SlackBusy.checking);
    String? problem;
    var refreshWidget = false;
    try {
      final log = ref.read(logProvider);
      final r = await buildSlackSync(
        ref.read(memoryDatabaseProvider),
        gate: await ref.read(privateGateProvider.future),
        api: ref.read(slackApiProvider),
        tokens: ref.read(slackTokenStoreProvider),
        llm: llm,
        contacts: _contacts(),
        clock: const AppClock(),
        log: log,
      ).run();
      log.log('CallSathiChat', LogLevel.info, 'Slack check: ${r.status.name}, ${r.messages} new messages, ${r.facts} found');
      refreshWidget = _refreshWidgetAfter(r);
      problem = switch (r.status) {
        SlackCheck.done || SlackCheck.busy || SlackCheck.notConnected || SlackCheck.signedOut => null,
        SlackCheck.failed => "The check didn't finish. Nothing is lost; it goes on from the same place next time.",
        SlackCheck.paused => 'Slack asked for a short pause. It goes on at the next check.',
        SlackCheck.contactsNeeded => 'Allow Contacts access to check Slack and leave out Private people.',
      };
    } on Object catch (e) {
      ref.read(logProvider).log('CallSathiChat', LogLevel.warn, 'Slack check failed: ${e.runtimeType}');
      problem = "The check didn't finish. Try again.";
    }
    if (!ref.mounted) return;
    state = SlackState(problem: problem);
    final memory = ref.read(memoryActionsProvider);
    refreshWidget ? memory.refreshReal() : memory.refresh();
  }

  ContactsSource? _contacts() {
    try {
      return ref.read(contactsSourceProvider);
    } on Object {
      return null; // Not wired (tests).
    }
  }

  void setSource(SlackChoice c, bool on) {
    on ? _store.addSource(c.channel, name: c.name) : _store.removeSource(c.channel.id);
    final memory = ref.read(memoryActionsProvider);
    on ? memory.refresh() : memory.refreshReal();
  }

  void removeSource(String channelId) {
    _store.removeSource(channelId);
    ref.read(memoryActionsProvider).refreshReal();
  }

  void answerPerson(int chatPersonId, int? personId) {
    _store.answerPerson(chatPersonId, personId);
    ref.read(memoryActionsProvider).refreshReal();
    // Their messages can be compared with their calls now.
    if (personId != null) unawaited(check());
  }

  /// Removes everything that came from Slack and ends the sign-in. False
  /// when Slack could not be told (the phone has nothing left either way).
  Future<bool> disconnect() async {
    await _check;
    state = const SlackState(busy: SlackBusy.disconnecting);
    var told = false;
    try {
      _store.disconnect();
      ref.read(memoryActionsProvider).refreshReal();
      await SharedPreferencesAsync().setBool(SlackPrefs.background, false).catchError((Object _) {});
      told = await session.signOut();
    } finally {
      if (ref.mounted) {
        ref.invalidate(slackBackgroundProvider);
        state = const SlackState();
      }
    }
    return told;
  }
}

/// "Check in the background", off at the start.
class SlackBackground extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async => await SharedPreferencesAsync().getBool(SlackPrefs.background) ?? false;

  Future<void> set(bool on) async {
    state = AsyncData(on);
    await SharedPreferencesAsync().setBool(SlackPrefs.background, on);
  }
}

final slackBackgroundProvider = AsyncNotifierProvider<SlackBackground, bool>(SlackBackground.new);
