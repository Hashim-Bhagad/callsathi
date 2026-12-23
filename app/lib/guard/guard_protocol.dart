/// App engine <-> Guard over flutter_foreground_task. Profile and privacy
/// edits carry no User data. The Guard reads the committed values itself.
library;

import 'dart:async';

abstract final class GuardMsg {
  static const type = 'type';
  static const started = 'guardStarted';
  static const stopped = 'guardStopped';
  static const pong = 'pong';
  static const memoryChanged = 'memoryChanged';

  static const ping = 'ping';
  static const appOpened = 'appOpened';
  static const privacyChanged = 'privacyChanged';
  static const settingsChanged = 'settingsChanged';
  static const micStatus = 'micStatus';
  static const overlayStatus = 'overlayStatus';

  /// App open: delete audio past its 30 days. The Guard writes call data.
  static const sweepRetention = 'sweepRetention';

  /// Debug: replay a WAV as if it were a call. `{type: replay, path: <wav>, replayId}`.
  static const replay = 'replay';
  static const replayPath = 'path';

  /// Matches a replay request to its [replayResult]. Optional.
  static const replayId = 'replayId';

  /// Guard -> app, once per replay request:
  /// `{type: replayResult, replayId, outcome: <ReplayOutcome.name>}`.
  static const replayResult = 'replayResult';
  static const replayOutcome = 'outcome';

  /// Debug demo tools, replay sandbox only:
  /// `{type: demo, action: <GuardDemo.name>, replayId}`. The Guard answers
  /// with a [replayResult] carrying the same replayId.
  static const demo = 'demo';
  static const demoAction = 'action';
}

/// What a Debug demo request asks the Guard to do. Each one touches only
/// the replay sandbox, never the User's Memory, and sends nothing out.
enum GuardDemo {
  /// Add a supplier's earlier quotes for the replay number.
  supplier,

  /// Play the scripted lookup lines as a replay.
  scriptLookup,

  /// Play the scripted payment lines as a replay.
  scriptPayment;

  static GuardDemo? parse(Object? name) => values.where((v) => v.name == name).firstOrNull;
}

/// How long Debug waits for the Guard's answer to a replay request.
const replayReplyWait = Duration(seconds: 10);

/// What happened to a Debug replay request.
enum ReplayOutcome {
  /// Playing as a call labelled Replay.
  started,

  /// Call protection is off.
  notRunning,

  /// A call or another replay is running.
  busy,

  /// Not 16 kHz mono PCM16 WAV.
  badFormat,

  /// The file could not be read.
  unreadable,

  /// The Guard could not start it.
  failed,

  /// The Guard did not answer in time.
  noReply;

  /// Only the app diagnoses a stopped service or a timeout.
  static ReplayOutcome fromGuard(Object? outcome) =>
      values.firstWhere((v) => v.name == outcome && v != notRunning && v != noReply, orElse: () => failed);
}

/// Subscribe before sending so even an immediate refusal reaches Debug.
/// A late answer to an earlier request must never confirm a newer replay.
Future<ReplayOutcome> requestReplay(
  String path, {
  required Stream<Map<String, Object?>> messages,
  required void Function(Map<String, Object?>) send,
  Duration timeout = replayReplyWait,
}) => _request({GuardMsg.type: GuardMsg.replay, GuardMsg.replayPath: path}, messages: messages, send: send, timeout: timeout);

/// The same request and answer for a Debug demo tool.
Future<ReplayOutcome> requestDemo(
  GuardDemo action, {
  required Stream<Map<String, Object?>> messages,
  required void Function(Map<String, Object?>) send,
  Duration timeout = replayReplyWait,
}) => _request({GuardMsg.type: GuardMsg.demo, GuardMsg.demoAction: action.name}, messages: messages, send: send, timeout: timeout);

Future<ReplayOutcome> _request(
  Map<String, Object?> request, {
  required Stream<Map<String, Object?>> messages,
  required void Function(Map<String, Object?>) send,
  required Duration timeout,
}) async {
  final id = DateTime.now().microsecondsSinceEpoch.toString();
  final answer = Completer<ReplayOutcome>();
  final sub = messages.listen((m) {
    if (m[GuardMsg.type] == GuardMsg.replayResult && m[GuardMsg.replayId] == id && !answer.isCompleted) {
      answer.complete(ReplayOutcome.fromGuard(m[GuardMsg.replayOutcome]));
    }
  });
  try {
    send({...request, GuardMsg.replayId: id});
    return await answer.future.timeout(timeout, onTimeout: () => ReplayOutcome.noReply);
  } finally {
    await sub.cancel();
  }
}
