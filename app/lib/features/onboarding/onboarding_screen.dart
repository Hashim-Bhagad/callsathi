/// First run: hero and consent (the call-audio choice), You, permissions,
/// Private people (right after Contacts is allowed), dialer recording check,
/// Emergency contact, the voice check on this phone.
///
/// Without call audio the dialer recording and Emergency contact steps are
/// skipped (both only work with it), and nothing that serves call audio
/// (Microphone, Accessibility, Audio files) is asked for.
library;

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show PrivateGate;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../platform/build_variant.dart';
import '../../platform/platform_api.dart';
import '../../platform/providers.dart' show privateGateProvider;
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/model_check_card.dart';
import '../../ui/pixel/pixel_morph.dart';
import '../../ui/pixel_voice_bars.dart';
import '../../ui/trust.dart' show InfoBanner;
import '../memory/ask_controller.dart' show askControllerProvider, askPersonProvider;
import '../settings/permissions_list.dart';
import '../settings/voice_models.dart' show voiceModelName, formatCheckTime;
import 'voice_model_download.dart';

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  static const stepCount = 7;

  /// Step indexes.
  static const hero = 0, you = 1, permissions = 2, private = 3, recording = 4, emergency = 5, model = 6;

  /// Steps that only matter with call audio.
  static const callAudioSteps = {recording, emergency};

  /// Whether [step] is shown: the call-audio steps only with call audio, and
  /// never the Emergency contact step in the download APK, which cannot send SMS.
  static bool shows(int step, {required bool callAudio, BuildVariant variant = BuildVariant.current}) =>
      (callAudio || !callAudioSteps.contains(step)) && !(variant.isDownload && step == emergency);

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  /// Reopens where the User left off, e.g. when Android closed the app while
  /// they were in system Settings allowing a permission.
  late int _step = ref.read(profileProvider.notifier).onboardingStep.clamp(0, OnboardingScreen.stepCount - 1);

  /// Steps already opened stay built, so Back keeps what was typed, ticked
  /// or checked on them.
  late final Set<int> _opened = {_step};

  void _go(int step) {
    final to = step.clamp(0, OnboardingScreen.stepCount - 1);
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() => (_step = to, _opened.add(to)));
    ref.read(profileProvider.notifier).setOnboardingStep(to);
  }

  bool _shown(int step) => OnboardingScreen.shows(
    step,
    callAudio: ref.read(profileProvider).recordingOptIn,
    variant: ref.read(buildVariantProvider),
  );

  void _next() {
    var to = _step + 1;
    while (to < OnboardingScreen.stepCount - 1 && !_shown(to)) {
      to++;
    }
    _go(to);
  }

  void _back() {
    var to = _step - 1;
    while (to > 0 && !_shown(to)) {
      to--;
    }
    _go(to);
  }

  Future<void> _finish({bool protectionOff = false}) async {
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(profileProvider.notifier).completeOnboarding();
    if (!mounted) return;
    context.go(Routes.home);
    if (protectionOff) {
      messenger.showSnackBar(
        const SnackBar(
          key: Key('protectionOffNotice'),
          content: Text("Call protection is off. Turn it on in Settings when you're ready."),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final steps = <Widget>[
      _HeroStep(onNext: _next),
      _YouStep(onNext: _next),
      _PermissionsStep(onNext: _next),
      _PrivateStep(onNext: _next),
      _RecordingStep(onNext: _next),
      _EmergencyStep(onNext: _next),
      _ModelStep(onDone: _finish),
    ];
    // The progress cells count only the steps this User goes through.
    final optIn = ref.watch(profileProvider).recordingOptIn;
    final variant = ref.watch(buildVariantProvider);
    final visible = [
      for (var i = 0; i < OnboardingScreen.stepCount; i++)
        if (OnboardingScreen.shows(i, callAudio: optIn, variant: variant)) i,
    ];
    final position = visible.indexOf(_step);
    return PopScope(
      canPop: _step == 0,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 8, 20, 4),
                child: Row(
                  children: [
                    SizedBox(
                      width: 48,
                      child: _step == 0
                          ? const Padding(padding: EdgeInsets.only(left: 12), child: CallSathiLogo(size: 24))
                          : IconButton(tooltip: 'Back', icon: const Icon(Icons.arrow_back), onPressed: _back),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _StepCells(current: position < 0 ? _step : position, total: visible.length),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: IndexedStack(
                  index: _step,
                  children: [
                    // The hero keeps nothing worth saving, and its bars animate:
                    // it is built only while it shows, so nothing ticks offstage.
                    for (final (i, step) in steps.indexed)
                      _opened.contains(i) && (i != OnboardingScreen.hero || _step == OnboardingScreen.hero)
                          ? step
                          : const SizedBox.shrink(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Progress as a row of pixel cells (no "1 / 7" counter).
class _StepCells extends StatelessWidget {
  const _StepCells({required this.current, required this.total});
  final int current;
  final int total;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Step ${current + 1} of $total',
      child: Row(
        children: [
          for (var i = 0; i < total; i++) ...[
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  // Done steps dim, the current step is full amber, the rest are ink.
                  color: i == current
                      ? Palette.amber500
                      : i < current
                      ? Palette.amber500.withValues(alpha: 0.45)
                      : Palette.ink4,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
            ),
            if (i < total - 1) const SizedBox(width: 4),
          ],
        ],
      ),
    );
  }
}

/// Title, body and one filled action at the bottom.
class _StepScaffold extends StatelessWidget {
  const _StepScaffold({
    required this.title,
    this.intro,
    required this.children,
    required this.primaryLabel,
    required this.onPrimary,
    this.secondary,
    this.hint,
    this.busy = false,
  });
  final String title;
  final String? intro;
  final List<Widget> children;
  final String primaryLabel;
  final VoidCallback? onPrimary;
  final Widget? secondary;

  /// Says why the primary action is not ready yet ("Run the model check first.").
  final String? hint;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(Space.gutter, Space.xl, Space.gutter, Space.xxl),
            children: [
              Semantics(header: true, child: Text(title, style: t.headlineMedium)),
              if (intro != null) ...[
                const SizedBox(height: Space.sm),
                Text(intro!, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
              ],
              const SizedBox(height: Space.xxl),
              ...children,
            ],
          ),
        ),
        Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Palette.separator)),
          ),
          padding: const EdgeInsets.fromLTRB(Space.gutter, Space.md, Space.gutter, Space.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hint != null && onPrimary == null && !busy) ...[
                Text(hint!, style: t.bodySmall, textAlign: TextAlign.center),
                const SizedBox(height: Space.sm),
              ],
              PrimaryAction(label: primaryLabel, onPressed: onPrimary, busy: busy),
              if (secondary != null) ...[const SizedBox(height: Space.xs), secondary!],
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 1. Hero

class _HeroStep extends ConsumerWidget {
  const _HeroStep({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final hero = CsType.of(context).hero;
    const points = <(IconData, String)>[
      (Icons.toggle_on_outlined, 'Call audio is your choice. You pick below, and you can change it any time.'),
      (Icons.graphic_eq, 'Audio goes to Sarvam to become text. Backups: Microsoft, ElevenLabs.'),
      (Icons.notes, "Transcript text goes to online AI hosts that say they don't store it."),
      (Icons.lock_outline, 'Your Memory stays encrypted on this phone.'),
      (Icons.auto_delete_outlined, 'Audio is deleted after 30 days unless you pin the call.'),
      (Icons.gavel_outlined, "Your data is handled under India's DPDP Act 2023."),
    ];
    return Column(
      children: [
        Expanded(
          child: Stack(
            children: [
              const Positioned.fill(child: FilmGrain()),
              ListView(
                padding: const EdgeInsets.fromLTRB(20, 28, 20, 24),
                children: [
                  // Decorative: nothing is listening before consent, so TalkBack says nothing here.
                  const ExcludeSemantics(child: PixelVoiceBars(bars: 22, rows: 6, cell: 6, gap: 3)),
                  const SizedBox(height: 28),
                  Text("Knows who's real.", style: hero),
                  Text('Remembers every call.', style: hero.copyWith(color: Palette.amber500)),
                  const SizedBox(height: 16),
                  Text('A call companion for people whose work runs on phone calls.', style: t.bodyLarge),
                  const SizedBox(height: 28),
                  const Eyebrow('Before you start'),
                  const SizedBox(height: 10),
                  for (final (icon, text) in points)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(icon, size: 18, color: Palette.grey500),
                          const SizedBox(width: 12),
                          Expanded(child: Text(text, style: t.bodyMedium)),
                        ],
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        // The choice itself: two equal buttons, each saying what it means.
        // No switch and no default, so the User picks (DPDP: free consent).
        Container(
          decoration: const BoxDecoration(
            border: Border(top: BorderSide(color: Palette.separator)),
          ),
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Picking one means you agree to the points above.',
                style: t.bodySmall,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: Space.md),
              ConsentChoice(
                key: const Key('consentUseAudio'),
                filled: true,
                label: 'Use call audio',
                outcome: 'Checks voices during calls and keeps what was said in Memory.',
                onPressed: () => _choose(ref, true),
              ),
              const SizedBox(height: Space.sm),
              ConsentChoice(
                key: const Key('consentNoAudio'),
                filled: false,
                label: "Don't use call audio",
                outcome: 'Call protection stays off. You can turn it on later in Settings.',
                onPressed: () => _choose(ref, false),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _choose(WidgetRef ref, bool useAudio) async {
    await ref.read(profileProvider.notifier).setRecordingOptIn(useAudio);
    onNext();
  }
}

/// One of the two call-audio choices: same size, filled or outlined, with
/// the outcome inside the button so the two read as equals.
class ConsentChoice extends StatelessWidget {
  const ConsentChoice({
    super.key,
    required this.filled,
    required this.label,
    required this.outcome,
    required this.onPressed,
  });
  final bool filled;
  final String label;
  final String outcome;
  final VoidCallback onPressed;

  static const height = 68.0;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final fg = filled ? Palette.amberInk : Palette.paper;
    final child = Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.sm),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: t.labelLarge?.copyWith(color: fg), textAlign: TextAlign.center),
          const SizedBox(height: 2),
          Text(
            outcome,
            style: t.bodySmall?.copyWith(color: filled ? fg.withValues(alpha: 0.85) : Palette.grey500),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
    const size = Size.fromHeight(height);
    return PressScale(
      enabled: true,
      child: filled
          ? FilledButton(style: FilledButton.styleFrom(minimumSize: size), onPressed: onPressed, child: child)
          : OutlinedButton(style: OutlinedButton.styleFrom(minimumSize: size), onPressed: onPressed, child: child),
    );
  }
}

// ---------------------------------------------------------------- 2. You

/// The About you form, also opened from Settings after onboarding.
class AboutYouEditor extends StatelessWidget {
  const AboutYouEditor({super.key, required this.onSaved});
  final VoidCallback onSaved;

  @override
  Widget build(BuildContext context) => _YouStep(onNext: onSaved, primaryLabel: 'Save');
}

class _YouStep extends ConsumerStatefulWidget {
  const _YouStep({required this.onNext, this.primaryLabel = 'Continue'});
  final VoidCallback onNext;
  final String primaryLabel;

  @override
  ConsumerState<_YouStep> createState() => _YouStepState();
}

class _YouStepState extends ConsumerState<_YouStep> {
  static const languages = ['Hindi', 'English', 'Marathi', 'Tamil', 'Bengali', 'Gujarati', 'Telugu', 'Kannada'];
  late final TextEditingController _name;
  late final TextEditingController _business;
  final _term = TextEditingController();
  final _termFocus = FocusNode();
  late String _language;
  late List<String> _terms;

  @override
  void initState() {
    super.initState();
    final p = ref.read(profileProvider);
    _name = TextEditingController(text: p.name);
    _business = TextEditingController(text: p.business);
    _language = p.language;
    _terms = [...p.terms];
  }

  @override
  void dispose() {
    _name.dispose();
    _business.dispose();
    _term.dispose();
    _termFocus.dispose();
    super.dispose();
  }

  void _addTerm() {
    final v = _term.text.trim();
    if (v.isEmpty || _terms.length >= UserProfile.maxTerms || _terms.contains(v)) return;
    setState(() => _terms.add(v));
    _term.clear();
  }

  Future<void> _save() async {
    _addTerm();
    await ref
        .read(profileProvider.notifier)
        .saveAboutYou(name: _name.text, business: _business.text, language: _language, terms: _terms);
    if (mounted) widget.onNext();
  }

  @override
  Widget build(BuildContext context) {
    final full = _terms.length >= UserProfile.maxTerms;
    return _StepScaffold(
      title: 'About you',
      intro: 'Summaries use your name, and transcripts spell your product names right.',
      primaryLabel: widget.primaryLabel,
      onPrimary: _save,
      children: [
        TextField(
          controller: _name,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.next,
          autofillHints: const [AutofillHints.name],
          decoration: const InputDecoration(labelText: 'Your name', helperText: 'Summaries call you by this name'),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _business,
          textCapitalization: TextCapitalization.sentences,
          textInputAction: TextInputAction.next,
          decoration: const InputDecoration(labelText: 'Your business', hintText: 'Tiles and sanitaryware shop'),
        ),
        const SizedBox(height: 12),
        DropdownMenu<String>(
          initialSelection: _language,
          expandedInsets: EdgeInsets.zero,
          label: const Text('Main language on calls'),
          dropdownMenuEntries: [for (final l in languages) DropdownMenuEntry(value: l, label: l)],
          onSelected: (v) => setState(() => _language = v ?? _language),
        ),
        const SizedBox(height: 24),
        Eyebrow(
          'Business terms',
          trailing: Text('${_terms.length} of ${UserProfile.maxTerms}', style: CsType.of(context).label),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('termField'),
          controller: _term,
          focusNode: _termFocus,
          enabled: !full,
          textInputAction: TextInputAction.done,
          // Handling Enter here stops the default unfocus, so the next term can be typed straight away.
          onEditingComplete: () {
            _addTerm();
            if (_terms.length < UserProfile.maxTerms) _termFocus.requestFocus();
          },
          textCapitalization: TextCapitalization.words,
          decoration: InputDecoration(
            hintText: full ? 'You have added all 20' : 'Kajaria, vitrified, GVT',
            helperText: full ? null : 'Product and brand names. Press enter to add each one.',
            suffixIcon: IconButton(tooltip: 'Add term', icon: const Icon(Icons.add), onPressed: full ? null : _addTerm),
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final term in _terms)
              InputChip(
                label: Text(term),
                deleteButtonTooltipMessage: 'Remove $term',
                onDeleted: () => setState(() => _terms.remove(term)),
              ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 3. Private people

/// Multi-select over Saved contacts, starred ones pre-ticked. Shared with Settings.
class PrivatePeoplePicker extends ConsumerStatefulWidget {
  const PrivatePeoplePicker({super.key, required this.builder});

  /// Gets the list and a save callback so the host chooses its own button.
  /// The callback returns false when the User cancelled (nothing saved).
  /// [canSave] is false until the contacts are listed (loading, Contacts not
  /// allowed, or unreadable): saving then would wipe the saved choice, so
  /// the host disables its button or moves on without saving.
  final Widget Function(BuildContext context, Widget list, Future<bool> Function() save, bool canSave) builder;

  @override
  ConsumerState<PrivatePeoplePicker> createState() => _PrivatePeoplePickerState();
}

class _PrivatePeoplePickerState extends ConsumerState<PrivatePeoplePicker> with WidgetsBindingObserver {
  /// Null while Contacts is not allowed: the list asks for it first, since
  /// without it the phone hands back no contacts at all.
  late Future<List<SavedContactInfo>?> _contacts = _load();

  /// The ticks. Null until the contacts are listed, so nothing is saved from
  /// a list the User never saw.
  Set<String>? _selected;

  /// Saved Private lookup keys that no longer match any listed contact.
  Set<String> _missingKeys = const {};

  /// Saved Private lookup keys that matched a renamed contact on the phone.
  Map<String, List<String>> _remapped = const {};

  /// Listed contacts ticked initially because their number is already in the
  /// Private gate (so unticking them clears the gate even when their key was
  /// not yet in `profile.privateKeys`).
  Set<String> _initialGated = const {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from system Settings, where a refused Contacts is turned on. A
  /// read that failed is tried again too.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final current = _contacts;
    current.catchError((Object _) => null).then((list) {
      if (list == null && mounted && identical(_contacts, current)) setState(_reload);
    });
  }

  Future<List<SavedContactInfo>?> _load() async {
    final api = ref.read(platformApiProvider);
    final status = (await api.permissionStatuses())[PermissionItem.contacts];
    if (status != PermissionStatusView.granted) return null;
    final list = await api.savedContacts();
    PrivateGate? gate;
    try {
      gate = ref.read(privateGateProvider).value ?? await ref.read(privateGateProvider.future);
    } on Object {
      gate = null;
    }
    if (mounted) setState(() => _selected ??= _initialTicks(list, gate));
    return list;
  }

  /// The saved choice; starred contacts are pre-ticked only until a choice
  /// is saved (FINAL_PLAN 7, onboarding step 3). Missing saved keys are
  /// matched to renamed contacts when possible, or shown so they can be
  /// unticked. Listed contacts whose number is already gated are ticked too.
  Set<String> _initialTicks(List<SavedContactInfo> contacts, PrivateGate? gate) {
    final profile = ref.read(profileProvider);
    final listedKeys = {for (final c in contacts) c.lookupKey};
    final remapped = <String, List<String>>{};
    final missing = <String>{};
    final gated = <String>{};
    final ticks = <String>{};
    final excluded = {...profile.privateKeys};
    for (final k in profile.privateKeys) {
      if (listedKeys.contains(k)) {
        ticks.add(k);
        continue;
      }
      final matches = gate?.matchingRenamedContacts(k, contacts, excludeKeys: excluded) ?? const <SavedContactInfo>[];
      if (matches.isNotEmpty) {
        final newKeys = [for (final m in matches) m.lookupKey];
        remapped[k] = newKeys;
        ticks.addAll(newKeys);
        gated.addAll(newKeys);
        excluded.addAll(newKeys);
      } else {
        missing.add(k);
        ticks.add(k);
      }
    }
    if (gate != null) {
      for (final c in contacts) {
        if (!ticks.contains(c.lookupKey) && gate.isMaybePrivate(c)) {
          ticks.add(c.lookupKey);
          gated.add(c.lookupKey);
        }
      }
    }
    if (!profile.privateChosen) {
      for (final c in contacts) {
        if (c.starred) ticks.add(c.lookupKey);
      }
    }
    _missingKeys = missing;
    _remapped = remapped;
    _initialGated = gated;
    return ticks;
  }

  Future<void> _allowContacts() async {
    final api = ref.read(platformApiProvider);
    await api.request(PermissionItem.contacts);
    if (mounted) setState(_reload);
  }

  void _reload() {
    // A read that fails can do so before the list is rebuilt to listen to
    // it. The list still shows the failure.
    _contacts = _load()..ignore();
  }

  Future<bool> _save() async {
    final selected = _selected;
    if (selected == null) return false; // Nothing listed yet: keep the saved choice.
    final keys = selected.toList();
    final listed = await _contacts.catchError((Object _) => <SavedContactInfo>[]) ?? const <SavedContactInfo>[];
    final contacts = [
      for (final c in listed)
        if (keys.contains(c.lookupKey)) c,
    ];
    final profile = ref.read(profileProvider.notifier);
    // Someone already in Memory: making them Private erases what it has.
    final known = profile.newlyPrivatePeople(keys, contacts: contacts).length;
    if (known > 0) {
      if (!mounted) return false;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Erase what Memory has about them?'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                known == 1
                    ? 'One person you picked already has calls in Memory. Making them Private erases those calls, '
                          'Promises and Notes.'
                    : '$known people you picked already have calls in Memory. Making them Private erases those calls, '
                          'Promises and Notes.',
              ),
              const SizedBox(height: 12),
              // As on a Person's page: the dialer's copies are not CallSathi's to delete.
              Text(
                'Your dialer keeps its own copy of call recordings. Delete those there too.',
                style: Theme.of(ctx).textTheme.bodySmall?.copyWith(color: Palette.paper),
              ),
              const SizedBox(height: 8),
              TextButton.icon(
                key: const Key('privateOpenDialerFolder'),
                onPressed: () => ref.read(platformApiProvider).openDialerRecordingsFolder(),
                icon: const Icon(Icons.folder_open_outlined, size: 18),
                label: const Text("Open the dialer's recordings"),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(
              key: const Key('privateEraseConfirm'),
              style: TextButton.styleFrom(foregroundColor: Palette.red500),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Erase and save'),
            ),
          ],
        ),
      );
      if (ok != true) return false;
    }
    // Every listed contact, so the ones unticked leave the Private gate too.
    final keySet = keys.toSet();
    final extraRemoved = [for (final k in _initialGated) if (!keySet.contains(k)) k];
    final rekeyed = {
      for (final e in _remapped.entries)
        if (e.value.any(keySet.contains)) e.key: [for (final nk in e.value) if (keySet.contains(nk)) nk],
    };
    final erased = await profile.setPrivateKeys(
      keys,
      contacts: contacts,
      known: listed,
      extraRemoved: extraRemoved,
      rekeyed: rekeyed,
    );
    // An Ask session about someone just erased ends with them.
    if (mounted && erased.contains(ref.read(askPersonProvider))) {
      ref.read(askControllerProvider.notifier).newConversation();
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final list = FutureBuilder<List<SavedContactInfo>?>(
      future: _contacts,
      builder: (context, snap) {
        if (snap.hasError) {
          return const EmptyState(
            icon: Icons.contacts_outlined,
            title: "Can't read your contacts",
            body: 'You can add Private people later in Settings.',
          );
        }
        if (snap.connectionState != ConnectionState.done) {
          return const Padding(padding: EdgeInsets.all(24), child: LinearProgressIndicator());
        }
        if (snap.data == null) {
          return EmptyState(
            icon: Icons.contacts_outlined,
            title: 'Allow Contacts to pick them',
            body: 'CallSathi lists your Saved contacts here so you can tick family and friends.',
            action: FilledButton.tonal(
              key: const Key('privateAllowContacts'),
              onPressed: _allowContacts,
              child: const Text('Allow Contacts'),
            ),
          );
        }
        final selected = _selected;
        if (selected == null) return const Padding(padding: EdgeInsets.all(24), child: LinearProgressIndicator());
        final contacts = [...snap.data!]
          ..sort((a, b) {
            if (a.starred != b.starred) return a.starred ? -1 : 1;
            return a.displayName.compareTo(b.displayName);
          });
        final missing = _missingKeys.toList();
        if (contacts.isEmpty && missing.isEmpty) {
          return const EmptyState(
            icon: Icons.contacts_outlined,
            title: 'No Saved contacts yet',
            body: 'Contacts you save on this phone show up here.',
          );
        }
        return Card(
          child: Column(
            children: [
              for (final k in missing)
                CheckboxListTile(
                  key: Key('private-missing-$k'),
                  value: selected.contains(k),
                  onChanged: (v) => setState(() => v! ? selected.add(k) : selected.remove(k)),
                  title: const Text('No longer in your contacts'),
                  subtitle: const Text('Untick to stop keeping their calls out of Memory'),
                  secondary: const Icon(Icons.person_off_outlined, size: 18),
                  controlAffinity: ListTileControlAffinity.trailing,
                ),
              for (final c in contacts)
                CheckboxListTile(
                  value: selected.contains(c.lookupKey),
                  onChanged: (v) => setState(() => v! ? selected.add(c.lookupKey) : selected.remove(c.lookupKey)),
                  title: Text(c.displayName),
                  subtitle: c.numbersE164.isEmpty
                      ? null
                      : Text(
                          formatPhone(c.numbersE164.first),
                          style: CsType.of(context).mono.copyWith(color: Palette.grey500, fontSize: 12),
                        ),
                  secondary: c.starred ? const Icon(Icons.star_outline, size: 18) : null,
                  controlAffinity: ListTileControlAffinity.trailing,
                ),
            ],
          ),
        );
      },
    );
    return widget.builder(context, list, _save, _selected != null);
  }
}

class _PrivateStep extends StatelessWidget {
  const _PrivateStep({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    return PrivatePeoplePicker(
      builder: (context, list, save, canSave) => _StepScaffold(
        title: 'Private people',
        intro:
            'Pick family and friends. Their calls are not recorded, written down or stored. CallSathi only checks '
            'for an AI voice, on this phone, and warns you if it hears one. '
            'Starred contacts are ticked for you. You can change this later in Settings.',
        // Saves the ticks too; "Save" read wrong with nobody to pick.
        primaryLabel: 'Continue',
        // Without a list (Contacts not allowed yet) there is nothing to save:
        // moving on keeps starred contacts pre-ticked for later.
        onPrimary: () async {
          if (!canSave || await save()) onNext();
        },
        children: [list],
      ),
    );
  }
}

// ---------------------------------------------------------------- 4. Permissions

class _PermissionsStep extends ConsumerWidget {
  const _PermissionsStep({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final optIn = ref.watch(profileProvider).recordingOptIn;
    return _StepScaffold(
      title: 'Permissions',
      intro: optIn
          ? 'Each row says what it unlocks. Allow what you want; '
                'you can change any of them later in Settings.'
          : 'Call protection stays off until you turn it on in Settings. '
                'Allow what you want now, or skip and change it later.',
      primaryLabel: 'Continue',
      onPrimary: onNext,
      // Sending SMS is asked only on the Emergency contact step. Without call
      // audio, the rows that serve only call audio are left out.
      children: [
        PermissionsList(
          // A new list when the choice changes, so asked rows start fresh.
          key: ValueKey(optIn),
          exclude: const {PermissionItem.smsSend},
          callAudio: optIn,
          onboarding: true,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 5. Dialer recording

class _RecordingStep extends ConsumerStatefulWidget {
  const _RecordingStep({required this.onNext});
  final VoidCallback onNext;

  @override
  ConsumerState<_RecordingStep> createState() => _RecordingStepState();
}

class _RecordingStepState extends ConsumerState<_RecordingStep> {
  RecordingCheckResult? _result;
  bool _busy = false;

  Future<void> _find() async {
    if (!mounted) return;
    final api = ref.read(platformApiProvider);
    setState(() => _busy = true);
    RecordingCheckResult r;
    try {
      r = await api.findNewestRecording();
    } on Object {
      r = const RecordingCheckResult(
        error: "Couldn't check your recordings. Allow Audio files in Permissions, or pick the folder.",
      );
    }
    if (mounted) setState(() => (_result = r, _busy = false));
  }

  Future<void> _pick() async {
    final api = ref.read(platformApiProvider);
    final profile = ref.read(profileProvider.notifier);
    final String? uri;
    try {
      uri = await api.pickRecordingsFolder();
    } on RecordingFolderUnreadable {
      if (mounted) setState(() => _result = const RecordingCheckResult(error: unreadableFolderText));
      return;
    } on Object {
      return;
    }
    if (uri == null) return;
    await profile.setRecordingFolder(uri);
    await _find();
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final folder = ref.watch(profileProvider).recordingFolder;
    final found = _result?.newestFileName;
    // Shown only with call audio (the first step's choice); without it the
    // flow skips this step.
    return _StepScaffold(
      title: 'Dialer recordings',
      intro: "Your dialer's own recording has both voices clearly. CallSathi reads it after each call.",
      primaryLabel: 'Continue',
      onPrimary: widget.onNext,
      children: [
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.settings_phone_outlined),
                title: const Text('Turn on auto-record in your dialer'),
                subtitle: const Text('Opens the dialer setting if your phone has one'),
                trailing: const Icon(Icons.open_in_new, size: 18),
                onTap: () => ref.read(platformApiProvider).openDialerRecordingSettings(),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.search),
                title: const Text('Find my newest recording'),
                subtitle: _busy ? const Text('Looking in your recordings') : null,
                trailing: _busy
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : null,
                onTap: _busy ? null : _find,
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: const Text('Pick the recordings folder'),
                subtitle: folder == null
                    ? const Text('Only if the search finds nothing')
                    : Text(recordingFolderLabel(folder), style: t.bodySmall),
                onTap: _pick,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        if (found != null)
          InfoBanner(
            icon: Icons.check_circle_outline,
            iconColor: Palette.mint400,
            text:
                'Found: $found'
                '${_result!.newestCreatedAtMs == null ? '' : ' (${formatWhen(_result!.newestCreatedAtMs!)})'}',
          )
        else if (_result != null)
          InfoBanner(
            icon: Icons.info_outline,
            text: _result!.error ?? 'No recording found yet. Make a short test call, or pick the folder.',
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------- 6. Emergency contact

/// Single-select over Saved contacts. Shared with Settings.
class EmergencyContactPicker extends ConsumerStatefulWidget {
  const EmergencyContactPicker({super.key, required this.builder});
  final Widget Function(BuildContext context, Widget list, Future<bool> Function() save, bool hasChoice) builder;

  @override
  ConsumerState<EmergencyContactPicker> createState() => _EmergencyContactPickerState();
}

class _EmergencyContactPickerState extends ConsumerState<EmergencyContactPicker> with WidgetsBindingObserver {
  /// Null while Contacts is not allowed: Android then hands back no contacts,
  /// so the list asks for it instead of saying there are none.
  late Future<List<SavedContactInfo>?> _contacts = _load();
  late String? _e164 = ref.read(profileProvider).emergencyE164;
  late String? _name = ref.read(profileProvider).emergencyName;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from system Settings, where Contacts may have been turned on. A
  /// read that failed is tried again too.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    final current = _contacts;
    current.catchError((Object _) => null).then((list) {
      if (list == null && mounted && identical(_contacts, current)) setState(_reload);
    });
  }

  Future<List<SavedContactInfo>?> _load() async {
    final api = ref.read(platformApiProvider);
    final status = (await api.permissionStatuses())[PermissionItem.contacts];
    if (status != PermissionStatusView.granted) return null;
    return api.savedContacts();
  }

  Future<void> _allowContacts() async {
    await ref.read(platformApiProvider).request(PermissionItem.contacts);
    if (mounted) setState(_reload);
  }

  void _reload() {
    // A read that fails can do so before the list is rebuilt to listen to
    // it. The list still shows the failure.
    _contacts = _load()..ignore();
  }

  /// Saves the choice and asks to send SMS (only here). Returns false if sending was refused.
  Future<bool> _save() async {
    if (_e164 == null) return true;
    final api = ref.read(platformApiProvider);
    final profile = ref.read(profileProvider.notifier);
    final name = _name;
    final e164 = _e164;
    final status = await api.request(PermissionItem.smsSend);
    await profile.setEmergencyContact(name, e164);
    return status == PermissionStatusView.granted;
  }

  @override
  Widget build(BuildContext context) {
    final list = FutureBuilder<List<SavedContactInfo>?>(
      future: _contacts,
      builder: (context, snap) {
        if (snap.hasError) {
          return const EmptyState(
            icon: Icons.contacts_outlined,
            title: "Can't read your contacts",
            body: 'You can choose an Emergency contact later in Settings.',
          );
        }
        if (snap.connectionState != ConnectionState.done) {
          return const Padding(padding: EdgeInsets.all(24), child: LinearProgressIndicator());
        }
        if (snap.data == null) {
          return EmptyState(
            icon: Icons.contacts_outlined,
            title: 'Allow Contacts to pick one',
            body: 'CallSathi lists your Saved contacts here so you can choose who gets the SMS.',
            action: FilledButton.tonal(
              key: const Key('emergencyAllowContacts'),
              onPressed: _allowContacts,
              child: const Text('Allow Contacts'),
            ),
          );
        }
        // Two Saved contacts can share a number, so a row is its name and
        // number: each is listed once.
        final options = {
          for (final c in snap.data!)
            for (final n in c.numbersE164.take(1)) (c.displayName, n),
        };
        if (options.isEmpty) {
          return const EmptyState(
            icon: Icons.contacts_outlined,
            title: 'No Saved contacts with a number yet',
            body: 'Save the person in your phone\'s Contacts with their number, then come back.',
          );
        }
        // A contact renamed since it was saved is found by its number.
        final sameNumber = options.where((o) => o.$2 == _e164);
        return Card(
          child: RadioGroup<(String, String)>(
            groupValue: sameNumber.where((o) => o.$1 == _name).firstOrNull ?? sameNumber.firstOrNull,
            onChanged: (v) => setState(() {
              _name = v?.$1;
              _e164 = v?.$2;
            }),
            child: Column(
              children: [
                for (final option in options)
                  RadioListTile<(String, String)>(
                    value: option,
                    title: Text(option.$1),
                    subtitle: Text(
                      formatPhone(option.$2),
                      style: CsType.of(context).mono.copyWith(color: Palette.grey500, fontSize: 12),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
    return widget.builder(context, list, _save, _e164 != null);
  }
}

class _EmergencyStep extends StatelessWidget {
  const _EmergencyStep({required this.onNext});
  final VoidCallback onNext;

  @override
  Widget build(BuildContext context) {
    return EmergencyContactPicker(
      builder: (context, list, save, hasChoice) => _StepScaffold(
        title: 'Emergency contact',
        intro:
            'Optional. If a Trust check says Likely scam for 5 seconds, this one person gets an SMS with the top reason '
            'and the number. Nothing else sends it. CallSathi asks to send SMS now, only for this.',
        primaryLabel: 'Save and allow SMS',
        onPrimary: hasChoice
            ? () async {
                final ok = await save();
                if (!ok && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text(
                        "Sending SMS is off, so CallSathi can't text your Emergency contact. "
                        'You can allow Send SMS in Settings, under Permissions.',
                      ),
                    ),
                  );
                }
                onNext();
              }
            : null,
        hint: 'Pick one person, or skip for now.',
        secondary: TextButton(onPressed: onNext, child: const Text('Skip for now')),
        children: [list],
      ),
    );
  }
}

// ---------------------------------------------------------------- 7. Model check

class _ModelStep extends ConsumerStatefulWidget {
  const _ModelStep({required this.onDone});
  final Future<void> Function({bool protectionOff}) onDone;

  @override
  ConsumerState<_ModelStep> createState() => _ModelStepState();
}

class _ModelStepState extends ConsumerState<_ModelStep> {
  ModelCheckResult? _result;
  bool _running = false;
  bool _starting = false;
  String? _startError;

  /// The last start failed for want of the Microphone, so the fix is one tap away.
  bool _needsMic = false;

  @override
  void initState() {
    super.initState();
    // Runs by itself on arrival: about a second on the bundled VoiceGuard Lite.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _run();
    });
  }

  /// One window on the model already on the phone, no download. The bigger
  /// model then downloads in the background (Wi-Fi rule kept), only with call
  /// audio: without it no voice is checked, so it would be 356 MB for nothing.
  Future<void> _run() async {
    if (_running) return;
    setState(() => _running = true);
    ModelCheckResult r;
    try {
      r = await ref.read(platformApiProvider).runQuickModelCheck();
    } on Object catch (e) {
      r = ModelCheckResult(
        modelId: 'aasist-l-indic-v0.1',
        executionProvider: 'none',
        msPerWindow: 0,
        error: 'The check stopped (${e.runtimeType}).',
      );
    }
    if (!mounted) return;
    setState(() => (_result = r, _running = false));
    if (ref.read(profileProvider).recordingOptIn) {
      ref.read(voiceModelDownloadProvider.notifier).start();
    }
  }

  Future<void> _start() async {
    final api = ref.read(platformApiProvider);
    setState(() => (_starting = true, _startError = null));
    try {
      bool ok;
      try {
        ok = await api.startProtection();
      } on Object {
        ok = false;
      }
      if (!mounted) return;
      if (ok) {
        await widget.onDone();
        return;
      }
      // Without the Microphone Android refuses to start it; say so and offer
      // the one fix. Anything else: try again, or finish without it.
      var mic = PermissionStatusView.unknown;
      try {
        mic = (await api.permissionStatuses())[PermissionItem.microphone] ?? PermissionStatusView.unknown;
      } on Object {
        // Unknown: the general message below.
      }
      if (!mounted) return;
      final needsMic = mic != PermissionStatusView.granted;
      setState(
        () => (
          _needsMic = needsMic,
          _startError = needsMic
              ? "Call protection didn't start because the Microphone is not allowed. "
                    'Allow it, or finish now and turn protection on later in Settings.'
              : "Call protection didn't start. Tap Start call protection to try again, "
                    'or finish now and turn it on later in Settings.',
        ),
      );
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  /// Asks for the Microphone, then starts protection straight away if it was allowed.
  Future<void> _allowMic() async {
    final api = ref.read(platformApiProvider);
    PermissionStatusView status;
    try {
      status = await api.request(PermissionItem.microphone);
    } on Object {
      status = PermissionStatusView.unknown;
    }
    if (!mounted) return;
    if (status == PermissionStatusView.granted) {
      await _start();
    } else {
      setState(
        () => _startError =
            'The Microphone is still not allowed. Allow it in Android Settings, under Permissions, '
            'or finish now and turn protection on later in Settings.',
      );
    }
  }

  /// The way out of a failed start: onboarding ends with protection off, and
  /// the app does not start it by itself until the User turns it on.
  Future<void> _finishWithoutProtection() async {
    final api = ref.read(platformApiProvider);
    setState(() => _starting = true);
    try {
      try {
        await api.stopProtection();
      } on Object {
        // Not running anyway.
      }
      if (mounted) await widget.onDone(protectionOff: true);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    final t = Theme.of(context).textTheme;
    final optIn = ref.watch(profileProvider).recordingOptIn;
    // Call audio turned on after this step ran its check (Back to the first
    // step, the other choice): the bigger model is wanted after all.
    ref.listen(profileProvider.select((p) => p.recordingOptIn), (_, on) {
      if (on) ref.read(voiceModelDownloadProvider.notifier).start();
    });
    return _StepScaffold(
      title: 'Voice check',
      intro: optIn
          ? 'CallSathi checks voices on this phone, not online. It runs one check now, so you can see it works.'
          : 'CallSathi checks voices on this phone, not online. It runs one check now. '
                'Call protection stays off until you turn on call audio in Settings.',
      // Without call audio nothing needs the Microphone, so protection is not
      // started (it would ask for it): the User goes straight to their calls.
      primaryLabel: optIn ? 'Start call protection' : 'Go to my calls',
      onPrimary: r == null || _running || _starting ? null : (optIn ? _start : () => widget.onDone()),
      busy: _starting,
      hint: 'Wait for the check to finish.',
      secondary: _startError == null
          ? null
          : TextButton(
              key: const Key('finishWithoutProtection'),
              onPressed: _starting ? null : _finishWithoutProtection,
              child: const Text('Finish without call protection'),
            ),
      children: [
        if (_running) ...[
          // The loader is the logo being built: meter, shield, mark.
          const Center(child: PixelMorph(key: Key('modelCheckMorph'), size: 72, loop: true)),
          const SizedBox(height: Space.md),
          Semantics(
            liveRegion: true,
            child: Row(
              key: const Key('modelChecking'),
              children: [
                Expanded(child: Text('Checking one window of sound on this phone', style: t.bodyMedium)),
              ],
            ),
          ),
        ],
        if (r != null && !_running) ...[
          Semantics(
            liveRegion: true,
            child: Text(
              r.error == null
                  ? 'Voice check works on this phone: ${formatCheckTime(r.msPerWindow)} a check '
                        'with ${voiceModelName(r.modelId)}.'
                  : "The voice check didn't run on this phone.",
              key: const Key('modelCheckSummary'),
              style: t.titleSmall,
            ),
          ),
          const SizedBox(height: Space.md),
          ModelCheckResultCard(
            result: r,
            again: 'Check again',
            failedHint: optIn
                ? 'Tap Check again. If it still fails, protection can start, but the voice check will not run.'
                : 'Tap Check again.',
          ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('modelCheckAgain'),
              onPressed: _run,
              icon: const Icon(Icons.refresh, size: 18),
              label: const Text('Check again'),
            ),
          ),
        ],
        if (optIn) ...[const SizedBox(height: Space.sm), const VoiceModelDownloadStatus()],
        if (_startError != null) ...[
          const SizedBox(height: Space.md),
          Semantics(
            liveRegion: true,
            child: InfoBanner(key: const Key('protectionStartError'), icon: Icons.error_outline, text: _startError!),
          ),
          if (_needsMic) ...[
            const SizedBox(height: Space.sm),
            OutlinedButton.icon(
              key: const Key('allowMicrophone'),
              onPressed: _starting ? null : _allowMic,
              icon: const Icon(Icons.mic_none, size: 18),
              label: const Text('Allow Microphone'),
            ),
          ],
        ],
      ],
    );
  }
}

