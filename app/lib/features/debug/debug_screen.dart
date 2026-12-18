import 'dart:io';

import 'package:callsathi_core/trust.dart' show ModelThresholds, VoiceSource;
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../data/memory_repo.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../../guard/guard_service.dart' show GuardService;
import '../../guard/call_audio.dart' show CallAudio;
import '../../guard/mic_capture.dart' show MicInput;
import '../../guard/voice_policy.dart';
import '../../platform/accessibility_channel.dart';
import '../../platform/adapters/npu_voiceguard_engine.dart';
import '../../platform/adapters/overlay_sink.dart' show OverlayPath;
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart';
import '../settings/on_phone_ai_screen.dart';

final _activeMicProvider = StreamProvider.autoDispose<String?>((ref) => GuardService.watchMic());

/// The model packs' calibration files ([PackCalibration]).
final packCalibrationProvider = FutureProvider.autoDispose<Map<String, ModelThresholds>>(
  (ref) => PackCalibration.load(),
);

final _activeOverlayProvider = StreamProvider.autoDispose<String?>((ref) => GuardService.watchOverlay());
final _overlayConnectedProvider = FutureProvider.autoDispose<bool>((ref) {
  ref.watch(_activeOverlayProvider);
  final listener = AppLifecycleListener(onResume: ref.invalidateSelf);
  ref.onDispose(listener.dispose);
  return AccessibilityChannel.isConnected();
});

/// 10 bins over [0, 1].
List<int> histogram(List<double> scores, {int bins = 10}) {
  final out = List<int>.filled(bins, 0);
  for (final s in scores) {
    out[(s.clamp(0.0, 0.9999) * bins).floor()]++;
  }
  return out;
}

/// The threshold slider's ends. The Trust policy rejects 0 and 1
/// (`ModelThresholds.fromJson` needs 0 < T_lo <= T_hi < 1).
const thresholdMin = 0.01;
const thresholdMax = 0.99;

/// True when the Guard will accept these thresholds.
bool validThresholds(double tLo, double tHi) => tLo >= thresholdMin && tLo <= tHi && tHi <= thresholdMax;

// Old versions allowed 0 and 1. Let the User repair those overrides
// without passing an out-of-range or inverted pair to RangeSlider.
RangeValues _savedRange(Object? saved) {
  if (saved case {'t_lo': num lo, 't_hi': num hi} when lo <= hi) {
    return RangeValues(
      lo.toDouble().clamp(thresholdMin, thresholdMax),
      hi.toDouble().clamp(thresholdMin, thresholdMax),
    );
  }
  return const RangeValues(0.5, 0.8);
}

/// What Debug says after a replay request: what the Guard actually did.
String replayOutcomeText(ReplayOutcome outcome) => switch (outcome) {
  ReplayOutcome.started => 'Replay started. Look for the REPLAY label.',
  ReplayOutcome.notRunning => 'Turn on call protection first, then replay.',
  ReplayOutcome.busy => 'Call protection is busy with a call or another replay. Try again when it ends.',
  ReplayOutcome.badFormat => 'This file is not a 16 kHz mono 16-bit WAV. Convert it, then replay.',
  ReplayOutcome.unreadable => "Couldn't read this file.",
  ReplayOutcome.failed => "Call protection couldn't start the replay. Try again.",
  ReplayOutcome.noReply => 'Call protection did not answer within ${replayReplyWait.inSeconds} seconds.',
};

/// Hidden developer screen (long-press the version line in Settings).
class DebugScreen extends ConsumerStatefulWidget {
  const DebugScreen({super.key});

  @override
  ConsumerState<DebugScreen> createState() => _DebugScreenState();
}

class _DebugScreenState extends ConsumerState<DebugScreen> {
  RangeValues? _thresholds;

  /// Picks a WAV and asks the Guard to replay it as a call (labelled Replay).
  Future<void> _replay() async {
    final api = ref.read(platformApiProvider);
    try {
      final path = await api.pickReplayWav();
      if (path == null) return;
      final outcome = await api.replayCall(path);
      if (mounted) _snack(replayOutcomeText(outcome));
    } on Object {
      if (mounted) _snack(replayOutcomeText(ReplayOutcome.failed));
    }
  }

  /// Shares the rotating local log (info, warn and error lines only).
  Future<void> _exportLog() async {
    final api = ref.read(platformApiProvider);
    final path = await api.exportLog();
    if (!mounted) return;
    if (path == null) {
      _snack('The log is empty.');
      return;
    }
    await api.shareFile(path, text: 'CallSathi log');
  }

  /// Shares every real Call's trust check rows, labelled with its "This was
  /// a mistake" mark, as a CSV for the next threshold fit (FINAL_PLAN 6.5).
  Future<void> _exportCalibration() async {
    final csv = ref.read(realMemoryRepoProvider).calibrationCsv();
    if (csv == null) {
      _snack('No trust checks yet.');
      return;
    }
    final String path;
    try {
      final f = File('${(await getTemporaryDirectory()).path}/callsathi-calibration.csv');
      await f.writeAsString(csv, flush: true);
      path = f.path;
    } on Object {
      if (mounted) _snack('Could not write the file.');
      return;
    }
    if (!mounted) return;
    await ref.read(platformApiProvider).shareFile(path, text: 'CallSathi calibration data');
  }

  void _snack(String s) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  @override
  Widget build(BuildContext context) {
    final prefs = ref.watch(sharedPrefsProvider);
    final mic = MicInput.selected(prefs);
    final callAudio = prefs.getBool(CallAudio.prefKey) == true;
    final activeMic = ref.watch(_activeMicProvider).value;
    final useAccessibility = OverlayPath.selected(prefs) == OverlayPath.accessibility;
    final activeOverlay = ref.watch(_activeOverlayProvider).value;
    final connected = ref.watch(_overlayConnectedProvider).value;
    final nextOverlay = useAccessibility && connected == true ? OverlayPath.accessibility : OverlayPath.plugin;
    final scores = ref.watch(voiceScoresProvider);
    final jobs = ref.watch(jobsProvider);
    final facts = ref.watch(onPhoneAiFactsProvider).value;
    final store = ref.watch(memoryDatabaseProvider).info;
    final modelId = facts?.modelId ?? 'aasist-l-indic-v0.1';
    final realRepo = ref.watch(realMemoryRepoProvider);
    final saved = realRepo.policyOverrides()[modelId];
    final inUse = effectiveTrustPolicy(
      realRepo.memory,
      packs: ref.watch(packCalibrationProvider).value ?? const {},
    ).forModel(modelId);
    final callSource = voiceSourceOfLabel(activeMic);
    final range = _thresholds ?? _savedRange(saved);
    final bins = histogram(scores);
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12);
    final sample = ref.watch(usingSampleProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Debug')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          if (sample) ...[
            const InfoBanner(
              icon: Icons.science_outlined,
              text: 'Showing the Sample. Memory has no calls of its own yet.',
            ),
            const SizedBox(height: 12),
          ],
          SectionCard(
            child: SwitchListTile(
              key: const Key('nativeMicSwitch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Use Android AudioRecord'),
              subtitle: Text(
                'Active mic: ${activeMic ?? 'off'}\n'
                "Next call: ${callAudio ? 'call audio if ready, else ' : ''}${mic.label}",
              ),
              value: mic == MicInput.native,
              onChanged: (enabled) async {
                await prefs.setBool(MicInput.prefKey, enabled);
                GuardService.settingsChanged();
                if (mounted) setState(() {});
              },
            ),
          ),
          if (callAudio) ...[
            const SizedBox(height: 12),
            SectionCard(
              child: SwitchListTile(
                key: const Key('callAudioSwapSwitch'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Swap the two sides'),
                subtitle: const Text('Call audio: the Other party is on the left unless this is on.'),
                value: prefs.getBool(CallAudio.swapPrefKey) == true,
                onChanged: (enabled) async {
                  await prefs.setBool(CallAudio.swapPrefKey, enabled);
                  GuardService.settingsChanged();
                  if (mounted) setState(() {});
                },
              ),
            ),
          ],
          const SizedBox(height: 12),
          SectionCard(
            child: SwitchListTile(
              key: const Key('accessibilityOverlaySwitch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Use accessibility overlay'),
              subtitle: Text(
                'Active overlay: ${activeOverlay ?? 'off'}\n'
                'Next call: ${nextOverlay.label}'
                "${useAccessibility && connected == false ? '\nAccessibility service is off.' : ''}",
              ),
              value: useAccessibility,
              onChanged: (enabled) async {
                await prefs.setBool(OverlayPath.prefKey, enabled);
                GuardService.settingsChanged();
                if (mounted) setState(() {});
              },
            ),
          ),
          const SizedBox(height: 12),
          const NpuDebugCard(),
          const SizedBox(height: 12),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Eyebrow(
                  'Per-window AI-voice scores',
                  trailing: Text('${scores.length} windows', style: CsType.of(context).label),
                ),
                const SizedBox(height: 16),
                SizedBox(
                  height: 160,
                  child: BarChart(
                    BarChartData(
                      alignment: BarChartAlignment.spaceBetween,
                      maxY: (bins.fold<int>(0, (a, b) => a > b ? a : b) + 1).toDouble(),
                      gridData: const FlGridData(show: false),
                      borderData: FlBorderData(show: false),
                      barTouchData: BarTouchData(enabled: false),
                      titlesData: FlTitlesData(
                        leftTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                        bottomTitles: AxisTitles(
                          sideTitles: SideTitles(
                            showTitles: true,
                            reservedSize: 20,
                            getTitlesWidget: (v, meta) => v.toInt().isEven
                                ? Text((v / 10).toStringAsFixed(1), style: CsType.of(context).label)
                                : const SizedBox.shrink(),
                          ),
                        ),
                      ),
                      barGroups: [
                        for (var i = 0; i < bins.length; i++)
                          BarChartGroupData(
                            x: i,
                            barRods: [
                              BarChartRodData(
                                toY: bins[i].toDouble(),
                                width: 14,
                                borderRadius: BorderRadius.circular(2),
                                color: i / 10 >= range.end
                                    ? Palette.red500
                                    : (i / 10 >= range.start ? Palette.yellow400 : Palette.mint400),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text('Bars at or above T_lo are yellow, at or above T_hi red.', style: t.bodySmall),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Eyebrow('Threshold override', trailing: Text(modelId, style: CsType.of(context).label)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Text('T_lo ${range.start.toStringAsFixed(2)}', style: mono),
                    const Spacer(),
                    Text('T_hi ${range.end.toStringAsFixed(2)}', style: mono),
                  ],
                ),
                RangeSlider(
                  key: const Key('thresholdSlider'),
                  values: range,
                  min: thresholdMin,
                  max: thresholdMax,
                  divisions: 98,
                  onChanged: (v) => setState(() => _thresholds = v),
                ),
                Row(
                  children: [
                    OutlinedButton(
                      key: const Key('saveOverride'),
                      onPressed: () {
                        // The Trust policy accepts 0 < T_lo <= T_hi < 1 only.
                        final lo = double.parse(range.start.toStringAsFixed(2));
                        final hi = double.parse(range.end.toStringAsFixed(2));
                        if (!validThresholds(lo, hi)) {
                          _snack('T_lo and T_hi must be between $thresholdMin and $thresholdMax. Not saved.');
                          return;
                        }
                        realRepo.setPolicyOverride(modelId, tLo: lo, tHi: hi);
                        ref.read(memoryActionsProvider).refresh();
                        // The Guard reads thresholds at its own start: tell it now.
                        GuardService.settingsChanged();
                        _snack('Override saved for $modelId');
                      },
                      child: const Text('Save override'),
                    ),
                    const SizedBox(width: 8),
                    TextButton(
                      onPressed: () {
                        realRepo.clearPolicyOverride(modelId);
                        setState(() => _thresholds = null);
                        ref.read(memoryActionsProvider).refresh();
                        GuardService.settingsChanged();
                      },
                      child: const Text('Clear'),
                    ),
                  ],
                ),
                Text('Stored in Memory meta "${MemoryRepo.policyOverrideKey}", per model id.', style: t.bodySmall),
                const SizedBox(height: 12),
                _SourceThresholds(thresholds: inUse, current: callSource, style: mono),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _MistakesCard(calls: realRepo.trustMistakes(), onExport: _exportCalibration),
          const SizedBox(height: 12),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Eyebrow('Demo'),
                const SizedBox(height: 10),
                PrimaryAction(label: 'Replay call', icon: Icons.replay, onPressed: _replay),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      final added = await ref.read(memoryActionsProvider).seedSampleIntoMemory();
                      if (!mounted) return;
                      _snack(
                        added == 0
                            ? 'Sample Memory is already there.'
                            : 'Added $added sample ${added == 1 ? 'call' : 'calls'}. Every item is labelled Sample.',
                      );
                    },
                    icon: const Icon(Icons.science_outlined, size: 18),
                    label: const Text('Seed sample Memory'),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    key: const Key('debugRemoveSample'),
                    onPressed: () async {
                      final actions = ref.read(memoryActionsProvider);
                      int removed;
                      try {
                        removed = await actions.removeSampleFromMemory();
                      } on Object {
                        if (mounted) _snack("Couldn't remove the sample. Try again.");
                        return;
                      }
                      if (!mounted) return;
                      _snack(
                        removed == 0
                            ? 'There is no sample in Memory.'
                            : 'Sample removed from Memory. Your own calls are unchanged.',
                      );
                    },
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Remove sample Memory'),
                  ),
                ),
                const SizedBox(height: 10),
                Text('Active vector index: ${facts?.vectorIndex ?? 'not reported'}', style: mono),
                const SizedBox(height: 4),
                Text('Keyword search: ${store.fts5 ? 'FTS5' : 'LIKE fallback'}', style: mono),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SectionCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Eyebrow('Local log'),
                const SizedBox(height: 8),
                Text(
                  'The last 500 KB of info, warn and error lines on this phone. No call text, codes or numbers.',
                  style: t.bodySmall,
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    key: const Key('exportLog'),
                    onPressed: _exportLog,
                    icon: const Icon(Icons.share_outlined, size: 18),
                    label: const Text('Export log'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          const Padding(padding: EdgeInsets.only(left: 4, bottom: 8), child: Eyebrow('Job queue')),
          Card(
            child: jobs.isEmpty
                ? const Padding(padding: EdgeInsets.all(16), child: Text('No jobs'))
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      headingTextStyle: CsType.of(context).label,
                      dataTextStyle: mono,
                      columns: const [
                        DataColumn(label: Text('ID'), numeric: true),
                        DataColumn(label: Text('KIND')),
                        DataColumn(label: Text('CALL'), numeric: true),
                        DataColumn(label: Text('STATE')),
                        DataColumn(label: Text('TRIES'), numeric: true),
                        DataColumn(label: Text('NEXT RUN')),
                        DataColumn(label: Text('ERROR')),
                      ],
                      rows: [
                        for (final j in jobs)
                          DataRow(
                            cells: [
                              DataCell(Text('${j.id}')),
                              DataCell(Text(j.kind)),
                              DataCell(Text(j.callId?.toString() ?? '')),
                              DataCell(Text(j.state)),
                              DataCell(Text('${j.attempts}')),
                              DataCell(Text(formatWhen(j.nextRunAt))),
                              DataCell(Text(j.lastError ?? '')),
                            ],
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// Calls marked "This was a mistake", with what the check said and which
/// model said it: the set to tune thresholds against.
class _MistakesCard extends StatelessWidget {
  const _MistakesCard({required this.calls, required this.onExport});
  final List<CallRow> calls;
  final VoidCallback onExport;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    return SectionCard(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow('Marked as mistakes', trailing: Text('${calls.length}', style: CsType.of(context).label)),
          const SizedBox(height: 6),
          if (calls.isEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text('None yet. "This was a mistake" on a call page adds it here.', style: t.bodySmall),
            )
          else
            for (final c in calls)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(c.person.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                subtitle: Text([formatWhen(c.startedAt), c.trustLevel.label, ?c.modelId].join(' · '), style: mono),
                trailing: const Icon(Icons.chevron_right, color: Palette.grey500),
                onTap: () => context.push(Routes.call(c.id)),
              ),
          TextButton.icon(
            key: const Key('exportCalibration'),
            onPressed: onExport,
            icon: const Icon(Icons.share_outlined, size: 18),
            label: const Text('Export all trust checks (CSV)'),
          ),
        ],
      ),
    );
  }
}

/// Debug: the NPU switches and the remembered NPU failure. The Guard reads
/// them at each model load. A model loaded in the last 30 s stays loaded
/// until it unloads, so a change applies from the next load.
class NpuDebugCard extends StatefulWidget {
  const NpuDebugCard({super.key, this.settings, this.channel = const NpuChannel(), this.onChanged});

  final NpuSettings? settings;
  final NpuChannel channel;

  /// Tells the Guard; defaults to [GuardService.settingsChanged].
  final void Function()? onChanged;

  @override
  State<NpuDebugCard> createState() => _NpuDebugCardState();
}

class _NpuDebugCardState extends State<NpuDebugCard> {
  NpuSettings? _settings;
  bool? _useNpu;
  bool? _any;
  NpuProbe? _probe;
  NpuFailureRecord? _failure;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final settings = _settings ??= widget.settings ?? NpuSettings();
      final use = await settings.useNpu();
      final any = await settings.anySnapdragon();
      final failure = await settings.stored();
      final probe = await widget.channel.probe(anySnapdragon: any);
      if (mounted) setState(() => (_useNpu = use, _any = any, _probe = probe, _failure = failure));
    } on Object {
      // No preferences store (tests): show the switches as unavailable.
      if (mounted) setState(() => _probe = NpuProbe.unavailable);
    }
  }

  Future<void> _set(Future<void> Function(NpuSettings s) write) async {
    final settings = _settings;
    if (settings == null) return;
    await write(settings);
    // A new choice gets a new try, so clear a remembered failure.
    await settings.clearFailure();
    (widget.onChanged ?? GuardService.settingsChanged)();
    await _read();
  }

  @override
  Widget build(BuildContext context) {
    final probe = _probe;
    final soc = probe?.socModel ?? 'not reported';
    final failure = _failure;
    final t = Theme.of(context).textTheme;
    // Without a build from the probe (no answer), the build cannot be compared.
    final buildKnown = probe?.buildKey != null;
    final thisBuild = failure != null && buildKnown && failure.key == NpuSettings.keyFor(probe!.buildKey);
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SwitchListTile(
            key: const Key('npuSwitch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Use the NPU model'),
            subtitle: Text(
              probe == null
                  ? 'Checking this phone'
                  : (probe.supported ? 'This phone can run it ($soc).' : 'Not on this phone: ${probe.reason}.'),
            ),
            value: _useNpu ?? true,
            onChanged: _useNpu == null ? null : (v) => _set((s) => s.setUseNpu(v)),
          ),
          SwitchListTile(
            key: const Key('npuAnySnapdragonSwitch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Try the NPU on any Snapdragon'),
            subtitle: const Text(
              'The model is built for SM8975. On other chips it will likely fail and fall back to the CPU.',
            ),
            value: _any ?? false,
            onChanged: _any == null ? null : (v) => _set((s) => s.setAnySnapdragon(v)),
          ),
          if (failure != null) ...[
            const SizedBox(height: 8),
            Text(
              !buildKnown
                  ? 'The NPU failed on this phone before:'
                  : thisBuild
                  ? 'The NPU failed on this phone, so VoiceGuard uses the CPU:'
                  : 'The NPU failed on an earlier app or system build. This build will try it again:',
              key: const Key('npuFailureTitle'),
              style: t.bodyMedium,
            ),
            const SizedBox(height: 4),
            Text(
              failure.error,
              key: const Key('npuFailureError'),
              style: CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('npuTryAgain'),
              onPressed: () => _set((_) async {}),
              child: const Text('Try the NPU again'),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            'Changes apply from the next model load. The model stays loaded for 30 s after a call.',
            key: const Key('npuAppliesNote'),
            style: t.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// Read-only: the thresholds and weight each capture source uses now, for
/// the model in use, with the current call's source marked.
class _SourceThresholds extends StatelessWidget {
  const _SourceThresholds({required this.thresholds, required this.current, required this.style});

  final ModelThresholds thresholds;
  final VoiceSource? current;
  final TextStyle style;

  static String _f(double v) => v.toStringAsFixed(2);

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      key: const Key('sourceThresholds'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          current == null ? 'In use by source. No call now.' : 'In use by source. This call: ${voiceSourceName(current!)}.',
          style: t.bodySmall,
        ),
        const SizedBox(height: 4),
        for (final s in VoiceSource.values)
          Builder(
            builder: (context) {
              final v = thresholds.forSource(s);
              return Text(
                '${voiceSourceName(s).padRight(10)} T_lo ${_f(v.tLo)}  T_hi ${_f(v.tHi)}  '
                'c ${_f(v.offset)}  w ${_f(v.spectraWeight)}',
                key: Key('sourceThresholds.${s.wire}'),
                style: s == current ? style.copyWith(fontWeight: FontWeight.w700) : style,
              );
            },
          ),
        const SizedBox(height: 4),
        Text('w weighs the two halves when the model gives both.', style: t.bodySmall),
      ],
    );
  }
}
