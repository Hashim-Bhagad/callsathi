/// The inquiry brief: a second, small model call after the digest, only for
/// an Unsaved person's first calls. When the Other party is a new business
/// inquiry (they ask about the User's service, product, price or
/// availability), it gives a short English card: what they want, budget,
/// timing, how they heard of the User, the agreed next step, and their name
/// and company. Every field points to the turn it came from; a field without
/// a real turn, or with a number nobody said, is dropped. Not an inquiry:
/// nothing is stored.
library;

import 'dart:convert';

import '../llm/fireworks.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'digest.dart' show DigestTurn;

/// Bump when the inquiry prompt, schema or validation changes. Independent of
/// `digestPromptVersion`: a change here never reprocesses stored Calls.
const int inquiryPromptVersion = 1;

/// Only an Unsaved person's first this-many answered Calls are checked.
const int inquiryFirstCalls = 2;

/// One fact on the card and the turn it was said in.
class InquiryField {
  const InquiryField(this.text, this.turnIdx);
  final String text;
  final int turnIdx;

  Map<String, Object> toJson() => {'text': text, 'turn_idx': turnIdx};

  static InquiryField? fromJson(Object? j) {
    if (j is! Map || j['text'] is! String || j['turn_idx'] is! int) return null;
    final text = (j['text'] as String).trim();
    return text.isEmpty ? null : InquiryField(text, j['turn_idx'] as int);
  }
}

/// The card. [want] is always present; every other field only when said.
class InquiryBrief {
  const InquiryBrief({
    required this.want,
    this.budget,
    this.timing,
    this.source,
    this.nextStep,
    this.callerName,
    this.company,
  });
  final InquiryField want;
  final InquiryField? budget;
  final InquiryField? timing;

  /// How they heard of the User.
  final InquiryField? source;
  final InquiryField? nextStep;
  final InquiryField? callerName;
  final InquiryField? company;

  /// Wire keys, in the order the card shows them.
  static const keys = ['want', 'budget', 'timing', 'source', 'next_step', 'caller_name', 'company'];

  InquiryField? operator [](String key) => switch (key) {
    'want' => want,
    'budget' => budget,
    'timing' => timing,
    'source' => source,
    'next_step' => nextStep,
    'caller_name' => callerName,
    'company' => company,
    _ => null,
  };

  Map<String, Object> toJson() => {
    for (final k in keys)
      if (this[k] case final f?) k: f.toJson(),
  };

  /// Null when [j] has no usable [want].
  static InquiryBrief? fromJson(Object? j) {
    if (j is! Map) return null;
    final want = InquiryField.fromJson(j['want']);
    if (want == null) return null;
    return InquiryBrief(
      want: want,
      budget: InquiryField.fromJson(j['budget']),
      timing: InquiryField.fromJson(j['timing']),
      source: InquiryField.fromJson(j['source']),
      nextStep: InquiryField.fromJson(j['next_step']),
      callerName: InquiryField.fromJson(j['caller_name']),
      company: InquiryField.fromJson(j['company']),
    );
  }

  String encode() => jsonEncode(toJson());
}

class InquiryInput {
  const InquiryInput({
    required this.callStartMs,
    required this.turns,
    this.userName,
    this.userBusiness,
    this.userSpeakerId,
  });
  final int callStartMs;
  final List<DigestTurn> turns;
  final String? userName;
  final String? userBusiness;

  /// The User's speaker id when the digest or "Swap speakers" settled it.
  final String? userSpeakerId;
}

/// The strict output contract. Each field is `{text, turn_idx}`, both null
/// when it was not said.
Map<String, dynamic> inquiryJsonSchema() {
  Map<String, dynamic> obj(Map<String, dynamic> props) => {
    'type': 'object',
    'additionalProperties': false,
    'required': props.keys.toList(),
    'properties': props,
  };
  final field = obj({
    'text': {
      'type': ['string', 'null'],
    },
    'turn_idx': {
      'type': ['integer', 'null'],
    },
  });
  return obj({
    'is_inquiry': {'type': 'boolean'},
    for (final k in InquiryBrief.keys) k: field,
  });
}

List<Map<String, dynamic>> buildInquiryMessages(InquiryInput input) {
  final name = input.userName?.trim(), business = input.userBusiness?.trim();
  final who = [if (name != null && name.isNotEmpty) name, if (business != null && business.isNotEmpty) business];
  final user = who.isEmpty ? 'the User' : 'the User (${who.join(', ')})';
  final system = [
    'One phone call between $user and a caller whose number the User has not saved. '
        'Call date: ${formatPromptDate(input.callStartMs)}. Input: speaker-labelled turns, often Hindi or Hinglish.',
    if (input.userSpeakerId case final String id)
      'Speaker id "$id" is the User; every other id is the caller.'
    else
      'Which speaker is the User is not known: decide from what is said.',
    'is_inquiry is true only when the caller is a possible new customer: they ask about the User\'s service, product, '
        'price or availability. It is false for a courier or delivery, a bank or sales pitch, spam, a scam, family or '
        'friends, a supplier, an existing client following up on work already agreed, and whenever you are not sure. '
        'When false, every field is null.',
    'When true, fill each field in short plain English (translate Hindi), one line each:',
    '- want: what they want from the User.',
    '- budget: the budget or price they said, keeping every number exactly as said (write numbers in digits).',
    '- timing: when they need it or any deadline, in their words ("by Diwali", "next week"). Never turn a day into a date.',
    '- source: how they heard of the User (a friend, Instagram, Google), only if they said it.',
    '- next_step: what both sides agreed happens next (a quote, a visit, a call back), only if agreed.',
    '- caller_name: the name the caller gave for themselves. Never the User\'s name.',
    '- company: the caller\'s company or shop, if they said it.',
    'Every field needs turn_idx: the idx of the turn where it was said. If nobody said it, text and turn_idx are both '
        'null. Never guess, never add facts, never fill a field from general knowledge.',
  ].join('\n');
  final body = {
    'turns': [
      for (final t in input.turns) {'idx': t.idx, 'spk': t.speakerId, 'text': t.text},
    ],
  };
  return [
    {'role': 'system', 'content': system},
    {'role': 'user', 'content': jsonEncode(body)},
  ];
}

class InquiryInvalid implements Exception {
  InquiryInvalid(this.errors);
  final List<String> errors;
  @override
  String toString() => 'InquiryInvalid(${errors.join('; ')})';
}

final _latinOnly = RegExp(r'^[\x00-\x7F₹]*$');

String _norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true), ' ').trim();

/// Parses an inquiry answer. Throws [InquiryInvalid] only when the answer is
/// not the contract at all (not JSON, no `is_inquiry`). Returns null when it
/// is not an inquiry, or when nothing it says about what they want holds up.
/// A field that names no real turn, or has a number not said in that turn or
/// the turns beside it, is dropped.
InquiryBrief? validateInquiry(String? content, InquiryInput input) {
  Map<String, dynamic> j;
  try {
    j = decodeJsonContent(content);
  } catch (_) {
    throw InquiryInvalid(['the answer is not valid JSON']);
  }
  final flag = j['is_inquiry'];
  if (flag is! bool) throw InquiryInvalid(['is_inquiry must be true or false']);
  if (!flag) return null;

  final text = {for (final t in input.turns) t.idx: t.text};
  final speaker = {for (final t in input.turns) t.idx: t.speakerId};

  InquiryField? field(String key) {
    final raw = j[key];
    if (raw is! Map) return null;
    final value = raw['text'], idx = raw['turn_idx'];
    if (value is! String || value.trim().isEmpty || idx is! int || !text.containsKey(idx)) return null;
    final v = value.trim();
    final window = [text[idx - 1], text[idx], text[idx + 1]].nonNulls.join(' ');
    // Numbers on the card were said there ("1.5 lakh" == "dedh lakh").
    final said = extractNumbers(window);
    if (!extractNumbers(v, skipAmbiguousStandalone: true).every(said.contains)) return null;
    if (key == 'caller_name' || key == 'company') {
      // Never the User's own words about themselves.
      final user = input.userSpeakerId;
      if (key == 'caller_name' && user != null && speaker[idx] == user) return null;
      // A romanised turn must hold the name it gave; another script cannot be checked here.
      final own = text[idx]!;
      if (_latinOnly.hasMatch(own) && !' ${_norm(own)} '.contains(' ${_norm(v).split(' ').first} ')) return null;
    }
    return InquiryField(v, idx);
  }

  final want = field('want');
  if (want == null) return null;
  return InquiryBrief(
    want: want,
    budget: field('budget'),
    timing: field('timing'),
    source: field('source'),
    nextStep: field('next_step'),
    callerName: field('caller_name'),
    company: field('company'),
  );
}

class InquiryRunner {
  InquiryRunner(this.llm, {this.model = FireworksModels.deepseekFlash, this.timeout = const Duration(seconds: 60)});
  final LlmClient llm;
  final String model;
  final Duration timeout;

  /// "inquiry:v1@deepseek-v4p1-flash"
  String get version => 'inquiry:v$inquiryPromptVersion@${FireworksModels.short(model)}';

  /// One call; one retry when the answer is not the contract. Null when it is
  /// not an inquiry or both answers were unusable. [ApiError] and
  /// [ApiTimeout] propagate (the job queue retries them).
  Future<InquiryBrief?> run(InquiryInput input, {void Function()? beforeRequest}) async {
    if (input.turns.isEmpty) return null;
    final messages = buildInquiryMessages(input);
    final schema = inquiryJsonSchema();
    for (var attempt = 0; attempt < 2; attempt++) {
      beforeRequest?.call();
      final res = await llm.chat(
        model: model,
        messages: messages,
        jsonSchema: schema,
        schemaName: 'inquiry_brief',
        temperature: 0.1,
        reasoningEffort: 'low',
        timeout: timeout,
      );
      try {
        return validateInquiry(res.content, input);
      } on InquiryInvalid catch (e) {
        messages
          ..add(res.message)
          ..add({
            'role': 'user',
            'content': 'Your answer failed validation:\n- ${e.errors.join('\n- ')}\nReturn the corrected JSON only.',
          });
      }
    }
    return null;
  }
}
