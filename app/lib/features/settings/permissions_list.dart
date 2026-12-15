import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../platform/platform_api.dart';
import '../calls/calls_screen.dart' show overlayMissingProvider;
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/trust.dart' show InfoBanner;

/// The permissions checklist with live status (user stories 4 and 5). Status
/// is re-read on every resume, since most rows are granted in system screens.
class PermissionsList extends ConsumerStatefulWidget {
  const PermissionsList({super.key, this.exclude = const {}});
  final Set<PermissionItem> exclude;

  @override
  ConsumerState<PermissionsList> createState() => _PermissionsListState();
}

class _PermissionsListState extends ConsumerState<PermissionsList> with WidgetsBindingObserver {
  Map<PermissionItem, PermissionStatusView> _statuses = const {};

  /// The phone did not answer; the rows show a Try again instead of a bar
  /// that never stops.
  bool _failed = false;

  /// One system request at a time: Android refuses a second while the first
  /// dialog is up.
  bool _requesting = false;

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
      // The Calls tab shows the Caller brief when the overlay can't.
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
      await _ask(item);
    } on Object {
      // The status read below says what happened.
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

  /// Grouped by what each permission is for, in the order of user story 4.
  static const _groups = <(String, List<PermissionItem>)>[
    ('Before a call', [PermissionItem.phone, PermissionItem.contacts, PermissionItem.callScreening]),
    (
      'During a call',
      [
        PermissionItem.microphone,
        PermissionItem.overlay,
        PermissionItem.accessibility,
        PermissionItem.sms,
        PermissionItem.smsSend,
      ],
    ),
    ('After a call', [PermissionItem.notifications, PermissionItem.audioFiles]),
    ('Keep protection running', [PermissionItem.battery, PermissionItem.autoStart]),
  ];

  static bool _done(PermissionStatusView? s) =>
      s == PermissionStatusView.granted || s == PermissionStatusView.notApplicable;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final items = PermissionItem.values.where((p) => !widget.exclude.contains(p)).toList();
    final grouped = {for (final (_, g) in _groups) ...g};
    final groups = [
      for (final (title, g) in _groups) (title, g.where(items.contains).toList()),
      // Anything new that is not in a group yet still shows.
      ('Other', items.where((p) => !grouped.contains(p)).toList()),
    ].where((g) => g.$2.isNotEmpty).toList();
    final loaded = _statuses.isNotEmpty;
    final done = items.where((p) => _done(_statuses[p])).length;
    // A sideloaded APK on Android 13+ gets no SMS dialog at all: Android
    // reports it like a permanent refusal. Either way the fix starts on the
    // app's settings page, so the guide is highlighted for both.
    bool blocked(PermissionItem p) =>
        items.contains(p) &&
        (_statuses[p] == PermissionStatusView.restricted || _statuses[p] == PermissionStatusView.permanentlyDenied);
    final restricted =
        _statuses[PermissionItem.accessibility] == PermissionStatusView.restricted ||
        blocked(PermissionItem.sms) ||
        blocked(PermissionItem.smsSend);
    // The OTP shield reads incoming SMS; without it the shield cannot run.
    final shieldOff =
        loaded && items.contains(PermissionItem.sms) && _statuses[PermissionItem.sms] != PermissionStatusView.granted;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Honest progress: real counts from the live statuses.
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
        if (_failed && !loaded) ...[
          const SizedBox(height: Space.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(key: const Key('permissionsRetry'), onPressed: _load, child: const Text('Try again')),
          ),
        ],
        if (shieldOff) ...[
          const SizedBox(height: Space.lg),
          const InfoBanner(
            key: Key('otpShieldOff'),
            icon: Icons.sms_failed_outlined,
            iconColor: Palette.amber500,
            text: "The OTP shield is off. Allow Read SMS so CallSathi can warn you before you read out a code.",
          ),
        ],
        for (final (title, group) in groups) ...[
          const SizedBox(height: Space.xl),
          Padding(
            padding: const EdgeInsets.only(left: Space.xs, bottom: Space.sm),
            child: Semantics(
              header: true,
              child: Text(title, style: t.labelLarge?.copyWith(color: Palette.grey500)),
            ),
          ),
          Card(
            child: Column(
              children: [
                for (final (i, item) in group.indexed) ...[
                  if (i > 0) const Divider(),
                  _PermissionTile(
                    item: item,
                    status: _statuses[item] ?? PermissionStatusView.unknown,
                    onTap: () => _request(item),
                  ),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: Space.xl),
        _RestrictedSettingsGuide(
          highlight: restricted,
          onOpen: () => ref.read(platformApiProvider).openRestrictedSettingsGuide(),
        ),
      ],
    );
  }
}

class _PermissionTile extends StatelessWidget {
  const _PermissionTile({required this.item, required this.status, required this.onTap});
  final PermissionItem item;
  final PermissionStatusView status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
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
    final why = status == PermissionStatusView.restricted
        ? '${item.why}. Allow restricted settings first, below.'
        : item.why;
    return ListTile(
      key: ValueKey('perm-${item.name}'),
      title: Text(item.title),
      subtitle: Text(why),
      onTap: tappable ? onTap : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(word, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: color)),
          const SizedBox(width: Space.xs),
          Icon(icon, size: 18, color: color),
        ],
      ),
    );
  }
}

/// Sideloaded APKs on Android 13+ must allow restricted settings before
/// Accessibility and SMS can be turned on.
class _RestrictedSettingsGuide extends StatelessWidget {
  const _RestrictedSettingsGuide({required this.highlight, required this.onOpen});
  final bool highlight;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    const steps = [
      'Tap Open app settings below.',
      'Tap the three dots at the top right.',
      'Tap Allow restricted settings and confirm.',
      'Come back here and tap Accessibility.',
    ];
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Shape.radius),
        side: BorderSide(color: highlight ? Palette.amber500.withValues(alpha: 0.6) : Palette.hairline),
      ),
      child: Padding(
        padding: const EdgeInsets.all(Space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('Allow restricted settings', style: t.titleMedium)),
                if (highlight) const Tag('Needed on this phone', color: Palette.amber500),
              ],
            ),
            const SizedBox(height: Space.xs),
            Text(
              highlight
                  ? 'Android blocks Accessibility and SMS for apps installed from a file until you allow this.'
                  : 'Only if Accessibility or SMS is greyed out.',
              style: t.bodySmall,
            ),
            const SizedBox(height: 10),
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
        ),
      ),
    );
  }
}
