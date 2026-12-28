/// Every live side effect requires a current, identified, non-Private session,
/// and every persistent asynchronous result requires a surviving Call with
/// the expected identity and revision.
library;

export 'src/brain/brain.dart' show CallBrain;
export 'src/brain/assist.dart'
    show AssistAnswer, AssistLookup, AssistSource, LiveAssist, LiveAssistKind, QuoteChangeKind, ResearchDraft,
        ResearchField, ResearchInitiator, ResearchKind, ResearchSuggestion, detectResearch, gradesConflict, gradesIn, isAssistQuestion,
        liveUnit, quoteChange, safeResearchField;
export 'src/brain/changed_terms.dart' show ChangedKind, ChangedTerm, ChangedTerms;
export 'src/brain/session.dart' show BrainPhase;
export 'src/brain/live_sides.dart' show LiveSides, LiveSpeaker;
export 'src/brain/tips.dart' show InCallTips, promisedDay;
export 'src/brain/capture_files.dart' show IoCaptureFiles;
export 'src/ingest/live_draft.dart' show LiveDraftSummarizer;
export 'src/brain/ports.dart';
export 'src/brain/replay.dart' show ReplaySandbox, ReplaySmsGateway, replayPcm;
export 'src/brain/replay_demo.dart'
    show ReplayDemoQuote, replayCallerE164, replayDemoQuotes, replayDemoSourcePrefix, seedReplaySupplierHistory;
export 'src/trust/otp_shield.dart' show SmsSignal;
