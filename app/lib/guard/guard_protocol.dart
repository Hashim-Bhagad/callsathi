/// App engine <-> Guard over flutter_foreground_task. Profile and privacy
/// edits carry no User data. The Guard reads the committed values itself.
library;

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

  /// Debug: replay a WAV as if it were a call. `{type: replay, path: <wav>}`.
  static const replay = 'replay';
  static const replayPath = 'path';
}
