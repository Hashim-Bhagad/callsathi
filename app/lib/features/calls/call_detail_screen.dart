import 'dart:async';

import 'package:callsathi_core/calendar.dart' show MeetingTime;
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart'
    show EnglishStatus, InquiryBrief, SkipPickResult, scamAfterCallWarning, speakerConfidenceThreshold;
import 'package:callsathi_core/trust.dart' show ScamCategory, ScamTaxonomy;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/core_services.dart' show ensureEnglishProvider;
import '../../data/memory_repo.dart' show MemoryRepo;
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
import '../../ui/pixel/verdict_stamp.dart';
import '../../ui/trust.dart';
import '../calendar/calendar_flow.dart' show suggestTimeFor;
import '../calendar/meeting_times_card.dart';
import '../inquiries/inquiries_screen.dart' show InquiryCard;
import '../today/today_screen.dart' show CallBackTodayAction;
import '../promises/promise_tile.dart';
import '../settings/voice_models.dart' show voiceModelName;
import 'calls_screen.dart' show IngestLabel;

class CallDetailScreen extends ConsumerStatefulWidget {
  const CallDetailScreen({super.key, required this.callId, this.seekToMs, this.autoplay = true});
  final int callId;

  /// A citation's t_start_ms: the player starts 1 s before it and the
  /// transcript scrolls to the turn.
  final int? seekToMs;

  /// False when opened during a call ("See that call"): the Other party would
  /// hear it.
  final bool autoplay;

  @override
  ConsumerState<CallDetailScreen> createState() => _CallDetailScreenState();
}

enum _TranscriptView { original, english }

class _CallDetailScreenState extends ConsumerState<CallDetailScreen> {
  /// The English transcript run for this Call: null until it is asked for,
  /// then how it ended. "Try again" sets it back to null.
  EnglishStatus? _english;
  bool _translating = false;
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
      // No turn to show (an empty transcript, or a time before the first
      // line), or the end is reached: stop rather than jump to the bottom.
      if (tries >= 60 || !_hasFocusTurn || !_scroll.hasClients) return;
      final p = _scroll.position;
      if (p.pixels >= p.maxScrollExtent) return;
      _scroll.jumpTo((p.pixels + p.viewportDimension).clamp(0, p.maxScrollExtent));
      _revealFocus(tries + 1);
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  /// Whether the cited time falls on a transcript line (see [focusTurn]).
  bool get _hasFocusTurn {
    final d = ref.read(callDetailProvider(widget.callId));
    return d != null && focusTurn(d.turns, widget.seekToMs) != null;
  }

  /// A "Pick the recording" or "Try again" is running: its button waits.
  bool _busy = false;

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
    final now = DateTime.now().millisecondsSinceEpoch;
    _snack(
      pinned
          ? 'Pinned. The audio is kept past 30 days.'
          : expires == null
          ? 'Unpinned.'
          : expires <= now
          ? 'Unpinned. The audio is past its 30 days, so it is deleted at the next cleanup.'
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
    final now = DateTime.now().millisecondsSinceEpoch;
    _snack(
      pinned
          ? 'Clip pinned. It is kept past 30 days.'
          : expires == null
          ? 'Clip unpinned.'
          : expires <= now
          ? 'Clip unpinned. It is past its 30 days, so it is deleted at the next cleanup.'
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

  /// Makes the English lines once, the first time this Call is read in
  /// English. The original lines show meanwhile.
  Future<void> _translate(int callId) async {
    EnglishStatus status;
    try {
      status = await ref.read(ensureEnglishProvider)(callId);
    } on Object {
      status = EnglishStatus.failed;
    }
    if (!mounted) return;
    ref.invalidate(turnEnglishProvider(callId));
    setState(() {
      _translating = false;
      _english = status;
    });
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
    // The User has call audio off: only call details are kept, and nothing
    // made from call audio is tried again.
    final audioOff = !ref.watch(profileProvider).recordingOptIn && !c.isSample;
    // A missed call was never heard: there is no Trust check to show.
    final unheard = c.direction == CallDirection.missed && c.trustLevel == TrustLevel.notChecked;
    // Likely scam: no recap to send them and no one-tap call back to the same
    // number. The banner says to call the official number instead.
    final scam = (c.trustLevel == TrustLevel.likelyScam || _scamAfter(c)) && !c.trustMistake;
    final trust = _TrustSection(detail: detail);
    // Never on a likely scam: a scammer asking for a quote is not a lead.
    final inquiry = scam ? null : ref.watch(callInquiryProvider(c.id));
    final inEnglish = ref.watch(transcriptEnglishProvider);
    // A Sample Call shows its own English (the Passage rewrites) and is
    // never sent; a real Call gets one English line per turn, made once.
    final english = c.isSample ? const <int, String>{} : ref.watch(turnEnglishProvider(c.id));
    // Meeting times said on a real call, read on the phone. Never on a
    // sample or a likely scam.
    final meetings = c.isSample || scam
        ? const <MeetingTime>[]
        : upcomingMeetingTimes(detail.turns.map((t) => t.text), callStartedAt: c.startedAt);
    if (inEnglish &&
        !c.isSample &&
        !_translating &&
        _english == null &&
        detail.turns.any((turn) => !english.containsKey(turn.idx))) {
      _translating = true;
      Future.microtask(() => _translate(c.id));
    }
    const gap = SizedBox(height: 12);

    return Scaffold(
      appBar: AppBar(
        // Name on top, role under it, as a chat header: "Probably: Raju" fits
        // beside the actions where "Probably: Raju, courier (dakiya)" did not.
        title: _PersonTitle(person: c.person),
        actions: [
          // Pinning keeps audio: no button on a call without any (missed,
          // details only, audio already gone, Sample), unless it is pinned.
          if (c.hasAudio || c.pinned)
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
                case 'compare':
                  context.push(Routes.pickQuotes(withCall: c.id));
              }
            },
            itemBuilder: (_) => [
              if (detail.turns.isNotEmpty) const PopupMenuItem(value: 'swap', child: Text('Swap speakers')),
              if (c.direction != CallDirection.missed && !c.inProgress)
                const PopupMenuItem(value: 'compare', child: Text('Compare quotes')),
            ],
          ),
        ],
      ),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        children: [
          _Header(call: c, showTrust: !risky && !unheard, callBack: !scam && !c.inProgress, saveContact: !scam),
          const SizedBox(height: 16),
          // Puts this Person on the To do list with this Call as the reason. Never on
          // a Likely scam: no call back to the number that called.
          if (!scam && !c.inProgress) ...[CallBackTodayAction(callId: c.id), gap],
          // Next to "Save contact": what this Unsaved caller asked for.
          if (inquiry != null) ...[
            InquiryCard(
              row: inquiry,
              onEvidence: c.hasAudio
                  ? (idx) {
                      final turn = detail.turns.where((t) => t.idx == idx).firstOrNull;
                      if (turn != null) _player.seekTo(turn.tStartMs);
                    }
                  : null,
            ),
            // A new lead usually wants a visit or a call back: offer free times.
            if (!c.isSample)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const Key('inquirySuggestTime'),
                  onPressed: () => suggestTimeFor(context, ref, e164: c.e164),
                  icon: const Icon(Icons.event_available_outlined, size: 18),
                  label: const Text('Suggest a time'),
                ),
              ),
            gap,
          ],
          // A risky call leads with why; every other call leads with what was said.
          if (risky) ...[trust, gap],
          // A missed call never has audio, so "No recording" would say nothing.
          if (c.ingestState != IngestState.indexed &&
              !(c.direction == CallDirection.missed && c.ingestState == IngestState.metadataOnly)) ...[
            _StatusCard(
              state: c.ingestState,
              inProgress: c.inProgress,
              audioOff: audioOff,
              noCloudKeys: !ref.watch(cloudKeysProvider) && !c.isSample,
              busy: _busy,
              onPick: c.ingestState == IngestState.needsRecordingPick ? () => _pickRecording(c) : null,
              onSkip: c.ingestState == IngestState.needsRecordingPick && ref.watch(recordingPickHooksProvider).onSkip != null
                  ? () => _skipPick(c)
                  : null,
              // With call audio off nothing made from it runs again.
              onTryAgain: !audioOff && c.ingestState == IngestState.failed && (c.hasAudio || detail.turns.isNotEmpty)
                  ? () => _tryAgain(c)
                  : null,
              retry: c.ingestState == IngestState.failed ? null : detail.retry,
              onTryNow: !audioOff && c.ingestState != IngestState.failed && detail.retry != null && !detail.retry!.parked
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
                        subtitle: Text('Not sure these were agreed. Keep only the ones that were.', style: t.bodySmall),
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
          if (meetings.isNotEmpty) ...[MeetingTimesCard(callId: c.id, times: meetings), gap],
          if (c.recapDraft != null && c.recapDraft!.trim().isNotEmpty && !scam) ...[_Recap(call: c), gap],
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
                      autoplay: widget.autoplay,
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
          if (detail.turns.isEmpty && detail.liveLines.isNotEmpty) ...[
            _LiveText(
              lines: detail.liveLines,
              cleanerComing: const {
                IngestState.awaitingRecording,
                IngestState.needsRecordingPick,
                IngestState.queuedOffline,
                IngestState.transcribing,
                IngestState.digesting,
              }.contains(c.ingestState),
            ),
            gap,
          ],
          if (detail.turns.isNotEmpty) ...[
            _Transcript(
              detail: detail,
              view: inEnglish ? _TranscriptView.english : _TranscriptView.original,
              onView: (v) => ref.read(transcriptEnglishProvider.notifier).set(v == _TranscriptView.english),
              english: english,
              translating: _translating,
              englishFailed: _english == EnglishStatus.failed || _english == EnglishStatus.offline,
              onRetryEnglish: () => setState(() => _english = null),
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
              onRetry: (clip) => _cutProofClip(c, clip.id, clip.tStartMs, clip.tEndMs),
              onDelete: (clip) => _deleteProofClip(c, clip),
            ),
        ],
      ),
    );
  }

  /// Long-press on a transcript line: play, Proof clip and copy, each a
  /// visible button, so the line's text and time are checked before acting.
  Future<void> _lineActions(CallRow c, TurnRow turn) async {
    final detail = ref.read(callDetailProvider(c.id));
    final who = speakerLabel(turn, c.person, detail?.turns ?? const []);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      // A long line or large text scrolls inside the sheet instead of
      // pushing the actions off the screen.
      isScrollControlled: true,
      builder: (ctx) {
        final t = Theme.of(ctx).textTheme;
        return SafeArea(
          child: SingleChildScrollView(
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
    final int clipId;
    try {
      clipId = actions.run((r) => r.makeProofClip(c.id, turn));
    } on Object {
      _snack("Couldn't make a Proof clip. The call audio may be gone.");
      return;
    }
    await _cutProofClip(c, clipId, turn.tStartMs, turn.tEndMs, made: true);
  }

  /// Cuts the audio of Proof clip [clipId]. While it runs the clip reads
  /// "Cutting the audio"; if it fails (or the app is closed during it) the
  /// clip says so and offers Retry and Delete. [made] is true for a clip
  /// just made, so the result line also says the call is now pinned.
  Future<void> _cutProofClip(CallRow c, int clipId, int startMs, int endMs, {bool made = false}) async {
    final source = c.audioPath;
    if (source == null) {
      _snack("This call's audio is gone, so the clip can't be cut. Delete it instead.");
      return;
    }
    // Read before any await: this screen may be gone when the cut ends.
    final actions = ref.read(memoryActionsProvider);
    final repo = ref.read(memoryRepoProvider);
    final api = ref.read(platformApiProvider);
    repo.startCuttingProofClip(clipId);
    actions.refresh();
    String? cut;
    try {
      final out = await api.proofClipPath(callId: c.id, clipId: clipId, sourcePath: source);
      cut = await api.cutProofClip(sourcePath: source, startMs: startMs, endMs: endMs, outPath: out);
    } on Object {
      cut = null;
    } finally {
      repo.endCuttingProofClip(clipId);
      actions.refresh();
    }
    if (cut == null) {
      if (mounted) _snack("Couldn't cut the audio for this Proof clip. Tap Retry on the clip, or delete it.");
      return;
    }
    final attached = actions.run((r) => r.setProofClipFile(clipId, cut!, source: source, callId: c.id));
    if (!attached) {
      await AudioVault.device.delete(cut);
      return;
    }
    if (mounted) {
      _snack(made ? 'Proof clip made at ${formatOffset(startMs)}. The call is now pinned.' : 'Proof clip ready.');
    }
  }

  /// Deletes a Proof clip and its file. Unpins the call again if this clip
  /// was what pinned it.
  Future<void> _deleteProofClip(CallRow c, ProofClipRow clip) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete this Proof clip?'),
        content: Text('"${clip.quote}" at ${formatOffset(clip.tStartMs)}. The words stay in the transcript.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: Palette.red500),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final actions = ref.read(memoryActionsProvider);
    final path = actions.run((r) => r.deleteProofClip(clip.id));
    if (path != null) {
      try {
        await AudioVault.device.delete(path);
      } on Object {
        // The row is gone; a stray file is swept with the call's audio.
      }
    }
    if (mounted) _snack('Proof clip deleted.');
  }

  /// "Try again" on a failed call: the summary again from the saved words,
  /// or the audio turned into text again.
  Future<void> _tryAgain(CallRow c) async {
    if (_busy) return;
    final tryAgain = ref.read(recordingPickHooksProvider).tryAgain;
    if (tryAgain == null) {
      _snack("Trying again isn't connected in this build yet.");
      return;
    }
    final actions = ref.read(memoryActionsProvider);
    setState(() => _busy = true);
    try {
      final ok = await actions.runAsync((_) => tryAgain(c.id));
      if (mounted) _snack(ok ? 'Trying again now.' : 'There is nothing left to try again from.');
    } on Object {
      if (mounted) _snack("Couldn't start again. Check your connection, then tap Try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// "No recording": the Call keeps its own capture if it has one, else
  /// only its details. Nothing is attached. The message says what the core
  /// did.
  Future<void> _skipPick(CallRow c) async {
    if (_busy) return;
    final onSkip = ref.read(recordingPickHooksProvider).onSkip;
    final actions = ref.read(memoryActionsProvider);
    final online = ref.read(cloudKeysProvider);
    if (onSkip == null) return;
    setState(() => _busy = true);
    try {
      final result = await actions.runAsync((_) => onSkip(c.id));
      if (mounted) {
        _snack(switch (result) {
          SkipPickResult.usingLiveCapture => online
              ? "Using CallSathi's own recording of this call. It is turned into text next."
              : "Using CallSathi's own recording of this call. This build has no cloud keys, so it is not turned into text yet.",
          SkipPickResult.detailsOnly => 'No recording attached. The call details are kept.',
          SkipPickResult.unchanged => 'This call is no longer waiting for a recording.',
        });
      }
    } on Object {
      if (mounted) _snack("Couldn't save that. Try again.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// "Pick the recording": the core's candidates first, then any audio file.
  Future<void> _pickRecording(CallRow c) async {
    if (_busy) return;
    final hooks = ref.read(recordingPickHooksProvider);
    final api = ref.read(platformApiProvider);
    final actions = ref.read(memoryActionsProvider);
    final online = ref.read(cloudKeysProvider);
    setState(() => _busy = true);
    try {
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
      final attached = await actions.runAsync((_) => onPicked(c.id, chosen!));
      if (!attached) {
        if (mounted) _snack("That recording wasn't attached. It may be another call's. Pick another file.");
        return;
      }
      if (mounted) {
        _snack(
          online
              ? 'Recording attached. It is turned into text next, which can take a few minutes.'
              : 'Recording attached. This build has no cloud keys, so it is not turned into text yet.',
        );
      }
    } on Object {
      if (mounted) _snack("Couldn't attach that recording. Try again, or pick another file.");
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}

/// The transcript line nearest before [seekToMs] (a citation's time), or
/// null when there is no line or the time comes before the first one.
@visibleForTesting
TurnRow? focusTurn(List<TurnRow> turns, int? seekToMs) {
  if (seekToMs == null) return null;
  TurnRow? focus;
  for (final turn in turns) {
    if (turn.tStartMs <= seekToMs + 500) focus = turn;
  }
  return focus;
}

/// The name on a transcript line. An "unknown" line (speakers unsure) is
/// "Speaker 1" or "Speaker 2" by its voice, so the two stay apart. The
/// Other party is named only by a name that may be shown, with "Probably: "
/// on an inferred one.
@visibleForTesting
String speakerLabel(TurnRow turn, PersonRow person, List<TurnRow> turns) {
  switch (turn.speaker) {
    case 'user':
      return 'You';
    case 'other':
      return person.displayName != null && person.name == person.displayName
          ? MemoryRepo.shownName(person)
          : 'Other party';
  }
  final ids = <String>{
    for (final t in turns)
      if (t.speakerId != null) t.speakerId!,
  }.toList()..sort();
  final i = turn.speakerId == null ? -1 : ids.indexOf(turn.speakerId!);
  return i < 0 || ids.length < 2 ? 'Speaker' : 'Speaker ${i + 1}';
}

class _Header extends ConsumerWidget {
  const _Header({required this.call, required this.showTrust, required this.callBack, required this.saveContact});
  final CallRow call;

  /// Not on a Likely scam: a saved number would make its next call look
  /// like a Saved contact. The Trust card's call-back step leads instead.
  final bool saveContact;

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
            if (showTrust) TrustBadge.of(call.trustState, compact: true),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          [
            dir,
            formatWhen(call.startedAt),
            if (call.inProgress)
              'On a call now'
            else if (call.direction != CallDirection.missed)
              formatDuration(call.durationS),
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
            if (!p.isSaved && saveContact)
              OutlinedButton.icon(
                onPressed: () => _saveContact(context, ref, p, call.e164, ref.read(callInquiryProvider(call.id))?.brief),
                icon: const Icon(Icons.person_add_alt, size: 18),
                label: const Text('Save contact'),
              ),
          ],
        ),
      ],
    );
  }

  Future<void> _saveContact(BuildContext context, WidgetRef ref, PersonRow p, String e164, InquiryBrief? inquiry) async {
    // Only a name that may be shown is offered: an unproven guess is not
    // put into Contacts for the User. An inquiry's name was said by the
    // caller in a turn it points to, so it may stand in.
    final shown = p.displayName != null && p.name == p.displayName ? p.displayName! : null;
    final said = inquiry?.callerName?.text;
    final suggested = shown != null
        ? (p.role == null ? shown : '$shown - ${p.role!.split(' (').first}')
        : said == null
        ? ''
        : (inquiry?.company == null ? said : '$said - ${inquiry!.company!.text}');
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
                decoration: InputDecoration(
                  labelText: 'Name',
                  helperText: p.isSample
                      ? 'This is a Sample. Contacts opens with it filled in, and nothing is saved unless you save it there.'
                      : 'Contacts opens with this filled in.',
                  helperMaxLines: 3,
                ),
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
  /// Gives up after 30 minutes, so a listener never outlives the visit to
  /// Contacts if the app is not resumed (split screen, closed from Recents).
  static void _linkWhenBack(PlatformApi api, MemoryActions actions, int personId, String e164) {
    late final AppLifecycleListener listener;
    var done = false;
    void finish() {
      if (done) return;
      done = true;
      listener.dispose();
    }

    final timer = Timer(const Duration(minutes: 30), finish);
    listener = AppLifecycleListener(
      onResume: () async {
        if (done) return;
        timer.cancel();
        finish();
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
    this.onSkip,
    this.onTryAgain,
    this.inProgress = false,
    this.audioOff = false,
    this.noCloudKeys = false,
    this.busy = false,
    this.retry,
    this.onTryNow,
  });
  final IngestState state;

  /// A step failed and waits to run again: the card says so.
  final RetryInfo? retry;

  /// "Try again now" while [retry] waits for its time.
  final VoidCallback? onTryNow;

  /// The pick or the retry is running: its button waits, with a spinner.
  final bool busy;
  final VoidCallback? onPick;

  /// "No recording", next to "Pick the recording".
  final VoidCallback? onSkip;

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
    final waiting = retry;
    final retrying = !inProgress && waiting != null && !waiting.parked && state != IngestState.queuedOffline;
    final title = inProgress
        ? 'On a call now'
        : retrying
        ? 'Trying again'
        : IngestLabel.textFor(state);
    final body = inProgress
        ? 'This page fills in after the call.'
        : retrying
        ? 'It is taking longer than usual. CallSathi tries again on its own at ${formatClock(waiting.nextRunAt)}.'
        : switch (state) {
            IngestState.awaitingRecording => 'Your dialer saves it after the call. It is picked up on its own.',
            IngestState.needsRecordingPick =>
              "CallSathi isn't sure which recording is this call's. Pick the right one, so the wrong file is never attached.",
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
              onTryAgain != null
                  ? "Processing didn't finish. Tap Try again to start it over."
                  : audioOff
                  ? "Processing didn't finish. Call audio is off in Settings, so it is not tried again."
                  : "Processing didn't finish, and there is no audio left to try again.",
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
                child: IngestLabel.mark(state, inProgress: inProgress, color: color),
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
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : onPick,
                    icon: busy ? const _ButtonSpinner() : const Icon(Icons.audio_file_outlined, size: 18),
                    label: const Text('Pick the recording'),
                  ),
                  if (onSkip != null)
                    TextButton(
                      key: const Key('skipPick'),
                      onPressed: busy ? null : onSkip,
                      child: const Text('No recording'),
                    ),
                ],
              ),
            ),
          ],
          if (onTryAgain != null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: OutlinedButton.icon(
                key: const Key('tryAgain'),
                onPressed: busy ? null : onTryAgain,
                icon: busy ? const _ButtonSpinner() : const Icon(Icons.refresh, size: 18),
                label: const Text('Try again'),
              ),
            ),
          ],
          if (retrying && onTryNow != null) ...[
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: OutlinedButton.icon(
                key: const Key('tryNow'),
                onPressed: busy ? null : onTryNow,
                icon: busy ? const _ButtonSpinner() : const Icon(Icons.refresh, size: 18),
                label: const Text('Try again now'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The live text heard during a streamed call, until the batch transcript
/// (with who said what) replaces it. Labelled as live text: it has no
/// speakers and may mishear.
class _LiveText extends StatelessWidget {
  const _LiveText({required this.lines, required this.cleanerComing});
  final List<LiveTextLine> lines;

  /// The batch transcript is still on its way.
  final bool cleanerComing;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return SectionCard(
      key: const Key('liveText'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Eyebrow('Transcript', trailing: Tag('Live text')),
          const SizedBox(height: 6),
          Text(
            cleanerComing
                ? 'Live text. A cleaner version is on its way.'
                : 'Live text, heard during the call. It may have mistakes.',
            style: t.bodySmall,
          ),
          const SizedBox(height: 10),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 44,
                    child: Text(formatOffset(l.startMs), style: CsType.of(context).label),
                  ),
                  Expanded(child: Text(l.text, style: t.bodyMedium)),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// An 18 dp spinner in place of a button's icon while its action runs.
class _ButtonSpinner extends StatelessWidget {
  const _ButtonSpinner();

  @override
  Widget build(BuildContext context) => const BusyMark(semanticsLabel: 'Working');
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
          // Only where the voice check ran: the stamp is the heard audio.
          if (maxVoice != null && VerdictStamp.stamps(c.trustState.level)) ...[
            VerdictStamp(
              level: c.trustState.level,
              seed: c.id,
              callId: c.id,
              levels: c.trustState.meter,
              rigid: maxVoice >= 0.5,
            ),
            const SizedBox(height: 12),
          ],
          // After the call there is nothing to hang up: the call-back step
          // says so, and goes once the User marked the result a mistake.
          TrustPanel(c.trustState, afterCall: !c.inProgress, hideCallBack: c.trustMistake),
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
              'Voice checked in ${voice.length} ${voice.length == 1 ? 'part' : 'parts'} of the call. '
              'Highest AI-voice reading ${maxVoice!.toStringAsFixed(2)} out of 1.',
              style: t.bodySmall,
            ),
            if (c.modelId case final id?) _CheckedBy(id),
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
          // a call that was never checked has nothing to mark. Scam signs
          // found after the call are a result too: the User can clear them.
          if (isVerdict(c.trustLevel) || _scamAfter(c) || c.trustMistake) ...[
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

/// "Checked by VoiceGuard Lite": the model that scored this call's voice,
/// by its readable name (the raw id when the app does not know it). Opens
/// the Voice models screen on that model.
class _CheckedBy extends StatelessWidget {
  const _CheckedBy(this.modelId);
  final String modelId;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return InkWell(
      key: const Key('checkedBy'),
      onTap: () => context.push(Routes.voiceModel(modelId)),
      borderRadius: BorderRadius.circular(Shape.radiusSmall),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: Shape.minTouch),
        child: Row(
          children: [
            const Icon(Icons.graphic_eq, size: 16, color: Palette.grey500),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    const TextSpan(text: 'Checked by '),
                    TextSpan(
                      text: voiceModelName(modelId),
                      style: const TextStyle(color: Palette.paper, fontWeight: FontWeight.w500),
                    ),
                  ],
                ),
                style: t.bodySmall,
              ),
            ),
            const Icon(Icons.chevron_right, size: 18, color: Palette.grey500),
          ],
        ),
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
          _TimeCell(turn == null ? '' : formatOffset(turn.tStartMs), style: mono),
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 8),
            child: Icon(reasonIcon(category), size: 16, color: Palette.red500),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ScamTaxonomy.signText(category) ?? 'Scam sign', style: t.bodyMedium),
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
        'sent' => (text: 'SMS sent to your Emergency contact', icon: 'alert'),
        'failed' => (text: "SMS to your Emergency contact didn't send", icon: 'alert'),
        'requested' => null,
        _ => (text: 'SMS to your Emergency contact: delivery unknown', icon: 'alert'),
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

/// A time at the start of a row ("02:14", "1:02:14"). At least 48 dp wide so
/// rows line up, and wider when large text or an hour-long call needs it,
/// never wrapped or cut.
class _TimeCell extends StatelessWidget {
  const _TimeCell(this.text, {required this.style});
  final String text;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minWidth: 48),
    child: Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Text(text, style: style, maxLines: 1, softWrap: false),
    ),
  );
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({required this.event, required this.offsetMs});
  final TrustEventRow event;

  /// Time into the call, from [timelineOffsetMs].
  final int offsetMs;

  @override
  Widget build(BuildContext context) {
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    final time = _TimeCell(formatOffset(offsetMs), style: mono);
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
          child: Row(children: [time, Flexible(child: TrustBadge(level, compact: true))]),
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
    required this.english,
    required this.translating,
    required this.englishFailed,
    required this.onRetryEnglish,
    required this.focusMs,
    required this.focusKey,
    required this.onTapTurn,
    required this.onLongPressTurn,
    required this.onSwap,
  });
  final CallDetail detail;
  final _TranscriptView view;
  final ValueChanged<_TranscriptView> onView;

  /// The English line of each turn, by idx (empty for a Sample Call).
  final Map<int, String> english;

  /// The English lines are being made: the original shows meanwhile.
  final bool translating;

  /// They could not be made (offline, or the AI failed).
  final bool englishFailed;
  final VoidCallback onRetryEnglish;
  final int? focusMs;
  final GlobalKey focusKey;
  final ValueChanged<TurnRow>? onTapTurn;
  final ValueChanged<TurnRow> onLongPressTurn;
  final VoidCallback onSwap;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final mono = CsType.of(context).mono.copyWith(fontSize: 12, color: Palette.grey500);
    // Below 0.7 the speakers are stored as unknown (SPEC, FINAL_PLAN 4.1).
    final lowConfidence = (detail.call.speakerConfidence ?? 1) < speakerConfidenceThreshold;
    final focus = focusTurn(detail.turns, focusMs);
    final inEnglish = view == _TranscriptView.english;
    // A Sample Call's own English: its Passage rewrites. It is never sent.
    final sampleEnglish = inEnglish && detail.call.isSample && detail.passages.any((p) => p.rewriteEn != null);
    bool holdsFocus(PassageRow p) => focus != null && focus.idx >= p.turnFrom && focus.idx <= p.turnTo;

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
                  segments: const [
                    ButtonSegment(value: _TranscriptView.english, label: Text('English')),
                    ButtonSegment(value: _TranscriptView.original, label: Text('Original')),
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
          if (!sampleEnglish) ...[
            if (inEnglish) ...[
              Text('English, for reading. Quotes always come from the original.', style: t.bodySmall),
              const SizedBox(height: 6),
            ],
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
            if (inEnglish && translating) ...[
              Row(
                children: [
                  const Icon(Icons.translate, size: 14, color: Palette.grey500),
                  const SizedBox(width: 6),
                  Expanded(child: Text('Translating. The original shows until then.', style: t.bodySmall)),
                ],
              ),
              const SizedBox(height: 8),
            ] else if (inEnglish && englishFailed) ...[
              InfoBanner(
                icon: Icons.cloud_off_outlined,
                text: 'English not available right now.',
                action: TextButton(onPressed: onRetryEnglish, child: const Text('Try again')),
              ),
              const SizedBox(height: 8),
            ],
            for (final turn in detail.turns)
              _TurnLine(
                key: identical(turn, focus) ? focusKey : null,
                speaker: speakerLabel(turn, detail.call.person, detail.turns),
                isUser: turn.speaker == 'user',
                time: formatOffset(turn.tStartMs),
                text: inEnglish ? english[turn.idx] ?? turn.text : turn.text,
                focused: identical(turn, focus),
                onTap: onTapTurn == null ? null : () => onTapTurn!(turn),
                onLongPress: () => onLongPressTurn(turn),
              ),
          ] else ...[
            Text('English rewrite of this sample, for reading. Quotes always come from the original.', style: t.bodySmall),
            const SizedBox(height: 10),
            for (final p in detail.passages)
              if (p.rewriteEn != null)
                // The Passage holding a cited turn is the one scrolled to and marked.
                Container(
                  key: holdsFocus(p) ? focusKey : null,
                  margin: const EdgeInsets.only(bottom: 10),
                  decoration: holdsFocus(p)
                      ? const BoxDecoration(
                          border: Border(left: BorderSide(color: Palette.amber500, width: 2)),
                        )
                      : null,
                  padding: const EdgeInsets.only(left: 6),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _TimeCell(formatOffset(p.tStartMs), style: mono),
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
  const _ProofClips({
    required this.detail,
    required this.onTogglePin,
    required this.onRetry,
    required this.onDelete,
    this.onPlay,
  });
  final CallDetail detail;
  final ValueChanged<ProofClipRow> onTogglePin;

  /// Cut the audio again, for a clip whose cut failed.
  final ValueChanged<ProofClipRow> onRetry;
  final ValueChanged<ProofClipRow> onDelete;

  /// Plays the call audio from a clip's start, when the call has audio.
  final ValueChanged<int>? onPlay;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = Theme.of(context).textTheme;
    final canRetry = detail.call.hasAudio;
    return SectionCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Eyebrow('Proof clips'),
          const SizedBox(height: 4),
          Text('A pinned clip is kept past 30 days. Making one pins the call too.', style: t.bodySmall),
          const SizedBox(height: 4),
          for (final clip in detail.proofClips) ...[
            ListTile(
              contentPadding: EdgeInsets.zero,
              onTap: onPlay == null ? null : () => onPlay!(clip.tStartMs),
              leading: Text(formatOffset(clip.tStartMs), style: CsType.of(context).mono),
              title: Text('"${clip.quote}"', style: t.bodyMedium),
              subtitle: clip.cutting
                  ? const Row(
                      children: [
                        BusyMark(size: 12),
                        SizedBox(width: 8),
                        Flexible(child: Text('Cutting the audio')),
                      ],
                    )
                  : clip.failed
                  ? Text(
                      canRetry
                          ? "The audio couldn't be cut, so this clip has no file to share."
                          : "The audio couldn't be cut, and the call audio is gone now.",
                      style: t.bodySmall?.copyWith(color: Palette.paper),
                    )
                  : null,
              trailing: clip.failed
                  ? null
                  : Row(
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
                          icon: const Icon(Icons.share_outlined),
                          onPressed: clip.filePath == null
                              ? null
                              : () async {
                                  final actions = ref.read(memoryActionsProvider);
                                  try {
                                    final name = MemoryRepo.shownName(detail.call.person);
                                    final label = citationLabel(name, detail.call.startedAt, clip.tStartMs);
                                    await ref.read(platformApiProvider).shareFile(
                                      clip.filePath!,
                                      text: '"${clip.quote}" ($label)',
                                      proofClip: true,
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
            // A failed cut: say so where it happened and offer both ways out.
            if (clip.failed)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    if (canRetry)
                      OutlinedButton.icon(
                        key: ValueKey('clipRetry-${clip.id}'),
                        onPressed: () => onRetry(clip),
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('Retry'),
                      ),
                    TextButton.icon(
                      key: ValueKey('clipDelete-${clip.id}'),
                      onPressed: () => onDelete(clip),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Delete'),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _Recap extends ConsumerWidget {
  const _Recap({required this.call});
  final CallRow call;

  static String _normaliseLines(String s) => s.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  Future<void> _edit(BuildContext context, WidgetRef ref) async {
    // Read before the dialog: this widget may be gone when it closes.
    final actions = ref.read(memoryActionsProvider);
    final ctrl = TextEditingController(text: _normaliseLines(call.recapDraft!));
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => DisposeWith(
        controllers: [ctrl],
        child: AlertDialog(
          scrollable: true,
          title: const Text('Edit recap'),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            maxLines: 8,
            minLines: 2,
            keyboardType: TextInputType.multiline,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              helperText: 'Sent as you write it. Nothing is sent until you tap Send.',
              helperMaxLines: 3,
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ListenableBuilder(
              listenable: ctrl,
              builder: (_, _) => CommitBurst(
                child: TextButton(
                  onPressed: ctrl.text.trim().isEmpty ? null : () => Navigator.pop(ctx, _normaliseLines(ctrl.text).trim()),
                  child: const Text('Save'),
                ),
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
    final recap = _normaliseLines(call.recapDraft!);
    final lines = [for (final line in recap.split('\n')) if (line.trim().isNotEmpty) line];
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
                    await Clipboard.setData(ClipboardData(text: recap));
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
          if (lines.length <= 1)
            Text(recap, style: t.bodyLarge)
          else
            for (final (i, line) in lines.indexed)
              Padding(
                padding: EdgeInsets.only(bottom: i == lines.length - 1 ? 0 : 4),
                child: Text(line, style: t.bodyLarge),
              ),
          const SizedBox(height: 4),
          Text('Both sides then have it in writing.', style: t.bodySmall),
          const SizedBox(height: 14),
          PrimaryAction(
            label: 'Send on WhatsApp',
            icon: Icons.send,
            onPressed: () async {
              final ok = await ref.read(platformApiProvider).openWhatsApp(e164: call.e164, text: recap);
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
    final title = role == null || role.isEmpty ? name : Column(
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
    return Semantics(
      button: true,
      hint: 'Opens this Person',
      child: InkWell(
        key: const Key('callPerson'),
        borderRadius: BorderRadius.circular(Shape.radiusSmall),
        onTap: () => context.push(Routes.person(p.id)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: Shape.minTouch),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: title),
              const Icon(Icons.chevron_right, size: 18, color: Palette.grey500),
            ],
          ),
        ),
      ),
    );
  }
}
