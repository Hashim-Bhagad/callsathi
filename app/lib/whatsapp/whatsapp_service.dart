/// WhatsApp in the app (ADR-0011): takes over what the notification listener
/// read, and one place that builds a check for the app, the Guard and the
/// 15-minute watch.
library;

import 'dart:async';
import 'dart:typed_data' show Uint8List;

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/chat.dart';
import 'package:callsathi_core/memory.dart' show MemoryStore, PrivateGate;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/api_keys.dart';
import '../data/chats.dart' show AppClock;
import '../data/clock.dart';
import '../data/cloud_clients.dart';
import '../data/core_services.dart' show fireworksClientProvider;
import '../data/providers.dart';
import '../platform/adapters/contacts_source.dart';
import '../platform/adapters/secret_store.dart';
import '../platform/adapters/widget_refresher.dart';
import '../platform/build_variant.dart';
import '../platform/chat_notice.dart';
import '../platform/providers.dart';
import '../platform/storage.dart';
import '../platform/whatsapp_inbox.dart';
import 'whatsapp_backup.dart';

const _tag = 'CallSathiChat';

/// Stores what the listener read. Returns how many messages were new, edited
/// or deleted. [saved] are all Saved contacts.
Future<int> takeInbox(WhatsAppInbox inbox, WhatsAppStore store, List<SavedContactInfo> saved, {Log log = const NullLog()}) async {
  if (!store.isOn) return 0;
  final (:upTo, :notices) = await inbox.pending();
  if (upTo == 0 || !store.isOn) return 0;
  var changed = 0;
  for (final n in notices) {
    if (!store.isOn) return changed;
    changed += store.take(n, saved);
  }
  if (store.isOn) await inbox.done(upTo);
  log.log(
    _tag,
    LogLevel.info,
    'WhatsApp inbox: ${notices.length} notices, $changed messages new or changed; left out: '
    '${store.notSaved} not in Contacts, ${store.maybePrivate} Private, ${store.other} other',
  );
  return changed;
}

WhatsAppSync buildWhatsAppSync(
  MemoryDatabase db, {
  required PrivateGate gate,
  required LlmClient llm,
  required Future<List<SavedContactInfo>> Function() contacts,
  Clock clock = const SystemClock(),
  Log log = const NullLog(),
}) => WhatsAppSync(
  store: WhatsAppStore(db, gate: gate, clock: clock),
  chats: ChatStore(db, gate: gate, clock: clock),
  extractor: ChatExtractor(llm, log: log),
  overviews: OverviewBuilder(db, llm, clock: clock, log: log),
  contacts: contacts,
  clock: clock,
  log: log,
);

/// Outside the app engine: the Guard and the 15-minute watch. Takes over what
/// waits and, with [read], sends what is due to the AI. Returns what was
/// stored and whether Memory changed.
Future<({int stored, bool changed})> runBackgroundWhatsApp({
  required Log log,
  required bool read,
  WhatsAppInbox inbox = const DeviceWhatsAppInbox(),
}) async {
  if (BuildVariant.current.isDownload) return (stored: 0, changed: false);
  final secrets = KeystoreSecretStore();
  final db = await openMemoryDatabase(secrets);
  try {
    final backup = WhatsAppBackup(db, const DeviceWhatsAppBackupAccess(), log: log);
    if (WhatsAppStore.isDeletePendingIn(db) && !WhatsAppStore.isOnIn(db)) {
      await backup.disconnect();
      ChatStore(db).clearChats(ChatApp.whatsapp);
      WhatsAppStore.setDeletePendingIn(db, false);
    }
    await backup.sweep();
    if (!WhatsAppStore.isOnIn(db)) return (stored: 0, changed: false);
    final gate = await PrivateGate.open(db, secrets);
    final store = WhatsAppStore(db, gate: gate);
    final contacts = DeviceContactsSource(log: log);
    // Without Contacts, no name is known to keep Private or to hide from the
    // AI. Everything waits in the inbox.
    final saved = await contacts.all();
    if (saved.isEmpty || !store.isOn) return (stored: 0, changed: false);
    var stored = await takeInbox(inbox, store, saved, log: log);
    if (!store.isOn) return (stored: stored, changed: stored > 0);
    if (read) stored += await backup.check(store, saved);
    if (!store.isOn || !read || !ApiKeys.hasFireworks) return (stored: stored, changed: stored > 0);
    final llm = CloudClients.fireworks();
    try {
      final r = await buildWhatsAppSync(db, gate: gate, llm: llm, contacts: () async => saved, log: log).run();
      log.log(_tag, LogLevel.info, 'background WhatsApp check: ${r.status.name}, ${r.messages} new messages, ${r.facts} found');
      // A message can move a Promise by itself, and the widget shows them.
      if (r.facts > 0) await MemoryStore(db, gate: gate).promises.refreshWidget(HomeScreenWidgetRefresher());
      if (store.isOn) await showChatNotice(ChatApp.whatsapp, changed: r.changed, newTerms: r.newTerms);
      return (stored: stored, changed: stored > 0 || r.facts > 0 || r.overviews > 0);
    } finally {
      llm.close();
    }
  } finally {
    db.close();
  }
}

/// The Guard's part: messages are stored within seconds. One with an amount
/// or a date reaches the AI within about a minute, the rest every 15 minutes.
/// Nothing is sent while a call is on.
class WhatsAppWatch {
  WhatsAppWatch({
    required this.arrivals,
    required this.check,
    required this.onCall,
    required this.onChanged,
    this.log = const NullLog(),
  });

  final Stream<void> arrivals;
  final Future<({int stored, bool changed})> Function({required bool read}) check;
  final bool Function() onCall;
  final void Function() onChanged;
  final Log log;

  static const takeAfter = Duration(seconds: 2);
  static const readAfter = Duration(seconds: 30);
  static const groupEvery = Duration(minutes: 15);

  StreamSubscription<void>? _sub;
  Timer? _take, _read, _group;
  Future<void> _last = Future.value();
  bool _stopped = false;

  void start() {
    _sub = arrivals.listen(
      // Several messages come together; one look takes them all.
      (_) => _take ??= Timer(takeAfter, () {
        _take = null;
        _run(read: false);
      }),
      onError: (Object _) => log.log(_tag, LogLevel.warn, 'WhatsApp events failed'),
    );
    _group = Timer.periodic(groupEvery, (_) => _readSoon(Duration.zero));
    _readSoon(readAfter); // What came while the Guard was off.
  }

  void _readSoon(Duration after) => _read ??= Timer(after, () {
    _read = null;
    onCall() ? _readSoon(const Duration(minutes: 1)) : _run(read: true);
  });

  /// One at a time.
  void _run({required bool read}) => _last = _last.then((_) async {
    if (_stopped) return;
    try {
      final r = await check(read: read);
      if (_stopped) return;
      if (r.changed) onChanged();
      if (!read && r.stored > 0) _readSoon(readAfter);
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'background WhatsApp check failed: ${e.runtimeType}');
    }
  });

  Future<void> stop() async {
    _stopped = true;
    _take?.cancel();
    _read?.cancel();
    _group?.cancel();
    await _sub?.cancel();
  }
}

// ------------------------------------------------------------------ providers

final whatsAppInboxProvider = Provider<WhatsAppInbox>((ref) => const DeviceWhatsAppInbox());

final whatsAppBackupAccessProvider = Provider<WhatsAppBackupAccess>((ref) => const DeviceWhatsAppBackupAccess());

/// Reading the User's own side from WhatsApp's backup: is it on, when, and
/// what went wrong.
final whatsAppBackupProvider = Provider<WhatsAppBackup>((ref) {
  ref.watch(memoryRevisionProvider);
  return WhatsAppBackup(ref.watch(memoryDatabaseProvider), ref.watch(whatsAppBackupAccessProvider), log: ref.watch(logProvider));
});
final whatsAppFilesAllowedProvider = FutureProvider<bool>((ref) => ref.watch(whatsAppBackupAccessProvider).isAllowed());

/// The AI for the WhatsApp check; null when this build has no key.
final whatsAppLlmProvider = Provider<LlmClient?>((ref) => ref.watch(fireworksClientProvider));

/// Always the User's own Memory, never the sample. Null until the Private
/// list is ready: nothing of WhatsApp is touched without it.
final whatsAppStoreProvider = Provider<WhatsAppStore?>((ref) {
  ref.watch(memoryRevisionProvider);
  final gate = ref.watch(privateGateProvider).value;
  return gate == null ? null : WhatsAppStore(ref.watch(memoryDatabaseProvider), gate: gate, clock: const AppClock());
});

final whatsAppOnProvider = Provider<bool>((ref) {
  ref.watch(memoryRevisionProvider);
  return WhatsAppStore.isOnIn(ref.watch(memoryDatabaseProvider));
});
final whatsAppHasDataProvider = Provider<bool>((ref) {
  ref.watch(memoryRevisionProvider);
  final db = ref.watch(memoryDatabaseProvider);
  return WhatsAppStore.hasDataIn(db) || ref.watch(whatsAppBackupProvider).isOn;
});
final whatsAppWaitingProvider = Provider<int>((ref) => ref.watch(whatsAppStoreProvider)?.waitingCount ?? 0);

/// Whether the phone lets CallSathi read notifications.
final whatsAppAccessProvider = FutureProvider<bool>((ref) => ref.watch(whatsAppInboxProvider).isEnabled());

final whatsAppQuestionsProvider = FutureProvider<List<WhatsAppQuestion>>((ref) async {
  if (!ref.watch(whatsAppOnProvider)) return const [];
  final store = ref.watch(whatsAppStoreProvider);
  if (store == null) return const [];
  return store.questions(await _contactsOf(ref)());
});

/// The Overview of a Person. The sample has none: its ids are another
/// database's.
final overviewProvider = Provider.family<List<OverviewLine>, int>((ref, personId) {
  ref.watch(memoryRevisionProvider);
  return ref.watch(usingSampleProvider) ? const [] : OverviewStore(ref.watch(memoryDatabaseProvider)).lines(personId);
});

Future<List<SavedContactInfo>> Function() _contactsOf(Ref ref) {
  ContactsSource? source;
  try {
    source = ref.read(contactsSourceProvider);
  } on Object {
    source = null; // Not wired (tests).
  }
  return () async => await source?.all() ?? const [];
}

class WhatsAppState {
  const WhatsAppState({this.checking = false, this.readingPerson, this.problem});
  final bool checking;

  /// Whose Overview is being written.
  final int? readingPerson;

  /// One plain line about what went wrong last, for the User.
  final String? problem;
}

final whatsAppProvider = NotifierProvider<WhatsAppController, WhatsAppState>(WhatsAppController.new);

class WhatsAppController extends Notifier<WhatsAppState> {
  @override
  WhatsAppState build() => const WhatsAppState();

  DateTime? _lastAuto;
  Future<void> _last = Future.value();

  Future<WhatsAppStore> _store() async => WhatsAppStore(
    ref.read(memoryDatabaseProvider),
    gate: await ref.read(privateGateProvider.future),
    clock: const AppClock(),
  );

  void _changed() => ref.read(memoryRevisionProvider.notifier).bump();

  /// Starts keeping messages. Notification access is the phone's own switch.
  Future<void> turnOn() async {
    final db = ref.read(memoryDatabaseProvider);
    WhatsAppStore.setDeletePendingIn(db, false);
    WhatsAppStore.setOnIn(db, true);
    await ref.read(whatsAppInboxProvider).setOn(true);
    if (ref.mounted) _changed();
  }

  /// Stops at once. What is already in Memory stays.
  Future<void> turnOff() async {
    WhatsAppStore.setOnIn(ref.read(memoryDatabaseProvider), false);
    await ref.read(whatsAppInboxProvider).setOn(false);
    if (ref.mounted) _changed();
  }

  /// "Delete everything from WhatsApp". Also turns it off.
  Future<void> deleteAll() async {
    final db = ref.read(memoryDatabaseProvider);
    final backup = ref.read(whatsAppBackupProvider);
    WhatsAppStore.setDeletePendingIn(db, true);
    WhatsAppStore.setOnIn(db, false);
    await ref.read(whatsAppInboxProvider).setOn(false);
    await backup.disconnect();
    Future<void> clear() async {
      if (ref.mounted) {
        await ref.read(memoryActionsProvider).runRealAsync((_) async => ChatStore(db, clock: const AppClock()).clearChats(ChatApp.whatsapp));
      } else {
        ChatStore(db, clock: const AppClock()).clearChats(ChatApp.whatsapp);
      }
    }

    await clear();
    // Wait for any running check to end, then clear once more in case it wrote
    // right before seeing turnOff.
    await _last;
    if (!WhatsAppStore.isOnIn(db)) {
      await backup.disconnect();
      await clear();
      WhatsAppStore.setDeletePendingIn(db, false);
    }
  }

  Future<void> openFilesAccess() => ref.read(whatsAppBackupAccessProvider).openSettings();

  /// Null when [key] opened the backup and is kept.
  Future<BackupTrouble?> connectBackup(Uint8List key) {
    final opening = _connectBackup(key);
    // "Delete everything" waits for this too, or the key would be kept after it.
    _last = Future.wait([_last, opening.then((_) {}, onError: (Object _) {})]);
    return opening;
  }

  Future<BackupTrouble?> _connectBackup(Uint8List key) async {
    final store = await _store();
    final saved = await _contactsOf(ref)();
    if (!ref.mounted) return null;
    final trouble = await ref.read(whatsAppBackupProvider).connect(key, store, saved);
    if (!ref.mounted) return trouble;
    _changed();
    if (trouble == null && store.isOn) unawaited(check());
    return trouble;
  }

  Future<void> disconnectBackup() async {
    await _last;
    if (!ref.mounted) return;
    await ref.read(whatsAppBackupProvider).disconnect();
    if (ref.mounted) _changed();
  }

  Future<void> openAccess() => ref.read(whatsAppInboxProvider).openSettings();

  Future<void> answer(int chatPersonId, int? personId) async {
    (await _store()).answer(chatPersonId, personId);
    if (!ref.mounted) return;
    _changed();
    if (personId != null) unawaited(check(personId: personId));
  }

  /// On app open and resume: quiet, and at most every 2 minutes.
  Future<void> checkOnOpen() async {
    final db = ref.read(memoryDatabaseProvider);
    final backup = ref.read(whatsAppBackupProvider);
    if (WhatsAppStore.isDeletePendingIn(db) && !WhatsAppStore.isOnIn(db)) {
      await backup.disconnect();
      if (ref.mounted) {
        await ref.read(memoryActionsProvider).runRealAsync((_) async => ChatStore(db, clock: const AppClock()).clearChats(ChatApp.whatsapp));
      } else {
        ChatStore(db, clock: const AppClock()).clearChats(ChatApp.whatsapp);
      }
      WhatsAppStore.setDeletePendingIn(db, false);
    }
    await backup.sweep();
    if (!ref.mounted) return;
    // Off costs nothing: no Keystore, no Contacts.
    if (!WhatsAppStore.isOnIn(db)) return;
    ref.invalidate(whatsAppAccessProvider);
    // Android can forget it when the app's data is restored.
    await ref.read(whatsAppInboxProvider).setOn(true);
    final now = appNow();
    if (_lastAuto != null && now.difference(_lastAuto!).abs() < const Duration(minutes: 2)) return;
    _lastAuto = now;
    await check();
  }

  /// With [personId]: their page opened, so their messages are read now and
  /// their Overview is brought up to date.
  Future<void> check({int? personId}) => _last = _last.then((_) => _run(personId));

  Future<void> _run(int? personId) async {
    if (!ref.mounted || !WhatsAppStore.isOnIn(ref.read(memoryDatabaseProvider))) return;
    final log = ref.read(logProvider);
    String? problem;
    try {
      final store = await _store();
      if (!ref.mounted || !store.isOn) return;
      final saved = await _contactsOf(ref)();
      if (!ref.mounted || !store.isOn) return;
      if (saved.isEmpty) {
        // No name is known to keep Private or to hide from the AI.
        state = const WhatsAppState(problem: 'Allow Contacts, so CallSathi knows who writes and who is Private.');
        return;
      }
      var changed = await takeInbox(ref.read(whatsAppInboxProvider), store, saved, log: log) > 0;
      if (!ref.mounted || !store.isOn) return;
      final backup = ref.read(whatsAppBackupProvider);
      if (backup.isOn) {
        final before = backup.trouble;
        changed = await backup.check(store, saved) > 0 || changed || backup.trouble != before;
        if (!ref.mounted || !store.isOn) return;
      }
      final llm = ref.read(whatsAppLlmProvider);
      if (llm == null) {
        if (changed) _changed();
        state = const WhatsAppState(problem: 'This build has no AI key, so WhatsApp messages cannot be read.');
        return;
      }
      final db = ref.read(memoryDatabaseProvider);
      // Nothing new about them: their page opens without a flicker.
      if (personId != null && store.chatsToRead(personId: personId).isEmpty && !OverviewBuilder(db, llm).isStale(personId)) {
        if (changed) _changed();
        return;
      }
      state = WhatsAppState(checking: true, readingPerson: personId);
      final r = await buildWhatsAppSync(
        db,
        gate: store.gate,
        llm: llm,
        contacts: () async => saved,
        clock: const AppClock(),
        log: log,
      ).run(personId: personId);
      log.log(_tag, LogLevel.info, 'WhatsApp check: ${r.status.name}, ${r.messages} new messages, ${r.facts} found');
      if (r.status == WhatsAppCheck.failed && store.isOn) {
        problem = "The check didn't finish. Nothing is lost; it goes on from the same place next time.";
      }
      changed = changed || r.messages > 0 || r.facts > 0 || r.overviews > 0;
      if (!ref.mounted) return;
      // Through MemoryActions, so the home-screen widget follows a changed Promise.
      if (changed) await ref.read(memoryActionsProvider).runRealAsync((_) async {});
    } on Object catch (e) {
      log.log(_tag, LogLevel.warn, 'WhatsApp check failed: ${e.runtimeType}');
      if (WhatsAppStore.isOnIn(ref.read(memoryDatabaseProvider))) {
        problem = "The check didn't finish. Try again.";
      }
      // What it saved before that is on the screens now.
      if (ref.mounted) _changed();
    }
    if (ref.mounted) state = WhatsAppState(problem: problem);
  }

  // ----------------------------------------------------------- the Overview

  OverviewStore get _overviews => OverviewStore(ref.read(memoryDatabaseProvider), clock: const AppClock());

  void editLine(OverviewLine line, String text) {
    _overviews.edit(line, text);
    _changed();
  }

  int? removeLine(OverviewLine line) {
    final id = _overviews.remove(line);
    _changed();
    return id;
  }

  void undoRemoveLine(int id) {
    _overviews.undoRemove(id);
    _changed();
  }
}
