import 'package:callsathi_core/memory.dart' show SideQuestion, SideQuestions;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../guard/call_audio.dart' show CallAudio, CallerSide;
import 'live_help.dart' show liveHelpChangedProvider;
import 'providers.dart';

/// The "Did you say this?" line of a real Call, while the app does not know
/// which side of this phone's call audio is the User.
final sideQuestionProvider = Provider.family<SideQuestion?, int>((ref, callId) {
  ref.watch(memoryRevisionProvider);
  if (CallAudio.side(ref.watch(sharedPrefsProvider)) != CallerSide.auto) return null;
  return ref.watch(realMemoryRepoProvider).sideQuestions.forCall(callId);
});

final callerSideActionsProvider = Provider<CallerSideActions>(CallerSideActions.new);

class CallerSideActions {
  CallerSideActions(this._ref);
  final Ref _ref;

  SideQuestions get _questions => _ref.read(realMemoryRepoProvider).sideQuestions;

  /// Stores the side for this phone and names the speakers of the calls that
  /// waited for it. Returns the undo.
  Future<Future<void> Function()> answer(SideQuestion q, {required bool saidByUser}) async {
    final before = CallAudio.side(_ref.read(sharedPrefsProvider));
    final answer = _questions.answer(q, saidByUser: saidByUser);
    await set(answer.otherIsFirst ? CallerSide.left : CallerSide.right);
    return () {
      _questions.undo(answer);
      return set(before);
    };
  }

  Future<void> skip(int callId) async {
    _questions.skip(callId);
    _done();
  }

  /// [CallerSide.auto]: ask again after the next call.
  Future<void> set(CallerSide side) async {
    await CallAudio.setSide(_ref.read(sharedPrefsProvider), side);
    _done();
  }

  void _done() {
    _ref.read(memoryRevisionProvider.notifier).bump();
    _ref.read(liveHelpChangedProvider)();
  }
}
