import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../data/providers.dart';
import '../guard/daily_digest_job.dart' show appOpenNotificationsProvider;
import 'calendar/calendar_flow.dart' show calendarSyncProvider;
import 'calls/calls_screen.dart' show overlayMissingProvider;
import 'home/to_do.dart' show toDoProvider;
import 'memory/ask_controller.dart' show askControllerProvider, askPersonProvider;
import 'onboarding/voice_model_download.dart' show voiceModelDownloadProvider;
import '../platform/build_variant.dart';
import '../platform/platform_api.dart';
import '../research/providers.dart' show researchJobsProvider;
import '../router/router.dart';
import '../slack/slack_service.dart' show slackProvider;
import '../theme/tokens.dart';
import '../whatsapp/whatsapp_service.dart' show whatsAppProvider;
import 'settings/permissions_list.dart';
import 'settings/settings_screen.dart' show protectionRunningProvider;

/// Bottom navigation Home · Calls · Ask · People on real glass (the only
/// in-app blur). Refreshes Memory on resume and restarts call protection
/// while the app is visible (user story 9), unless the User turned it off.
class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key, required this.shell});
  final StatefulNavigationShell shell;

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell> with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // After the start, so a Guard that just came up takes the request.
      _ensureProtection().whenComplete(_sweepRetention);
      _ensureVoiceModel();
      _syncCalendarLinks();
      _resyncPrivate().whenComplete(() {
        _notificationsOnOpen();
        _chatsOnOpen();
      });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(memoryActionsProvider).refresh();
      // Permissions may have changed in system Settings: the Caller brief
      // fallback on Home reads them again.
      // overlayAvailableProvider follows it.
      ref.invalidate(overlayMissingProvider);
      ref.invalidate(researchJobsProvider);
      if (widget.shell.currentIndex == _askTab) _askOpened();
      _ensureProtection().whenComplete(_sweepRetention);
      _syncCalendarLinks();
      _resyncPrivate().whenComplete(() {
        _notificationsOnOpen();
        _chatsOnOpen();
      });
    }
  }

  /// Drops stored calendar links whose event was deleted in the calendar app,
  /// so "On calendar" clears and the Add button returns.
  Future<void> _syncCalendarLinks() async {
    if (!mounted || ref.read(usingSampleProvider)) return;
    try {
      if (await ref.read(calendarSyncProvider).dropMissing() > 0 && mounted) {
        ref.read(memoryActionsProvider).refresh();
      }
    } on Object {
      // Next resume tries again.
    }
  }

  /// Picks up a bigger voice model download that waited for Wi-Fi or stopped
  /// before the app restarted. Wi-Fi only; a no-op once the model is here.
  void _ensureVoiceModel() {
    if (!mounted) return;
    final profile = ref.read(profileProvider);
    if (!profile.onboarded || !profile.recordingOptIn) return;
    unawaited(ref.read(voiceModelDownloadProvider.notifier).ensureOnOpen());
  }

  /// New Slack and WhatsApp messages, when they are on. After the Private
  /// resync, so a contact made Private meanwhile is not read.
  Future<void> _chatsOnOpen() async {
    if (!mounted) return;
    try {
      await ref.read(slackProvider.notifier).checkOnOpen();
    } on Object {
      // The next app open tries again.
    }
    if (!mounted || ref.read(buildVariantProvider).isDownload) return;
    try {
      await ref.read(whatsAppProvider.notifier).checkOnOpen();
    } on Object {
      // The next app open tries again.
    }
  }

  /// The calls summary gets the right count, and after 20:00 the daily
  /// digest posts if no background run did (Doze can skip them all).
  Future<void> _notificationsOnOpen() async {
    if (!mounted) return;
    try {
      await ref.read(appOpenNotificationsProvider)();
    } on Object {
      // Best effort; the 15-minute watch tries too.
    }
  }

  /// A number added to a Private Saved contact since it was picked is gated
  /// too (FINAL_PLAN: on app open and when contacts change). Needs Contacts.
  /// An Ask session about someone it erased ends with them, as on the
  /// Person page.
  Future<void> _resyncPrivate() async {
    try {
      final api = ref.read(platformApiProvider);
      if ((await api.permissionStatuses())[PermissionItem.contacts] != PermissionStatusView.granted) return;
      if (!mounted) return;
      final erased = await ref.read(profileProvider.notifier).resyncPrivateContacts();
      if (erased.isEmpty || !mounted) return;
      if (erased.contains(ref.read(askPersonProvider))) ref.read(askControllerProvider.notifier).newConversation();
    } on Object {
      // The next app open tries again.
    }
  }

  static const _askTab = 2;

  /// Ask is shown again: an idle session ends (see `AskController.opened`).
  void _askOpened() {
    try {
      ref.read(askControllerProvider.notifier).opened();
    } on Object {
      // Ask not ready; it checks again when a question is asked.
    }
  }

  /// When the sweep was last asked for in this process.
  static DateTime? _lastSweep;

  /// Audio past its 30 days goes when the app opens too, not only in the
  /// daily background run (which the phone may delay or skip). The app
  /// engine only asks: the Guard (or a one-off background job when the Guard
  /// is off) deletes it, since the brain writes call data (FINAL_PLAN 1).
  Future<void> _sweepRetention() async {
    if (!mounted || ref.read(usingSampleProvider)) return; // The Sample has no audio files.
    final now = DateTime.now();
    if (_lastSweep != null && now.difference(_lastSweep!) < const Duration(hours: 1)) return;
    _lastSweep = now;
    try {
      await ref.read(platformApiProvider).requestRetentionSweep();
    } on Object {
      // The daily run tries again.
    }
  }

  /// On every app open (cold start and resume). `startProtection` returns
  /// false without the mic permission, so this is a no-op until it is granted.
  /// The reboot notification only opens the app; this starts the Guard.
  /// Once the User turned protection off (in Settings, or by finishing
  /// onboarding without it), it stays off until they turn it on again.
  ///
  /// When protection was on but cannot start because the Microphone is no
  /// longer allowed (Android's unused-app auto-revoke, or the User), the
  /// app explains why and offers the permission list once per outage.
  Future<void> _ensureProtection() async {
    if (!ref.read(profileProvider).onboarded) return;
    try {
      final api = ref.read(platformApiProvider);
      final wanted = await api.protectionWanted();
      if (wanted == false) return;
      final started = await api.startProtection();
      // The status strip on Home reads the Guard's state again.
      if (mounted) ref.invalidate(protectionRunningProvider);
      if (started) {
        _micNoticeShown = false;
        return;
      }
      if (wanted != true || _micNoticeShown || !mounted) return;
      final mic = (await api.permissionStatuses())[PermissionItem.microphone];
      if (!mounted || _micNoticeShown || mic == PermissionStatusView.granted) return;
      _micNoticeShown = true;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          key: const Key('micMissingSnack'),
          // It goes by itself: Settings shows the same state.
          persist: false,
          duration: const Duration(seconds: 8),
          content: const Text('Call protection is off. Allow the Microphone in Permissions to turn it back on.'),
          action: SnackBarAction(label: 'Permissions', onPressed: _showPermissions),
        ),
      );
    } on Object {
      // Shown in Settings as "Call protection off"; never block the UI.
    }
  }

  bool _micNoticeShown = false;

  Future<void> _showPermissions() async {
    if (!mounted) return;
    final profile = ref.read(profileProvider);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => SizedBox(
        height: MediaQuery.sizeOf(ctx).height * 0.8,
        child: ListView(
          padding: const EdgeInsets.all(Space.lg),
          children: [
            Text('Permissions', style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: Space.md),
            PermissionsList(
              exclude: {
                if (profile.emergencyE164 == null) PermissionItem.smsSend,
                // The Microphone stays: call protection cannot start without it.
                if (!profile.recordingOptIn) ...{PermissionItem.accessibility, PermissionItem.audioFiles},
              },
            ),
          ],
        ),
      ),
    );
    // Granting the permission in a dialog need not resume the app.
    if (mounted) await _ensureProtection();
  }

  @override
  Widget build(BuildContext context) {
    final shell = widget.shell;
    final toDo = ref.watch(toDoProvider).length;
    return Scaffold(
      extendBody: true,
      body: shell,
      bottomNavigationBar: ClipRect(
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: Palette.glassEdge)),
            ),
            child: NavigationBar(
              selectedIndex: shell.currentIndex,
              onDestinationSelected: (i) {
                if (i == _askTab) _askOpened();
                shell.goBranch(i, initialLocation: i == shell.currentIndex);
              },
              destinations: [
                NavigationDestination(
                  icon: Badge(
                    isLabelVisible: toDo > 0,
                    label: Text(toDo > 9 ? '9+' : '$toDo', semanticsLabel: '$toDo to do'),
                    child: const Icon(Icons.home_outlined),
                  ),
                  selectedIcon: const Icon(Icons.home),
                  label: 'Home',
                  tooltip: toDo > 0 ? 'Home, $toDo to do' : 'Home',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.call_outlined),
                  selectedIcon: Icon(Icons.call),
                  label: 'Calls',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.forum_outlined),
                  selectedIcon: Icon(Icons.forum),
                  label: 'Ask',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.people_outline),
                  selectedIcon: Icon(Icons.people),
                  label: 'People',
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The gear in every tab's app bar.
class SettingsAction extends StatelessWidget {
  const SettingsAction({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Settings',
    icon: const Icon(Icons.settings_outlined),
    onPressed: () => context.push(Routes.settings),
  );
}
