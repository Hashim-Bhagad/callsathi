/// The one line at the top of Home that says whether call protection is on,
/// and what is missing, in plain words (review round 2, item 4). It agrees
/// with the User's call-audio choice: with no call audio it never says
/// voices are checked.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../platform/build_variant.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../theme/tokens.dart';
import '../../ui/pixel_voice_bars.dart';
import '../settings/permissions_list.dart';
import '../settings/settings_screen.dart' show protectionRunningProvider;
import '../calls/calls_screen.dart' show overlayMissingProvider;

enum ProtectionState {
  /// Running, call audio on, nothing missing: voices are checked.
  protecting,

  /// Running, but the User chose no call audio: who is calling, no voice check.
  noCallAudio,

  /// Running, but a permission it needs is missing.
  needsPermission,

  /// Not running because the Microphone is not allowed.
  stopped,

  /// Not running: the User turned it off, or it has not started.
  off,
}

class ProtectionStatus {
  const ProtectionStatus(this.state, {this.missing = const [], this.callAudio = false});
  final ProtectionState state;

  /// What it still needs, in the order to allow them.
  final List<PermissionItem> missing;

  /// The User chose to use call audio (voice checks and Memory).
  final bool callAudio;

  /// The missing permissions as words: Call screening and "Display over
  /// other apps".
  String get missingWords {
    final names = [for (final p in missing) p == PermissionItem.overlay ? '"${p.title}"' : p.title];
    if (names.length <= 1) return names.join();
    return '${names.sublist(0, names.length - 1).join(', ')} and ${names.last}';
  }

  String get title => switch (state) {
    ProtectionState.protecting => 'Protecting your calls',
    ProtectionState.noCallAudio => "Showing who's calling",
    ProtectionState.needsPermission => 'Call protection is on',
    ProtectionState.stopped => 'Call protection stopped',
    ProtectionState.off => 'Call protection is off',
  };

  String get detail => switch (state) {
    ProtectionState.protecting => 'Voice and Trust checks run on every call.',
    ProtectionState.noCallAudio => 'Voice check off: you chose not to use call audio.',
    ProtectionState.needsPermission =>
      '${missing.length == 1 ? 'Allow $missingWords' : 'Allow ${missing.length} permissions'} '
          '${missing.contains(PermissionItem.phone) ? 'so CallSathi can check your calls.' : 'to see the Trust check during calls.'}'
          '${callAudio ? '' : ' Voice check off.'}',
    ProtectionState.stopped => 'The Microphone is not allowed.',
    ProtectionState.off => 'Calls are not checked.',
  };

  /// The button, when the User can do something about it.
  String? get action => switch (state) {
    ProtectionState.protecting => null,
    ProtectionState.noCallAudio => 'Turn on',
    ProtectionState.needsPermission || ProtectionState.stopped => 'Fix',
    ProtectionState.off => 'Turn on',
  };
}

/// What the strip says, from the same sources as Settings: the Guard's
/// running state, its on/off choice, the permissions and the call-audio
/// choice. Read again when the app resumes or a permission changes (both
/// invalidate [overlayMissingProvider]).
final protectionStatusProvider = FutureProvider<ProtectionStatus>((ref) async {
  final api = ref.watch(platformApiProvider);
  final callAudio = ref.watch(profileProvider.select((p) => p.recordingOptIn));
  final download = ref.watch(buildVariantProvider).isDownload;
  await ref.watch(overlayMissingProvider.future);
  // A Guard that never reports reads as not running, as in Settings.
  final running = await ref
      .watch(protectionRunningProvider.future)
      .timeout(const Duration(seconds: 2), onTimeout: () => false);
  final s = await api.permissionStatuses();
  bool ok(PermissionItem p) => s[p] == PermissionStatusView.granted || s[p] == PermissionStatusView.notApplicable;
  if (!running) {
    // No choice yet: onboarding starts protection only with call audio, so
    // without call audio it never ran and nothing has stopped.
    final wanted = await api.protectionWanted() ?? callAudio;
    if (wanted && !ok(PermissionItem.microphone)) {
      return ProtectionStatus(
        ProtectionState.stopped,
        missing: const [PermissionItem.microphone],
        callAudio: callAudio,
      );
    }
    return ProtectionStatus(ProtectionState.off, callAudio: callAudio);
  }
  final missing = [
    for (final p in [
      PermissionItem.phone,
      PermissionItem.callScreening,
      PermissionItem.overlay,
      // Call audio needs the accessibility service to keep listening. The
      // download APK has none: it listens through Shizuku or on speaker.
      if (callAudio && !download) PermissionItem.accessibility,
    ])
      if (!ok(p)) p,
  ];
  if (missing.isNotEmpty) {
    return ProtectionStatus(ProtectionState.needsPermission, missing: missing, callAudio: callAudio);
  }
  return ProtectionStatus(callAudio ? ProtectionState.protecting : ProtectionState.noCallAudio, callAudio: callAudio);
});

/// The strip. Tap anywhere to fix (a permission sheet for a missing
/// permission, else Settings, where call protection and call audio live).
/// [work] is what is still being done with recent calls, one short line each.
class ProtectionStrip extends ConsumerWidget {
  const ProtectionStrip({super.key, this.work = const []});
  final List<Widget> work;

  Future<void> _fix(BuildContext context, WidgetRef ref, ProtectionStatus status) async {
    if (status.state == ProtectionState.needsPermission || status.state == ProtectionState.stopped) {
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
                  // The Microphone stays only when protection stopped for it;
                  // it cannot start without it.
                  if (!profile.recordingOptIn) ...{
                    if (status.state != ProtectionState.stopped) PermissionItem.microphone,
                    PermissionItem.accessibility,
                    PermissionItem.audioFiles,
                  },
                },
              ),
            ],
          ),
        ),
      );
      if (!context.mounted) return;
      ref.invalidate(protectionRunningProvider);
      ref.invalidate(overlayMissingProvider);
      return;
    }
    if (context.mounted) await context.push(Routes.settings);
    if (!context.mounted) return;
    ref.invalidate(protectionRunningProvider);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final status = ref.watch(protectionStatusProvider).value;
    final on = status?.state == ProtectionState.protecting;
    final title = status?.title ?? 'Checking call protection';
    final detail = status?.detail;
    final action = status?.action;
    return Semantics(
      container: true,
      button: status != null,
      label: [title, ?detail].join('. '),
      child: InkWell(
        key: const Key('protectionStrip'),
        borderRadius: BorderRadius.circular(Shape.radius),
        onTap: status == null ? null : () => _fix(context, ref, status),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: Space.sm),
            child: Row(
              children: [
                // A still frame of the voice bars: amber while voices are
                // checked, grey otherwise. No motion: this is read 50 times a day.
                ExcludeSemantics(
                  child: PixelVoiceBars(
                    key: const Key('protectionBars'),
                    levels: on ? const [0.45, 0.8, 0.6, 1, 0.55] : const [0.25, 0.25, 0.25, 0.25, 0.25],
                    bars: 5,
                    rows: 4,
                    cell: 3,
                    gap: 1.5,
                    live: false,
                    // Amber is "live", never a warning; red is kept for Likely scam.
                    color: on ? Palette.amber500 : Palette.grey500,
                  ),
                ),
                const SizedBox(width: Space.md),
                Expanded(
                  child: ExcludeSemantics(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: t.titleSmall),
                        if (detail != null) Text(detail, style: t.bodySmall),
                        for (final w in work) DefaultTextStyle.merge(style: t.bodySmall, child: w),
                      ],
                    ),
                  ),
                ),
                if (action != null) ...[
                  const SizedBox(width: Space.xs),
                  TextButton(
                    key: const Key('protectionFix'),
                    onPressed: () => _fix(context, ref, status!),
                    child: Text(action),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
