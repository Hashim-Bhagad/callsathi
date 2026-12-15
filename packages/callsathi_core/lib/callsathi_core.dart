/// CallSathi's pure Dart core.
///
/// - contracts: DTOs, ports, the Memory schema, the VectorIndex port, Fireworks over REST.
/// - `trust.dart`: VoiceGuard windows, voice state, lexicon, fusion, liveness,
///   OTP shield, Emergency-contact alert.
/// - `memory.dart`: repositories, ingestion, Person merge, deletion, retention.
/// - `ask.dart`: hybrid retrieval and the Ask agent.
/// - `brain.dart`: the call session that ties them together.
library;

export 'src/dto/dtos.dart';
export 'src/dto/enums.dart';
export 'src/dto/live.dart';
export 'src/llm/fireworks.dart';
export 'src/memory/database.dart';
export 'src/memory/schema.dart';
export 'src/memory/vector_index.dart';
export 'src/ports/ports.dart';
