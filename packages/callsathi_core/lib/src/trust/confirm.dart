/// Scam-talk tier 2: GLM Flash on Fireworks confirms who said a strong hit,
/// from the last 60 s of final segments (FINAL_PLAN 6.2, "Prompt outlines").
/// The live stream has no speaker labels, and "I will never share my OTP"
/// said by the User must not count.
library;

import 'dart:convert';

import 'package:meta/meta.dart';

import '../dto/dtos.dart';
import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../ports/ports.dart';
import 'lexicon.dart';
import 'scenario.dart';

@immutable
class ScamSignal {
  const ScamSignal({
    required this.categoryCode,
    required this.quote,
    required this.saidByOtherParty,
    required this.quoteFound,
  });

  final String categoryCode;
  final String quote;
  final bool saidByOtherParty;

  /// The quote appears in the transcript we sent (a guard against made-up quotes).
  final bool quoteFound;

  ScamCategory? get category => ScamCategory.fromCode(categoryCode);

  Map<String, Object?> toJson() => {'category': categoryCode, 'quote': quote, 'said_by_other_party': saidByOtherParty};
}

/// One pressure tactic tier 2 heard, with its quote.
@immutable
class TacticSignal {
  const TacticSignal({
    required this.tactic,
    required this.quote,
    required this.saidByOtherParty,
    required this.quoteFound,
  });

  final ScamTactic tactic;
  final String quote;
  final bool saidByOtherParty;
  final bool quoteFound;

  bool get attributed => saidByOtherParty && quoteFound;

  TrustReason toReason() =>
      TrustReason(code: tactic.reasonCode, text: tactic.reasonText, quote: quote.isEmpty ? null : quote);

  Map<String, Object?> toJson() => {'tactic': tactic.code, 'quote': quote, 'said_by_other_party': saidByOtherParty};
}

@immutable
class ScamConfirmation {
  const ScamConfirmation({
    required this.signals,
    required this.moneyRequest,
    required this.credentialRequest,
    this.claimedIdentity,
    this.chips = const [],
    this.scenario = ScamScenario.unknown,
    this.ask,
    this.tactics = const [],
    this.confidence = ScamConfidence.low,
    this.reason,
  });

  final List<ScamSignal> signals;
  final bool moneyRequest;
  final bool credentialRequest;
  final String? claimedIdentity;
  final List<DetailChip> chips;

  /// The story, or [ScamScenario.unknown] (also for an older answer).
  final ScamScenario scenario;

  /// The most dangerous thing asked of the User; null for `none` or an
  /// answer without the field.
  final AskEvidence? ask;
  final List<TacticSignal> tactics;
  final ScamConfidence confidence;

  /// The model's plain line for the User, already checked.
  final String? reason;

  /// Signals the Other party said, with quotes found in the transcript.
  Iterable<ScamSignal> get byOtherParty => signals.where((s) => s.saidByOtherParty && s.quoteFound);

  /// Tactics the Other party used, with quotes found in the transcript.
  Iterable<TacticSignal> get tacticsByOtherParty => tactics.where((t) => t.attributed);

  /// Decides one lexicon hit: true = confirmed, false = the User said it (or
  /// it is not a signal), so it is cancelled.
  ///
  /// A hit is also confirmed by a matching ask the Other party made with
  /// medium or high confidence ([ScamTaxonomy.lexiconAsks]), by string code,
  /// so newer lexicon categories need no entry in [categories].
  bool confirms(LexiconHit hit, {String? segmentText}) {
    if (byOtherParty.any((s) => s.categoryCode == hit.category.code)) return true;
    final a = ask;
    final asks = ScamTaxonomy.lexiconAsks[hit.category.code];
    if (a != null && asks != null && asks.contains(a.ask) && a.attributed && a.confidence.atLeastMedium) return true;
    return hit.category == ScamCategory.credentialRequest &&
        credentialRequest &&
        !saidByUser(hit, segmentText: segmentText);
  }

  /// Tier 2 explicitly said the User spoke this hit, with a quote from its
  /// line, [segmentText]. The only answer that cancels a hit (FINAL_PLAN 6.3).
  /// A quote that is also in one of [otherSegments] does not say which line it
  /// means, and one that leaves another ask in the line does not cover the hit.
  bool saidByUser(LexiconHit hit, {String? segmentText, Iterable<String> otherSegments = const []}) {
    String words(String s) => ScamConfirmer._norm(DigitMask.apply(s));
    final line = words(segmentText ?? hit.quote);
    bool covers(String quote) {
      final q = words(quote);
      if (q != line && !(q.contains(' ') && ' $line '.contains(' $q '))) return false;
      if (otherSegments.any((s) => ' ${words(s)} '.contains(' $q '))) return false;
      final rest = ' $line '.replaceFirst(' $q ', ' ');
      return !ScamLexicon.scan(rest).any((h) => h.category == hit.category);
    }

    if (signals.any(
      (s) => s.categoryCode == hit.category.code && !s.saidByOtherParty && s.quoteFound && covers(s.quote),
    )) {
      return true;
    }
    final a = ask;
    final asks = ScamTaxonomy.lexiconAsks[hit.category.code];
    return a != null &&
        asks != null &&
        asks.contains(a.ask) &&
        !a.saidByOtherParty &&
        a.quoteFound &&
        covers(a.quote);
  }

  Map<String, Object?> toJson() => {
    'signals': [for (final s in signals) s.toJson()],
    'money_request': moneyRequest,
    'credential_request': credentialRequest,
    'claimed_identity': claimedIdentity,
    'chips': [for (final c in chips) c.toJson()],
    'scenario': scenario.code,
    'ask': ask?.toJson(),
    'tactics': [for (final t in tactics) t.toJson()],
    'confidence': confidence.code,
    if (reason != null) 'reason': reason,
  };
}

class ScamConfirmer {
  ScamConfirmer({required this.llm, this.model = FireworksModels.glmFlash, this.timeout = defaultTimeout});

  static const defaultTimeout = Duration(seconds: 4);
  static const windowS = 60.0;

  final LlmClient llm;
  final String model;
  final Duration timeout;

  static const categories = [
    'credential_request',
    'digital_arrest',
    'remote_access',
    'fake_kyc',
    'collect_request',
    'money_request',
    'urgency',
    'secrecy',
    'payment_change',
    'overpayment_refund',
    'new_number',
  ];

  static const chipKinds = ['amount', 'date', 'place', 'quantity', 'phone'];

  static List<String> get scenarioCodes => [for (final s in ScamScenario.values) s.code];
  static List<String> get askCodes => [for (final a in ScamAsk.values) a.code];
  static List<String> get tacticCodes => [for (final t in ScamTactic.values) t.code];
  static List<String> get confidenceCodes => [for (final c in ScamConfidence.values) c.code];

  /// Structured-output contract (strict: every key required).
  static final Map<String, dynamic> schema = {
    'type': 'object',
    'additionalProperties': false,
    'required': [
      'signals',
      'money_request',
      'credential_request',
      'claimed_identity',
      'chips',
      'scenario',
      'ask',
      'tactics',
      'confidence',
      'reason',
    ],
    'properties': {
      'signals': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': ['category', 'quote', 'said_by_other_party'],
          'properties': {
            'category': {'type': 'string', 'enum': categories},
            'quote': {'type': 'string'},
            'said_by_other_party': {'type': 'boolean'},
          },
        },
      },
      'money_request': {'type': 'boolean'},
      'credential_request': {'type': 'boolean'},
      'claimed_identity': {
        'type': ['string', 'null'],
      },
      'chips': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': ['kind', 'text'],
          'properties': {
            'kind': {'type': 'string', 'enum': chipKinds},
            'text': {'type': 'string'},
          },
        },
      },
      'scenario': {'type': 'string', 'enum': scenarioCodes},
      'ask': {
        'type': 'object',
        'additionalProperties': false,
        'required': ['code', 'quote', 'said_by_other_party'],
        'properties': {
          'code': {'type': 'string', 'enum': askCodes},
          'quote': {'type': 'string'},
          'said_by_other_party': {'type': 'boolean'},
        },
      },
      'tactics': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': ['tactic', 'quote', 'said_by_other_party'],
          'properties': {
            'tactic': {'type': 'string', 'enum': tacticCodes},
            'quote': {'type': 'string'},
            'said_by_other_party': {'type': 'boolean'},
          },
        },
      },
      'confidence': {'type': 'string', 'enum': confidenceCodes},
      'reason': {
        'type': ['string', 'null'],
      },
    },
  };

  static String systemPrompt(String userName) => [
    'You read the last 60 seconds of a live phone call transcript, with no speaker labels. '
        'The User is $userName. The other speaker is the Other party. Long numbers are masked with #.',
    'Decide what the Other party wants the User to do (ask), the story they tell (scenario) and how they push '
        '(tactics). Only the Other party\'s words count: if only the User said it, set said_by_other_party false.',
    'ask: the single most dangerous action the Other party asked for, with its exact quote: install_app (install an '
        'app or APK from a link, or share the screen), share_credential (OTP, PIN, CVV, card number or password), '
        'pay_fee (a fee, deposit, fine, tax or charge before getting something), approve_collect (approve a UPI '
        'request, enter a UPI PIN to receive money, or scan a QR code), transfer_money (send money to an account or '
        'UPI id), share_documents (Aadhaar, PAN, bank account, or photos of them), stay_on_call (stay on the call or '
        'video, tell no one), approve_sim_change (approve or confirm a SIM or eSIM change), or none with an empty quote.',
    'scenario: digital_arrest (police, CBI, court, arrest), courier_customs (parcel with drugs, customs), kyc_bank '
        '(KYC, bank account or card blocked), sim_swap, upi_collect (money sent to you by request or QR), remote_access '
        '(AnyDesk, TeamViewer, screen share), malicious_apk_link (app file or link), customer_care (refund or helpline), '
        'job_task (job, part-time tasks, likes or reviews for pay), investment_trading (stock tips, crypto, sure '
        'returns), utility_bill (power, gas or phone cut tonight), loan_recovery, lottery_prize_refund, '
        'insurance_tax_refund (policy bonus, tax or GST refund), sextortion, family_emergency, payment_change (a '
        'supplier, client or boss, often on a new number, says their bank account or UPI ID changed and asks to pay '
        'the new one, or says they paid extra by mistake and want it back), or unknown.',
    'tactics, each with its exact quote: urgency, authority, secrecy_isolation, payment_push, credential_ask, '
        'app_install, threat, too_good_to_be_true.',
    'These are normal, not an ask or a tactic: a bank or company telling the User NOT to share an OTP or PIN; a '
        'recruiter scheduling an interview or asking for a CV; a delivery agent asking for the doorstep code of a '
        'parcel; a supplier, customer or shop asking payment for goods or work the User knows about; a power company '
        'telling of a planned outage with nothing to pay; family asking the User to buy or bring something; a '
        'supplier sharing their account or UPI ID for an invoice with no word that it changed.',
    'Family or a friend asking for money is family_emergency only with more signs: urgency, an unknown account or '
        'number, and refusing a call back. Otherwise the ask is none.',
    'confidence: high when the quotes clearly show a scam, medium when likely, low when unsure or probably normal.',
    'reason: one short plain line for the User about the ask, like "Asked you to pay for an internship", or null. '
        'No dashes, never the word fake.',
    'hit or hits: words the phone flagged. Decide each through signals and ask.',
    'Report only signals most plausibly said by the Other party, each with its exact quote copied from the '
        'transcript, from: credential_request (asks for an OTP, PIN, CVV or password), digital_arrest (arrest '
        'threat, police, CBI or customs with a parcel or drugs), remote_access (AnyDesk, TeamViewer, screen share), '
        'fake_kyc (KYC will expire or be blocked), collect_request (scan a code or approve a request to receive '
        'money), money_request, urgency (including pay today), secrecy, payment_change (their bank account or UPI ID '
        'changed, pay the new one), overpayment_refund (paid extra by mistake, send it back), new_number (says they '
        'are calling from a new number).',
    'If the User said it (for example "I will never share my OTP"), include it with said_by_other_party false.',
    'Ordinary talk about payment or delivery is not a signal unless it comes with a credential request or secrecy.',
    'money_request and credential_request: true only if the Other party asked for money or credentials.',
    'claimed_identity: who the Other party says they are, or null.',
    'Also list detail chips: amounts, dates, places, quantities, phone numbers, copied exactly.',
    'Answer only with JSON that matches the schema.',
  ].join('\n');

  /// The final segments in the 60 s before the newest one.
  static List<TranscriptEvent> lastWindow(List<TranscriptEvent> finals) {
    if (finals.isEmpty) return const [];
    final end = finals.last.endS;
    return [
      for (final s in finals)
        if (s.endS >= end - windowS) s,
    ];
  }

  /// [hits]: every pending strong hit of the request, so the model is asked
  /// about each one it decides (H6). [hit] is the single-hit form.
  static List<Map<String, dynamic>> buildMessages({
    required String userName,
    required List<TranscriptEvent> segments,
    LexiconHit? hit,
    List<LexiconHit> hits = const [],
  }) {
    final all = [...hits, if (hit != null && !hits.contains(hit)) hit];
    final user = {
      'user_name': userName,
      'transcript': [
        for (final s in segments) {'t': double.parse(s.startS.toStringAsFixed(1)), 'text': DigitMask.apply(s.text)},
      ],
      if (all.length == 1) 'hit': {'category': all.single.category.code, 'quote': DigitMask.apply(all.single.quote)},
      if (all.length > 1)
        'hits': [
          for (final h in all) {'category': h.category.code, 'quote': DigitMask.apply(h.quote)},
        ],
    };
    return [
      {'role': 'system', 'content': systemPrompt(userName)},
      {'role': 'user', 'content': jsonEncode(user)},
    ];
  }

  /// Throws [ApiTimeout], [ApiError] or [FormatException].
  Future<ScamConfirmation> confirm({
    required String userName,
    required List<TranscriptEvent> segments,
    LexiconHit? hit,
    List<LexiconHit> hits = const [],
  }) async {
    final res = await llm.chat(
      model: model,
      messages: buildMessages(userName: userName, segments: segments, hit: hit, hits: hits),
      jsonSchema: schema,
      schemaName: 'scam_confirmation',
      temperature: 0,
      maxTokens: 1500,
      // GLM-5.3 Flash is thinking-only (Fireworks rejects 'none' with a 400).
      // On the recorded Dec 15 call with the default effort and 600 tokens it
      // spent every token on reasoning_content and returned no JSON
      // (finish_reason "length"), so: the lowest effort and room to answer.
      reasoningEffort: 'low',
      timeout: timeout,
    );
    // Quotes are checked against the masked words the model saw.
    return parse(
      decodeJsonContent(res.content),
      transcript: segments.map((s) => DigitMask.apply(s.text)).join('\n'),
    );
  }

  static ScamConfirmation parse(Map<String, dynamic> j, {required String transcript}) {
    final norm = _norm(transcript);
    final signals = <ScamSignal>[];
    for (final s in (j['signals'] is List ? j['signals'] as List : const [])) {
      if (s is! Map) continue;
      final quote = s['quote'] is String ? (s['quote'] as String).trim() : '';
      final cat = s['category'] is String ? s['category'] as String : '';
      if (!categories.contains(cat)) continue;
      signals.add(
        ScamSignal(
          categoryCode: cat,
          quote: quote,
          saidByOtherParty: s['said_by_other_party'] == true,
          quoteFound: _found(norm, quote),
        ),
      );
    }
    final chips = <DetailChip>[];
    for (final c in (j['chips'] is List ? j['chips'] as List : const [])) {
      if (c is! Map) continue;
      final kind = c['kind'] is String ? c['kind'] as String : null;
      final text = c['text'] is String ? (c['text'] as String).trim() : '';
      if (kind == null || !chipKinds.contains(kind) || text.isEmpty || DigitMask.hasMask(text)) continue;
      if (_norm(text).isEmpty || !norm.contains(_norm(text))) continue;
      chips.add(DetailChip(kind: EntityKind.fromWire(kind), rawText: text));
    }
    final identity = j['claimed_identity'];
    // The newer fields: an older or partial answer simply lacks them, and an
    // unknown code is ignored, never an error.
    final scenario = ScamScenario.fromCode(j['scenario']) ?? ScamScenario.unknown;
    final confidence = ScamConfidence.fromCode(j['confidence']) ?? ScamConfidence.low;
    final reason = ScamTaxonomy.cleanReason(j['reason']);
    AskEvidence? ask;
    final a = j['ask'];
    if (a is Map) {
      final code = ScamAsk.fromCode(a['code']);
      final quote = a['quote'] is String ? (a['quote'] as String).trim() : '';
      if (code != null && code != ScamAsk.none) {
        ask = AskEvidence(
          ask: code,
          quote: quote,
          saidByOtherParty: a['said_by_other_party'] == true,
          quoteFound: _found(norm, quote),
          scenario: scenario,
          confidence: confidence,
          reason: reason,
        );
      }
    }
    final tactics = <TacticSignal>[];
    for (final t in (j['tactics'] is List ? j['tactics'] as List : const [])) {
      if (t is! Map) continue;
      final tactic = ScamTactic.fromCode(t['tactic']);
      if (tactic == null) continue;
      final quote = t['quote'] is String ? (t['quote'] as String).trim() : '';
      tactics.add(
        TacticSignal(
          tactic: tactic,
          quote: quote,
          saidByOtherParty: t['said_by_other_party'] == true,
          quoteFound: _found(norm, quote),
        ),
      );
    }
    return ScamConfirmation(
      signals: signals,
      moneyRequest: j['money_request'] == true,
      credentialRequest: j['credential_request'] == true,
      claimedIdentity: identity is String && identity.trim().isNotEmpty ? identity.trim() : null,
      chips: chips,
      scenario: scenario,
      ask: ask,
      tactics: tactics,
      confidence: confidence,
      reason: reason,
    );
  }

  /// A quote with words that appear in the transcript (a bare mask or
  /// punctuation is not a quote).
  static bool _found(String norm, String quote) {
    final q = _norm(quote);
    return q.isNotEmpty && norm.contains(q);
  }

  /// Quotes are compared on words only: case, spacing, apostrophes and
  /// punctuation (",", ".", "।", "-") may differ between the transcript
  /// Sarvam sent and the model's copy (H6). Letters, marks and digits of
  /// every script stay.
  static String _norm(String s) => s
      .toLowerCase()
      .replaceAll(_apostrophes, '')
      .replaceAll(_punctuation, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static final _apostrophes = RegExp('[\'\u2018\u2019\u02bc`]');
  static final _punctuation = RegExp(r'[^\p{L}\p{M}\p{N}\s]', unicode: true);
}
