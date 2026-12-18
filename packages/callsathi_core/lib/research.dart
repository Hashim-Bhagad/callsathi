/// Research with evidence: the `POST /research/search` contract and the pure
/// checks that turn fetched page lines into a cited price range.
///
/// - `ResearchRequest`: validated public slots and the exact outbound query.
/// - `ResearchSearchResponse` / `ResearchFailure`: the Worker's answers.
/// - `evaluateEvidence`: accepted rows, cited low and high, and a reply draft.
///
/// No network here: the app sends the request and passes the decoded body in.
library;

export 'src/research/evidence.dart';
