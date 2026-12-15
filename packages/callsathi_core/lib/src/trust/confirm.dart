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

@immutable
class ScamConfirmation {
  const ScamConfirmation({
    required this.signals,
    required this.moneyRequest,
    required this.credentialRequest,
    this.claimedIdentity,
    this.chips = const [],
  });

  final List<ScamSignal> signals;
  final bool moneyRequest;
  final bool credentialRequest;
  final String? claimedIdentity;
  final List<DetailChip> chips;

  /// Signals the Other party said, with quotes found in the transcript.
  Iterable<ScamSignal> get byOtherParty => signals.where((s) => s.saidByOtherParty && s.quoteFound);

  /// Decides one lexicon hit: true = confirmed, false = the User said it (or
  /// it is not a signal), so it is cancelled.
  bool confirms(LexiconHit hit) {
    if (byOtherParty.any((s) => s.categoryCode == hit.category.code)) return true;
    return hit.category == ScamCategory.credentialRequest && credentialRequest && !saidByUser(hit);
  }

  /// Tier 2 explicitly said the User spoke this hit's category. The only
  /// answer that cancels a hit (FINAL_PLAN 6.3).
  bool saidByUser(LexiconHit hit) => signals.any((s) => s.categoryCode == hit.category.code && !s.saidByOtherParty);

  Map<String, Object?> toJson() => {
    'signals': [for (final s in signals) s.toJson()],
    'money_request': moneyRequest,
    'credential_request': credentialRequest,
    'claimed_identity': claimedIdentity,
    'chips': [for (final c in chips) c.toJson()],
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
  ];

  static const chipKinds = ['amount', 'date', 'place', 'quantity', 'phone'];

  /// Structured-output contract (strict: every key required).
  static const Map<String, dynamic> schema = {
    'type': 'object',
    'additionalProperties': false,
    'required': ['signals', 'money_request', 'credential_request', 'claimed_identity', 'chips'],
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
    },
  };

  static String systemPrompt(String userName) => [
    'You read the last 60 seconds of a live phone call transcript, with no speaker labels. '
        'The User is $userName. The other speaker is the Other party.',
    'Report only signals most plausibly said by the Other party, each with its exact quote copied from the '
        'transcript, from: credential_request (asks for an OTP, PIN, CVV or password), digital_arrest (arrest '
        'threat, police, CBI or customs with a parcel or drugs), remote_access (AnyDesk, TeamViewer, screen share), '
        'fake_kyc (KYC will expire or be blocked), collect_request (scan a code or approve a request to receive '
        'money), money_request, urgency, secrecy.',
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
        for (final s in segments) {'t': double.parse(s.startS.toStringAsFixed(1)), 'text': s.text},
      ],
      if (all.length == 1) 'hit': {'category': all.single.category.code, 'quote': all.single.quote},
      if (all.length > 1)
        'hits': [
          for (final h in all) {'category': h.category.code, 'quote': h.quote},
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
    return parse(decodeJsonContent(res.content), transcript: segments.map((s) => s.text).join('\n'));
  }

  static ScamConfirmation parse(Map<String, dynamic> j, {required String transcript}) {
    final norm = _norm(transcript);
    final signals = <ScamSignal>[];
    for (final s in (j['signals'] as List?) ?? const []) {
      if (s is! Map) continue;
      final quote = (s['quote'] as String?)?.trim() ?? '';
      final cat = s['category'] as String? ?? '';
      if (!categories.contains(cat)) continue;
      signals.add(
        ScamSignal(
          categoryCode: cat,
          quote: quote,
          saidByOtherParty: s['said_by_other_party'] == true,
          quoteFound: quote.isNotEmpty && norm.contains(_norm(quote)),
        ),
      );
    }
    final chips = <DetailChip>[];
    for (final c in (j['chips'] as List?) ?? const []) {
      if (c is! Map) continue;
      final kind = c['kind'] as String?;
      final text = (c['text'] as String?)?.trim() ?? '';
      if (kind == null || !chipKinds.contains(kind) || text.isEmpty || !norm.contains(_norm(text))) continue;
      chips.add(DetailChip(kind: EntityKind.fromWire(kind), rawText: text));
    }
    final identity = j['claimed_identity'];
    return ScamConfirmation(
      signals: signals,
      moneyRequest: j['money_request'] == true,
      credentialRequest: j['credential_request'] == true,
      claimedIdentity: identity is String && identity.trim().isNotEmpty ? identity.trim() : null,
      chips: chips,
    );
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
