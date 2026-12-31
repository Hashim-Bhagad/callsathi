/// The digest: one DeepSeek V4.1 Flash call per Call with structured JSON
/// output (SPEC "Ingestion > Digest"), validated in Dart.
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;

import '../dto/enums.dart';
import '../llm/fireworks.dart';
import '../memory/values.dart';
import '../ports/ports.dart';
import 'chunker.dart';

/// Bump when the prompt, schema or validation changes: a change queues
/// reprocess jobs that rebuild from stored turns.
///
/// Not bumped for the Dec 18 scam-story codes in [scamCategories], nor for
/// `payment_change` (Dec 19): the User
/// chose not to pay to summarise old Calls again. New Calls get the new
/// prompt; old Calls keep their signs (`fake_kyc` still reads fine).
const int digestPromptVersion = 2;

class DigestTurn {
  const DigestTurn({required this.idx, required this.speakerId, required this.startMs, required this.endMs, required this.text});
  final int idx;
  final String? speakerId;
  final int startMs;
  final int endMs;
  final String text;
}

class DigestInput {
  const DigestInput({
    required this.callStartMs,
    required this.direction,
    required this.turns,
    required this.chunks,
    this.userName,
    this.userBusiness,
    this.personName,
    this.personRole,
    this.isSavedContact = false,
    this.userSpeakerId,
    this.callSpeakerIds,
  });
  final int callStartMs;
  final CallDirection direction;
  final List<DigestTurn> turns;
  final List<Chunk> chunks;
  final String? userName;
  final String? userBusiness;
  final String? personName;
  final String? personRole;
  final bool isSavedContact;

  /// The User's speaker id when it is known already, heard from the two sides
  /// of the call or set with "Swap speakers", so the model need not guess.
  final String? userSpeakerId;

  /// The speaker ids of the whole Call when this is one part of it, so a
  /// part where only one side talks may still name either side (and the
  /// known User id) as the User.
  final List<String>? callSpeakerIds;

  /// This Call's speaker ids, plus the known User id: the ids the schema
  /// offers and validation accepts.
  List<String> get speakerIds {
    final ids = <String>{
      ...?callSpeakerIds,
      for (final t in turns) if (t.speakerId != null) t.speakerId!,
      ?userSpeakerId,
    }.toList()..sort();
    return ids;
  }
}

class DigestPassage {
  const DigestPassage({required this.id, required this.rewriteEn, required this.keywordsEn});
  final int id;
  final String rewriteEn;
  final List<String> keywordsEn;
}

/// The unit of an amount said in dollars or another currency. It has no value,
/// so it is never shown as rupees.
const otherCurrencyUnit = 'other currency';

class DigestEntity {
  const DigestEntity({
    required this.passageId,
    required this.turnIdx,
    required this.kind,
    required this.rawText,
    this.valueNum,
    this.unit,
    this.valueDate,
  });
  final int passageId;
  final int turnIdx;
  final EntityKind kind;
  final String rawText;
  final num? valueNum;
  final String? unit;
  final String? valueDate;
}

class DigestPromise {
  const DigestPromise({
    required this.owedBy,
    required this.what,
    required this.turnIdx,
    required this.confidence,
    this.amountPaise,
    this.dueDate,
    this.duePhrase,
  });
  final OwedBy owedBy;
  final String what;
  final int? amountPaise;
  final String? dueDate;
  final String? duePhrase;
  final int turnIdx;
  final double confidence;

  DigestPromise withOwedBy(OwedBy side) => DigestPromise(
        owedBy: side,
        what: what,
        turnIdx: turnIdx,
        confidence: confidence,
        amountPaise: amountPaise,
        dueDate: dueDate,
        duePhrase: duePhrase,
      );

  DigestPromise withConfidence(double value) => DigestPromise(
        owedBy: owedBy,
        what: what,
        turnIdx: turnIdx,
        confidence: value,
        amountPaise: amountPaise,
        dueDate: dueDate,
        duePhrase: duePhrase,
      );
}

/// A Promise's words with case, spaces and end punctuation set aside.
String normPromiseWhat(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'[\s.!?,।]+$'), '').trim();

/// [promises] with one said again in the same call kept once: the same side,
/// words, amount and due time; the surest copy stays. Anything that differs
/// stays a second Promise, and so do two times on one day that were not
/// understood ("kal subah", "kal shaam").
Iterable<DigestPromise> promisesSaidOnce(Iterable<DigestPromise> promises, int callStartMs) {
  final once = <(OwedBy, String, int?, int?, String?), DigestPromise>{};
  for (final p in promises) {
    final phrase = p.duePhrase;
    final key = (
      p.owedBy,
      normPromiseWhat(p.what),
      p.amountPaise,
      resolveDueAtMs(phrase, p.dueDate, callStartMs),
      phrase == null || dueTimeOfDayMinutes(phrase) != null ? null : normPromiseWhat(phrase),
    );
    final first = once[key];
    if (first == null || p.confidence > first.confidence) once[key] = p;
  }
  return once.values;
}

class DigestOtherParty {
  const DigestOtherParty({this.nameSaid, this.role, this.org, this.evidenceTurnIdx, required this.confidence});
  final String? nameSaid;
  final String? role;
  final String? org;
  final int? evidenceTurnIdx;
  final double confidence;
}

class DigestScamSignal {
  const DigestScamSignal({required this.category, required this.turnIdx});
  final String category;
  final int turnIdx;
}

class DigestOutput {
  const DigestOutput({
    required this.userSpeakerId,
    required this.speakerConfidence,
    required this.summary,
    required this.passages,
    required this.entities,
    required this.promises,
    required this.otherParty,
    required this.recapDraft,
    required this.scamSignals,
  });
  final String userSpeakerId;
  final double speakerConfidence;
  final List<String> summary;
  final List<DigestPassage> passages;
  final List<DigestEntity> entities;
  final List<DigestPromise> promises;
  final DigestOtherParty? otherParty;
  final String? recapDraft;
  final List<DigestScamSignal> scamSignals;
}

/// Scam signs the digest may report: an OTP, PIN or password request, or
/// one of the scam stories of the live check (`ScamScenario`, same codes).
const scamCategories = [
  'credential_request',
  'digital_arrest',
  'courier_customs',
  'kyc_bank',
  'sim_swap',
  'upi_collect',
  'remote_access',
  'malicious_apk_link',
  'customer_care',
  'job_task',
  'investment_trading',
  'utility_bill',
  'loan_recovery',
  'lottery_prize_refund',
  'insurance_tax_refund',
  'sextortion',
  'family_emergency',
  'payment_change',
];

/// Codes an older prompt used, read as today's.
const _legacyScamCategories = {'fake_kyc': 'kyc_bank'};

/// The exact output contract as a strict JSON schema. `user_speaker_id` is
/// limited to this Call's speaker ids plus "unknown", or to [userSpeakerId].
Map<String, dynamic> digestJsonSchema(List<String> speakerIds, {String? userSpeakerId}) {
  Map<String, dynamic> nullable(String type) => {
        'type': [type, 'null']
      };
  Map<String, dynamic> obj(Map<String, dynamic> props) => {
        'type': 'object',
        'additionalProperties': false,
        'required': props.keys.toList(),
        'properties': props,
      };
  return obj({
    'user_speaker_id': {
      'type': 'string',
      'enum': userSpeakerId == null ? {...speakerIds, 'unknown'}.toList() : [userSpeakerId],
    },
    'speaker_confidence': {'type': 'number', 'minimum': 0, 'maximum': 1},
    'summary_en': {
      'type': 'array',
      'items': {'type': 'string'},
      'minItems': 3,
      'maxItems': 3,
    },
    'passages': {
      'type': 'array',
      'items': obj({
        'id': {'type': 'integer'},
        'rewrite_en': {'type': 'string'},
        'keywords_en': {
          'type': 'array',
          'items': {'type': 'string'},
        },
      }),
    },
    'entities': {
      'type': 'array',
      'items': obj({
        'passage_id': {'type': 'integer'},
        'turn_idx': {'type': 'integer'},
        'kind': {
          'type': 'string',
          'enum': [for (final k in EntityKind.values) k.wire],
        },
        'raw_text': {'type': 'string'},
        'value_num': nullable('number'),
        'unit': nullable('string'),
        'value_date': nullable('string'),
      }),
    },
    'promises': {
      'type': 'array',
      'items': obj({
        'owed_by': {
          'type': 'string',
          'enum': ['user', 'other'],
        },
        'what': {'type': 'string'},
        'amount_paise': nullable('integer'),
        'due_date': nullable('string'),
        'due_phrase': nullable('string'),
        'turn_idx': {'type': 'integer'},
        'confidence': {'type': 'number', 'minimum': 0, 'maximum': 1},
      }),
    },
    'other_party': obj({
      'name_said': nullable('string'),
      'role': nullable('string'),
      'org': nullable('string'),
      'evidence_turn_idx': nullable('integer'),
      'confidence': {'type': 'number', 'minimum': 0, 'maximum': 1},
    }),
    'recap_draft': nullable('string'),
    'scam_signals': {
      'type': 'array',
      'items': obj({
        'category': {'type': 'string', 'enum': scamCategories},
        'turn_idx': {'type': 'integer'},
      }),
    },
  });
}

/// Where a part of a long Call sits in it ([DigestRunner] digests a long
/// Call in parts).
class DigestPart {
  const DigestPart({required this.number, required this.of, required this.startMs, required this.endMs});

  /// 1-based.
  final int number;
  final int of;
  final int startMs;
  final int endMs;
}

/// The prompt from FINAL_PLAN "Prompt outlines". With [part], the turns are
/// one part of a longer Call and the prompt says so.
List<Map<String, dynamic>> buildDigestMessages(DigestInput input, {DigestPart? part}) {
  final who = input.personName == null
      ? 'an unsaved person'
      : '${input.personName}${input.personRole == null ? '' : ' (${input.personRole})'}'
          '${input.isSavedContact ? ', a saved contact' : ', an unsaved person'}';
  // A blank onboarding answer is stored as an empty string.
  final name = input.userName?.trim(), business = input.userBusiness?.trim();
  final user = name == null || name.isEmpty
      ? (business == null || business.isEmpty ? 'the User' : 'the User ($business)')
      : 'the User ($name${business == null || business.isEmpty ? '' : ', $business'})';
  final system = [
    'One phone call between $user and $who. Call date: ${formatPromptDate(input.callStartMs)}. '
        'Direction: ${input.direction == CallDirection.outgoing ? 'out' : 'in'}. '
        'Input: speaker-labelled turns in mixed Hindi, Marathi, Tamil and English, grouped into Passages.',
    if (part != null)
      'This is part ${part.number} of ${part.of} of a longer call, from minute ${part.startMs ~/ 60000} to minute '
          '${(part.endMs + 59999) ~/ 60000}. Work only from these turns. summary_en covers this part only. List only the '
          'Promises, entities and scam signals made in this part.',
    if (input.userSpeakerId case final String id)
      'Speaker id "$id" is the User and every other id is the Other party. Answer that id with speaker_confidence 1.'
    else
      'Decide which speaker id is the User, and give speaker_confidence from 0 to 1. Go only by what is said: a name '
          'someone gives or is called by, or a side talking about its own shop, goods or work. Who called, who speaks '
          'first, who asks and who agrees show nothing: either side can do that. If nothing said shows it, answer '
          'unknown with speaker_confidence 0, and do not weigh which is more likely: a wrong guess tells the wrong '
          'person they owe money. The summary and recap then name neither side: write "one side" and "the other side". '
          'Still list every Promise: owed_by is then only a guess that the User will check.',
    'For each Passage write a short, faithful English rewrite. Keep every name, number, unit and date exactly '
        '(write numbers in digits). Never add facts. Return every Passage id exactly once.',
    'Spoken fractions are exact, in every field: saade or sadhe adds a half (saade teen hazaar = 3,500), sava adds a '
        'quarter (sava lakh = 1,25,000), paune takes a quarter off (paune do sau = 175), dedh or deed = 1.5, dhai or '
        'adeech = 2.5. Never round them or write "about" unless the speaker did.',
    'keywords_en: 3 to 8 search words: romanised key words from the original plus English synonyms for roles and items '
        '(dakiya -> postman, mailman, courier). Synonyms go only in keywords, never in the rewrite.',
    'entities: amounts, quantities, dates, places, phone numbers, roles, organisations, items and names, each with the '
        'Passage id and turn idx it comes from. Amount value_num is in paise (12 hazaar -> 1200000), unit "paise". '
        'Dates as yyyy-mm-dd resolved against the call date.',
    'A Promise is an explicit commitment by one side to the other: who owes it (user or other), what, the amount in '
        'paise, the due date resolved against the call date (yyyy-mm-dd) and the words used for it (due_phrase), and '
        'the turn idx where it was made. No wishes, no questions. Leave out answers that only put it off: thinking it '
        'over, asking someone first, trying, or letting the other side know later with no day given. confidence below '
        '0.6 if it is not clearly a commitment. Give each Promise once, even when it is repeated or confirmed later.',
    'other_party: name and role only if stated or clearly implied, with the turn that shows it. summary_en: exactly '
        'three lines: who, what, next.',
    'recap_draft: for a deal, put "As discussed:" on line 1, then one line per detail actually said, in order when '
        'present: Item, Rate, Quantity, Total, Delivery, Payment, then any other firm commitment as a plain line '
        '(at most 7 lines total). Leave out anything not said. When a price, quantity or day changed during the call, '
        'give only the last one both sides agreed, never the earlier one. No guesses, no calculated sums, no thanks or '
        'greetings; answers that only put something off are not commitments. When nothing like a deal was said, keep the '
        'one-line form "As discussed: ...". When speakers are unknown, name neither side.',
    'scam_signals: only when the Other party is running a phone scam, at the turn that shows it: credential_request '
        '(asks for an OTP, PIN, CVV, card number or password), or the scam story: digital_arrest (police, CBI or court '
        'threaten arrest), courier_customs (a parcel with drugs or held by customs), kyc_bank (KYC, bank account or card '
        'to be blocked), sim_swap, upi_collect (approve a UPI request or scan a QR code to receive money), remote_access '
        '(AnyDesk, TeamViewer or screen share), malicious_apk_link (install an app file or open a link), customer_care '
        '(a helpline or refund desk that wants codes, apps or payment), job_task (a job or paid tasks that need a fee or '
        'deposit), investment_trading (sure or very high returns), utility_bill (power, gas or phone cut tonight unless '
        'you pay now), loan_recovery (threats to pay a loan), lottery_prize_refund (a prize or refund that needs a fee), '
        'insurance_tax_refund (a policy, tax or GST refund that needs a fee), sextortion, family_emergency (someone close '
        'needs money now to an unknown account), payment_change (a supplier, client or boss, often on a new number, says '
        'their bank account or UPI ID changed and pushes to pay the new one, or says they paid extra by mistake and '
        'wants it back). Normal calls are not signs: a bank warning not to share an OTP, a '
        'recruiter setting an interview, a delivery doorstep code, payment for known goods or work, a supplier sharing '
        'their account details for an invoice, a planned power outage notice. Otherwise an empty list.',
  ].join('\n');
  final body = {
    'turns': [
      for (final t in input.turns) {'idx': t.idx, 'spk': t.speakerId, 't0': t.startMs, 't1': t.endMs, 'text': t.text}
    ],
    'passages': [
      for (final c in input.chunks) {'id': c.idx, 'turn_from': c.turnFrom, 'turn_to': c.turnTo}
    ],
  };
  return [
    {'role': 'system', 'content': system},
    {'role': 'user', 'content': jsonEncode(body)},
  ];
}

class DigestInvalid implements Exception {
  DigestInvalid(this.errors);
  final List<String> errors;
  @override
  String toString() => 'DigestInvalid(${errors.join('; ')})';
}

final _thousandsComma = RegExp(r'(?<=\d),(?=(?:\d{2,3},)*\d{3}(?!\d))');
final _asciiNumber = RegExp(r'\d+(?:\.\d+)?');
final _numberOrTime = RegExp(r'(?<![\d:])(\d{1,2}):(\d{2})(?![\d:])|\d+(?:\.\d+)?');
final _digitGroups = RegExp(r'\d+(?:[ ,\-]\d+)*');

/// The numbers in [s]: thousands commas dropped, Devanagari digits read as
/// ASCII, and a zero decimal part ("12,000.00") the same as none.
Set<String> _numbers(String s) => {
      for (final m in _asciiNumber.allMatches(asciiDigits(s).replaceAll(_thousandsComma, '')))
        _wholeOrDecimal(m[0]!),
    };

String _wholeOrDecimal(String number) => number.replaceFirst(RegExp(r'\.0+$'), '');

/// Phone numbers in [s] by their digits, also written in groups
/// ("98765 43210", "98765-43210"), with where each stands.
Iterable<({int start, int end, String digits})> _phoneDigits(String s) sync* {
  for (final run in _digitGroups.allMatches(s)) {
    final groups = RegExp(r'\d+').allMatches(run[0]!).toList();
    for (var i = 0; i < groups.length; i++) {
      var digits = '';
      for (final g in groups.skip(i)) {
        digits += g[0]!;
        if (digits.length > 15) break;
        if (digits.length >= 10) yield (start: run.start + groups[i].start, end: run.start + g.end, digits: digits);
      }
    }
  }
}

/// The numbers of [original] that [rewrite] does not have. A number in
/// another form counts as kept: a phone number in other groups, "10:00" as
/// "10", and "5.30" as "5:30".
Set<String> _droppedNumbers(String original, String rewrite) {
  final from = asciiDigits(original).replaceAll(_thousandsComma, '');
  final to = asciiDigits(rewrite).replaceAll(_thousandsComma, '');
  final all = _numbers(rewrite);
  final times = {for (final m in _numberOrTime.allMatches(to)) ?_asTime(m[0]!)};
  final notInTimes = {for (final m in _numberOrTime.allMatches(to)) if (m[1] == null) m[0]!};
  final phones = {for (final p in _phoneDigits(to)) p.digits};
  final keptPhones = [for (final p in _phoneDigits(from)) if (phones.contains(p.digits)) p];
  bool kept(Match m) {
    if (times.contains(_asTime(m[0]!)) || keptPhones.any((p) => m.start >= p.start && m.end <= p.end)) return true;
    final hour = m[1], minutes = m[2];
    if (hour == null || minutes == null) return all.contains(_wholeOrDecimal(m[0]!));
    return minutes == '00' ? notInTimes.contains('${int.parse(hour)}') : notInTimes.containsAll([hour, minutes]);
  }

  return {for (final m in _numberOrTime.allMatches(from)) if (!kept(m)) _wholeOrDecimal(m[0]!)};
}

/// "5:30", "05:30" and "5.30" as "5:30"; null for any other number.
String? _asTime(String s) {
  final m = RegExp(r'^(\d{1,2})[:.](\d{2})$').firstMatch(s);
  return m == null ? null : '${int.parse(m[1]!)}:${m[2]}';
}

/// Parses and validates a digest answer: every Passage id exactly once, every
/// turn_idx exists, and each rewrite keeps every number of its Passage.
/// Throws [DigestInvalid] with every problem found.
/// Below the firm-Promise line (0.6): shown under "Possible Promises".
const double unsupportedPromiseConfidence = 0.5;

/// A Promise amount in paise. A model that gave rupees (8000 for ₹8,000) is
/// put right when an amount taken from its own turn, or the turns next to it
/// ([nearby]), says so. An amount that was itself said is never changed: in
/// its own turn, anywhere in the call ([said]), or in digits around it
/// ([window]).
int promiseAmountPaise(
  int given, {
  required Set<int> own,
  required Set<int> nearby,
  required Set<int> said,
  required String window,
}) {
  final rupees = given * 100;
  if (own.contains(given)) return given;
  if (own.contains(rupees)) return rupees;
  if (said.contains(given) || _digitsAsPaise(window).contains(given)) return given;
  return nearby.contains(rupees) ? rupees : given;
}

/// Every number written in digits in [s], read as rupees, in paise. Longer
/// ones than any amount (an account number) are left out.
Set<int> _digitsAsPaise(String s) => {
      for (final n in _numbers(s))
        if (n.length <= 15) (double.parse(n) * 100).round(),
    };

/// Whether a Promise's details are in the words around its turn ([window]:
/// the turn and its neighbours). The due phrase must be said there, and a due
/// date needs a due phrase. An amount ([promiseAmountPaise]) must match an
/// extracted amount entity, or be written in digits there.
bool promiseEvidenceHolds({
  required String window,
  required int? amountPaise,
  required Set<int> saidAmountsPaise,
  required String? dueDate,
  required String? duePhrase,
}) {
  final words = _evidenceNorm(window);
  final phrase = duePhrase == null ? '' : _evidenceNorm(duePhrase);
  if (phrase.isNotEmpty && !' $words '.contains(' $phrase ')) return false;
  if (dueDate != null && dueDate.trim().isNotEmpty && phrase.isEmpty) return false;
  return amountPaise == null || saidAmountsPaise.contains(amountPaise) || _digitsAsPaise(window).contains(amountPaise);
}

String _evidenceNorm(String s) =>
    s.toLowerCase().replaceAll(RegExp(r'[^\p{L}\p{N}\p{M}]+', unicode: true), ' ').trim();

const int _maxRecapLines = 7;

final _bareRecapHeader = RegExp(r'^as discussed:?\s*$', caseSensitive: false);
final _recapPrefix = RegExp(r'^as discussed:', caseSensitive: false);
final _negationWord = RegExp(r'(?:^|\s)(?:nahi|nahin|नहीं|not|mat)(?=\s|$)');
final _clauseSplit = RegExp(r'[,.;!?।]+|\b(?:aur|and)\b', caseSensitive: false);

const _monthPat = r'jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|june?|july?|aug(?:ust)?|'
    r'sept?(?:ember)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?';
final _isoDateRe = RegExp(r'\b(\d{4})-(\d{1,2})-(\d{1,2})\b');
final _monthDayRe = RegExp('\\b($_monthPat)\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?(?:,?\\s+(\\d{4}))?\\b', caseSensitive: false);
final _dayMonthRe = RegExp('\\b(\\d{1,2})(?:st|nd|rd|th)?\\s+($_monthPat)\\.?(?:,?\\s+(\\d{4}))?\\b', caseSensitive: false);
final _slashDateRe = RegExp(r'(?<![\d/₹-])(\d{1,2})[/-](\d{1,2})(?:[/-](\d{2,4}))?(?![\d/-])');
final _clockTimeRe = RegExp(r'\b(\d{1,2}):(\d{2})(?:\s*(a\.?m\.?|p\.?m\.?))?\b', caseSensitive: false);

DateTime? _validDate(int y, int m, int d) {
  if (m < 1 || m > 12 || d < 1 || d > 31) return null;
  final dt = DateTime.utc(y, m, d);
  return dt.year == y && dt.month == m && dt.day == d ? dt : null;
}

DateTime? _resolveExplicitDate(int? y, int m, int d, DateTime callDay) {
  if (y != null) return _validDate(y, m, d);
  final thisYear = _validDate(callDay.year, m, d);
  if (thisYear != null && !thisYear.isBefore(callDay)) return thisYear;
  return _validDate(callDay.year + 1, m, d) ?? thisYear;
}

String _maskResolvedDatesAndTimes(String line, Set<DateTime> dates, Set<int> times) {
  var s = asciiDigits(line);
  if (dates.isNotEmpty) {
    bool has(int? y, int m, int d) => dates.any((dt) => dt.month == m && dt.day == d && (y == null || dt.year == y));
    s = s.replaceAllMapped(_isoDateRe, (m) => has(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)) ? ' ' : m[0]!);
    s = s.replaceAllMapped(_monthDayRe, (m) {
      final y = m[3] == null ? null : int.parse(m[3]!);
      return has(y, monthNumbers[m[1]!.toLowerCase()]!, int.parse(m[2]!)) ? ' ' : m[0]!;
    });
    s = s.replaceAllMapped(_dayMonthRe, (m) {
      final y = m[3] == null ? null : int.parse(m[3]!);
      return has(y, monthNumbers[m[2]!.toLowerCase()]!, int.parse(m[1]!)) ? ' ' : m[0]!;
    });
    s = s.replaceAllMapped(_slashDateRe, (m) {
      final rawY = m[3];
      final y = rawY == null ? null : (rawY.length == 2 ? 2000 + int.parse(rawY) : int.parse(rawY));
      return has(y, int.parse(m[2]!), int.parse(m[1]!)) ? ' ' : m[0]!;
    });
  }
  if (times.isNotEmpty) {
    s = s.replaceAllMapped(_clockTimeRe, (m) {
      final h = int.parse(m[1]!), min = int.parse(m[2]!);
      if (min > 59 || h > 23) return m[0]!;
      final mer = m[3];
      if (mer != null) {
        if (h < 1 || h > 12) return m[0]!;
        final pm = mer.toLowerCase().startsWith('p');
        final hh = pm ? (h == 12 ? 12 : h + 12) : (h == 12 ? 0 : h);
        return times.contains(hh * 60 + min) ? ' ' : m[0]!;
      }
      final ok = times.contains(h * 60 + min) || (h >= 1 && h <= 11 && times.contains((h + 12) * 60 + min));
      return ok ? ' ' : m[0]!;
    });
  }
  return s;
}

/// Drops any recap line whose number was neither said in the call nor part of
/// a date or time the call resolves to. A dropped line never fails the digest;
/// with no detail line left there is no recap.
String? _validateRecap(
  String? raw,
  DigestInput input,
  Map<int, String> turnText,
  List<DigestEntity> entities,
  List<DigestPromise> promises,
) {
  if (raw == null) return null;
  final lines = [
    for (final line in raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n'))
      if (line.trim().isNotEmpty) line.trim(),
  ];
  if (lines.isEmpty) return null;

  final saidNumbers = <String>{};
  final resolvedDates = <DateTime>{};
  final resolvedTimes = <int>{};
  final callDay = istDate(input.callStartMs);

  void addPhrase(String phrase) {
    final d = resolveDuePhrase(phrase, input.callStartMs);
    if (d != null) resolvedDates.add(d);
    final tm = dueTimeOfDayMinutes(phrase);
    if (tm != null) resolvedTimes.add(tm);
    final ascii = asciiDigits(phrase);
    for (final m in _monthDayRe.allMatches(ascii)) {
      final dt = _resolveExplicitDate(
        m[3] == null ? null : int.parse(m[3]!),
        monthNumbers[m[1]!.toLowerCase()]!,
        int.parse(m[2]!),
        callDay,
      );
      if (dt != null) resolvedDates.add(dt);
    }
    for (final m in _dayMonthRe.allMatches(ascii)) {
      final dt = _resolveExplicitDate(
        m[3] == null ? null : int.parse(m[3]!),
        monthNumbers[m[2]!.toLowerCase()]!,
        int.parse(m[1]!),
        callDay,
      );
      if (dt != null) resolvedDates.add(dt);
    }
  }

  final clausesByTurn = <int, List<String>>{};
  for (final t in input.turns) {
    saidNumbers.addAll(extractNumbers(t.text));
    final affirmative = <String>[];
    for (final clause in t.text.split(_clauseSplit)) {
      final norm = _evidenceNorm(clause);
      if (norm.isEmpty || _negationWord.hasMatch(norm)) continue;
      affirmative.add(' $norm ');
      addPhrase(clause);
    }
    clausesByTurn[t.idx] = affirmative;
  }
  void addVerifiedPhrase(int turnIdx, String? phrase) {
    if (phrase == null || !turnText.containsKey(turnIdx)) return;
    final norm = _evidenceNorm(phrase);
    if (norm.isEmpty) return;
    final clauses = clausesByTurn[turnIdx] ?? const [];
    if (clauses.any((c) => c.contains(' $norm '))) addPhrase(phrase);
  }

  for (final e in entities) {
    if (e.kind == EntityKind.date) addVerifiedPhrase(e.turnIdx, e.rawText);
  }
  for (final p in promises) {
    addVerifiedPhrase(p.turnIdx, p.duePhrase);
  }

  bool lineBacked(String line) {
    final masked = _maskResolvedDatesAndTimes(line, resolvedDates, resolvedTimes);
    return extractNumbers(clockTimesAsSaid(masked, saidNumbers), skipAmbiguousStandalone: true).every(saidNumbers.contains);
  }

  if (lines.length == 1 && !_bareRecapHeader.hasMatch(lines.single)) return lineBacked(lines.single) ? lines.single : null;
  final details = [
    for (final line in lines)
      if (!_bareRecapHeader.hasMatch(line) && lineBacked(line)) line,
  ];
  if (details.isEmpty) return null;
  if (!_recapPrefix.hasMatch(details.first)) details.insert(0, 'As discussed:');
  return details.take(_maxRecapLines).join('\n');
}

DigestOutput validateDigest(String? content, DigestInput input) {
  final errors = <String>[];
  Map<String, dynamic> j;
  try {
    j = decodeJsonContent(content);
  } catch (e) {
    throw DigestInvalid(['the answer is not valid JSON']);
  }
  final turnIdx = {for (final t in input.turns) t.idx};
  final passageIds = {for (final c in input.chunks) c.idx};
  final speakerIds = {...input.speakerIds, 'unknown'};

  T? field<T>(Map m, String k, String where) {
    final v = m[k];
    if (v is T) return v;
    if (v == null) return null;
    errors.add('$where.$k has the wrong type');
    return null;
  }

  int? turnOf(Map m, String k, String where, {bool optional = false}) {
    final v = m[k];
    if (v == null && optional) return null;
    if (v is! int) {
      errors.add('$where.$k must be an integer turn idx');
      return null;
    }
    if (!turnIdx.contains(v)) errors.add('$where.$k = $v is not a turn idx');
    return v;
  }

  double conf(Map m, String k, String where) {
    final v = m[k];
    if (v is! num || v < 0 || v > 1) {
      errors.add('$where.$k must be a number from 0 to 1');
      return 0;
    }
    return v.toDouble();
  }

  final userSpk = j['user_speaker_id']?.toString() ?? 'unknown';
  if (!speakerIds.contains(userSpk)) errors.add('user_speaker_id must be one of ${speakerIds.join(', ')}');
  final speakerConfidence = conf(j, 'speaker_confidence', 'root');

  final summary = [for (final s in field<List>(j, 'summary_en', 'root') ?? const []) if (s is String) s];
  if (summary.length != 3) errors.add('summary_en must have exactly 3 lines');

  final passages = <DigestPassage>[];
  final seen = <int>{};
  for (final (i, raw) in (field<List>(j, 'passages', 'root') ?? const []).indexed) {
    if (raw is! Map) {
      errors.add('passages[$i] must be an object');
      continue;
    }
    final id = raw['id'];
    if (id is! int || !passageIds.contains(id)) {
      errors.add('passages[$i].id = $id is not a Passage id');
      continue;
    }
    if (!seen.add(id)) {
      errors.add('Passage id $id appears more than once');
      continue;
    }
    final rewrite = field<String>(raw, 'rewrite_en', 'passages[$i]') ?? '';
    if (rewrite.trim().isEmpty) errors.add('Passage $id has an empty rewrite_en');
    final chunk = input.chunks.firstWhere((c) => c.idx == id);
    final original = [
      for (final t in input.turns)
        if (t.idx >= chunk.turnFrom && t.idx <= chunk.turnTo) t.text
    ].join(' ');
    final missing = _droppedNumbers(original, rewrite);
    if (missing.isNotEmpty) errors.add('Passage $id rewrite_en drops the numbers ${missing.join(', ')}');
    passages.add(DigestPassage(
      id: id,
      rewriteEn: rewrite.trim(),
      keywordsEn: [
        for (final k in field<List>(raw, 'keywords_en', 'passages[$i]') ?? const [])
          if (k is String && k.trim().isNotEmpty) k.trim(),
      ],
    ));
  }
  final absent = passageIds.difference(seen);
  if (absent.isNotEmpty) errors.add('Passage ids missing: ${(absent.toList()..sort()).join(', ')}');

  final turnText = {for (final t in input.turns) t.idx: t.text};
  final entities = <DigestEntity>[];
  for (final (i, raw) in (field<List>(j, 'entities', 'root') ?? const []).indexed) {
    if (raw is! Map) continue;
    final where = 'entities[$i]';
    final pid = raw['passage_id'];
    if (pid is! int || !passageIds.contains(pid)) errors.add('$where.passage_id = $pid is not a Passage id');
    final t = turnOf(raw, 'turn_idx', where);
    final kindWire = raw['kind'];
    final kind = EntityKind.values.where((k) => k.wire == kindWire).firstOrNull;
    if (kind == null) errors.add('$where.kind = $kindWire is not a known kind');
    final rawText = field<String>(raw, 'raw_text', where) ?? '';
    if (pid is int && t != null && kind != null) {
      final value = field<num>(raw, 'value_num', where);
      final unit = field<String>(raw, 'unit', where);
      final foreign = kind == EntityKind.amount && (foreignMoney.hasMatch(unit ?? '') || isForeignAmount(rawText, turnText[t] ?? ''));
      entities.add(DigestEntity(
        passageId: pid,
        turnIdx: t,
        kind: kind,
        rawText: rawText,
        valueNum: foreign ? null : value,
        unit: foreign ? otherCurrencyUnit : unit,
        valueDate: field<String>(raw, 'value_date', where),
      ));
    }
  }

  // Amounts said near each turn, parsed from the words when possible (the
  // model's value_num can be wrong): a Promise is backed only by an amount
  // said in its own turn or the turns next to it.
  final amountsByTurn = <int, Set<int>>{};
  for (final e in entities) {
    if (e.kind != EntityKind.amount || e.unit == otherCurrencyUnit) continue;
    final v = parseAmountPaise(e.rawText) ?? e.valueNum?.round();
    if (v != null) amountsByTurn.putIfAbsent(e.turnIdx, () => {}).add(v);
  }
  final promises = <DigestPromise>[];
  for (final (i, raw) in (field<List>(j, 'promises', 'root') ?? const []).indexed) {
    if (raw is! Map) continue;
    final where = 'promises[$i]';
    final owed = raw['owed_by'];
    if (owed != 'user' && owed != 'other') errors.add('$where.owed_by must be user or other');
    final t = turnOf(raw, 'turn_idx', where);
    final what = field<String>(raw, 'what', where) ?? '';
    if (what.trim().isEmpty) errors.add('$where.what is empty');
    final c = conf(raw, 'confidence', where);
    if ((owed == 'user' || owed == 'other') && t != null) {
      // Something free ("no charge") can come back as 0: no amount.
      final given = field<num>(raw, 'amount_paise', where)?.round();
      final dueDate = field<String>(raw, 'due_date', where);
      final duePhrase = field<String>(raw, 'due_phrase', where);
      final window = [turnText[t - 1], turnText[t], turnText[t + 1]].nonNulls.join(' ');
      final nearby = {...?amountsByTurn[t - 1], ...?amountsByTurn[t], ...?amountsByTurn[t + 1]};
      // "$500" is no rupee amount: with another currency near, only one said
      // in rupees counts.
      final foreign = foreignMoney.hasMatch(window) && !nearby.contains(given) && !nearby.contains((given ?? 0) * 100);
      final amount = given == null || given == 0 || foreign
          ? null
          : promiseAmountPaise(
              given,
              own: amountsByTurn[t] ?? const {},
              nearby: nearby,
              said: {for (final v in amountsByTurn.values) ...v},
              window: window,
            );
      final supported = promiseEvidenceHolds(
        window: window,
        amountPaise: amount,
        saidAmountsPaise: nearby,
        dueDate: dueDate,
        duePhrase: duePhrase,
      );
      promises.add(DigestPromise(
        owedBy: OwedBy.fromWire(owed as String),
        what: what.trim(),
        amountPaise: amount,
        dueDate: dueDate,
        duePhrase: duePhrase,
        turnIdx: t,
        // Unsupported details make it a Possible Promise for the User to check.
        confidence: supported || c < unsupportedPromiseConfidence ? c : unsupportedPromiseConfidence,
      ));
    }
  }

  DigestOtherParty? other;
  final op = j['other_party'];
  if (op is Map) {
    other = DigestOtherParty(
      nameSaid: field<String>(op, 'name_said', 'other_party'),
      role: field<String>(op, 'role', 'other_party'),
      org: field<String>(op, 'org', 'other_party'),
      evidenceTurnIdx: turnOf(op, 'evidence_turn_idx', 'other_party', optional: true),
      confidence: conf(op, 'confidence', 'other_party'),
    );
  }

  final scam = <DigestScamSignal>[];
  for (final (i, raw) in (field<List>(j, 'scam_signals', 'root') ?? const []).indexed) {
    if (raw is! Map) continue;
    final t = turnOf(raw, 'turn_idx', 'scam_signals[$i]');
    final raw0 = raw['category'];
    final cat = raw0 is String ? (_legacyScamCategories[raw0] ?? raw0) : null;
    // An unknown code is left out, never a reason to run the digest again.
    if (cat != null && scamCategories.contains(cat) && t != null) {
      scam.add(DigestScamSignal(category: cat, turnIdx: t));
    }
  }

  final recap = field<String>(j, 'recap_draft', 'root');
  if (errors.isNotEmpty) throw DigestInvalid(errors);
  final checkedRecap = _validateRecap(recap, input, turnText, entities, promises);
  passages.sort((a, b) => a.id.compareTo(b.id));
  return DigestOutput(
    userSpeakerId: userSpk,
    speakerConfidence: userSpk == 'unknown' ? 0 : speakerConfidence,
    summary: summary,
    passages: passages,
    entities: entities,
    promises: promises,
    otherParty: other,
    recapDraft: checkedRecap,
    scamSignals: scam,
  );
}

sealed class DigestResult {}

class DigestOk extends DigestResult {
  DigestOk(this.output, {this.models = const {}});
  final DigestOutput output;

  /// The models whose answers made [output]: more than one when a part was
  /// tried again on the other model, or the merge ran on another.
  final Set<String> models;
}

/// Both attempts failed validation: store transcripts only, "Needs reprocessing".
class DigestRejected extends DigestResult {
  DigestRejected(this.errors);
  final List<String> errors;
}


/// How one try of a digest is cut up and which model answers it.
class DigestPlan {
  const DigestPlan({required this.model, required this.partChars, required this.partMs});
  final String model;

  /// Most transcript characters in one request.
  final int partChars;

  /// Most call time in one request.
  final int partMs;

  @override
  String toString() => 'DigestPlan(${FireworksModels.short(model)}, $partChars chars, ${partMs ~/ 1000} s)';
}

/// The digest: one request for a short Call; a long Call in parts of about
/// [partMs] / [partChars], at most [parallel] at a time, merged into one
/// [DigestOutput] that passes the same checks (every Passage once, every
/// turn idx real, numbers kept). Each request has a timeout sized to its part.
///
/// When a part times out, it is tried once more at once, cut in half, on the
/// other model ([fallbackModel]). When the whole digest timed out before
/// ([run]'s `timeouts`), it starts with smaller parts, and every other try
/// starts on the other model, so a retry is never the same oversized request.
class DigestRunner {
  DigestRunner(
    this.llm, {
    this.model = FireworksModels.deepseekFlash,
    this.fallbackModel = FireworksModels.glmFlash,
    this.timeout,
    this.partChars = 2500,
    this.partMs = 4 * 60 * 1000,
    this.parallel = 3,
    this.log = const NullLog(),
  });
  final LlmClient llm;
  final String model;

  /// Answers a part the first model timed out on. Null: the same model.
  final String? fallbackModel;

  /// A fixed timeout for every request. Null: sized to the request ([timeoutFor]).
  final Duration? timeout;
  final int partChars;
  final int partMs;
  final int parallel;
  final Log log;

  static const _tag = 'CallSathiDigest';

  /// Parts never get smaller than this, however many timeouts.
  static const minPartChars = 700;
  static const minPartMs = 60 * 1000;

  /// The plan for a try after [timeouts] earlier timeouts of the same digest.
  DigestPlan planFor(int timeouts) {
    // The raw count picks the model, so tries keep alternating after the
    // parts stop getting smaller.
    final shrink = timeouts.clamp(0, 4);
    return DigestPlan(
      model: timeouts.isOdd ? (fallbackModel ?? model) : model,
      partChars: math.max(minPartChars, partChars >> shrink),
      partMs: math.max(minPartMs, partMs >> shrink),
    );
  }

  /// About 20 s plus 30 s per 1,000 characters, from 30 s to 2 minutes.
  Duration timeoutFor(int chars) =>
      timeout ?? Duration(seconds: (20 + chars * 30 ~/ 1000).clamp(30, 120));

  static int _chars(Iterable<DigestTurn> turns) => turns.fold(0, (n, t) => n + t.text.length);

  /// The Passages of [input], in runs that each fit [plan]. A Passage is
  /// never split, so one longer than the plan stands alone.
  static List<List<Chunk>> split(DigestInput input, DigestPlan plan) {
    final byIdx = {for (final t in input.turns) t.idx: t};
    int charsOf(Chunk c) => [
          for (var i = c.turnFrom; i <= c.turnTo; i++) byIdx[i]?.text.length ?? 0,
        ].fold(0, (a, b) => a + b);
    final parts = <List<Chunk>>[];
    var current = <Chunk>[];
    var chars = 0;
    for (final c in input.chunks) {
      final n = charsOf(c);
      if (current.isNotEmpty && (chars + n > plan.partChars || c.endMs - current.first.startMs > plan.partMs)) {
        parts.add(current);
        current = [];
        chars = 0;
      }
      current.add(c);
      chars += n;
    }
    if (current.isNotEmpty) parts.add(current);
    return parts;
  }

  /// [input] cut to [chunks]: their turns only, and the same Call details.
  static DigestInput partOf(DigestInput input, List<Chunk> chunks) {
    final from = chunks.first.turnFrom, to = chunks.last.turnTo;
    return DigestInput(
      callStartMs: input.callStartMs,
      direction: input.direction,
      turns: [for (final t in input.turns) if (t.idx >= from && t.idx <= to) t],
      chunks: chunks,
      userName: input.userName,
      userBusiness: input.userBusiness,
      personName: input.personName,
      personRole: input.personRole,
      isSavedContact: input.isSavedContact,
      userSpeakerId: input.userSpeakerId,
      callSpeakerIds: input.speakerIds,
    );
  }

  /// [timeouts]: how often this digest timed out before (from the job), so
  /// this try starts smaller. [ApiError] and [ApiTimeout] propagate (the job
  /// queue retries them).
  Future<DigestResult> run(DigestInput input, {void Function()? beforeRequest, int timeouts = 0}) async {
    final plan = planFor(timeouts);
    final watch = Stopwatch()..start();
    final chunks = split(input, plan);
    if (chunks.length <= 1) {
      final r = await _ask(input, plan.model, beforeRequest: beforeRequest, label: 'whole');
      // [DigestOk.models] is set by [_ask].
      log.log(_tag, LogLevel.info, 'digest ${r is DigestOk ? 'done' : 'rejected'}: one request, '
          '${_chars(input.turns)} chars, ${_secs(watch)} s');
      return r;
    }
    final slots = _Slots(parallel);
    var stopped = false;
    final total = chunks.length;
    log.log(_tag, LogLevel.info, 'digest in $total parts, $plan, try ${timeouts + 1}');

    // One part, and once more in halves on the other model if it times out
    // or its answer fails the checks twice.
    Future<List<(DigestInput, DigestOutput, Set<String>)>> part(DigestInput p, String label, String useModel,
        {bool again = false}) async {
      await slots.take();
      Object? failure;
      try {
        if (stopped) throw _Stopped();
        final r = await _ask(p, useModel, beforeRequest: beforeRequest, label: label, part: _info(p, label, total));
        if (r is DigestOk) return [(p, r.output, r.models)];
        failure = DigestInvalid((r as DigestRejected).errors);
      } on ApiTimeout catch (e) {
        failure = e;
      } on ApiError catch (e) {
        if (!e.retryable) rethrow;
        failure = e;
      } finally {
        slots.give();
      }
      if (again || stopped) throw failure;
      final other = fallbackModel ?? model;
      log.log(_tag, LogLevel.info, 'digest part $label: ${failure.runtimeType}, trying it in halves on '
          '${FireworksModels.short(other)}');
      if (p.chunks.length < 2) return part(p, '$label*', other, again: true);
      final half = p.chunks.length ~/ 2;
      final halves = await Future.wait([
        part(partOf(input, p.chunks.sublist(0, half)), '${label}a', other, again: true),
        part(partOf(input, p.chunks.sublist(half)), '${label}b', other, again: true),
      ]);
      return [...halves[0], ...halves[1]];
    }

    final List<List<(DigestInput, DigestOutput, Set<String>)>> done;
    try {
      done = await Future.wait([
        for (final (i, c) in chunks.indexed) part(partOf(input, c), '${i + 1}', plan.model),
      ], eagerError: true);
    } on DigestInvalid catch (e) {
      stopped = true;
      log.log(_tag, LogLevel.info, 'digest rejected: a part failed the checks, ${_secs(watch)} s');
      return DigestRejected(e.errors);
    } catch (_) {
      stopped = true;
      log.log(_tag, LogLevel.info, 'digest stopped after ${_secs(watch)} s');
      rethrow;
    }
    final outs = [for (final d in done) ...d];
    final models = {for (final o in outs) ...o.$3};
    final merged = await _merge(input, [for (final o in outs) (o.$1, o.$2)], beforeRequest: beforeRequest, models: models);
    log.log(_tag, LogLevel.info, 'digest done: ${outs.length} parts, ${_chars(input.turns)} chars, ${_secs(watch)} s');
    return DigestOk(merged, models: models);
  }

  DigestPart _info(DigestInput p, String label, int total) => DigestPart(
        number: int.tryParse(label.replaceAll(RegExp(r'\D'), '')) ?? 1,
        of: total,
        startMs: p.turns.first.startMs,
        endMs: p.turns.last.endMs,
      );

  static String _secs(Stopwatch w) => (w.elapsedMilliseconds / 1000).toStringAsFixed(1);

  /// One request; on a validation failure one retry with the error text.
  Future<DigestResult> _ask(
    DigestInput input,
    String useModel, {
    void Function()? beforeRequest,
    required String label,
    DigestPart? part,
  }) async {
    final messages = buildDigestMessages(input, part: part);
    final schema = digestJsonSchema(input.speakerIds, userSpeakerId: input.userSpeakerId);
    final chars = _chars(input.turns);
    final limit = timeoutFor(chars);
    List<String>? lastErrors;
    for (var attempt = 0; attempt < 2; attempt++) {
      // Validation can request a second response after ownership changed.
      beforeRequest?.call();
      final watch = Stopwatch()..start();
      final ChatResult res;
      try {
        res = await llm.chat(
          model: useModel,
          messages: messages,
          jsonSchema: schema,
          schemaName: 'call_digest',
          temperature: 0.1,
          reasoningEffort: 'low',
          timeout: limit,
        );
      } on Object catch (e) {
        log.log(_tag, LogLevel.info, 'digest part $label: ${e is ApiError ? 'ApiError ${e.status}' : e.runtimeType} after '
            '${_secs(watch)} s ($chars chars, limit ${limit.inSeconds} s, ${FireworksModels.short(useModel)})');
        rethrow;
      }
      try {
        final out = validateDigest(res.content, input);
        log.log(_tag, LogLevel.info, 'digest part $label: ok in ${_secs(watch)} s ($chars chars, '
            '${FireworksModels.short(useModel)})');
        return DigestOk(out, models: {useModel});
      } on DigestInvalid catch (e) {
        lastErrors = e.errors;
        log.log(_tag, LogLevel.info, 'digest part $label: ${e.errors.length} problems after ${_secs(watch)} s');
        messages
          ..add(res.message)
          ..add({
            'role': 'user',
            'content': 'Your answer failed validation:\n- ${e.errors.join('\n- ')}\nReturn the corrected JSON only.',
          });
      }
    }
    return DigestRejected(lastErrors ?? const []);
  }

  // -------------------------------------------------------------------------
  // Merging the parts
  // -------------------------------------------------------------------------

  /// The parts as one digest of the whole Call. Passages, entities and scam
  /// signals add up. The User's speaker id is the one the parts agree on, or
  /// unknown when two parts name different ids with some confidence (a
  /// wrong side tells the wrong person they owe money). A part that did not
  /// know the sides only guessed who owes its Promises, so they stay
  /// Possible Promises for the User to check. A Promise said again in a
  /// later part is kept once, by the same rule as the commit
  /// ([promisesSaidOnce]). The three summary lines come from one small
  /// request over the parts' own, and so does the recap; if that request
  /// fails, the summary is joined from the parts and there is no recap (a
  /// joined recap can keep an early price and drop the final agreement).
  /// [models] gets the merge request's model when its answer is used.
  Future<DigestOutput> _merge(
    DigestInput input,
    List<(DigestInput, DigestOutput)> parts, {
    void Function()? beforeRequest,
    Set<String>? models,
  }) async {
    final outs = [for (final p in parts) p.$2];
    final (speaker, confidence) = mergeSpeaker(input, outs);
    final twoSpeakers = input.speakerIds.length == 2;
    final all = <DigestPromise>[];
    for (final out in outs) {
      // A part that took the other id for the User has every side swapped.
      final flip = twoSpeakers &&
          speaker != 'unknown' &&
          out.userSpeakerId != 'unknown' &&
          out.userSpeakerId != speaker;
      // A part that did not know the sides guessed owed_by: the merged
      // speaker must not make that guess look sure.
      final guessed = speaker != 'unknown' && out.userSpeakerId == 'unknown';
      for (final p in out.promises) {
        var q = flip ? p.withOwedBy(p.owedBy == OwedBy.user ? OwedBy.other : OwedBy.user) : p;
        if (guessed && q.confidence > unsupportedPromiseConfidence) q = q.withConfidence(unsupportedPromiseConfidence);
        all.add(q);
      }
    }
    final promises = promisesSaidOnce(all, input.callStartMs).toList();
    final entities = [for (final o in outs) ...o.entities];
    final turnText = {for (final t in input.turns) t.idx: t.text};
    // The surest Other party that says something, from a part that did not
    // mix up the sides; else the first given.
    DigestOtherParty? other;
    for (final o in outs) {
      if (speaker != 'unknown' && o.userSpeakerId != 'unknown' && o.userSpeakerId != speaker) continue;
      final c = o.otherParty;
      if (c == null) continue;
      bool says(DigestOtherParty x) => x.nameSaid != null || x.role != null || x.org != null;
      if (other == null || (says(c) && (!says(other) || c.confidence > other.confidence))) other = c;
    }
    var summary = <String>[];
    String? recap;
    try {
      beforeRequest?.call();
      (summary, recap) = await _mergeSummary(input, outs, speaker);
      models?.add(model);
    } on Object catch (e) {
      if (e is! ApiError && e is! ApiTimeout && e is! DigestInvalid) rethrow;
      log.log(_tag, LogLevel.info, 'digest merge: ${e.runtimeType}; joined the parts instead, no recap');
    }
    if (summary.length != 3) {
      summary = [
        outs.first.summary.first,
        _cap(outs.map((o) => o.summary.length > 1 ? o.summary[1] : '').where((s) => s.isNotEmpty).join(' ')),
        outs.last.summary.last,
      ];
      recap = null;
    }
    final passages = [for (final o in outs) ...o.passages]..sort((a, b) => a.id.compareTo(b.id));
    return DigestOutput(
      userSpeakerId: speaker,
      speakerConfidence: speaker == 'unknown' ? 0 : confidence,
      summary: summary,
      passages: passages,
      entities: entities,
      promises: promises,
      otherParty: other,
      recapDraft: _validateRecap(recap, input, turnText, entities, promises),
      scamSignals: [for (final o in outs) ...o.scamSignals],
    );
  }

  static String _cap(String s) {
    if (s.length <= 280) return s;
    final cut = s.lastIndexOf(' ', 279);
    return '${s.substring(0, cut > 100 ? cut : 279)}…';
  }

  /// The User's speaker id over all parts, and its confidence.
  static (String, double) mergeSpeaker(DigestInput input, List<DigestOutput> outs) {
    if (input.userSpeakerId case final String id) return (id, 1);
    final best = <String, double>{};
    for (final o in outs) {
      if (o.userSpeakerId == 'unknown') continue;
      best[o.userSpeakerId] = math.max(best[o.userSpeakerId] ?? 0, o.speakerConfidence);
    }
    if (best.isEmpty) return ('unknown', 0);
    final ranked = best.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    if (ranked.length > 1 && ranked[1].value >= 0.5) return ('unknown', 0);
    return (ranked.first.key, ranked.first.value);
  }


  /// Three lines and a recap for the whole Call, from the parts' own.
  Future<(List<String>, String?)> _mergeSummary(DigestInput input, List<DigestOutput> outs, String speaker) async {
    final system = [
      'You join the notes of consecutive parts of one phone call into notes for the whole call.',
      'summary_en: exactly three lines for the whole call: who, what, next.',
      'recap_draft: one recap for the whole call in the same form as the parts\' ("As discussed:" then one line per '
          'detail, at most 7 lines). When a price, quantity or day changed between parts, give only the last one. '
          'Never add a detail or a number that is not in the parts. null when no part has a recap.',
      if (speaker == 'unknown') 'It is not known which side is the User: name neither side, write "one side" and "the other side".',
    ].join('\n');
    final body = {
      'parts': [
        for (final o in outs) {'summary_en': o.summary, 'recap_draft': o.recapDraft},
      ],
    };
    final chars = jsonEncode(body).length;
    final res = await llm.chat(
      model: model,
      messages: [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': jsonEncode(body)},
      ],
      jsonSchema: _mergeSchema,
      schemaName: 'call_digest_merge',
      temperature: 0.1,
      reasoningEffort: 'low',
      timeout: timeoutFor(chars),
    );
    final Map<String, dynamic> j;
    try {
      j = decodeJsonContent(res.content);
    } catch (_) {
      throw DigestInvalid(['the merge answer is not valid JSON']);
    }
    final lines = j['summary_en'];
    final summary = [
      if (lines is List)
        for (final s in lines)
          if (s is String && s.trim().isNotEmpty) s.trim(),
    ];
    if (summary.length != 3) throw DigestInvalid(['summary_en must have exactly 3 lines']);
    final recap = j['recap_draft'];
    return (summary, recap is String ? recap : null);
  }

  static const Map<String, dynamic> _mergeSchema = {
    'type': 'object',
    'additionalProperties': false,
    'required': ['summary_en', 'recap_draft'],
    'properties': {
      'summary_en': {
        'type': 'array',
        'items': {'type': 'string'},
        'minItems': 3,
        'maxItems': 3,
      },
      'recap_draft': {
        'type': ['string', 'null'],
      },
    },
  };
}

class _Stopped implements Exception {}

/// At most [n] requests at a time.
class _Slots {
  _Slots(this._free);
  int _free;
  final _waiting = Queue<Completer<void>>();

  Future<void> take() {
    if (_free > 0) {
      _free--;
      return Future.value();
    }
    final c = Completer<void>();
    _waiting.add(c);
    return c.future;
  }

  void give() {
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
    } else {
      _free++;
    }
  }
}
