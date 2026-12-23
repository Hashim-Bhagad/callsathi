/// Ports: every platform and network dependency enters the core through one
/// of these interfaces (SPEC "Testing Decisions"). The Flutter app implements
/// them with plugins; tests implement them with deterministic fakes.
///
/// Frozen contract: add members only with a default, never change a signature
/// without updating every adapter in `app/lib/platform/`.
library;

import 'dart:async';
import 'dart:typed_data';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../dto/live.dart';

// ---------------------------------------------------------------------------
// Time and logging
// ---------------------------------------------------------------------------

abstract interface class Clock {
  int nowMs();
}

class SystemClock implements Clock {
  const SystemClock();
  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch;
}

/// A settable clock for tests and replays.
class FakeClock implements Clock {
  FakeClock([this._now = 1765000000000]);
  int _now;
  @override
  int nowMs() => _now;
  void advance(Duration d) => _now += d.inMilliseconds;
  set now(int ms) => _now = ms;
}

enum LogLevel { debug, info, warn, error }

abstract interface class Log {
  /// Never log transcript text, quotes, OTP codes or phone numbers at info or
  /// above: logcat is readable over adb.
  void log(String tag, LogLevel level, String message);
}

class PrintLog implements Log {
  const PrintLog();
  @override
  void log(String tag, LogLevel level, String message) {
    // ignore: avoid_print
    print('[$tag] ${level.name}: $message');
  }
}

class NullLog implements Log {
  const NullLog();
  @override
  void log(String tag, LogLevel level, String message) {}
}

// ---------------------------------------------------------------------------
// Cloud APIs (text only; audio goes to speech-to-text only, see ADR-0003)
// ---------------------------------------------------------------------------

class ApiTimeout implements Exception {
  ApiTimeout(this.what);
  final String what;
  @override
  String toString() => 'ApiTimeout($what)';
}

class ApiError implements Exception {
  ApiError(this.status, this.message, {this.retryable = false});
  final int status;
  final String message;
  final bool retryable;
  @override
  String toString() => 'ApiError($status, $message)';
}

/// One tool call from an assistant message (OpenAI-compatible).
class ToolCall {
  const ToolCall({required this.id, required this.name, required this.argumentsJson});
  final String id;
  final String name;

  /// The raw JSON string the model produced. Parse it defensively: a model can
  /// emit invalid JSON, which is reported back to it as a tool error.
  final String argumentsJson;
}

/// The result of one chat-completions call.
class ChatResult {
  const ChatResult({required this.message, required this.toolCalls, this.content, this.finishReason, this.usage});

  /// The assistant message in OpenAI format, built by the adapter from the
  /// response: role, content, tool_calls (with their ids and argument strings)
  /// and the model's reasoning fields (`reasoning_content`), which some models
  /// need sent back. Other provider fields may be dropped. The agent appends
  /// THIS map to history unchanged (SPEC "History rule"); callers never
  /// rebuild it from [content] / [toolCalls].
  final Map<String, dynamic> message;
  final String? content;
  final List<ToolCall> toolCalls;
  final String? finishReason;
  final Map<String, dynamic>? usage;
}

/// The one language-model port (ADR-0009). The adapter speaks the
/// OpenAI-compatible chat-completions API at Fireworks AI; a Gemini adapter
/// is the fallback behind the same port. Text only, never audio.
abstract interface class LlmClient {
  /// POST /chat/completions.
  ///
  /// - [messages]: OpenAI-format messages (system, user, assistant, tool).
  /// - [tools]: `[{type: 'function', function: {name, description, parameters}}]`.
  /// - [jsonSchema]: when set, asks for structured output via
  ///   `response_format: {type: 'json_schema', json_schema: {name: schemaName, schema, strict: true}}`.
  /// - [reasoningEffort]: 'low' / 'none' where the model supports it [verify per model].
  ///
  /// Throws [ApiTimeout] or [ApiError].
  Future<ChatResult> chat({
    required String model,
    required List<Map<String, dynamic>> messages,
    List<Map<String, dynamic>>? tools,
    Map<String, dynamic>? jsonSchema,
    String schemaName = 'output',
    double temperature = 0.2,
    int? maxTokens,
    String? reasoningEffort,
    Duration? timeout,
  });
}

/// Embeddings (Qwen3 Embedding 8B on Fireworks, 768-d). Vectors are
/// L2-normalised by the implementation, so cosine similarity is a dot product.
/// Vectors from different [modelId]s must never share a table.
abstract interface class EmbeddingApi {
  /// e.g. `qwen3-embedding-8b@768`; recorded in `proc_version`.
  String get modelId;
  int get dimensions;

  /// One /embeddings request with an array input. Documents are plain text;
  /// queries carry the Qwen3 instruction (see `EmbedText.query`).
  Future<List<Float32List>> embed(List<String> texts, {Duration? timeout});
}

/// Sarvam realtime speech-to-text (saaras:v4, codemix, linear16 16 kHz). No
/// speaker labels. Only used for Unsaved people, pitch mode, or the User's
/// "Check what they're saying" tap.
abstract interface class RealtimeTranscriber {
  /// Partial and final segments.
  Stream<TranscriptEvent> get events;

  /// true while the socket is open; false while reconnecting or offline.
  Stream<bool> get connected;

  Future<void> start({required String languageCode, required List<String> keyterms});

  /// PCM16 little-endian mono 16 kHz. Implementations batch to ~100 ms frames.
  void addPcm(Uint8List pcm16le);

  /// Sends `{"event":"end"}` and closes.
  Future<void> stop();
}

// ---------------------------------------------------------------------------
// On-phone model
// ---------------------------------------------------------------------------

/// VoiceGuard: `waveform float32[1,64600]` -> `spoof_logit`. Loaded only from
/// ringing until 30 s after the call.
abstract interface class VoiceGuardEngine {
  /// e.g. `xlsr-aasist-indic-v0.1-int8` or `aasist-l-indic-v0.1`.
  String get modelId;

  /// SHA-256 of the model file (On-phone AI screen).
  String? get modelSha256;

  /// `CPU`, `QNN_HTP`, ... Whatever the runtime actually assigned.
  String get executionProvider;

  bool get isLoaded;

  /// AASIST-L's `ai` state never counts toward Likely scam.
  bool get isWeakFallback;

  Future<void> load();

  /// [window] is exactly 64,600 pre-processed samples. Returns the raw spoof logit.
  Future<double> infer(Float32List window);

  Future<void> unload();
}

// ---------------------------------------------------------------------------
// Telephony, SMS, contacts, call log, recordings
// ---------------------------------------------------------------------------

enum SmsSendResult { sent, failed, unknown }

abstract interface class SmsGateway {
  /// Emergency-contact alert only. An `unknown` result is logged
  /// "Delivery unknown" and never resent automatically.
  Future<SmsSendResult> send(String toE164, String body);
}

class SavedContactInfo {
  const SavedContactInfo({
    required this.lookupKey,
    required this.displayName,
    required this.numbersE164,
    this.starred = false,
  });
  final String lookupKey;
  final String displayName;
  final List<String> numbersE164;
  final bool starred;
}

abstract interface class ContactsSource {
  Future<SavedContactInfo?> lookupByNumber(String e164);
  Future<List<SavedContactInfo>> all();
}

class CallLogEntry {
  const CallLogEntry({
    required this.e164,
    required this.direction,
    required this.startedAtMs,
    required this.durationS,
    this.cachedName,
  });
  final String e164;
  final CallDirection direction;
  final int startedAtMs;
  final int durationS;
  final String? cachedName;

  /// Unique key so a Call is never ingested twice (`call.source_key`).
  String get sourceKey => 'log:$e164:$startedAtMs';
}

abstract interface class CallLogSource {
  /// Entries strictly newer than [watermarkMs], oldest first.
  Future<List<CallLogEntry>> entriesSince(int watermarkMs);
}

/// One audio file from MediaStore (or the SAF folder the User picked).
class RecordingCandidate {
  const RecordingCandidate({
    required this.uri,
    required this.displayName,
    required this.durationMs,
    required this.sizeBytes,
    required this.createdAtMs,
  });
  final String uri;
  final String displayName;
  final int durationMs;
  final int sizeBytes;
  final int createdAtMs;
}

abstract interface class RecordingSource {
  /// Audio files created in [fromMs, toMs].
  Future<List<RecordingCandidate>> query({required int fromMs, required int toMs});

  /// Re-reads one candidate (for the size-stable-across-two-polls check).
  Future<RecordingCandidate?> refresh(String uri);

  /// Copies the file into app-private storage and returns the new path.
  Future<String> copyToPrivate(String uri, {required String fileName});
}

// ---------------------------------------------------------------------------
// Keys
// ---------------------------------------------------------------------------

/// Backed by Android Keystore (flutter_secure_storage) on the phone.
abstract interface class SecretStore {
  /// 32 random bytes for the SQLite3MultipleCiphers key. Created on first use.
  Future<Uint8List> databaseKey();

  /// 32 random bytes keying HMAC-SHA256(e164) for Private people.
  Future<Uint8List> privateNumberKey();
}

// ---------------------------------------------------------------------------
// UI surfaces driven by the brain
// ---------------------------------------------------------------------------

/// Brain -> overlay engine. Implementations throttle to 5 Hz or less.
abstract interface class OverlaySink {
  Future<void> show(LiveCallView view);
  Future<void> update(LiveCallView view);
  Future<void> dismiss();

  /// Full screen "Do not read this code out. Banks never ask for it."
  /// The code itself is never passed here.
  Future<void> showOtpShield();
}

class NotificationSpec {
  const NotificationSpec({required this.id, required this.title, required this.body, this.deepLink});
  final int id;
  final String title;
  final String body;

  /// go_router location, e.g. `/calls/42`.
  final String? deepLink;
}

abstract interface class Notifier {
  Future<void> show(NotificationSpec spec);
}

abstract interface class Connectivity {
  bool get isOnline;
  Stream<bool> get changes;
}

/// Refreshes the home-screen widget after each ingest and at midnight.
abstract interface class WidgetRefresher {
  Future<void> refresh({required int youOwe, required int owedToYou, required List<String> nextThree});
}
