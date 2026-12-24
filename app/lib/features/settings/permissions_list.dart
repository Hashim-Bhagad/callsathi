import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/build_variant.dart';
import '../../platform/platform_api.dart';
import '../calls/calls_screen.dart' show overlayMissingProvider;
import '../../theme/tokens.dart';
import '../../ui/common.dart';

/// The permissions checklist with live status (user stories 4 and 5). Status
/// is re-read on every resume, since some rows are granted in system screens.
///
/// Grouped by how Android grants each one: a small system box (one tap each,
/// and one button asks for them in a row) or a page in Android Settings.
/// Each row says what it unlocks. Without call audio ([callAudio] false) the
/// rows that only serve call audio (Microphone, Accessibility, Audio files)
/// are not shown, so they are never asked for.
class PermissionsList extends ConsumerStatefulWidget {
  const PermissionsList({super.key, this.exclude = const {}, this.callAudio = true, this.onboarding = false});
  final Set<PermissionItem> exclude;

  /// The User chose to use call audio.
  final bool callAudio;

  /// On the onboarding step: no overall count, and the "Without it" lines
  /// show only after a row was asked. In Settings every missing row says what
  /// is off.
  final bool onboarding;

  /// Rows that exist only for call audio.
  static const callAudioOnly = {PermissionItem.microphone, PermissionItem.accessibility, PermissionItem.audioFiles};

  @override
  ConsumerState<PermissionsList> createState() => _PermissionsListState();
}

/// What a row unlocks (its title) and what stays off without it.
const _unlocks = <PermissionItem, (String, String)>{
  PermissionItem.phone: ('Know who called, even a missed call', "Without it, CallSathi can't see your calls."),
  PermissionItem.contacts: ('Show names, and pick Private people', 'Without it, calls show numbers, not names.'),
  PermissionItem.callScreening: (
    'See who is calling before you pick up',
    'Without it, names show after the call, not before.',
  ),
  PermissionItem.notifications: (
    'Hear when a call is ready to read',
    "Without it, you won't know when a call summary is ready.",
  ),
  PermissionItem.microphone: ('Check voices during a call', 'Without it, voices are not checked during calls.'),
  PermissionItem.sms: ('Get warned before you read out an OTP', 'Without it, the OTP shield stays off.'),
  PermissionItem.smsSend: (
    'Text your Emergency contact on a Likely scam',
    'Without it, your Emergency contact gets no SMS.',
  ),
  PermissionItem.audioFiles: (
    "Read your dialer's call recordings",
    "Without it, CallSathi can't read your dialer's recordings.",
  ),
  PermissionItem.battery: (
    'Keep protection running in the background',
    'Without it, Android may stop protection to save battery.',
  ),
  PermissionItem.overlay: (
    'Show the Trust check over your call screen',
    'Without it, the Trust check shows only inside CallSathi.',
  ),
  PermissionItem.accessibility: (
    'Keep listening while you talk',
    "Without it, Android doesn't let CallSathi hear the call.",
  ),
  PermissionItem.autoStart: (
    'Start again after the phone restarts',
    'Without it, protection stays off after a restart until you open CallSathi.',
  ),
};

class _PermissionsListState extends ConsumerState<PermissionsList> with WidgetsBindingObserver {
  Map<PermissionItem, PermissionStatusView> _statuses = const {};

  /// The phone did not answer; the rows show a Try again instead of a bar
  /// that never stops.
  bool _failed = false;

  /// One system request at a time: Android refuses a second while the first
  /// dialog is up.
  bool _requesting = false;

  /// Rows asked for while this list is open: a refusal then says what is off.
  final Set<PermissionItem> _asked = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    final api = ref.read(platformApiProvider);
    try {
      final s = await api.permissionStatuses();
      if (!mounted) return;
      setState(() => (_statuses = s, _failed = false));
      // Home shows the Caller brief when the overlay can't.
      // overlayAvailableProvider follows it.
      ref.invalidate(overlayMissingProvider);
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _request(PermissionItem item) async {
    if (_requesting) return;
    _requesting = true;
    try {
      _asked.add(item);
      await _ask(item);
    } on Object {
      // The status read below says what happened.
    } finally {
      _requesting = false;
    }
    await _load();
  }

  /// Asks for every one-tap row not allowed yet, one system box after another.
  /// Rows Android no longer asks for (refused for good, restricted) are left
  /// for their own Open settings.
  Future<void> _requestAll(List<PermissionItem> group) async {
    if (_requesting) return;
    _requesting = true;
    setState(() {});
    try {
      for (final item in group) {
        final s = _statuses[item];
        if (s != PermissionStatusView.denied && s != PermissionStatusView.unknown) continue;
        _asked.add(item);
        try {
          await _ask(item);
        } on Object {
          // Read back below.
        }
        if (!mounted) return;
      }
    } finally {
      _requesting = false;
    }
    await _load();
  }

  Future<void> _ask(PermissionItem item) async {
    final api = ref.read(platformApiProvider);
    final status = await api.request(item);
    // No API reads auto-start back on vivo and iQOO, so the User says it is on.
    if (item == PermissionItem.autoStart && status == PermissionStatusView.unknown && mounted) {
      final on = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Is auto-start on?'),
          content: const Text(
            'Turn on auto-start for CallSathi on the page that opened, then come back. '
            'Your phone does not tell CallSathi, so tap "It is on" once you have done it.',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Not yet')),
            TextButton(
              key: const Key('autoStartConfirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('It is on'),
            ),
          ],
        ),
      );
      if (on == true) await api.confirmAutoStart();
    }
  }

  /// Small system boxes: one tap each.
  static const _oneTap = [
    PermissionItem.phone,
    PermissionItem.contacts,
    PermissionItem.callScreening,
    PermissionItem.notifications,
    PermissionItem.microphone,
    PermissionItem.sms,
    PermissionItem.smsSend,
    PermissionItem.audioFiles,
    PermissionItem.battery,
  ];

  /// Each opens a page in Android Settings.
  static const _settingsPages = [PermissionItem.overlay, PermissionItem.accessibility, PermissionItem.autoStart];

  static bool _done(PermissionStatusView? s) =>
      s == PermissionStatusView.granted || s == PermissionStatusView.notApplicable;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    // The download APK does not declare SMS or Accessibility: never shown, never asked.
    final missing = ref.watch(buildVariantProvider).missingPermissions;
    final items = PermissionItem.values
        .where((p) => !widget.exclude.contains(p) && !missing.contains(p))
        .where((p) => widget.callAudio || !PermissionsList.callAudioOnly.contains(p))
        .toList();
    final grouped = {..._oneTap, ..._settingsPages};
    final oneTap = _oneTap.where(items.contains).toList()
      // Anything new that is not in a group yet still shows.
      ..addAll(items.where((p) => !grouped.contains(p)));
    final pages = _settingsPages.where(items.contains).toList();
    final loaded = _statuses.isNotEmpty;
    final done = items.where((p) => _done(_statuses[p])).length;
    // A sideloaded APK on Android 13+ gets no SMS dialog at all: Android
    // reports it like a permanent refusal. Either way the fix starts on the
    // app's settings page, so the guide shows right under the group it blocks.
    bool blocked(PermissionItem p) =>
        items.contains(p) &&
        (_statuses[p] == PermissionStatusView.restricted ||
            (p != PermissionItem.accessibility && _statuses[p] == PermissionStatusView.permanentlyDenied));
    final smsBlocked = blocked(PermissionItem.sms) || blocked(PermissionItem.smsSend);
    final a11yBlocked = blocked(PermissionItem.accessibility);
    final guide = RestrictedSettingsGuide(
      highlight: smsBlocked || a11yBlocked,
      onOpen: () => ref.read(platformApiProvider).openRestrictedSettingsGuide(),
    );

    bool showWithout(PermissionItem p) {
      final s = _statuses[p];
      if (!loaded || _done(s)) return false;
      if (!widget.onboarding) return true;
      return _asked.contains(p) || s == PermissionStatusView.permanentlyDenied || s == PermissionStatusView.restricted;
    }

    Widget group({
      required String title,
      required String intro,
      required List<PermissionItem> rows,
      Widget? action,
    }) {
      final allowed = rows.where((p) => _done(_statuses[p])).length;
      final all = loaded && allowed == rows.length;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: Space.xl),
          Padding(
            padding: const EdgeInsets.only(bottom: Space.xs),
            child: Row(
              children: [
                Expanded(
                  child: Semantics(header: true, child: Text(title, style: t.titleSmall)),
                ),
                if (loaded)
                  Text(
                    all ? 'All allowed' : '$allowed of ${rows.length}',
                    style: t.labelMedium?.copyWith(color: all ? Palette.mint400 : Palette.grey500),
                  ),
                if (all) ...[
                  const SizedBox(width: Space.xs),
                  const Icon(Icons.check_circle, size: 16, color: Palette.mint400),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(bottom: Space.sm),
            child: Text(intro, style: t.bodySmall),
          ),
          if (action != null && !all) ...[action, const SizedBox(height: Space.sm)],
          Card(
            child: Column(
              children: [
                for (final (i, item) in rows.indexed) ...[
                  if (i > 0) const Divider(),
                  _PermissionTile(
                    item: item,
                    status: _statuses[item] ?? PermissionStatusView.unknown,
                    without: showWithout(item) ? _unlocks[item]?.$2 : null,
                    onTap: () => _request(item),
                  ),
                ],
              ],
            ),
          ),
        ],
      );
    }

    final askable = oneTap.where(
      (p) => _statuses[p] == PermissionStatusView.denied || _statuses[p] == PermissionStatusView.unknown,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Honest progress: real counts from the live statuses. On the
        // onboarding step each group says its own count instead.
        if (!widget.onboarding || (_failed && !loaded)) ...[
          Semantics(
            liveRegion: true,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _failed && !loaded
                        ? "Couldn't check what is allowed"
                        : !loaded
                        ? 'Checking what is allowed'
                        : done == items.length
                        ? 'All ${items.length} allowed'
                        : '$done of ${items.length} allowed',
                    style: t.titleSmall,
                  ),
                ),
                if (loaded && done == items.length) const Icon(Icons.check_circle, size: 18, color: Palette.mint400),
              ],
            ),
          ),
          const SizedBox(height: Space.sm),
          // The words above already say it; TalkBack read the bar as a bare "80".
          ExcludeSemantics(
            child: LinearProgressIndicator(
              value: loaded ? done / items.length : (_failed ? 0 : null),
              borderRadius: BorderRadius.circular(1),
            ),
          ),
        ],
        if (_failed && !loaded) ...[
          const SizedBox(height: Space.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(key: const Key('permissionsRetry'), onPressed: _load, child: const Text('Try again')),
          ),
        ],
        if (oneTap.isNotEmpty)
          group(
            title: 'Allow in one tap',
            intro: 'Android asks in a small box for each one. Tap Allow there.',
            rows: oneTap,
            action: loaded && askable.isNotEmpty
                ? OutlinedButton.icon(
                    key: const Key('permissionsAllowAll'),
                    onPressed: _requesting ? null : () => _requestAll(oneTap),
                    icon: const Icon(Icons.done_all, size: 18),
                    label: Text(askable.length == 1 ? 'Allow the one left' : 'Allow all ${askable.length}'),
                  )
                : null,
          ),
        if (smsBlocked) ...[const SizedBox(height: Space.md), guide],
        if (pages.isNotEmpty)
          group(
            title: 'Turn on in Android Settings',
            intro: 'Each one opens a page in Android Settings. Turn CallSathi on there, then press Back.',
            rows: pages,
          ),
        if (a11yBlocked && !smsBlocked) ...[const SizedBox(height: Space.md), guide],
        if (!smsBlocked && !a11yBlocked && (items.contains(PermissionItem.sms) || items.contains(PermissionItem.accessibility))) ...[
          const SizedBox(height: Space.xl),
          guide,
        ],
      ],
    );
  }
}

class _PermissionTile extends StatelessWidget {
  const _PermissionTile({required this.item, required this.status, required this.onTap, this.without});
  final PermissionItem item;
  final PermissionStatusView status;
  final VoidCallback onTap;

  /// What stays off without it; null when allowed or not asked yet.
  final String? without;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final (icon, word, color) = switch (status) {
      PermissionStatusView.granted => (Icons.check_circle, 'Allowed', Palette.mint400),
      PermissionStatusView.notApplicable => (Icons.check_circle_outline, 'Not needed', Palette.grey500),
      PermissionStatusView.restricted => (Icons.lock_outline, 'Restricted', Palette.paper),
      PermissionStatusView.permanentlyDenied => (Icons.open_in_new, 'Open settings', Palette.amber500),
      PermissionStatusView.denied || PermissionStatusView.unknown => (Icons.chevron_right, 'Allow', Palette.amber500),
    };
    final done = status == PermissionStatusView.granted || status == PermissionStatusView.notApplicable;
    // Auto-start is only the User's word: they can always reopen its page.
    final tappable = !done || (item == PermissionItem.autoStart && status == PermissionStatusView.granted);
    final (unlocks, _) = _unlocks[item] ?? (item.why, '');
    final note = switch (status) {
      PermissionStatusView.restricted => 'Allow restricted settings first. The steps are below.',
      PermissionStatusView.permanentlyDenied => "Android won't ask again. Turn it on in Settings, under Permissions.",
      _ => null,
    };
    return ListTile(
      key: ValueKey('perm-${item.name}'),
      title: Text(unlocks),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(item.title, style: t.bodySmall?.copyWith(color: Palette.grey500)),
          if (without != null) ...[
            const SizedBox(height: 2),
            Text(without!, key: ValueKey('perm-${item.name}-without'), style: t.bodySmall),
          ],
          if (note != null) ...[const SizedBox(height: 2), Text(note, style: t.bodySmall)],
        ],
      ),
      onTap: tappable ? onTap : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(word, style: t.labelLarge?.copyWith(color: color)),
          const SizedBox(width: Space.xs),
          Icon(icon, size: 18, color: color),
        ],
      ),
    );
  }
}

/// Sideloaded APKs on Android 13+ must allow restricted settings before
/// Accessibility and SMS can be turned on. Open and highlighted when a row
/// is blocked; folded away otherwise.
class RestrictedSettingsGuide extends StatelessWidget {
  const RestrictedSettingsGuide({
    super.key,
    this.highlight = false,
    required this.onOpen,
    this.when = 'Only if a row says Restricted or Android shows no box',
  });
  final bool highlight;
  final VoidCallback onOpen;

  /// Under the title while it is folded away.
  final String when;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    const steps = [
      'Tap Open app settings below.',
      'Tap the three dots at the top right.',
      'Tap Allow restricted settings and confirm.',
      'Come back here and tap the row again.',
    ];
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final (i, s) in steps.indexed)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 20,
                  child: Text('${i + 1}', style: t.bodyMedium?.copyWith(color: Palette.grey500)),
                ),
                Expanded(child: Text(s, style: t.bodyMedium)),
              ],
            ),
          ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: onOpen,
          icon: const Icon(Icons.open_in_new, size: 18),
          label: const Text('Open app settings'),
        ),
      ],
    );
    if (!highlight) {
      return Card(
        key: const Key('restrictedGuide'),
        clipBehavior: Clip.antiAlias,
        child: ExpansionTile(
          shape: const Border(),
          collapsedShape: const Border(),
          title: Text('Allow restricted settings', style: t.titleSmall),
          subtitle: Text(when, style: t.bodySmall),
          childrenPadding: const EdgeInsets.fromLTRB(Space.lg, 0, Space.lg, Space.lg),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          children: [body],
        ),
      );
    }
    return Card(
      key: const Key('restrictedGuide'),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Shape.radius),
        side: BorderSide(color: Palette.amber500.withValues(alpha: 0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('Allow restricted settings', style: t.titleMedium)),
                const Tag('Needed on this phone', color: Palette.amber500),
              ],
            ),
            const SizedBox(height: Space.xs),
            Text(
              'Android blocks Accessibility and SMS for apps installed from a file until you allow this.',
              style: t.bodySmall,
            ),
            const SizedBox(height: 10),
            body,
          ],
        ),
      ),
    );
  }
}
