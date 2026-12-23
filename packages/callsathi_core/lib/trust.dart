/// The Trust check: VoiceGuard windows and voice state, the scam lexicon and
/// tier-2 confirmation, fusion, the liveness challenge, the OTP shield,
/// detail chips, the Emergency-contact alert, the Sarvam realtime client and
/// the per-call [TrustSession] that composes them.
///
/// Test fakes: `package:callsathi_core/src/testing/trust_fakes.dart`.
library;

export 'src/trust/audio.dart';
// The threshold fit's CSV reader, so the app can test its export against it.
export 'src/trust/calibration.dart' show CalCall, CalWindow, WindowKind, parseTrustCsv;
export 'src/trust/chips.dart';
export 'src/trust/confirm.dart';
export 'src/trust/emergency.dart';
export 'src/trust/fusion.dart';
export 'src/trust/lexicon.dart';
export 'src/trust/liveness.dart';
export 'src/trust/otp_shield.dart';
export 'src/trust/policy.dart';
export 'src/trust/sarvam_realtime.dart';
export 'src/trust/scenario.dart';
export 'src/trust/session.dart';
export 'src/trust/voice_state.dart';
export 'src/trust/voiceguard_runner.dart';
