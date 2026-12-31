import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../../data/side_question.dart';
import '../../guard/call_audio.dart';
import '../../guard/guard_service.dart';
import '../../platform/platform_api.dart';

/// "Hear both voices without the speaker": the switch, and what is still
/// missing in plain words. A tap on the row turns it on, then does the next
/// step until it is ready.
class CallAudioTile extends ConsumerStatefulWidget {
  const CallAudioTile({super.key});

  @override
  ConsumerState<CallAudioTile> createState() => _CallAudioTileState();
}

class _CallAudioTileState extends ConsumerState<CallAudioTile> with WidgetsBindingObserver {
  CallAudioState? _state;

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

  // The User comes back from the Play Store or from Shizuku.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    final state = await ref.read(platformApiProvider).callAudioState();
    if (mounted) setState(() => _state = state);
  }

  Future<void> _set(bool on) async {
    await ref.read(sharedPrefsProvider).setBool(CallAudio.prefKey, on);
    GuardService.settingsChanged();
    if (mounted) setState(() {});
    await _load();
  }

  Future<void> _askSideAgain() async {
    final actions = ref.read(callerSideActionsProvider), messenger = ScaffoldMessenger.of(context);
    final before = CallAudio.side(ref.read(sharedPrefsProvider));
    Future<void> set(CallerSide side) async {
      await actions.set(side);
      if (mounted) setState(() {});
    }

    await set(CallerSide.auto);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: const Text('CallSathi asks again after your next call.'),
          action: SnackBarAction(label: 'Undo', onPressed: () => set(before)),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final on = ref.watch(sharedPrefsProvider).getBool(CallAudio.prefKey) == true;
    final state = _state;
    final usable = state != null && state != CallAudioState.unsupported;
    final sideKnown = CallAudio.side(ref.watch(sharedPrefsProvider)) != CallerSide.auto;
    const title = 'Hear both voices without the speaker';
    final tile = ListTile(
      key: const Key('callAudioTile'),
      leading: const Icon(Icons.hearing_outlined),
      title: const Text(title),
      subtitle: Text(switch (state) {
        null => 'Checking',
        CallAudioState.unsupported => 'Needs Android 12 or later',
        CallAudioState.ready when on && !sideKnown => 'Ready. After a call, CallSathi asks which voice is yours',
        CallAudioState.ready => 'Ready',
        _ when !on => 'Needs the free Shizuku app',
        CallAudioState.notInstalled => 'Install Shizuku to use this',
        CallAudioState.notRunning => 'Open Shizuku and tap Start',
        CallAudioState.needsPermission => 'Allow CallSathi in Shizuku',
      }),
      trailing: Semantics(
        label: title,
        child: Switch(
          key: const Key('callAudioSwitch'),
          value: on && usable,
          onChanged: usable ? _set : null,
        ),
      ),
      onTap: !usable
          ? null
          : on && state != CallAudioState.ready
          ? () => ref.read(platformApiProvider).requestCallAudio()
          : () => _set(!on),
    );
    if (!on || !usable || !sideKnown) return tile;
    return Column(
      children: [
        tile,
        ListTile(
          key: const Key('callSideTile'),
          leading: const Icon(Icons.record_voice_over_outlined),
          title: const Text('Which voice is yours'),
          subtitle: const Text('CallSathi knows. Tap if it mixes you up with the other person'),
          onTap: _askSideAgain,
        ),
      ],
    );
  }
}
