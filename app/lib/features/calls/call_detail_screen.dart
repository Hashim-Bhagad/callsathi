import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show scamAfterCallWarning;
import 'package:callsathi_core/trust.dart' show ScamCategory;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/models.dart';
import '../../data/providers.dart';
import '../../platform/audio_vault.dart';
import '../../platform/platform_api.dart';
import '../../router/router.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../../ui/call_audio_player.dart';
import '../../ui/common.dart';
import '../../ui/format.dart';
import '../../ui/trust.dart';
import '../promises/promise_tile.dart';
import 'calls_screen.dart' show IngestLabel;

class CallDetailScreen extends ConsumerStatefulWidget {
  const CallDetailScreen({super.key, required this.callId, this.seekToMs});
  final int callId;

  /// A citation's t_start_ms: the player starts 1 s before it and the
  /// transcript scrolls to the turn.
  final int? seekToMs;

  @override
  ConsumerState<CallDetailScreen> createState() => _CallDetailScreenState();
}

enum _TranscriptView { original, english }

class _CallDetailScreenState extends ConsumerState<CallDetailScreen> {
  _TranscriptView _view = _TranscriptView.original;
  final _player = CallAudioController();
  final _focusKey = GlobalKey();
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.seekToMs != null) _revealFocus();
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// Scrolls the cited turn into view. The list builds lazily, so a turn far
  /// down has no context yet: step down a screen at a time until it is built.
  void _revealFocus([int tries = 0]) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ctx = _focusKey.currentContext;
      if (ctx != null) {
        Scrollable.ensureVisible(ctx, alignment: 0.3, duration: const Duration(milliseconds: 250));
        return;
      }
      if (tries >= 60) return;
      if (_scroll.hasClients) {
        final p = _scroll.position;
        if (p.pixels < p.maxScrollExtent) _scroll.jumpTo((p.pixels + p.viewportDimension).clamp(0, p.maxScrollExtent));
      }
      _revealFocus(tries + 1);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _snack(String text, {VoidCallback? undo}) {
    final m = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    m.showSnackBar(
      SnackBar(
        content: Text(text),
        action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
      ),
    );
  }

  void _setPinned(CallRow c, bool pinned) {
    final actions = ref.read(memoryActionsProvider);
    actions.run((r) => r.setPinned(c.id, pinned));
    final expires = c.audioExpiresAt;
    _snack(
      pinned
          ? 'Pinned. The audio is kept past 30 days.'
          : expires == null
          ? 'Unpinned.'
          : 'Unpinned. The audio is deleted on ${formatDayMonth(expires)}.',
      undo: () => actions.run((r) => r.setPinned(c.id, !pinned)),
    );
  }

  void _setClipPinned(CallRow c, ProofClipRow clip, bool pinned) {
    final actions = ref.read(memoryActionsProvider);
    // Unpinning the last clip also unpins a call that a clip pinned.
    final callUnpinned = actions.run((r) {
      r.setProofClipPinned(clip.id, pinned);
      return c.pinned && r.call(c.id)?.pinned == false;
    });
    final expires = c.audioExpiresAt;
    _snack(
      pinned
          ? 'Clip pinned. It is kept past 30 days.'
          : expires == null
          ? 'Clip unpinned.'
          : callUnpinned
          ? 'Clip unpinned. It and the call audio are deleted on ${formatDayMonth(expires)}.'
          : 'Clip unpinned. It is deleted on ${formatDayMonth(expires)}.',
      undo: () => actions.run((r) => r.setProofClipPinned(clip.id, !pinned)),
    );
  }

  void _swap(CallRow c) {
    final actions = ref.read(memoryActionsProvider);
    actions.run((r) => r.swapSpeakers(c.id));
    _snack('Speakers swapped. Promises follow the new labels.', undo: () => actions.run((r) => r.swapSpeakers(c.id)));
  }

  @override
  Widget build(BuildContext context) {
    final detail = ref.watch(callDetailProvider(widget.callId));
    if (detail == null) {
      return Scaffold(
        appBar: AppBar(),
        body: EmptyState(
          icon: Icons.call_outlined,
          title: 'This call is no longer in Memory',
          body: 'It may have been deleted, or its Person was marked Private.',
          action: TextButton(onPressed: () => context.go(Routes.calls), child: const Text('Go to Calls')),
        ),
      );
    }
    final c = detail.call;
    final t = Theme.of(context).textTheme;
    final promises = detail.promises.where((p) => !p.isPossible).toList();
    final possible = detail.promises.where((p) => p.isPossible).toList();
    // Scam signs read in the transcript of a call nobody checked live (the
    // speaker was off): the page leads with them, as with a risky result.
    final risky = isRisky(c.trustLevel) || _scamAfter(c);
    // A missed call was never heard: there is no Trust check to show.
    final unheard = c.direction == CallDirection.missed && c.trustLevel == TrustLevel.notChecked;
    // Likely scam: no recap to send them and no one-tap call back to the same
    // number. The banner says to call the official number instead.
    final scam = (c.trustLevel == TrustLevel.likelyScam || _scamAfter(c)) && !c.trustMistake;
    final trust = _TrustSection(detail: detail);
    const gap = SizedBox(height: 12);

    return Scaffold(
      appBar: AppBar(
        // Name on top, role under it, as a chat header: "Probably: Raju" fits
        // beside the actions where "Probably: Raju, courier (dakiya)" did not.
        title: _PersonTitle(person: c.person),
        actions: [
          // Pinning keeps audio; a missed call never has any.
          if (c.direction != CallDirection.missed || c.pinned)
            IconButton(
              tooltip: c.pinned ? 'Unpin' : 'Pin: keep the audio past 30 days',
              isSelected: c.pinned,
              icon: const Icon(Icons.push_pin_outlined),
              selectedIcon: const Icon(Icons.push_pin, color: Palette.amber500),
              onPressed: () => _setPinned(c, !c.pinned),
            ),
          PopupMenuButton<String>(
            tooltip: 'More',
            onSelected: (v) async {
              switch (v) {
                case 'swap':
                  _swap(c);
                case 'person':
                  context.push(Routes.person(c.person.id));
              }
            },
            itemBuilder: (_) => [
              if (detail.turns.isNotEmpty) const PopupMenuItem(value: 'swap', child: Text('Swap speakers')),
              const PopupMenuItem(value: 'person', child: Text('Open Person')),
            ],
          ),
        ],
      ),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          _Header(call: c, showTrust: !risky && !unheard, callBack: !scam),
          const SizedBox(height: 16),
          // A risky call leads with why; every other call leads with what was said.
          if (risky) ...[trust, gap],
          // A missed call never has audio, so "No recording" would say nothing.
          if (c.ingestState != IngestState.indexed &&
              !(c.direction == CallDirection.missed && c.ingestState == IngestState.metadataOnly)) ...[
            _StatusCard(
              state: c.ingestState,
              inProgress: c.inProgress,
              audioOff: !ref.watch(profileProvider).recordingOptIn && !c.isSample,
              noCloudKeys: !ref.watch(cloudKeysProvider) && !c.isSample,
              onPick: c.ingestState == IngestState.needsRecordingPick ? () => _pickRecording(c) : null,
              onTryAgain: c.ingestState == IngestState.failed && (c.hasAudio || detail.turns.isNotEmpty)
                  ? () => _tryAgain(c)
                  : null,
            ),
            gap,
          ],
          if (c.summary.isNotEmpty) ...[
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Eyebrow('Summary', trailing: c.summaryIsDraft ? const Tag('Draft') : null),
                  const SizedBox(height: 10),
                  for (final line in c.summary.take(3))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(line, style: t.bodyLarge),
                    ),
                  if (c.summaryIsDraft)
                    Text('From the live text. The full summary replaces it soon.', style: t.bodySmall),
                ],
              ),
            ),
            gap,
          ],
          if (promises.isNotEmpty || possible.isNotEmpty) ...[
            SectionCard(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Eyebrow('Promises'),
                  const SizedBox(height: 4),
                  for (final (i, p) in promises.indexed) ...[
                    if (i > 0) const Divider(height: 1),
                    PromiseTile(promise: p, showCitation: false),
                  ],
                  if (possible.isNotEmpty)
                    Theme(
                      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: EdgeInsets.zero,
                        title: Text('Possible Promises (${possible.length})', style: t.titleSmall),
                        subtitle: Text('Not sure these were agreed. Confirm only if they were.', style: t.bodySmall),
                        children: [
                          for (final p in possible) PromiseTile(promise: p, showCitation: false, markPossible: false),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            gap,
          ],
          if (c.recapDraft != null && !scam) ...[_Recap(call: c), gap],
          if (!risky && !unheard) ...[trust, gap],
          // With no audio, the status card above already says why; the Audio
          // card stays for done calls, where it says the audio is gone.
          if (c.hasAudio || c.ingestState == IngestState.indexed) ...[
            SectionCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Eyebrow(
                    'Audio',
                    trailing: c.hasAudio && c.audioExpiresAt != null && !c.pinned
                        ? Text('Deleted ${formatDayMonth(c.audioExpiresAt!)}', style: CsType.of(context).label)
                        : c.hasAudio && c.pinned
                        ? Text('Pinned', style: CsType.of(context).label)
                        : null,
                  ),
                  const SizedBox(height: 8),
                  if (c.hasAudio)
                    CallAudioPlayer(
                      key: ValueKey(c.audioPath),
                      source: c.audioPath!,
                      seekToMs: widget.seekToMs,
                      controller: _player,
                    )
                  else
                    Text(
                      c.isSample ? 'Sample calls have no audio.' : 'No audio kept for this call.',
                      style: t.bodyMedium?.copyWith(color: Palette.grey500),
                    ),
                ],
              ),
            ),
            gap,
          ],
          if (detail.turns.isNotEmpty) ...[
            _Transcript(
              detail: detail,
              view: _view,
              onView: (v) => setState(() => _view = v),
              focusMs: widget.seekToMs,
              focusKey: _focusKey,
              onTapTurn: c.hasAudio ? (turn) => _player.seekTo(turn.tStartMs + 1000) : null,
              onLongPressTurn: (turn) => _lineActions(c, turn),
              onSwap: () => _swap(c),
            ),
            gap,
          ],
          if (detail.proofClips.isNotEmpty)
            _ProofClips(
              detail: detail,
              onPlay: c.hasAudio ? (ms) => _player.seekTo(ms + 1000) : null,
              onTogglePin: (clip) => _setClipPinned(c, clip, !clip.pinned),
            ),
        ],
      ),
    );
  }

  /// Long-press on a transcript line: play, Proof clip and copy, each a
  /// visible button, so the line's text and time are checked before acting.
  Future<void> _lineActions(CallRow c, TurnRow turn) async {
    final who = switch (turn.speaker) {
      'user' => 'You',
      'other' => c.person.displayName ?? 'Other party',
      _ => 'Speaker',
    };
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        final t = Theme.of(ctx).textTheme;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '$who · ${formatOffset(turn.tStartMs)}',
                  style: CsType.of(ctx).mono.copyWith(fontSize: 12, color: Palette.grey500),
                ),
                const SizedBox(height: 6),
                Text(turn.text, style: t.bodyLarge),
                const SizedBox(height: 16),
                if (c.hasAudio) ...[
                  ListTile(
                    leading: const Icon(Icons.play_arrow_outlined),
                    title: const Text('Play from here'),
                    onTap: () => Navigator.pop(ctx, 'play'),
                  ),
                  ListTile(
                    leading: const Icon(Icons.content_cut),
                    title: const Text('Make a Proof clip'),
                    subtitle: const Text('Keeps this moment as audio and pins the call.'),
                    onTap: () => Navigator.pop(ctx, 'clip'),
                  ),
                ],
                ListTile(
                  leading: const Icon(Icons.copy_outlined),
                  title: const Text('Copy the line'),
                  onTap: () => Navigator.pop(ctx, 'copy'),
                ),
              ],
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    switch (choice) {
      case 'play':
        await _player.seekTo(turn.tStartMs + 1000);
      case 'clip':
        await _makeProofClip(c, turn);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: '"${turn.text}" ($who, ${formatOffset(turn.tStartMs)})'));
        if (mounted) _snack('Line copied.');
    }
  }

  Future<void> _makeProofClip(CallRow c, TurnRow turn) async {
    if (!c.hasAudio) {
      _snack('A Proof clip needs the call audio, and this call has none.');
      return;
    }
    final actions = ref.read(memoryActionsProvider);
    final api = ref.read(platformApiProvider);
    final clipId = actions.run((r) => r.makeProofClip(c.id, turn));
    _snack('Proof clip made at ${formatOffset(turn.tStartMs)}. The call is now pinned.');
    final source = c.audioPath!;
    final out = await api.proofClipPath(callId: c.id, clipId: clipId, sourcePath: source);
    final cut = await api.cutProofClip(sourcePath: source, startMs: turn.tStartMs, endMs: turn.tEndMs, outPath: out);
    if (cut == null) {
      if (mounted) _snack("Couldn't cut the audio for this Proof clip.");
      return;
    }
    final attached = actions.run((r) => r.setProofClipFile(clipId, cut, source: source, callId: c.id));
    if (!attached) await AudioVault.device.delete(cut);
  }

  /// "Try again" on a failed call: the summary again from the saved words,
  /// or the audio turned into text again.
  Future<void> _tryAgain(CallRow c) async {
    final tryAgain = ref.read(recordingPickHooksProvider).tryAgain;
    if (tryAgain == null) {
      _snack("Trying again isn't connected in this build yet.");
      return;
    }
    final ok = await ref.read(memoryActionsProvider).runAsync((_) => tryAgain(c.id));
    if (mounted) _snack(ok ? 'Trying again now.' : 'There is nothing left to try again from.');
  }

  /// "Pick the recording": the core's candidates first, then any audio file.
  Future<void> _pickRecording(CallRow c) async {
    final hooks = ref.read(recordingPickHooksProvider);
    final api = ref.read(platformApiProvider);
    final candidates = await hooks.candidates?.call(c.id) ?? const <RecordingCandidate>[];
    if (!mounted) return;
    RecordingCandidate? chosen;
    if (candidates.isNotEmpty) {
      final pick = await showModalBottomSheet<Object>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => _RecordingPicker(candidates: candidates),
      );
      if (pick == null) return;
      if (pick is RecordingCandidate) chosen = pick;
    }
    if (chosen == null) {
      final path = await api.pickRecordingForCall(c.id);
      if (path == null) return;
      chosen = pickedFileCandidate(path);
    }
    final onPicked = hooks.onPicked;
    if (onPicked == null) {
      if (mounted) _snack("Picking a recording isn't connected in this build yet.");
      return;
    }
    await ref.read(memoryActionsProvider).runAsync((_) => onPicked(c.id, chosen!));
    if (mounted) _snack('Recording attached. Turning it into text now.');
  }
}

class _Header extends ConsumerWidget {
  const _Header({required this.call, required this.showTrust, required this.callBack});
  final CallRow call;

  /// The Trust level at a glance when the Trust card sits further down.
  final bool showTrust;
  final bool callBack;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mono = CsType.of(context).mono;
    final p = call.person;
    final dir = switch (call.direction) {
      CallDirection.incoming => 'Incoming',
      CallDirection.outgoing => 'Outgoing',
      CallDirection.missed => 'Missed',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // A Wrap, not a Row: with large text the badge drops below rather
        // than squeezing the number onto two lines.
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 6,
          children: [
            // With no name, the app bar already shows the number: say what it is.
            p.name == formatPhone(call.e164)
                ? Text(p.isSaved ? 'Saved contact' : 'Unsaved person', style: Theme.of(context).textTheme.bodyLarge)
                : Text(formatPhone(call.e164), style: mono.copyWith(fontSize: 15)),
            if (showTrust) TrustBadge(call.trustLevel, compact: true),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          [
            dir,
            formatWhen(call.startedAt),
            if (call.direction != CallDirection.missed) formatDuration(call.durationS),
          ].join(' · '),
          style: mono.copyWith(fontSize: 12, color: Palette.grey500),
        ),
        if (call.isSample || call.isReplay) ...[
          const SizedBox(height: 8),
          Wrap(spacing: 6, children: [if (call.isReplay) const Tag.replay(), if (call.isSample) const Tag.sample()]),
        ],
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (callBack)
              OutlinedButton.icon(
                onPressed: () => ref.read(platformApiProvider).dial(call.e164),
                icon: const Icon(Icons.call_outlined, size: 18),
                label: const Text('Call back'),
              ),
            if (!p.isSaved)
              OutlinedButton.icon(
                onPressed: () => _saveContact(context, ref, p, call.e164),
                icon: const Icon(Icons.person_add_alt, size: 18),
                label: const Text('Save contact'),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _saveContact(BuildContext context, WidgetRef ref, PersonRow p, String e164) async {
    final suggested = p.displayName == null
        ? ''
        : p.role == null
        ? p.displayName!
        : '${p.displayName} - ${p.role!.split(' (').first}';
    final ctrl = TextEditingController(text: suggested);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [ctrl],
        child: AlertDialog(
          title: const Text('Save contact'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Name', helperText: 'Contacts opens with this filled in.'),
              ),
              const SizedBox(height: 12),
              Text(formatPhone(e164), style: CsType.of(ctx).mono),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ListenableBuilder(
              listenable: ctrl,
              builder: (_, _) => TextButton(
                onPressed: ctrl.text.trim().isEmpty ? null : () => Navigator.pop(ctx, ctrl.text.trim()),
                child: const Text('Open Contacts'),
              ),
            ),
          ],
        ),
      ),
    );
    if (name == null || name.isEmpty) return;
    final api = ref.read(platformApiProvider);
    final actions = ref.read(memoryActionsProvider);
    final ok = await api.saveContact(name: name, e164: e164);
    if (ok) {
      _linkWhenBack(api, actions, p.id, e164);
    } else if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text("Couldn't open Contacts on this device.")));
    }
  }

  /// Contacts opens on top of the app. When the User comes back, the contact
  /// they saved (if they pressed Save) names this Person.
  static void _linkWhenBack(PlatformApi api, MemoryActions actions, int personId, String e164) {
    late final AppLifecycleListener listener;
    listener = AppLifecycleListener(
      onResume: () async {
        listener.dispose();
        final contact = await api.contactFor(e164);
        if (contact != null) actions.run((r) => r.linkSavedContact(personId, contact));
      },
    );
  }
}

/// Why a call is not fully in Memory yet, and the one thing to do about it.
class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.state,
    this.onPick,
    this.onTryAgain,
    this.inProgress = false,
    this.audioOff = false,
    this.noCloudKeys = false,
  });
  final IngestState state;
  final VoidCallback? onPick;

  /// "Try again" on a failed call, when there is a transcript or audio to
  /// try again from.
  final VoidCallback? onTryAgain;

  /// Still ringing or talking.
  final bool inProgress;

  /// The User has call audio off, which is why only details are kept.
  final bool audioOff;

  /// This build has no cloud keys, so a queued call waits on those, not on
  /// the network.
  final bool noCloudKeys;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    // The title is the state's name, the same words as on the Calls list.
    final title = inProgress ? 'On a call now' : state.label;
    final body = inProgress
        ? 'This page fills in after the call.'
        : switch (state) {
            IngestState.awaitingRecording => 'Your dialer saves it after the call. It is picked up on its own.',
            IngestState.needsRecordingPick =>
              'More than one recording could match. Pick the right one, so the wrong file is never attached.',
            IngestState.queuedOffline =>
              noCloudKeys
                  ? 'This build has no cloud keys, so it cannot be turned into text yet.'
                  : 'It is turned into text when you are back online.',
            IngestState.transcribing ||
            IngestState.digesting => 'The summary and Promises show up here when it is done.',
            IngestState.metadataOnly =>
              audioOff
                  ? 'Call audio is off in Settings, so only the call details are kept.'
                  : 'Only the call details are kept.',
            IngestState.needsReprocessing =>
              'The words are saved and searchable. The summary is made again when CallSathi gets a newer model.',
            IngestState.failed =>
              onTryAgain == null
                  ? "Processing didn't finish, and there is no audio left to try again."
                  : "Processing didn't finish. Tap Try again to start it over.",
            IngestState.indexed => '',
          };
    final color = onPick == null ? Palette.grey500 : Palette.amber500;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  inProgress ? Icons.phone_in_talk_outlined : IngestLabel.iconFor(state),
                  size: 18,
                  color: color,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: t.titleSmall),
                    const SizedBox(height: 2),
                    Text(body, style: t.bodyMedium?.copyWith(color: Palette.grey500)),
                  ],
                ),
              ),
            ],
          ),
          if (onPick != null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: OutlinedButton.icon(
                onPressed: onPick,
                icon: const Icon(Icons.audio_file_outlined, size: 18),
                label: const Text('Pick the recording'),
              ),
            ),
          ],
          if (onTryAgain != null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: OutlinedButton.icon(
                key: const Key('tryAgain'),
                onPressed: onTryAgain,
                icon: const Icon(Icons.refresh, size: 18),
                label: const Text('Try again'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Scam signs from the transcript, shown when there was no live result.
bool _scamAfter(CallRow c) => c.scamSignsUnchecked;

class _TrustSection extends ConsumerWidget {
  const _TrustSection({required this.detail});
  final CallDetail detail;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = detail.call;
    final t = Theme.of(context).textTheme;
    final label = CsType.of(context).label;
    final voice = [for (final e in detail.events) ?e.voiceScore];
    // Voice scores show as the summary line. A level equal to the one before
    // says nothing new: every call ends by stamping its final level. Nor does
    // the Not checked every call opens with, before the check starts.
    final timeline = <TrustEventRow>[];
    String? lastLevel;
    for (final e in detail.events) {
      if (e.kind == 'level') {
        if (e.value == lastLevel) continue;
        if (lastLevel == null && e.value == TrustLevel.notChecked.wire) continue;
        lastLevel = e.value;
      } else if (timelineEntry(e) == null) {
        continue;
      }
      timeline.add(e);
    }
    final maxVoice = voice.isEmpty ? null : voice.reduce((a, b) => a > b ? a : b);

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Eyebrow('Trust check'),
          const SizedBox(height: 10),
          TrustPanel(c.trustState),
          if (_scamAfter(c)) ...[
            const SizedBox(height: 12),
            const InfoBanner(
              icon: Icons.warning_amber_rounded,
              color: Palette.red500,
              text: scamAfterCallWarning,
              emphasis: true,
            ),
            const SizedBox(height: 14),
            Text('SCAM SIGNS IN WHAT WAS SAID', style: label),
            const SizedBox(height: 6),
            for (final s in c.scamSignals)
              _ScamSignRow(category: s.category, turn: detail.turns.where((t) => t.idx == s.turnIdx).firstOrNull),
          ],
          if (voice.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              'Voice checked in ${voice.length} windows${c.modelId == null ? '' : ' by ${c.modelId}'}. '
              'Highest AI-voice score ${maxVoice!.toStringAsFixed(2)}.',
              style: t.bodySmall,
            ),
          ],
          if (timeline.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Divider(),
            const SizedBox(height: 10),
            Text('TIMELINE', style: label),
            const SizedBox(height: 6),
            for (final e in timeline) _TimelineRow(event: e, offsetMs: timelineOffsetMs(e.tMs, c)),
          ],
          // Only a result can be a false alarm or a miss (SPEC story 95);
          // a call that was never checked has nothing to mark.
          if (isVerdict(c.trustLevel) || c.trustMistake) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => ref.read(memoryActionsProvider).run((r) => r.setTrustMistake(c.id, !c.trustMistake)),
                icon: Icon(c.trustMistake ? Icons.check_box : Icons.check_box_outline_blank, size: 18),
                label: Text(c.trustMistake ? 'Marked as a mistake' : 'This was a mistake'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// "02:14  Asked for your OTP, PIN or password", with the words said.
class _ScamSignRow extends StatelessWidget {
  const _ScamSignRow({required this.category, required this.turn});
  final String category;
  final TurnRow? turn;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final turn = this.turn;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 48, child: Text(turn == null ? '' : formatOffset(turn.tStartMs), style: mono)),
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 8),
            child: Icon(reasonIcon(category), size: 16, color: Palette.red500),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ScamCategory.fromCode(category)?.reasonText ?? 'Scam sign', style: t.bodyMedium),
                if (turn != null) Text('"${turn.text}"', style: t.bodySmall),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// One stored Trust event in words, or null to leave it out of the
/// timeline. The Guard stores codes and the steps of each check; the User
/// sees what was heard, what the check found and what CallSathi did.
@visibleForTesting
({String text, String icon})? timelineEntry(TrustEventRow e) {
  final reason = e.reason;
  if (reason != null) return (text: reason.display, icon: e.kind == 'otp' || e.kind == 'alert' ? e.kind : reason.code);
  switch (e.kind) {
    case 'lexicon':
      final c = ScamCategory.fromCode(e.value ?? '');
      if (c == null) return null;
      final what = c.reasonText;
      return (text: 'Heard: ${what[0].toLowerCase()}${what.substring(1)}', icon: c.code);
    case 'llm':
      // Requests, timeouts and fallbacks are the check's own steps.
      if (e.value != 'answered') return null;
      final signals = [
        for (final s in (e.detail['signals'] as List?) ?? const [])
          if (s is Map) s,
      ];
      if (signals.isEmpty) return (text: 'Checked: no scam signs in what was said', icon: 'llm');
      final byThem = signals.any((s) => s['said_by_other_party'] == true);
      return (text: byThem ? 'Checked: they said it' : 'Checked: you said it, not them', icon: 'llm');
    case 'liveness':
      return switch (e.value) {
        'started' => (text: 'Live check started', icon: 'liveness_passed'),
        'passed' => (text: 'Live check passed', icon: 'liveness_passed'),
        'failed' => (text: 'Live check failed', icon: 'liveness_failed'),
        'inconclusive' => (text: 'Live check: no clear answer', icon: 'liveness_failed'),
        _ => null,
      };
    case 'otp':
      return (text: 'OTP shield shown', icon: 'otp');
    // Worded by what the SMS send returned: never "told" when it failed.
    case 'alert':
      return switch (e.value) {
        'sent' => (text: 'SMS sent to your emergency contact', icon: 'alert'),
        'failed' => (text: "SMS to your emergency contact didn't send", icon: 'alert'),
        'requested' => null,
        _ => (text: 'SMS to your emergency contact: delivery unknown', icon: 'alert'),
      };
    default:
      return null;
  }
}

/// Where a Trust event (clock time) falls in the call, counted as the
/// transcript and audio count: from the answer, not the first ring. The
/// stored start is the ring, so the answer is the hang-up less the talk
/// time. Nothing shows before 00:00 or past the call's length (the final
/// level is stamped just after hang-up).
@visibleForTesting
int timelineOffsetMs(int eventMs, CallRow call) {
  final talkMs = call.durationS * 1000;
  final ended = call.endedAt;
  final answered = ended != null && talkMs > 0 && ended - talkMs > call.startedAt ? ended - talkMs : call.startedAt;
  final into = eventMs - answered;
  if (into < 0) return 0;
  return talkMs > 0 && into > talkMs ? talkMs : into;
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.event, required this.offsetMs});
  final TrustEventRow event;

  /// Time into the call, from [timelineOffsetMs].
  final int offsetMs;

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final time = SizedBox(width: 48, child: Text(formatOffset(offsetMs), style: mono));
    if (event.kind == 'level') {
      TrustLevel? level;
      try {
        level = TrustLevel.fromWire(event.value ?? '');
      } on ArgumentError {
        level = null;
      }
      if (level != null) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(children: [time, TrustBadge(level, compact: true)]),
        );
      }
    }
    final entry = timelineEntry(event);
    if (entry == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          time,
          Icon(reasonIcon(entry.icon), size: 15, color: Palette.grey500),
          const SizedBox(width: 8),
          Expanded(child: Text(entry.text, style: Theme.of(context).textTheme.bodyMedium)),
        ],
      ),
    );
  }
}

class _Transcript extends StatelessWidget {
  const _Transcript({
    required this.detail,
    required this.view,
    required this.onView,
    required this.focusMs,
    required this.focusKey,
    required this.onTapTurn,
    required this.onLongPressTurn,
    required this.onSwap,
  });
  final CallDetail detail;
  final _TranscriptView view;
  final ValueChanged<_TranscriptView> onView;
  final int? focusMs;
  final GlobalKey focusKey;
  final ValueChanged<TurnRow>? onTapTurn;
  final ValueChanged<TurnRow> onLongPressTurn;
  final VoidCallback onSwap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final otherName = detail.call.person.displayName ?? 'Other party';
    final lowConfidence = (detail.call.speakerConfidence ?? 1) < 0.8;
    TurnRow? focus;
    if (focusMs != null) {
      for (final turn in detail.turns) {
        if (turn.tStartMs <= focusMs! + 500) focus = turn;
      }
    }
    final hasEnglish = detail.passages.any((p) => p.rewriteEn != null);

    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A Wrap, so with very large text the switch moves under the
          // heading instead of running off the card.
          SizedBox(
            width: double.infinity,
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              runSpacing: 8,
              children: [
                const Eyebrow('Transcript'),
                SegmentedButton<_TranscriptView>(
                  showSelectedIcon: false,
                  segments: [
                    const ButtonSegment(value: _TranscriptView.original, label: Text('Original')),
                    ButtonSegment(value: _TranscriptView.english, label: const Text('English'), enabled: hasEnglish),
                  ],
                  selected: {view},
                  onSelectionChanged: (s) => onView(s.first),
                ),
              ],
            ),
          ),
          if (lowConfidence) ...[
            const SizedBox(height: 10),
            InfoBanner(
              icon: Icons.swap_horiz,
              text: 'Speaker labels may be wrong.',
              action: TextButton(onPressed: onSwap, child: const Text('Swap speakers')),
            ),
          ],
          const SizedBox(height: 12),
          if (view == _TranscriptView.original) ...[
            Row(
              children: [
                const Icon(Icons.touch_app_outlined, size: 14, color: Palette.grey500),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    onTapTurn == null
                        ? 'Long-press a line to copy it.'
                        : 'Tap a line to play it. Long-press for a Proof clip.',
                    style: t.bodySmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final turn in detail.turns)
              _TurnLine(
                key: identical(turn, focus) ? focusKey : null,
                speaker: switch (turn.speaker) {
                  'user' => 'You',
                  'other' => otherName,
                  _ => 'Speaker',
                },
                isUser: turn.speaker == 'user',
                time: formatOffset(turn.tStartMs),
                text: turn.text,
                focused: identical(turn, focus),
                onTap: onTapTurn == null ? null : () => onTapTurn!(turn),
                onLongPress: () => onLongPressTurn(turn),
              ),
          ] else ...[
            Text('English rewrite, for reading. Quotes always come from the original.', style: t.bodySmall),
            const SizedBox(height: 10),
            for (final p in detail.passages)
              if (p.rewriteEn != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 48, child: Text(formatOffset(p.tStartMs), style: mono)),
                      Expanded(child: Text(p.rewriteEn!, style: t.bodyMedium)),
                    ],
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

/// One transcript turn. The User's lines carry a paper edge, the Other
/// party's a grey one, and the cited line an amber one ("here").
class _TurnLine extends StatelessWidget {
  const _TurnLine({
    super.key,
    required this.speaker,
    required this.isUser,
    required this.time,
    required this.text,
    required this.focused,
    required this.onTap,
    required this.onLongPress,
  });
  final String speaker;
  final bool isUser;
  final String time;
  final String text;
  final bool focused;
  final VoidCallback? onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final edge = focused ? Palette.amber500 : (isUser ? Palette.paper.withValues(alpha: 0.5) : Palette.grey700);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: focused ? Palette.ink3 : Colors.transparent,
        borderRadius: BorderRadius.circular(Shape.radius),
        clipBehavior: Clip.antiAlias,
        child: Semantics(
          onTapHint: onTap == null ? null : 'Play from $time',
          onLongPressHint: 'Line actions',
          child: InkWell(
            onTap: onTap,
            onLongPress: onLongPress,
            child: Container(
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: edge, width: 2)),
              ),
              padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          speaker,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: t.labelMedium?.copyWith(color: isUser ? Palette.paper : Palette.grey500),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(time, style: mono),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Text(text, style: t.bodyMedium),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Candidate recordings for one Call. Pops a [RecordingCandidate], or
/// `'file'` for the file picker.
class _RecordingPicker extends StatelessWidget {
  const _RecordingPicker({required this.candidates});
  final List<RecordingCandidate> candidates;

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const Padding(padding: EdgeInsets.fromLTRB(16, 0, 16, 8), child: Eyebrow('Pick the recording')),
          for (final r in candidates)
            ListTile(
              leading: const Icon(Icons.audio_file_outlined),
              title: Text(r.displayName, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [formatWhen(r.createdAtMs), if (r.durationMs > 0) formatDuration(r.durationMs ~/ 1000)].join(' · '),
                style: mono,
              ),
              onTap: () => Navigator.pop(context, r),
            ),
          ListTile(
            leading: const Icon(Icons.folder_open_outlined),
            title: const Text('Choose another file'),
            onTap: () => Navigator.pop(context, 'file'),
          ),
        ],
      ),
    );
  }
}

class _ProofClips extends ConsumerWidget {
  const _ProofClips({required this.detail, required this.onTogglePin, this.onPlay});
  final CallDetail detail;
  final ValueChanged<ProofClipRow> onTogglePin;

  /// Plays the call audio from a clip's start, when the call has audio.
  final ValueChanged<int>? onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Eyebrow('Proof clips'),
          const SizedBox(height: 4),
          Text('A pinned clip is kept past 30 days. Making one pins the call too.', style: t.bodySmall),
          const SizedBox(height: 4),
          for (final clip in detail.proofClips)
            ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: onPlay == null ? null : () => onPlay!(clip.tStartMs),
              leading: Text(formatOffset(clip.tStartMs), style: CsType.of(context).mono),
              title: Text('"${clip.quote}"', style: t.bodyMedium),
              subtitle: clip.filePath == null ? const Text('Cutting the audio') : null,
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: ValueKey('clipPin-${clip.id}'),
                    tooltip: clip.pinned ? 'Unpin clip' : 'Pin clip',
                    isSelected: clip.pinned,
                    icon: const Icon(Icons.push_pin_outlined),
                    selectedIcon: const Icon(Icons.push_pin, color: Palette.amber500),
                    onPressed: () => onTogglePin(clip),
                  ),
                  IconButton(
                    key: ValueKey('clipShare-${clip.id}'),
                    tooltip: 'Share',
                    icon: const Icon(Icons.ios_share),
                    onPressed: clip.filePath == null
                        ? null
                        : () async {
                            final actions = ref.read(memoryActionsProvider);
                            try {
                              await ref.read(platformApiProvider).shareFile(
                                clip.filePath!,
                                text: '"${clip.quote}" (${citationLabel(detail.call.person.name, detail.call.startedAt, clip.tStartMs)})',
                              );
                              actions.run((r) => r.markProofClipShared(clip.id));
                            } on Object {
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  const SnackBar(content: Text("Couldn't share this Proof clip.")),
                                );
                              }
                            }
                          },
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _Recap extends ConsumerWidget {
  const _Recap({required this.call});
  final CallRow call;

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    // Read before the dialog: this widget may be gone when it closes.
    final actions = ref.read(memoryActionsProvider);
    final ctrl = TextEditingController(text: call.recapDraft);
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [ctrl],
        child: AlertDialog(
          title: const Text('Edit recap'),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            maxLines: 4,
            minLines: 2,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(helperText: 'Sent as you write it. Nothing is sent until you tap Send.'),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ListenableBuilder(
              listenable: ctrl,
              builder: (_, _) => TextButton(
                onPressed: ctrl.text.trim().isEmpty ? null : () => Navigator.pop(ctx, ctrl.text.trim()),
                child: const Text('Save'),
              ),
            ),
          ],
        ),
      ),
    );
    if (text != null && text.isNotEmpty) actions.run((r) => r.saveRecap(call.id, text));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Eyebrow(
            'WhatsApp recap',
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'Copy recap',
                  icon: const Icon(Icons.copy_outlined, size: 18),
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: call.recapDraft!));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context)
                        ..hideCurrentSnackBar()
                        ..showSnackBar(const SnackBar(content: Text('Recap copied.')));
                    }
                  },
                ),
                IconButton(
                  tooltip: 'Edit recap',
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  onPressed: () => _edit(context, ref),
                ),
              ],
            ),
          ),
          Text(call.recapDraft!, style: t.bodyLarge),
          const SizedBox(height: 4),
          Text('Both sides then have it in writing.', style: t.bodySmall),
          const SizedBox(height: 14),
          PrimaryAction(
            label: 'Send on WhatsApp',
            icon: Icons.send,
            onPressed: () async {
              final ok = await ref.read(platformApiProvider).openWhatsApp(e164: call.e164, text: call.recapDraft!);
              if (!ok && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text("Couldn't open WhatsApp. Copy the recap and send it yourself.")),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}

class _PersonTitle extends StatelessWidget {
  const _PersonTitle({required this.person});
  final PersonRow person;

  @override
  Widget build(BuildContext context) {
    final p = person;
    final role = p.role;
    final name = Text(p.isProbable ? 'Probably: ${p.name}' : p.name, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (role == null || role.isEmpty) return name;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        name,
        Text(
          role,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Palette.grey500),
        ),
      ],
    );
  }
}
