import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:callsathi_core/memory.dart' show AskHistory;

import '../../app.dart';
import '../../data/ask_history.dart';
import '../../data/live_help.dart' show liveHelpPeopleProvider;
import '../../data/providers.dart';
import '../../guard/daily_digest_job.dart' show dailyDigestSettingProvider;
import '../../platform/adapters/ear_voice.dart' show speakInEarbudsProvider;
import '../../platform/adapters/warning_alerts.dart' show vibrateOnWarningsProvider;
import '../../platform/locked_audio.dart';
import '../../platform/build_variant.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../slack/slack_service.dart' show slackAccountProvider, slackSourcesProvider;
import '../../whatsapp/whatsapp_service.dart' show whatsAppAccessProvider, whatsAppOnProvider;
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../calendar/calendar_settings_tiles.dart';
import '../live_help/live_help_ui.dart' show LiveHelpList, liveHelpSubtitle;
import '../memory/ask_controller.dart' show askControllerProvider;
import '../onboarding/onboarding_screen.dart';
import '../onboarding/voice_model_download.dart' show voiceModelDownloadProvider;
import 'call_audio_tile.dart';
import 'permissions_list.dart';

final protectionRunningProvider = StreamProvider<bool>((ref) => ref.watch(platformApiProvider).protectionRunning);

final _emergencySmsStatusProvider = FutureProvider.autoDispose<PermissionStatusView>((ref) async {
  final api = ref.watch(platformApiProvider);
  try {
    return (await api.permissionStatuses())[PermissionItem.smsSend] ?? PermissionStatusView.unknown;
  } on Exception {
    return PermissionStatusView.unknown;
  }
});

class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key});

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> with WidgetsBindingObserver {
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ref.invalidate(_emergencySmsStatusProvider);
  }

  Future<void> _sheet(BuildContext context, Widget child) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SizedBox(height: MediaQuery.sizeOf(ctx).height * 0.8, child: child),
  );

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider);
    final running = ref.watch(protectionRunningProvider).value ?? false;
    ref.watch(memoryRevisionProvider);
    // True totals over all of real Memory, never the Sample preview.
    final storage = ref.watch(realMemoryRepoProvider).storageCounts();
    final api = ref.read(platformApiProvider);
    final t = Theme.of(context).textTheme;
    final lockedAudio = ref.watch(lockedAudioFilesProvider).value ?? const <String>[];
    // The download APK leaves out SMS and Accessibility; each spot says so.
    final download = ref.watch(buildVariantProvider).isDownload;
    final emergencyName = profile.emergencyName;
    final emergencySms = download
        ? DownloadVersionCopy.emergencySms
        : emergencyName == null
        ? 'Optional. None chosen.'
        : ref.watch(_emergencySmsStatusProvider).when(
            skipLoadingOnRefresh: false,
            loading: () => 'Checking Send SMS access…',
            error: (_, _) => 'Could not check Send SMS access.',
            data: (status) => switch (status) {
              PermissionStatusView.granted => '$emergencyName gets an SMS only on Likely scam',
              PermissionStatusView.unknown => 'Could not check Send SMS access.',
              _ => "$emergencyName can't get an SMS yet. Allow Send SMS in Permissions.",
            },
          );
    // Unsaved people marked Private leave only number HMACs: no name to list.
    // The count also holds every Saved contact's numbers, so it can only say
    // that some exist when no Saved contact is Private.
    final privateNumbers = ref.watch(privateNumberCountProvider);
    final privateCount = profile.privateKeys.length;
    final helped = ref.watch(liveHelpPeopleProvider);
    final privateSubtitle = privateCount == 0
        ? (privateNumbers > 0
              ? 'Only Unsaved people you marked Private. Their calls never enter Memory.'
              : 'None chosen. Calls with people you add never enter Memory.')
        : '$privateCount Saved ${privateCount == 1 ? 'contact' : 'contacts'}. Their calls never enter Memory.';
    final aboutYou = profile.name.isEmpty && profile.business.isEmpty
        ? 'Add your name, business and product names, so summaries get them right'
        : [
            if (profile.name.isNotEmpty) profile.name,
            if (profile.business.isNotEmpty) profile.business,
            profile.language,
            if (profile.terms.isNotEmpty)
              '${profile.terms.length} business ${profile.terms.length == 1 ? 'term' : 'terms'}',
          ].join(' · ');

    // A word heading over one card of rows; every row is icon, title, one
    // short line and its control (a switch, a chevron or a small button).
    var first = true;
    Widget section(String title, List<Widget> tiles) {
      final top = first ? Space.sm : Space.xxl;
      first = false;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SectionTitle(title, top: top),
          Card(
            child: Column(
              children: [
                for (final (i, tile) in tiles.indexed) ...[if (i > 0) const Divider(), tile],
              ],
            ),
          ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          section('Call protection', [
            _ProtectionTile(running: running, recordingOptIn: profile.recordingOptIn),
            ListTile(
              leading: const Icon(Icons.checklist),
              title: const Text('Permissions'),
              subtitle: const Text('What CallSathi is allowed to use, live'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await _sheet(
                  context,
                  _SheetBody(
                    title: 'Permissions',
                    // Sending SMS matters only with an Emergency contact.
                    child: PermissionsList(
                      exclude: profile.emergencyE164 == null ? const {PermissionItem.smsSend} : const {},
                      callAudio: profile.recordingOptIn,
                    ),
                  ),
                );
                if (context.mounted) ref.invalidate(_emergencySmsStatusProvider);
              },
            ),
            if (download)
              const ListTile(
                key: Key('otpShieldDownloadNote'),
                leading: Icon(Icons.sms_failed_outlined),
                title: Text('OTP shield'),
                subtitle: Text(DownloadVersionCopy.otpShield),
              ),
          ]),
          section('During calls', [
            if (download)
              const ListTile(
                key: Key('accessibilityDownloadNote'),
                leading: Icon(Icons.hearing_outlined),
                title: Text('Listening during calls'),
                subtitle: Text(DownloadVersionCopy.accessibility),
              ),
            const CallAudioTile(),
            SwitchListTile(
              key: const Key('liveCheckAllCallsSwitch'),
              secondary: const Icon(Icons.manage_search),
              value: profile.liveCheckAllCalls,
              title: const Text('Check words on every call'),
              subtitle: const Text(
                'Scam checks on what is said, for saved contacts too. Call audio goes to Sarvam for live text while the call lasts. Off: only numbers you have not saved, and people you choose below.',
              ),
              onChanged: (v) => ref.read(profileProvider.notifier).setLiveCheckAllCalls(v),
            ),
            ListTile(
              key: const Key('liveHelpTile'),
              leading: const Icon(Icons.support_agent_outlined),
              title: const Text('Help during calls'),
              subtitle: Text(
                liveHelpSubtitle(
                  on: helped.where((p) => p.on).length,
                  found: helped.length,
                  all: profile.liveCheckAllCalls,
                ),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _sheet(context, const _SheetBody(title: 'Help during calls', child: LiveHelpList())),
            ),
            SwitchListTile(
              key: const Key('vibrateOnWarningsSwitch'),
              secondary: const Icon(Icons.vibration),
              value: ref.watch(vibrateOnWarningsProvider).value ?? true,
              title: const Text('Vibrate on warnings'),
              subtitle: const Text('Two short taps for Be careful, three long ones for Likely scam.'),
              onChanged: (v) => ref.read(vibrateOnWarningsProvider.notifier).set(v),
            ),
            SwitchListTile(
              key: const Key('speakInEarbudsSwitch'),
              secondary: const Icon(Icons.headphones_outlined),
              value: ref.watch(speakInEarbudsProvider).value ?? false,
              title: const Text('Speak in my earbuds'),
              subtitle: const Text(
                'Short tips in your ear during a call, in a voice that runs on the phone. The same words show on screen. Spoken only when earbuds or a headset are connected, never on loudspeaker.',
              ),
              onChanged: (v) => ref.read(speakInEarbudsProvider.notifier).set(v),
            ),
            SwitchListTile(
              key: const Key('pitchModeSwitch'),
              secondary: const Icon(Icons.sticky_note_2_outlined),
              value: profile.pitchMode,
              title: const Text('Pitch mode'),
              subtitle: const Text(
                'Shows the part of your Pitch Notes that fits what they say. Call audio goes to Sarvam for live text while the call lasts.',
              ),
              onChanged: (v) => ref.read(profileProvider.notifier).setPitchMode(v),
            ),
          ]),
          section('Privacy', [
            ListTile(
              leading: const Icon(Icons.shield_outlined),
              title: const Text('Private people'),
              subtitle: Text(privateSubtitle),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _sheet(
                context,
                PrivatePeoplePicker(
                  builder: (ctx, list, save, canSave) => _SheetBody(
                    title: 'Private people',
                    // Off until the contacts are listed: saving an unseen
                    // list would clear the Private people already chosen.
                    action: TextButton(
                      key: const Key('privateSave'),
                      onPressed: canSave
                          ? () async {
                              if (!await save()) return;
                              if (ctx.mounted) Navigator.pop(ctx);
                              if (context.mounted) _saved(context, 'Private people saved');
                            }
                          : null,
                      child: const Text('Save'),
                    ),
                    child: list,
                  ),
                ),
              ),
            ),
            ListTile(
              key: const Key('emergencyContactTile'),
              leading: const Icon(Icons.sos_outlined),
              title: const Text('Emergency contact'),
              subtitle: Text(emergencySms),
              trailing: download ? null : const Icon(Icons.chevron_right),
              onTap: download ? null : () => _sheet(
                context,
                EmergencyContactPicker(
                  builder: (ctx, list, save, hasChoice) => _SheetBody(
                    title: 'Emergency contact',
                    action: TextButton(
                      onPressed: hasChoice
                          ? () async {
                              final smsOk = await save();
                              if (ctx.mounted) Navigator.pop(ctx);
                              if (context.mounted) {
                                ref.invalidate(_emergencySmsStatusProvider);
                                _saved(
                                  context,
                                  smsOk
                                      ? 'Emergency contact saved'
                                      : "Saved, but sending SMS is off, so CallSathi can't text them. "
                                            'Allow Send SMS in Permissions.',
                                );
                              }
                            }
                          : null,
                      child: const Text('Save'),
                    ),
                    // Above the list, so it is not buried under every contact.
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (profile.emergencyName != null) ...[
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              key: const Key('removeEmergencyContact'),
                              style: TextButton.styleFrom(foregroundColor: Palette.red500),
                              onPressed: () async {
                                final notifier = ref.read(profileProvider.notifier);
                                await notifier.setEmergencyContact(null, null);
                                if (ctx.mounted) Navigator.pop(ctx);
                                if (context.mounted) _saved(context, 'Emergency contact removed');
                              },
                              icon: const Icon(Icons.remove_circle_outline, size: 18),
                              label: const Text('Remove Emergency contact'),
                            ),
                          ),
                          const SizedBox(height: Space.sm),
                        ],
                        list,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ]),
          section('Call audio', [
            SwitchListTile(
              key: const Key('useCallAudioSwitch'),
              secondary: const Icon(Icons.mic_none_outlined),
              value: profile.recordingOptIn,
              title: const Text('Use call audio'),
              subtitle: const Text(
                'For voice checks and Memory. Audio goes to Sarvam for text. Backups: Microsoft, ElevenLabs.',
              ),
              onChanged: (v) async {
                await ref.read(profileProvider.notifier).setRecordingOptIn(v);
                // The bigger voice model is only worth its size with call audio.
                if (v) ref.read(voiceModelDownloadProvider.notifier).start();
              },
            ),
            ListTile(
              key: const Key('recordingFolderTile'),
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('Recording folder'),
              subtitle: Text(
                profile.recordingFolder == null
                    ? 'Found automatically'
                    : recordingFolderLabel(profile.recordingFolder!),
              ),
              trailing: profile.recordingFolder == null
                  ? const Icon(Icons.chevron_right)
                  : TextButton(
                      key: const Key('resetRecordingFolder'),
                      onPressed: () async {
                        final notifier = ref.read(profileProvider.notifier);
                        await api.clearRecordingsFolder();
                        await notifier.setRecordingFolder(null);
                        if (context.mounted) _saved(context, 'Recordings are found automatically again');
                      },
                      child: Semantics(
                        label: 'Reset recording folder',
                        excludeSemantics: true,
                        child: const Text('Reset'),
                      ),
                    ),
              onTap: () async {
                final notifier = ref.read(profileProvider.notifier);
                final String? uri;
                try {
                  uri = await api.pickRecordingsFolder();
                } on RecordingFolderUnreadable {
                  if (context.mounted) _saved(context, unreadableFolderText);
                  return;
                } on Object {
                  return;
                }
                if (uri != null) await notifier.setRecordingFolder(uri);
              },
            ),
          ]),
          section('Reminders and calendar', [
            SwitchListTile(
              key: const Key('dailyDigestSwitch'),
              secondary: const Icon(Icons.notifications_none),
              value: ref.watch(dailyDigestSettingProvider).value ?? true,
              title: const Text('Daily digest at 8 pm'),
              subtitle: const Text('Who called, what you owe and what is due. None on quiet days.'),
              onChanged: (v) => ref.read(dailyDigestSettingProvider.notifier).set(v),
            ),
            const CalendarTargetTile(),
            const WorkHoursTile(),
          ]),
          // Who the summaries are about: name, business, language, terms (SPEC story 2).
          section('You', [
            ListTile(
              key: const Key('aboutYouTile'),
              leading: const Icon(Icons.person_outline),
              title: const Text('About you'),
              subtitle: Text(aboutYou),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _sheet(
                context,
                Builder(
                  builder: (ctx) => AboutYouEditor(
                    onSaved: () {
                      Navigator.pop(ctx);
                      if (context.mounted) _saved(context, 'About you saved');
                    },
                  ),
                ),
              ),
            ),
          ]),
          section('Chats', [
            // The download APK cannot read notifications.
            if (!download)
              ListTile(
                key: const Key('whatsAppTile'),
                leading: const Icon(Icons.chat_outlined),
                title: const Text('WhatsApp'),
                subtitle: Text(
                  !ref.watch(whatsAppOnProvider)
                      ? 'Off. Adds what people write to what they say on calls.'
                      : ref.watch(whatsAppAccessProvider).value == false
                      ? 'One step left: allow notification access.'
                      : 'On',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push(Routes.whatsApp),
              ),
            ListTile(
              key: const Key('slackTile'),
              leading: const Icon(Icons.tag),
              title: const Text('Slack'),
              subtitle: Text(switch (ref.watch(slackAccountProvider)) {
                null => 'Not connected. Adds promises people write there.',
                final a when a.signedOut => 'Signed out by Slack. Connect again.',
                final a => '${a.teamName} · ${ref.watch(slackSourcesProvider).length} picked',
              }),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.slack),
            ),
          ]),
          section('Storage and retention', [
            ListTile(
              leading: const Icon(Icons.auto_delete_outlined),
              title: const Text('Audio is deleted after 30 days'),
              subtitle: const Text('Unless the call is pinned. Transcripts and Promises stay.'),
            ),
            ListTile(
              leading: const Icon(Icons.storage_outlined),
              title: Text('${storage.calls} ${storage.calls == 1 ? 'call' : 'calls'} in Memory'),
              subtitle: Text(
                '${storage.withAudio} with audio · ${storage.pinned} pinned',
                style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500),
              ),
            ),
            // Says "encrypted" only when the database reports a cipher.
            Builder(
              builder: (context) {
                final cipher = ref.read(memoryDatabaseProvider).info.cipherVersion;
                return ListTile(
                  leading: Icon(cipher == null ? Icons.lock_open_outlined : Icons.lock_outline),
                  title: Text(cipher == null ? 'Memory is not encrypted' : 'Encrypted on this phone'),
                  subtitle: Text(
                    cipher ?? 'The cipher did not load on this phone',
                    style: cipher == null
                        ? null
                        : CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500),
                  ),
                );
              },
            ),
            const _AskHistoryTile(),
            // Only when there is something locked, so no divider is left hanging.
            if (lockedAudio.isNotEmpty) const _LockedAudioTile(),
          ]),
          section('On-phone AI', [
            ListTile(
              leading: const Icon(Icons.memory_outlined),
              title: const Text('On-phone AI'),
              subtitle: const Text('What runs the voice check here, and how fast'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.onPhoneAi),
            ),
            ListTile(
              leading: const Icon(Icons.graphic_eq),
              title: const Text('Voice models'),
              subtitle: const Text('Which model checks voices, and how well'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push(Routes.voiceModels),
            ),
          ]),
          GestureDetector(
            key: const Key('versionLine'),
            onLongPress: () => context.push(Routes.debug),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 16),
              child: Center(child: Text('CallSathi $appVersion', style: t.bodySmall)),
            ),
          ),
        ],
      ),
    );
  }
}

/// The Call protection switch. The choice is kept by the Guard (`guard.wanted`):
/// turned off, the app does not turn it back on when it opens again.
class _ProtectionTile extends ConsumerStatefulWidget {
  const _ProtectionTile({required this.running, required this.recordingOptIn});
  final bool running;
  final bool recordingOptIn;

  @override
  ConsumerState<_ProtectionTile> createState() => _ProtectionTileState();
}

class _ProtectionTileState extends ConsumerState<_ProtectionTile> {
  /// While the service starts or stops; the switch takes no second tap.
  bool _busy = false;

  Future<void> _set(bool on) async {
    final api = ref.read(platformApiProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    var ok = true;
    try {
      if (on) {
        ok = await api.startProtection();
      } else {
        await api.stopProtection();
      }
    } on Object {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ref.invalidate(protectionRunningProvider);
    // Turning it on needs no note: the switch and its line say it.
    if (on && ok) return;
    messenger.showSnackBar(
      SnackBar(
        key: const Key('protectionSnack'),
        duration: const Duration(seconds: 4),
        content: Text(switch ((on, ok)) {
          (true, true) => '',
          // Without call audio, Permissions has no Microphone row.
          (true, false) =>
            widget.recordingOptIn
                ? "Call protection didn't start. Allow the Microphone in Permissions, then try again."
                : "Call protection didn't start. It needs the Microphone. Tap Turn on call audio to allow it.",
          (false, true) => 'Call protection is off. It stays off until you turn it on here.',
          (false, false) => "Couldn't turn off call protection. Try again.",
        }),
      ),
    );
  }

  /// The fix for "call audio is off", where the problem is shown: turns it
  /// on, asks for the Microphone (the User tapped for exactly this), then
  /// starts protection.
  Future<void> _turnOnCallAudio() async {
    final api = ref.read(platformApiProvider);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    await ref.read(profileProvider.notifier).setRecordingOptIn(true);
    ref.read(voiceModelDownloadProvider.notifier).start();
    var ok = false;
    try {
      final mic = await api.request(PermissionItem.microphone);
      if (mic == PermissionStatusView.granted) ok = await api.startProtection();
    } on Object {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ref.invalidate(protectionRunningProvider);
    if (!ok) {
      messenger.showSnackBar(
        const SnackBar(
          key: Key('callAudioOnSnack'),
          content: Text('Call audio is on. Allow the Microphone in Permissions so calls can be checked.'),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final running = widget.running;
    return SwitchListTile(
      key: const Key('protectionSwitch'),
      value: running,
      secondary: _busy
          ? const SizedBox.square(
              dimension: 24,
              child: Padding(padding: EdgeInsets.all(3), child: CircularProgressIndicator(strokeWidth: 2)),
            )
          : Icon(running ? Icons.shield : Icons.shield_outlined, color: running ? Palette.paper : Palette.grey500),
      title: const Text('Call protection'),
      // Never "On" alone while call audio is off: the line says what runs,
      // and the fix sits right under it.
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(switch ((running, widget.recordingOptIn)) {
            (true, true) => 'On. Trust checks run on calls.',
            (true, false) => 'On, without call audio: it shows who is calling, but voices are not checked.',
            (false, true) => 'Off. Calls are not checked.',
            (false, false) => 'Off. You chose not to use call audio, so calls are not checked.',
          }),
          if (!widget.recordingOptIn)
            TextButton(
              key: const Key('turnOnCallAudio'),
              style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
              onPressed: _busy ? null : _turnOnCallAudio,
              child: const Text('Turn on call audio'),
            ),
        ],
      ),
      onChanged: _busy ? null : _set,
    );
  }
}

/// Shown only when the phone lost the audio key while recordings sealed
/// with it were still on disk (see `platform/locked_audio.dart`).
class _LockedAudioTile extends ConsumerWidget {
  const _LockedAudioTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locked = ref.watch(lockedAudioFilesProvider).value ?? const <String>[];
    if (locked.isEmpty) return const SizedBox.shrink();
    final n = locked.length;
    return ListTile(
      key: const Key('lockedAudio'),
      leading: const Icon(Icons.lock_reset_outlined),
      title: Text(n == 1 ? '1 recording is locked' : '$n recordings are locked'),
      subtitle: const Text('This phone lost the key that opens them, so they cannot be played.'),
      trailing: TextButton(
        key: const Key('deleteLockedAudio'),
        onPressed: () => _delete(context, ref, n),
        child: const Text('Delete'),
      ),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, int n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(n == 1 ? 'Delete 1 locked recording?' : 'Delete $n locked recordings?'),
        content: const Text('They cannot be opened again. Transcripts and Promises stay.'),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          TextButton(
            key: const Key('confirmDeleteLockedAudio'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final removed = await ref.read(lockedAudioProvider)?.deleteAll() ?? 0;
    if (!context.mounted) return;
    ref.invalidate(lockedAudioFilesProvider);
    _saved(context, removed == 1 ? 'Deleted 1 locked recording' : 'Deleted $removed locked recordings');
  }
}

/// How many Ask questions Memory keeps, and a way to clear them.
class _AskHistoryTile extends ConsumerWidget {
  const _AskHistoryTile();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(askHistoryCountProvider);
    return ListTile(
      key: const Key('askHistoryCount'),
      leading: const Icon(Icons.history),
      title: Text(n == 1 ? '1 Ask question saved' : '$n Ask questions saved'),
      subtitle: const Text('With their answers, encrypted in Memory. The newest 500 are kept.'),
      trailing: TextButton(
        key: const Key('clearAskHistory'),
        onPressed: n == 0 ? null : () => _clear(context, ref, n),
        child: Semantics(label: 'Clear Ask history', excludeSemantics: true, child: const Text('Clear')),
      ),
    );
  }

  Future<void> _clear(BuildContext context, WidgetRef ref, int n) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Ask history?'),
        content: Text(
          '${n == 1 ? 'The 1 saved question' : 'All $n saved questions'} and ${n == 1 ? 'its answer' : 'their answers'} are deleted. Your calls stay in Memory.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          TextButton(
            key: const Key('confirmClearAskHistory'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    // Each store on its own, so one that cannot be read does not keep the
    // other's questions.
    try {
      ref.read(askHistoryProvider).clear();
    } on Object {
      // Not open.
    }
    // The Memory file too, when the screens show the Sample store.
    try {
      AskHistory(ref.read(memoryDatabaseProvider)).clear();
    } on Object {
      // Memory not open.
    }
    // And the Sample store, when it was opened earlier (it comes back when
    // the last real call is deleted). Never opened just for this.
    try {
      if (ref.read(sampleDatabaseProvider.exists)) AskHistory(ref.read(sampleDatabaseProvider)).clear();
    } on Object {
      // Closed.
    }
    ref.read(askHistoryRevisionProvider.notifier).bump();
    ref.read(askControllerProvider.notifier).historyDeleted();
    if (context.mounted) _saved(context, 'Ask history cleared');
  }
}

void _saved(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));

/// Title row and a scrolling body, for bottom sheets.
class _SheetBody extends StatelessWidget {
  const _SheetBody({required this.title, required this.child, this.action});
  final String title;
  final Widget child;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.xxl),
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.titleLarge)),
            ),
            ?action,
          ],
        ),
        const SizedBox(height: 12),
        child,
      ],
    );
  }
}
