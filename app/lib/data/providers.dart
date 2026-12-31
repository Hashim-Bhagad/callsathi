/// Riverpod providers for the read layer, the User profile and the Ask backend.
/// No code generation: plain Provider / NotifierProvider.
library;

import 'dart:async';
import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart' hide Notifier;
import 'package:callsathi_core/chat.dart' show WhatsAppStore;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:callsathi_core/memory.dart'
    show DeletionResult, InquiryRow, MemoryStore, TriageItem, digestPromptVersion, rankMissedCalls;
import 'package:callsathi_core/testing.dart' as fixtures show FakeEmbeddingApi, FakeLlmClient, removeSampleMemory, seedSampleMemory;

import '../platform/adapters/notifier.dart' show LocalNotifier;
import '../platform/audio_vault.dart' show AudioVault;
import '../platform/providers.dart'
    show contactsSourceProvider, privateGateProvider, tryReadPort, vectorIndexProvider, widgetRefresherProvider;
import 'api_keys.dart';
import 'cloud_clients.dart' show CloudClients;
import 'ask_backend.dart';
import 'core_ask_backend.dart';
import 'core_services.dart' show askServiceProvider, fireworksClientProvider, personLifecycleProvider;
import 'memory_repo.dart';
import 'models.dart';
import 'sample_data.dart';
import '../guard/guard_service.dart' show GuardService;
import 'clock.dart';

// ------------------------------------------------------------------ storage

/// Loaded in `main()` before `runApp` and overridden there.
final sharedPrefsProvider = Provider<SharedPreferences>(
  (ref) => throw UnimplementedError('Override sharedPrefsProvider in main() or the test'),
);

/// The one encrypted Memory file. The platform layer overrides this through
/// `platformOverrides()` with the Keystore-keyed database. The default is an
/// empty in-memory store, so the screens fall back to the sample.
final memoryDatabaseProvider = Provider<MemoryDatabase>((ref) {
  final db = MemoryDatabase.inMemory();
  ref.onDispose(db.close);
  return db;
});

/// A separate in-memory store holding only the labelled sample.
final sampleDatabaseProvider = Provider<MemoryDatabase>((ref) {
  final db = MemoryDatabase.inMemory();
  seedSampleMemory(db);
  ref.onDispose(db.close);
  return db;
});

/// Bumped after every User action, on app resume and on pull-to-refresh, so
/// reads pick up rows the Guard engine wrote.
class MemoryRevision extends Notifier<int> {
  @override
  int build() => 0;
  void bump() => state++;
}

final memoryRevisionProvider = NotifierProvider<MemoryRevision, int>(MemoryRevision.new);

/// True while Memory has no calls of its own: screens show the sample.
/// Both cloud keys are set in this build (see [ApiKeys]). Without them the
/// after-call work waits as if offline; the UI says why.
final cloudKeysProvider = Provider<bool>((ref) => ApiKeys.hasFireworks && ApiKeys.hasSarvam);

final usingSampleProvider = Provider<bool>((ref) {
  ref.watch(memoryRevisionProvider);
  return MemoryRepo(ref.watch(memoryDatabaseProvider)).isEmpty;
});

final memoryRepoProvider = Provider<MemoryRepo>((ref) {
  final sample = ref.watch(usingSampleProvider);
  ref.watch(memoryRevisionProvider);
  if (sample) return MemoryRepo(ref.watch(sampleDatabaseProvider));
  return MemoryRepo(ref.watch(memoryDatabaseProvider), lifecycle: () => ref.read(personLifecycleProvider.future));
});

/// The real store, for writes that must never land in the sample (Debug seed,
/// Private people).
final realMemoryRepoProvider = Provider<MemoryRepo>(
  (ref) => MemoryRepo(ref.watch(memoryDatabaseProvider), lifecycle: () => ref.read(personLifecycleProvider.future)),
);

/// Takes the notifications of erased Calls off the screen
/// ([LocalNotifier.cancelCalls]). Tests override it to record the ids.
final cancelCallNotificationsProvider = Provider<Future<void> Function(Iterable<int> callIds)>(
  (ref) => LocalNotifier.cancelCalls,
);

/// Runs a User action against the store the screens are showing, then
/// refreshes the reads.
class MemoryActions {
  MemoryActions(this._ref);
  final Ref _ref;

  T run<T>(T Function(MemoryRepo repo) action) {
    final repo = _ref.read(memoryRepoProvider);
    final r = action(repo);
    _afterWrite(repo);
    return r;
  }

  Future<T> runAsync<T>(Future<T> Function(MemoryRepo repo) action) async {
    // Read first: the write may empty Memory and switch the screens to the sample.
    final sample = _ref.read(usingSampleProvider);
    final repo = _ref.read(memoryRepoProvider);
    final cancel = _ref.read(cancelCallNotificationsProvider);
    final r = await action(repo);
    // Sample Call ids live in another database: they never match a notification.
    if (!sample) await _forgetNotifications(r, cancel);
    _afterWrite(repo);
    return r;
  }

  /// Runs [action] on the User's own Memory, whatever the screens show. For
  /// writes on a real Person that must not slip into the sample when the
  /// write empties Memory (the last real Person marked Private).
  Future<T> runRealAsync<T>(Future<T> Function(MemoryRepo repo) action) async {
    final repo = _ref.read(realMemoryRepoProvider);
    final cancel = _ref.read(cancelCallNotificationsProvider);
    final r = await action(repo);
    await _forgetNotifications(r, cancel);
    _afterWrite(repo, real: true);
    return r;
  }

  /// A Person deleted or made Private: their call notifications go too.
  static Future<void> _forgetNotifications(Object? r, Future<void> Function(Iterable<int>) cancel) async {
    if (r is DeletionResult && r.callIds.isNotEmpty) await cancel(r.callIds);
  }

  /// Refreshes the screens, and the home-screen widget when the action was on
  /// the User's own Memory: a Confirm or Mark done changes its counts now, not
  /// at the next call.
  void _afterWrite(MemoryRepo repo, {bool real = false}) {
    final sample = !real && _ref.read(usingSampleProvider);
    _ref.read(memoryRevisionProvider.notifier).bump();
    if (sample) return;
    final WidgetRefresher widget;
    try {
      widget = _ref.read(widgetRefresherProvider);
    } on Object {
      return; // Not wired (tests).
    }
    unawaited(repo.refreshWidget(widget).catchError((Object _) {}));
  }

  void refresh() => _ref.read(memoryRevisionProvider.notifier).bump();

  void refreshReal() => _afterWrite(_ref.read(realMemoryRepoProvider), real: true);

  /// Debug "Seed sample Memory": runs the core's Sample Memory through the
  /// real commit and embedding path into the real store, every row tagged
  /// `is_sample = 1`. Digests are canned. Embeddings come from Fireworks when
  /// there is a key, so Ask's real query vectors can find these rows (canned
  /// vectors would sit in a different space and add noise); without a key
  /// Ask is off and canned vectors are used. Only this synthetic text is
  /// sent. Does nothing when the core sample is already there. Returns calls
  /// added.
  Future<int> seedSampleIntoMemory() async {
    final db = _ref.read(memoryDatabaseProvider);
    if (db.db.select("SELECT 1 FROM call WHERE source_key LIKE 'sample:%' LIMIT 1").isNotEmpty) return 0;
    final gate = await _ref.read(privateGateProvider.future);
    final vectors = await _ref.read(vectorIndexProvider.future);
    final fireworks = _ref.read(fireworksClientProvider);
    final seeded = await fixtures.seedSampleMemory(
      db,
      llm: fixtures.FakeLlmClient(),
      embeddings: fireworks == null ? fixtures.FakeEmbeddingApi() : CloudClients.embeddings(fireworks),
      vectors: vectors,
      store: MemoryStore(db, gate: gate),
    );
    // The Guard rebuilds Calls whose processing version is not its own. A
    // Sample row with canned vectors, or whose embedding failed offline,
    // would be sent to Fireworks again and could post live notifications,
    // so every Sample Call is stamped with the Guard's version. Without a
    // key the Guard stays offline and rebuilds nothing.
    if (fireworks != null) {
      db.db.execute("UPDATE call SET proc_version = ? WHERE is_sample = 1 AND ingest_state = 'indexed'", [
        guardProcVersion(CloudClients.embeddings(fireworks).modelId),
      ]);
    }
    refresh();
    return seeded.callIds.length;
  }

  /// Debug "Remove sample Memory": erases every Sample row the seed added
  /// (Calls, People, Promises, Notes, vectors, files and their jobs) from the
  /// real store, and redraws the widget so no Sample Promise stays on it. The
  /// User's own calls are untouched. Returns the rows removed.
  Future<int> removeSampleFromMemory() async {
    final db = _ref.read(memoryDatabaseProvider);
    final gate = await _ref.read(privateGateProvider.future);
    final vectors = await _ref.read(vectorIndexProvider.future);
    WidgetRefresher? widget;
    try {
      widget = _ref.read(widgetRefresherProvider);
    } on Object {
      widget = null; // Not wired (tests).
    }
    final n = await fixtures.removeSampleMemory(
      MemoryStore(db, gate: gate),
      vectors: vectors,
      files: AudioVault.device,
      widget: widget,
    );
    refresh();
    return n;
  }

  /// The version the Guard's `AfterCallPipeline` stamps on a Call it fully
  /// processed (its `procVersion`, with the default digest model).
  static String guardProcVersion(String embeddingModelId) =>
      'digest:v$digestPromptVersion@${FireworksModels.short(FireworksModels.deepseekFlash)}|embed:$embeddingModelId';
}

final memoryActionsProvider = Provider<MemoryActions>(MemoryActions.new);

// ------------------------------------------------------------------ reads

final callsProvider = Provider.family<List<CallRow>, CallFilter>(
  (ref, f) => ref.watch(memoryRepoProvider).calls(filter: f),
);
final callDetailProvider = Provider.family<CallDetail?, int>((ref, id) => ref.watch(memoryRepoProvider).callDetail(id));
final peopleProvider = Provider<List<PersonRow>>((ref) => ref.watch(memoryRepoProvider).people());

/// See [MemoryRepo.scamPeople].
final scamPeopleProvider = Provider<Set<int>>((ref) => ref.watch(memoryRepoProvider).scamPeople());
final personDetailProvider = Provider.family<PersonDetail?, int>(
  (ref, id) => ref.watch(memoryRepoProvider).personDetail(id),
);
final openPromisesProvider = Provider<List<PromiseRow>>((ref) => ref.watch(memoryRepoProvider).promises());
final notesProvider = Provider<List<NoteRow>>((ref) => ref.watch(memoryRepoProvider).notes());
final jobsProvider = Provider<List<JobRow>>((ref) => ref.watch(memoryRepoProvider).jobs());
final voiceScoresProvider = Provider<List<double>>((ref) => ref.watch(memoryRepoProvider).voiceScores());
final latestBriefProvider = Provider<(CallerBrief, CallRow)?>((ref) => ref.watch(memoryRepoProvider).latestBrief());

/// Inquiry briefs from Unsaved callers, newest first, "Not a lead" hidden.
final inquiriesProvider = Provider<List<InquiryRow>>((ref) => ref.watch(memoryRepoProvider).inquiries());
final newInquiryCountProvider = Provider<int>((ref) => ref.watch(memoryRepoProvider).newInquiryCount());
final callInquiryProvider = Provider.family<InquiryRow?, int>((ref, callId) => ref.watch(memoryRepoProvider).inquiry(callId));
final turnEnglishProvider = Provider.family<Map<int, String>, int>(
  (ref, callId) => ref.watch(memoryRepoProvider).turnEnglish(callId),
);

/// Whether transcripts open in English (the default) or as spoken. One
/// choice for the whole app, kept across restarts.
final transcriptEnglishProvider = NotifierProvider<TranscriptEnglishPref, bool>(TranscriptEnglishPref.new);

class TranscriptEnglishPref extends Notifier<bool> {
  static const key = 'transcript_english';

  @override
  bool build() => ref.watch(sharedPrefsProvider).getBool(key) ?? true;

  void set(bool english) {
    if (english == state) return;
    state = english;
    unawaited(ref.read(sharedPrefsProvider).setBool(key, english));
  }
}

/// Missed calls ranked by what is pending with each Person, not by time
/// (SPEC story 86). Risky callers come last and are flagged.
final missedTriageProvider = Provider<List<TriageItem>>(
  (ref) => rankMissedCalls(
    ref.watch(memoryRepoProvider).memory,
    nowMs: appNow().millisecondsSinceEpoch,
    // The sample store holds only sample rows; real Memory leaves them out.
    includeSample: ref.watch(usingSampleProvider),
  ),
);

// ------------------------------------------------------------------ profile

/// What onboarding collects. Stored in shared_preferences under the keys in
/// [ProfileKeys], and mirrored to Memory `meta.user_profile` (JSON) so the
/// core can read the business terms for transcription.
class UserProfile {
  const UserProfile({
    this.onboarded = false,
    this.recordingOptIn = false,
    this.name = '',
    this.business = '',
    this.language = 'Hindi',
    this.terms = const [],
    this.privateKeys = const [],
    this.privateChosen = false,
    this.emergencyName,
    this.emergencyE164,
    this.recordingFolder,
    this.pitchMode = false,
    this.liveCheckAllCalls = false,
  });

  final bool onboarded;
  final bool recordingOptIn;
  final String name;
  final String business;
  final String language;
  final List<String> terms;

  /// Saved-contact lookup keys of Private people.
  final List<String> privateKeys;

  /// True once a Private people choice was saved, even an empty one. Starred
  /// contacts are pre-ticked only before that, so the picker never shows
  /// ticks the User already removed.
  final bool privateChosen;
  final String? emergencyName;
  final String? emergencyE164;
  final String? recordingFolder;

  /// Pitch mode (SPEC story 46): during a call, the best section of the
  /// User's pitch Notes is highlighted as the other party speaks.
  final bool pitchMode;

  /// Check what is said live on every call, Saved contacts too.
  final bool liveCheckAllCalls;

  static const maxTerms = 20;

  /// The keys the core's `UserProfile.load` reads (`language_code`,
  /// `business_terms`), so after-call transcription gets the main language
  /// and spells the business terms right.
  /// A blank name or business is left out (null), not an empty string, so
  /// the core's prompts never read "" as a name.
  Map<String, Object?> toJson() => {
    'name': name.trim().isEmpty ? null : name.trim(),
    'business': business.trim().isEmpty ? null : business.trim(),
    'language_code': sarvamLanguageCode(language),
    'business_terms': terms.take(maxTerms).toList(),
  };
}

/// Sarvam `language_code` for a language name from the About you step.
String sarvamLanguageCode(String language) => switch (language) {
  'English' => 'en-IN',
  'Marathi' => 'mr-IN',
  'Tamil' => 'ta-IN',
  'Bengali' => 'bn-IN',
  'Gujarati' => 'gu-IN',
  'Telugu' => 'te-IN',
  'Kannada' => 'kn-IN',
  _ => 'hi-IN',
};

abstract final class ProfileKeys {
  static const onboarded = 'onboarded';
  static const recordingOptIn = 'recording_opt_in';
  static const name = 'user_name';
  static const business = 'user_business';
  static const language = 'user_language';
  static const terms = 'user_terms';
  static const privateKeys = 'private_lookup_keys';
  static const emergencyName = 'emergency_name';
  static const emergencyE164 = 'emergency_e164';
  static const recordingFolder = 'recording_folder_uri';
  static const memoryMetaKey = 'user_profile';
  static const pitchMode = 'pitch_mode';
  static const liveCheckAllCalls = 'live_check_all_calls';

  /// The onboarding step to reopen on, until onboarding finishes.
  static const onboardingStep = 'onboarding_step';
}

class ProfileNotifier extends Notifier<UserProfile> {
  SharedPreferences get _p => ref.read(sharedPrefsProvider);

  @override
  UserProfile build() {
    final p = ref.watch(sharedPrefsProvider);
    return UserProfile(
      onboarded: p.getBool(ProfileKeys.onboarded) ?? false,
      recordingOptIn: p.getBool(ProfileKeys.recordingOptIn) ?? false,
      name: p.getString(ProfileKeys.name) ?? '',
      business: p.getString(ProfileKeys.business) ?? '',
      language: p.getString(ProfileKeys.language) ?? 'Hindi',
      terms: p.getStringList(ProfileKeys.terms) ?? const [],
      privateKeys: p.getStringList(ProfileKeys.privateKeys) ?? const [],
      privateChosen: p.containsKey(ProfileKeys.privateKeys),
      emergencyName: p.getString(ProfileKeys.emergencyName),
      emergencyE164: p.getString(ProfileKeys.emergencyE164),
      recordingFolder: p.getString(ProfileKeys.recordingFolder),
      pitchMode: p.getBool(ProfileKeys.pitchMode) ?? false,
      liveCheckAllCalls: p.getBool(ProfileKeys.liveCheckAllCalls) ?? false,
    );
  }

  Future<void> setPitchMode(bool v) async {
    await _p.setBool(ProfileKeys.pitchMode, v);
    ref.invalidateSelf();
    GuardService.settingsChanged();
  }

  Future<void> setLiveCheckAllCalls(bool v) async {
    await _p.setBool(ProfileKeys.liveCheckAllCalls, v);
    ref.invalidateSelf();
    GuardService.settingsChanged();
  }

  Future<void> setRecordingOptIn(bool v) async {
    await _p.setBool(ProfileKeys.recordingOptIn, v);
    ref.invalidateSelf();
    GuardService.settingsChanged();
  }

  Future<void> saveAboutYou({
    required String name,
    required String business,
    required String language,
    required List<String> terms,
  }) async {
    await _p.setString(ProfileKeys.name, name.trim());
    await _p.setString(ProfileKeys.business, business.trim());
    await _p.setString(ProfileKeys.language, language);
    await _p.setStringList(ProfileKeys.terms, terms.take(UserProfile.maxTerms).toList());
    ref.invalidateSelf();
    GuardService.settingsChanged();
    _mirror();
  }

  /// People already in Memory who would become Private with [keys] and
  /// [contacts] (only the newly added ones), so the picker can ask first.
  List<int> newlyPrivatePeople(List<String> keys, {Iterable<SavedContactInfo> contacts = const []}) {
    final before = state.privateKeys.toSet();
    final added = keys.where((k) => !before.contains(k)).toSet();
    return ref
        .read(realMemoryRepoProvider)
        .personIdsForContacts(
          lookupKeys: added,
          numbers: [
            for (final c in contacts)
              if (added.contains(c.lookupKey)) ...c.numbersE164,
          ],
        );
  }

  /// Stores the Private lookup keys. [contacts] are the picked Saved
  /// contacts: each goes through the core Private gate, which also stores
  /// the HMAC of every number, so their calls are ignored even before the
  /// contact is matched by lookup key. Anyone newly Private who is already
  /// in Memory is erased the same way as "Mark as Private" on their page,
  /// so their old calls cannot be searched or asked about.
  ///
  /// A key that was Private before and is not in [keys] any more is taken
  /// out of the Private gate: its lookup key, and the HMACs of its numbers
  /// when [known] has the contact (the picker passes every contact it
  /// listed). A number another Private contact still has stays gated.
  /// Returns the ids of the People erased.
  Future<List<int>> setPrivateKeys(
    List<String> keys, {
    Iterable<SavedContactInfo> contacts = const [],
    Iterable<SavedContactInfo> known = const [],
    Iterable<String> extraRemoved = const [],
    Map<String, List<String>> rekeyed = const {},
  }) async {
    final erase = newlyPrivatePeople(keys, contacts: contacts);
    final removed = {...state.privateKeys.toSet().difference(keys.toSet()), ...extraRemoved}..removeAll(keys);
    await _p.setStringList(ProfileKeys.privateKeys, keys);
    final repo = ref.read(realMemoryRepoProvider);
    var droppedChats = 0;
    if (removed.isNotEmpty || contacts.isNotEmpty || rekeyed.isNotEmpty) {
      final gate = await ref.read(privateGateProvider.future);
      for (final e in rekeyed.entries) {
        gate.rekeyContact(e.key, e.value);
        removed.remove(e.key);
      }
      final byKey = {
        for (final c in [...known, ...contacts]) c.lookupKey: c,
      };
      for (final k in removed) {
        gate.removeContact(byKey[k] ?? SavedContactInfo(lookupKey: k, displayName: '', numbersE164: const []));
      }
      // After the removals, so a number shared with a removed contact is gated again.
      contacts.forEach(gate.addContact);
      if (contacts.isNotEmpty) {
        droppedChats = WhatsAppStore(
          ref.read(memoryDatabaseProvider),
          gate: gate,
        ).dropPrivate(contacts: [...known, ...contacts]);
      }
    }
    repo.addPrivateLookupKeys(keys);
    final cancel = ref.read(cancelCallNotificationsProvider);
    final calls = <int>[];
    final erased = <int>[];
    if (erase.isNotEmpty) {
      // The same rule as the resume resync, checked against the gate now.
      final lifecycle = await ref.read(personLifecycleProvider.future);
      for (final id in erase) {
        final d = await lifecycle.markPrivateIfPrivate(id);
        if (!d.deleted) continue;
        erased.add(id);
        calls.addAll(d.callIds);
      }
    }
    if (calls.isNotEmpty) await cancel(calls);
    if (erased.isNotEmpty || droppedChats > 0) ref.read(memoryActionsProvider).refresh();
    ref.invalidateSelf();
    ref.invalidate(privateNumberCountProvider);
    GuardService.privacyChanged();
    return erased;
  }

  /// Hashes numbers added to a Private Saved contact since it was picked
  /// (FINAL_PLAN: on app open and when contacts change), then erases anyone
  /// in Memory who is Private by it, as "Mark as Private" does (see
  /// `PersonLifecycle.resyncPrivateContacts`: a non-Private Person who only
  /// shares a number is kept). Takes the erased Calls' notifications off the
  /// screen. Needs Contacts; without the contacts port (tests) it does
  /// nothing. Returns the ids of the People erased, so an Ask session about
  /// one of them can end.
  Future<List<int>> resyncPrivateContacts() async {
    final source = tryReadPort(ref, contactsSourceProvider);
    if (source == null) return const [];
    // Read before the await: the notifier may be rebuilt meanwhile.
    final actions = ref.read(memoryActionsProvider);
    final cancel = ref.read(cancelCallNotificationsProvider);
    final lifecycle = await ref.read(personLifecycleProvider.future);
    final r = await lifecycle.resyncPrivateContacts(source);
    if (r.replacedKeys.isNotEmpty && _p.containsKey(ProfileKeys.privateKeys)) {
      final current = _p.getStringList(ProfileKeys.privateKeys) ?? const [];
      final updated = <String>[];
      final seen = <String>{};
      for (final k in current) {
        final next = r.replacedKeys[k];
        if (next != null) {
          for (final nk in next) {
            if (seen.add(nk)) updated.add(nk);
          }
        } else if (seen.add(k)) {
          updated.add(k);
        }
      }
      await _p.setStringList(ProfileKeys.privateKeys, updated);
      if (ref.mounted) ref.invalidateSelf();
    }
    // Only on a change: this runs on every app open and resume.
    if (r.changed) {
      if (ref.mounted) ref.invalidate(privateNumberCountProvider);
      GuardService.privacyChanged();
    }
    if (r.erasedCallIds.isNotEmpty) await cancel(r.erasedCallIds);
    if (r.erasedPersonIds.isNotEmpty || r.droppedChats > 0) actions.refresh();
    return r.erasedPersonIds;
  }

  /// The step onboarding was on when the app last closed.
  int get onboardingStep => _p.getInt(ProfileKeys.onboardingStep) ?? 0;

  Future<void> setOnboardingStep(int step) => _p.setInt(ProfileKeys.onboardingStep, step);

  Future<void> setEmergencyContact(String? name, String? e164) async {
    if (name == null || e164 == null) {
      await _p.remove(ProfileKeys.emergencyName);
      await _p.remove(ProfileKeys.emergencyE164);
    } else {
      await _p.setString(ProfileKeys.emergencyName, name);
      await _p.setString(ProfileKeys.emergencyE164, e164);
    }
    ref.invalidateSelf();
    GuardService.settingsChanged();
  }

  Future<void> setRecordingFolder(String? uri) async {
    if (uri == null) {
      await _p.remove(ProfileKeys.recordingFolder);
    } else {
      await _p.setString(ProfileKeys.recordingFolder, uri);
    }
    ref.invalidateSelf();
    GuardService.settingsChanged();
  }

  Future<void> completeOnboarding() async {
    await _p.setBool(ProfileKeys.onboarded, true);
    await _p.remove(ProfileKeys.onboardingStep);
    ref.invalidateSelf();
  }

  void _mirror() {
    try {
      ref.read(memoryDatabaseProvider).setMeta(ProfileKeys.memoryMetaKey, jsonEncode(state.toJson()));
    } on Object {
      // Memory may not be open yet; prefs hold the truth.
    }
  }

  /// On app start: rewrites `meta.user_profile` from the saved profile when
  /// it differs, so installs that stored the old `language` / `terms` keys
  /// (which the core never read) carry their values over.
  void syncMemoryProfile() {
    try {
      final db = ref.read(memoryDatabaseProvider);
      final want = jsonEncode(state.toJson());
      if (db.getMeta(ProfileKeys.memoryMetaKey) != want) db.setMeta(ProfileKeys.memoryMetaKey, want);
    } on Object {
      // Memory may not be open; the next About you save writes it.
    }
  }
}

final profileProvider = NotifierProvider<ProfileNotifier, UserProfile>(ProfileNotifier.new);

/// How many number HMACs the Private gate holds. Unsaved people marked
/// Private are kept only this way (no name, no lookup key), so Settings uses
/// it to say they exist. 0 when Memory is not open.
final privateNumberCountProvider = Provider<int>((ref) {
  ref.watch(memoryRevisionProvider);
  try {
    return ref.watch(memoryDatabaseProvider).db.select('SELECT COUNT(*) AS n FROM private_number').first['n'] as int;
  } on Object {
    return 0;
  }
});

// ------------------------------------------------------------------ Ask

/// The core's Ask agent ([CoreAskBackend]) when a Fireworks key is set and
/// Memory has calls of its own; otherwise the labelled [SampleAskBackend].
final askBackendProvider = Provider<AskBackend>((ref) {
  final repo = ref.watch(memoryRepoProvider);
  if (ApiKeys.hasFireworks && !ref.watch(usingSampleProvider)) {
    return CoreAskBackend(repo, ref.watch(askServiceProvider.future));
  }
  return SampleAskBackend(repo);
});
