/// In-call assist (design "Answer on the call, check the rate after", 19 Dec,
/// builder 1 "Live", December 20 cut). Plain Dart, on the phone only: no
/// model, no network, no writes.
///
/// Three things come out of a live call's final segments:
///
/// 1. **One automatic Quick answer** ([LiveAssist] with
///    [LiveAssistKind.answer]): when the latest finals read as a question, the
///    same Person's Memory is searched locally ([AssistLookup]): an open
///    Promise first, then their latest quote for the thing asked about, then a
///    past Passage, then an approved Pitch Note section. The answer carries its
///    source and date ([AssistAnswer.label], e.g. "Memory · 12 Dec").
/// 2. **A changed quote** ([LiveAssistKind.quote]): the price just said differs
///    from this Person's last quote for the same item, unit and grade
///    ([quoteChange]). The Trust level never changes for it.
/// 3. **A research suggestion** ([ResearchSuggestion]): someone said they will
///    check a public rate ("Main Pune ka TMT rate check karke batata hoon",
///    "let me find out the price of cement"). Hindi, Hinglish and English, with
///    negation ("check mat karo", "already checked") handled.
///
/// ## Research suggestion contract (consumed by builder 3, app/lib/research/)
///
/// ```dart
/// // Core, in the Guard isolate:
/// Stream<ResearchSuggestion> CallBrain.researchSuggestions;   // broadcast
/// // App, in the Guard isolate (GuardBrain forwards the same values):
/// Stream<ResearchSuggestion> GuardBrain.researchSuggestions;  // broadcast
/// // App, in the main isolate (FlutterForegroundTask data), two messages:
/// {'type': ResearchSuggestion.messageType,  'suggestion': s.toJson()} // detected
/// {'type': ResearchSuggestion.openMessageType, 'suggestion': s.toJson()} // User tapped "Look this up" on the overlay
/// // Decode with ResearchSuggestion.fromJson (null on anything malformed).
/// ```
///
/// A suggestion holds typed, validated public fields only ([item], [grade],
/// [location], [unit]): never transcript text, names, numbers or quotes.
/// [ResearchSuggestion.query] builds the outbound text from those fields
/// alone ("TMT 10 mm Fe500 Pune INR per kg"). [ResearchSuggestion.missing]
/// lists what the confirm form must ask for. Live finals do not prove who
/// spoke, so a live suggestion's [ResearchSuggestion.initiator] is
/// [ResearchInitiator.unknown]: show "Look this up?", never a fixed task.
/// Nothing is searched until the User confirms the exact query. Private
/// people's calls never produce one (the brain stops before it reads a
/// word). Replay calls produce them with [ResearchSuggestion.replay] true;
/// label them and keep them out of Today.
library;

import 'dart:math' show Random, min;

import '../dto/live.dart' show LastQuote;
import '../memory/database.dart';
import '../memory/models.dart' show PersonRow;
import '../memory/tasks.dart' show firmPromiseConfidence;
import '../memory/topics.dart' show shownPersonName;
import '../memory/values.dart' show formatRupees;
import '../retrieval/pitch_matcher.dart' show PitchSection;
import '../retrieval/quote_matcher.dart' show QuoteMatcher, othersCalls;
import '../retrieval/quote_words.dart';

// ---------------------------------------------------------------------------
// Research suggestion contract
// ---------------------------------------------------------------------------

/// What a research task looks up. Live detection emits [price] only in the
/// December 20 cut; [publicFact] is for the manual form.
enum ResearchKind { price, publicFact }

/// Who asked for the lookup. Live finals carry no reliable speaker, so a live
/// suggestion is [unknown].
enum ResearchInitiator { user, otherParty, unknown }

/// The typed fields a price lookup needs.
enum ResearchField { item, grade, unit, location }

/// A local, unconfirmed suggestion to look up a public rate. Immutable.
class ResearchSuggestion {
  const ResearchSuggestion({
    required this.id,
    required this.sequence,
    required this.callToken,
    required this.kind,
    required this.detectedAtMs,
    this.initiator = ResearchInitiator.unknown,
    this.offer = false,
    this.item,
    this.grade,
    this.location,
    this.unit,
    this.replay = false,
  });

  /// Main-isolate message type for a new suggestion.
  static const messageType = 'researchSuggestion';

  /// Main-isolate message type when the User taps "Look this up" on the
  /// overlay: open the confirm form for it.
  static const openMessageType = 'researchOpen';

  /// The JSON shape version.
  static const version = 1;

  /// Random and opaque. Deduplicate manual requests by it.
  final String id;

  /// Increases by one for every suggestion this Guard emits.
  final int sequence;

  /// The live session token of the Call it came from: random, opaque and
  /// meaningless after the Call. For deduplication only (Call plus fields).
  final String callToken;
  final ResearchKind kind;

  /// Wall time it was detected (Unix ms).
  final int detectedAtMs;
  final ResearchInitiator initiator;

  /// Phrased as an offer to check ("check karke batata hoon", "let me find
  /// out"), rather than a request ("rate check karo"). Not proof of who spoke.
  final bool offer;

  /// "TMT", "cement". Letters, digits and spaces, at most 40 characters.
  final String? item;

  /// "10 mm Fe500", "53 grade", "OPC".
  final String? grade;

  /// A city, "Pune".
  final String? location;

  /// A unit key label, "kg", "ton", "bag", "sq ft".
  final String? unit;

  /// From a replayed call: label it, keep it out of Today.
  final bool replay;

  /// What the confirm form must still ask for.
  Set<ResearchField> get missing => {
    if (item == null) ResearchField.item,
    if (grade == null) ResearchField.grade,
    if (unit == null) ResearchField.unit,
    if (location == null) ResearchField.location,
  };

  /// The outbound search text, from the typed fields alone:
  /// "TMT 10 mm Fe500 Pune INR per kg". Null without an item.
  String? get query {
    if (item == null) return null;
    return [
      item,
      ?grade,
      ?location,
      if (kind == ResearchKind.price) unit == null ? 'INR' : 'INR per $unit',
    ].join(' ');
  }

  Map<String, Object?> toJson() => {
    'v': version,
    'id': id,
    'seq': sequence,
    'call': callToken,
    'kind': kind.name,
    'at': detectedAtMs,
    'initiator': initiator.name,
    'offer': offer,
    'item': ?item,
    'grade': ?grade,
    'location': ?location,
    'unit': ?unit,
    'replay': replay,
  };

  /// Null for anything malformed or from another version. Every text field
  /// is validated again: the message crossed an isolate.
  static ResearchSuggestion? fromJson(Object? j) {
    if (j is! Map || j['v'] != version) return null;
    final id = j['id'], seq = j['seq'], call = j['call'], at = j['at'];
    final kind = ResearchKind.values.where((k) => k.name == j['kind']).firstOrNull;
    final initiator = ResearchInitiator.values.where((k) => k.name == j['initiator']).firstOrNull;
    if (id is! String || id.isEmpty || seq is! int || call is! String || at is! int || kind == null || initiator == null) {
      return null;
    }
    String? field(String key) {
      final v = j[key];
      if (v == null) return null;
      return v is String ? safeResearchField(v) : null;
    }

    return ResearchSuggestion(
      id: id,
      sequence: seq,
      callToken: call,
      kind: kind,
      detectedAtMs: at,
      initiator: initiator,
      offer: j['offer'] == true,
      item: field('item'),
      grade: field('grade'),
      location: field('location'),
      unit: field('unit'),
      replay: j['replay'] == true,
    );
  }
}

/// A public research field as typed: letters, digits, spaces and hyphens,
/// 1 to 40 characters, no run of five or more digits (a number or an
/// account), no "@". Null when it fails.
String? safeResearchField(String raw) {
  final s = raw.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (s.isEmpty || s.length > 40) return null;
  if (!RegExp(r'^[\p{L}\p{M}\p{N} \-.]+$', unicode: true).hasMatch(s)) return null;
  if (RegExp(r'\p{N}{5,}', unicode: true).hasMatch(s.replaceAll(' ', ''))) return null;
  return s;
}

// ---------------------------------------------------------------------------
// Live assist events (Guard -> overlay)
// ---------------------------------------------------------------------------

enum LiveAssistKind {
  /// A Memory-backed answer for the Quick answer slot.
  answer,

  /// Something worth knowing that nobody asked for ([InCallTips]): in the
  /// same slot, with [LiveAssist.answer] set.
  tip,

  /// "Look this up?" for a [ResearchSuggestion].
  research,

  /// The slot empties (stale, privacy change, speaker loss, call end).
  clear,

  /// The verified difference for the price on screen: [LiveAssist.changedQuote]
  /// is the prior quote when the new price differs for the same item, unit
  /// and grade, null when it does not (or no longer does).
  quote,
}

enum AssistSource {
  promise,
  quote,
  memory,
  pitch,

  /// Whether the dates this Person gave before were kept.
  word,

  /// What someone else said about the same thing, on another call.
  topic,

  /// What the User already promised for the day just said.
  busy,

  /// Quote terms nobody has said yet on this call.
  terms,

  /// A date or a term that differs from what this Person said before.
  changed,

  /// The call is wrapping up: what was said, in [AssistAnswer.lines].
  closing,
}

/// One local answer and where it came from.
class AssistAnswer {
  const AssistAnswer({
    required this.source,
    required this.text,
    this.detail,
    this.sourceAtMs,
    this.callId,
    this.atMs,
    this.noteId,
    this.heading,
    this.passageId,
    this.promiseId,
    this.spoken,
    this.lines = const [],
  });

  final AssistSource source;

  /// For [AssistSource.closing], under [text]: up to three lines.
  final List<String> lines;

  /// First line: short, the evidence's own amount where there is one.
  final String text;

  /// Second line, optional.
  final String? detail;

  /// When the source Call started (Unix ms), for the date in the label.
  final int? sourceAtMs;

  /// The past Call and moment to open ("See that call"). Null for a Note.
  final int? callId;
  final int? atMs;

  /// The Pitch Note and its section heading; for [AssistSource.changed], the
  /// Promise in its own words.
  final int? noteId;
  final String? heading;
  final int? passageId;
  final int? promiseId;

  /// One short sentence for the User's earbuds. Null: show it, say nothing.
  final String? spoken;

  /// "Memory · 12 Dec", "Promise · 12 Dec", "Pitch Note · Delivery".
  String get label => switch (source) {
    AssistSource.pitch => 'Pitch Note${heading == null || heading!.isEmpty ? '' : ' · $heading'}',
    AssistSource.promise => 'Promise${_day(sourceAtMs)}',
    AssistSource.quote || AssistSource.memory => 'Memory${_day(sourceAtMs)}',
    AssistSource.word => 'Dates they gave before',
    AssistSource.topic => 'Another call${_day(sourceAtMs)}',
    AssistSource.busy => 'Your Promises',
    AssistSource.terms || AssistSource.closing => 'This call',
    AssistSource.changed => 'Their call${_day(sourceAtMs)}${heading == null || heading!.isEmpty ? '' : ' · $heading'}',
  };

  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  static String _day(int? ms) => ms == null ? '' : ' · ${dayOf(ms)}';

  /// "12 Dec" in the phone's zone, as the app's screens date a Call. The
  /// label and the spoken line give the same day.
  static String dayOf(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    return '${d.day} ${_months[d.month - 1]}';
  }

  AssistAnswer _spoken(String line) => AssistAnswer(
    source: source,
    text: text,
    detail: detail,
    sourceAtMs: sourceAtMs,
    callId: callId,
    atMs: atMs,
    passageId: passageId,
    promiseId: promiseId,
    spoken: line,
  );

  /// The same evidence: a repeat need not be shown again.
  String get key => '${source.name}:${promiseId ?? passageId ?? noteId ?? callId}:$text'
      '${source == AssistSource.changed ? ':$detail' : ''}${lines.isEmpty ? '' : ':${lines.join('|')}'}';

  Map<String, Object?> toJson() => {
    'source': source.name,
    'text': text,
    'detail': ?detail,
    'sourceAt': ?sourceAtMs,
    'callId': ?callId,
    'atMs': ?atMs,
    'noteId': ?noteId,
    'heading': ?heading,
    'spoken': ?spoken,
    if (lines.isNotEmpty) 'lines': lines,
  };

  static AssistAnswer? fromJson(Object? j) {
    if (j is! Map) return null;
    final source = AssistSource.values.where((s) => s.name == j['source']).firstOrNull;
    final text = j['text'];
    if (source == null || text is! String) return null;
    int? n(String k) => j[k] is int ? j[k] as int : null;
    return AssistAnswer(
      source: source,
      text: text,
      detail: j['detail'] is String ? j['detail'] as String : null,
      sourceAtMs: n('sourceAt'),
      callId: n('callId'),
      atMs: n('atMs'),
      noteId: n('noteId'),
      heading: j['heading'] is String ? j['heading'] as String : null,
      spoken: j['spoken'] is String ? j['spoken'] as String : null,
      lines: [if (j['lines'] case final List<Object?> l) ...l.whereType<String>()],
    );
  }
}

/// One Guard -> overlay assist event for the call named by [token].
class LiveAssist {
  const LiveAssist({
    required this.token,
    required this.sequence,
    required this.kind,
    this.answer,
    this.research,
    this.changedQuote,
    this.possible = true,
    this.replay = false,
  });

  final String token;

  /// Per call, increasing. The overlay ignores an older one.
  final int sequence;
  final LiveAssistKind kind;
  final AssistAnswer? answer;
  final ResearchSuggestion? research;
  final LastQuote? changedQuote;

  /// Live finals do not prove who asked: "Possible question".
  final bool possible;
  final bool replay;

  Map<String, Object?> toJson() => {
    'token': token,
    'seq': sequence,
    'kind': kind.name,
    if (answer != null) 'answer': answer!.toJson(),
    if (research != null) 'research': research!.toJson(),
    if (changedQuote != null) 'changedQuote': changedQuote!.toJson(),
    'possible': possible,
    'replay': replay,
  };

  static LiveAssist? fromJson(Object? j) {
    if (j is! Map) return null;
    final kind = LiveAssistKind.values.where((k) => k.name == j['kind']).firstOrNull;
    final token = j['token'], seq = j['seq'];
    if (kind == null || token is! String || seq is! int) return null;
    final answer = AssistAnswer.fromJson(j['answer']);
    final research = ResearchSuggestion.fromJson(j['research']);
    if ((kind == LiveAssistKind.answer || kind == LiveAssistKind.tip) && answer == null) return null;
    if (kind == LiveAssistKind.research && research == null) return null;
    LastQuote? quote;
    final q = j['changedQuote'];
    if (q is Map) {
      try {
        quote = LastQuote.fromJson(q.cast<String, Object?>());
      } on Object {
        return null;
      }
    }
    return LiveAssist(
      token: token,
      sequence: seq,
      kind: kind,
      answer: answer,
      research: research,
      changedQuote: quote,
      possible: j['possible'] != false,
      replay: j['replay'] == true,
    );
  }
}

// ---------------------------------------------------------------------------
// Words
// ---------------------------------------------------------------------------

final _tokenRe = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);

/// Lower-case word tokens, Devanagari digits as 0 to 9, nukta folded.
List<String> assistTokens(String text) => [
  for (final m in _tokenRe.allMatches(cleanText(text))) normaliseWord(m[0]!),
];

Set<String> _w(String words) => {for (final w in words.split(RegExp(r'\s+'))) if (w.isNotEmpty) normaliseWord(w)};

/// Interrogatives in Hinglish, Hindi, Marathi, Tamil and Bengali.
final _askWords = _w(
  'kitna kitne kitni kitna kab kaise kaisa kaisi kaun kaunsa konsa kaunsi konsi kahan kahaan kidhar kyun kyon '
  'कितना कितने कितनी कब कैसे कैसा कैसी कौन कौनसा कौनसी कहां कहाँ किधर क्यों '
  'किती कधी केव्हा कुठे '
  'எவ்வளவு எப்போ எப்போது எங்கே எத்தனை '
  'কত কখন কোথায় কেমন',
);

/// "kya", "what": a question with at least one more word.
final _whatWords = _w('kya kyaa क्या काय என்ன কী কি');

/// English openers of a question.
final _whStart = _w('what whats when where which who whom whose how why will would can could do does did is are shall should');

/// "rate batao": a request for information.
final _tellWords = _w('batao bataiye bataye bataiyega btao bata batana बताओ बताइए बताइये बताएं बताना सांगा');

/// "kitna bhi": whatever, not a question.
final _indefinite = _w('bhi भी');

/// Acknowledgements on their own are never a question.
final _acks = _w(
  'ok okay okk haan han haanji ha ji hmm hm accha acha achha theek thik hai right sure fine yes yeah yep no nahi '
  'thanks thank you ठीक है हाँ हां जी अच्छा हम्म बरं होय சரி ஆமா হ্যাঁ ঠিক',
);

/// Reported or quoted questions: "he asked", "usne pucha", "keh raha tha".
final _reported = [
  RegExp(r'\b(he|she|they|someone|customer|you)\s+(asked|was asking|said)\b'),
  RegExp(r'\basked\s+(me|him|her|if|whether|about)\b'),
  RegExp(r'\b(usne|unhone|woh|wo|vo)\s+(pucha|poocha|puchha|poochha|bola|kaha)\b'),
  RegExp(r'\b(puch|pooch|puchh|poochh|bol|keh|kah)\s*(raha|rahi|rahe)\s+(tha|thi|the)\b'),
  RegExp('(पूछा|पूछ रहा था|पूछ रही थी|कह रहा था|बोल रहा था)'),
  RegExp('["“”«»]'),
];

/// "koi sawaal nahi", "don't ask", "mat poocho".
final _noAsk = [
  RegExp(r'\b(koi|kuch)\s+(sawal|sawaal|question)?\s*(nahi|nahin)\b'),
  RegExp(r"\b(no questions?|don'?t ask|nothing to ask|not asking)\b"),
  RegExp(r'\bmat\s+(pucho|poocho|puchho|poochho)\b'),
  RegExp('(मत पूछो|कुछ नहीं पूछना|कोई सवाल नहीं)'),
];

final _priceWords = _w(
  'rate rates price prices pricing cost costs bhav bhaav bhaw daam dam keemat kimat '
  'भाव रेट दाम कीमत मूल्य दर किंमत விலை রেট দাম',
);

/// A question about how much: the quote source applies.
final _howMuch = _w('kitna kitne kitni lagega padega कितना कितने कितनी लगेगा पड़ेगा किती எவ்வளவு কত');

/// Whether [text] reads as a question to answer. Final segments only. Not
/// proof of who asked.
bool isAssistQuestion(String text) {
  final lower = cleanText(text).toLowerCase().trim();
  if (lower.isEmpty) return false;
  final tokens = assistTokens(lower);
  if (tokens.isEmpty) return false;
  if (tokens.every(_acks.contains)) return false;
  if (_reported.any((r) => r.hasMatch(lower)) || _noAsk.any((r) => r.hasMatch(lower))) return false;
  if (lower.contains('?') || lower.contains('？')) return true;
  for (final (i, t) in tokens.indexed) {
    if (_askWords.contains(t)) {
      // "kitna bhi ho": whatever it costs.
      if (i + 1 < tokens.length && _indefinite.contains(tokens[i + 1])) continue;
      return true;
    }
  }
  if (tokens.length >= 2 && tokens.any(_whatWords.contains)) return true;
  if (tokens.length >= 3 && _whStart.contains(tokens.first)) return true;
  if (tokens.length >= 2 && tokens.any(_tellWords.contains)) return true;
  return false;
}

// ---------------------------------------------------------------------------
// Research intent
// ---------------------------------------------------------------------------

/// "check", "pata", "find out": a lookup.
final _lookupVerbs = _w(
  'check confirm verify pata maloom malum enquire enquiry inquire search dhundh dhoondh khoj tapas dekh '
  'पता चेक मालूम कन्फर्म खोज ढूंढ तपास देख',
);

/// The second half of a Hinglish lookup: "karke", "karunga", "batata".
final _lookupActs = _w(
  'kar karke karkar karunga karungi karenge karta karti karte karo kariye karna kare lunga lenge lo lagata lagake lagao '
  'batata batati bataunga bataungi batayenge bataenge bolta bolunga sangto '
  'कर करके करता करती करते करूंगा करूँगा करेंगे करो करिए कीजिए करना लगाता लगाओ बताता बताती बताऊंगा बताऊँगा बताएंगे '
  'करून सांगतो सांगते',
);

/// English: "let me check", "I'll find out", "can you check".
final _englishIntent = _w('let me ll will can could please need to going lemme gonna');

/// The phrasing of an offer to check: "batata hoon", "karunga".
final _offerWords = _w(
  'batata batati bataunga bataungi batayenge bataenge bolta bolunga karunga karungi karenge lunga sangto '
  'बताता बताती बताऊंगा बताऊँगा बताएंगे करूंगा करूँगा करेंगे सांगतो',
);

/// Negation and "already done" within reach of the lookup.
final _negation = _w(
  'nahi nahin mat not dont don didn won haven never already chuka chuki chuke liya rehne rahne '
  'नहीं नही मत चुका चुकी चुके लिया रहने नको नाही',
);

/// Past tense: "I checked", "found out". Already done, nothing to suggest.
final _pastLookup = _w('checked confirmed verified searched found');

/// Private account checks, never a public lookup.
final _privateWords = _w(
  'balance account khata otp pin password kyc upi bank statement passbook loan emi salary pan aadhaar card '
  'बैलेंस खाता अकाउंट ओटीपी पिन बैंक पासवर्ड',
);

/// Reminders without a public question.
final _reminderWords = _w('remind reminder yaad याद');

/// Words that are part of the lookup phrasing, never the item.
final _notItem = {
  ..._lookupVerbs, ..._lookupActs, ..._englishIntent, ..._negation, ..._priceWords, ..._w(
    'find out look up into me let market going current latest today aaj abhi kal local bazaar bazar mandi wholesale '
    'retail per of for in the a an at on with about from kitna chal raha rahi hai karke batata hoon main mai ham hum '
    'जानकारी बाजार मंडी आज अभी',
  ),
};

const _cities = {
  'pune': 'Pune', 'पुणे': 'Pune', 'mumbai': 'Mumbai', 'bombay': 'Mumbai', 'मुंबई': 'Mumbai', 'delhi': 'Delhi',
  'दिल्ली': 'Delhi', 'nagpur': 'Nagpur', 'नागपुर': 'Nagpur', 'nashik': 'Nashik', 'नाशिक': 'Nashik', 'thane': 'Thane',
  'ठाणे': 'Thane', 'aurangabad': 'Aurangabad', 'kolhapur': 'Kolhapur', 'solapur': 'Solapur', 'surat': 'Surat',
  'ahmedabad': 'Ahmedabad', 'अहमदाबाद': 'Ahmedabad', 'jaipur': 'Jaipur', 'जयपुर': 'Jaipur', 'indore': 'Indore',
  'इंदौर': 'Indore', 'bhopal': 'Bhopal', 'lucknow': 'Lucknow', 'लखनऊ': 'Lucknow', 'kanpur': 'Kanpur', 'patna': 'Patna',
  'पटना': 'Patna', 'kolkata': 'Kolkata', 'calcutta': 'Kolkata', 'कोलकाता': 'Kolkata', 'chennai': 'Chennai',
  'சென்னை': 'Chennai', 'bangalore': 'Bengaluru', 'bengaluru': 'Bengaluru', 'hyderabad': 'Hyderabad',
  'हैदराबाद': 'Hyderabad', 'noida': 'Noida', 'gurgaon': 'Gurugram', 'gurugram': 'Gurugram', 'ghaziabad': 'Ghaziabad',
  'faridabad': 'Faridabad', 'ludhiana': 'Ludhiana', 'chandigarh': 'Chandigarh', 'raipur': 'Raipur', 'ranchi': 'Ranchi',
  'vadodara': 'Vadodara', 'baroda': 'Vadodara', 'rajkot': 'Rajkot', 'coimbatore': 'Coimbatore', 'madurai': 'Madurai',
  'visakhapatnam': 'Visakhapatnam', 'vizag': 'Visakhapatnam', 'kochi': 'Kochi', 'goa': 'Goa', 'agra': 'Agra',
  'varanasi': 'Varanasi', 'meerut': 'Meerut', 'jodhpur': 'Jodhpur', 'udaipur': 'Udaipur', 'jalna': 'Jalna',
  'raigad': 'Raigad', 'satara': 'Satara', 'sangli': 'Sangli', 'ahmednagar': 'Ahmednagar', 'latur': 'Latur',
};

const _unitTokens = {
  'kg': 'kg', 'kgs': 'kg', 'kilo': 'kg', 'kilos': 'kg', 'kilogram': 'kg', 'किलो': 'kg', 'ton': 'ton', 'tons': 'ton',
  'tonne': 'ton', 'tonnes': 'ton', 'टन': 'ton', 'quintal': 'quintal', 'क्विंटल': 'quintal', 'bag': 'bag', 'bags': 'bag',
  'bori': 'bag', 'बोरी': 'bag', 'katta': 'bag', 'piece': 'piece', 'pieces': 'piece', 'pcs': 'piece', 'nag': 'piece',
  'नग': 'piece', 'sqft': 'sq ft', 'litre': 'litre', 'liter': 'litre', 'लीटर': 'litre', 'metre': 'm', 'meter': 'm',
  'मीटर': 'm', 'box': 'box', 'boxes': 'box', 'peti': 'box', 'brass': 'brass', 'ब्रास': 'brass', 'trolley': 'trolley',
};

final _feGrade = RegExp(r'\bfe\s*-?\s*(\d{3})\s*(d)?\b', caseSensitive: false);
final _mmSize = RegExp(
  r'(?<![\d.])(\d{1,3}(?:\.\d+)?)\s*(?:mm|एमएम|मिमी|(sut|soot|सूत)(?![\p{L}\p{M}]))',
  caseSensitive: false,
  unicode: true,
);

/// A sut is 1/8 inch. Bars go by the round size: 4 sut is sold as 12 mm.
String _sutInMm(String sut) => const {'4': '12', '6': '20'}[sut] ?? '${(double.parse(sut) * 25.4 / 8).round()}';
final _cementGrade = RegExp(r'\b(\d{2})\s*(grade|ग्रेड)', caseSensitive: false);
final _cementType = RegExp(r'\b(opc|ppc|psc)\b', caseSensitive: false);

/// Grades and sizes said in [text]: "10 mm", "Fe500", "53 grade", "OPC".
List<String> gradesIn(String text) {
  final t = cleanText(text);
  return [
    for (final m in _mmSize.allMatches(t)) '${m[2] == null ? m[1] : _sutInMm(m[1]!)} mm',
    for (final m in _feGrade.allMatches(t)) 'Fe${m[1]}${m[2] == null ? '' : 'D'}',
    for (final m in _cementGrade.allMatches(t)) '${m[1]} grade',
    for (final m in _cementType.allMatches(t)) m[1]!.toUpperCase(),
  ];
}

String _gradeKind(String g) => g.endsWith(' mm')
    ? 'size'
    : g.startsWith('Fe')
    ? 'fe'
    : g.endsWith(' grade')
    ? 'grade'
    : 'type';

/// The grades and sizes [text] is about: its own, and for a kind it does not
/// name, those of the last of the [earlier] lines that does.
Set<String> liveGrades(String text, List<String> earlier) {
  final out = <String>{};
  for (final line in [text, ...earlier.reversed]) {
    final known = {...out.map(_gradeKind)};
    out.addAll(gradesIn(line).where((g) => !known.contains(_gradeKind(g))));
  }
  return out;
}

/// Whether two sets from [gradesIn] name different things: a size, a steel
/// grade, a cement grade or a cement type said on both sides, with no value
/// in common. "10 mm" against "Fe500" is no conflict.
bool gradesConflict(Iterable<String> a, Iterable<String> b) {
  for (final k in {...a.map(_gradeKind)}) {
    final x = {for (final g in a) if (_gradeKind(g) == k) g}, y = {for (final g in b) if (_gradeKind(g) == k) g};
    if (y.isNotEmpty && x.intersection(y).isEmpty) return true;
  }
  return false;
}

/// The typed fields of a research need, before it gets an id.
typedef ResearchDraft = ({
  ResearchKind kind,
  bool offer,
  String? item,
  String? grade,
  String? location,
  String? unit,
});

/// A research need in [text], or null. [earlier] is the previous final of
/// the same call within a few seconds, for a subject said just before ("TMT
/// ka rate kya hai?" then "main check karke batata hoon"). [names] are the
/// Person's own name words, never an item.
ResearchDraft? detectResearch(String text, {String? earlier, Iterable<String> names = const []}) {
  if (assistTokens(text).isEmpty) return null;
  final lower = cleanText(text).toLowerCase();
  final english = RegExp(r'\b(find out|look up|look into|going rate|market rate|check (the|on|what))\b').hasMatch(lower);
  var at = -1;
  var offer = false;
  // Clause by clause: "rate pata nahi, main check karke batata hoon" is a
  // lookup; the "nahi" belongs to the first clause.
  for (final clause in lower.split(RegExp(r'[,.;!?।|]'))) {
    final tokens = assistTokens(clause);
    if (tokens.any(_pastLookup.contains)) return null;
    for (final (i, t) in tokens.indexed) {
      if (!_lookupVerbs.contains(t) && !(t == 'find' && english) && !(t == 'look' && english)) continue;
      final after = tokens.skip(i + 1).take(3).toList();
      final before = tokens.sublist(i < 4 ? 0 : i - 4, i);
      final hinglish = after.any(_lookupActs.contains);
      final eng = english || before.any(_englishIntent.contains);
      if (!hinglish && !eng) continue;
      // Negation within reach: "check mat karo", "already checked", "pata
      // nahi karna", "don't search".
      final scope = tokens.sublist(i < 2 ? 0 : i - 2, min(tokens.length, i + 5));
      if (scope.any(_negation.contains)) return null;
      at = i;
      offer = after.any(_offerWords.contains) || before.any(_w('let lemme ll me').contains);
      break;
    }
    if (at >= 0) break;
  }
  if (at < 0) return null;
  final context = [?earlier, text].join(' ');
  final all = assistTokens(context);
  if (all.any(_privateWords.contains) || all.any(_reminderWords.contains)) return null;
  if (!all.any(_priceWords.contains) && !RegExp(r'\b(going|market) rate\b').hasMatch(context.toLowerCase())) return null;

  final nameTerms = [for (final n in names) ...[for (final w in Talk(cleanText(n), const []).words) w.term]];
  String? location;
  String? unit;
  for (final t in all) {
    location ??= _cities[t];
    unit ??= _unitTokens[t];
  }
  if (unit == null && RegExp(r'sq\.?\s*(ft|feet)|square\s*(foot|feet)').hasMatch(context.toLowerCase())) unit = 'sq ft';
  final grades = <String>{...gradesIn(context)};
  // The item: content words of the sentence with the price word, else the
  // earlier final, minus places, units, grades and the lookup itself.
  String? item;
  for (final source in [text, ?earlier]) {
    final words = Talk(cleanText(source), const []).words;
    final picked = <String>[];
    for (final w in words) {
      if (!w.isContent && !_itemWords.contains(w.text)) continue;
      if (_notItem.contains(w.text) || _cities.containsKey(w.text) || _unitTokens.containsKey(w.text)) continue;
      if (RegExp(r'\d').hasMatch(w.text) || _gradeWords.contains(w.text)) continue;
      if (_privateWords.contains(w.text) || nameTerms.any(w.term.same)) continue;
      if (picked.contains(w.text)) continue;
      picked.add(w.text);
    }
    if (picked.isNotEmpty) {
      item = safeResearchField(picked.take(3).map(_display).join(' '));
      if (item != null) break;
    }
  }
  if (item == null) return null;
  return (
    kind: ResearchKind.price,
    offer: offer,
    item: item,
    grade: grades.isEmpty ? null : safeResearchField(grades.join(' ')),
    location: location,
    unit: unit,
  );
}

/// Words that may name an item even if the price reader treats them as filler.
final _itemWords = _w('steel sariya sariye सरिया cement सीमेंट tmt');
final _gradeWords = _w('mm fe grade opc ppc psc एमएम ग्रेड सूत sut soot');

/// "tmt" -> "TMT"; longer words as said.
String _display(String w) => RegExp(r'^[a-z]{2,3}$').hasMatch(w) && !_w('bar rod tap pan pot ply').contains(w) ? w.toUpperCase() : w;

// ---------------------------------------------------------------------------
// Changed quote
// ---------------------------------------------------------------------------

enum QuoteChangeKind {
  /// The same price as last time.
  same,

  /// A different price for the same item, unit and grade: verified.
  changed,

  /// Comparable but not verified (a unit missing on either side): show the
  /// dated prior quote alone.
  priorOnly,

  /// The grade or size differs: not the same thing, show nothing.
  otherGrade,
}

/// Whether [quote] (QuoteMatcher's match for the price in [text]) is a
/// verified change. [earlier] are the finals before [text], for the grade.
QuoteChangeKind quoteChange(LastQuote quote, String text, {List<String> earlier = const []}) {
  final live = liveGrades(text, earlier);
  final past = {...gradesIn(quote.line ?? '')};
  if (gradesConflict(live, past)) return QuoteChangeKind.otherGrade;
  if (quote.same) return QuoteChangeKind.same;
  final unit = liveUnit(text);
  if (quote.unit != null && unit != null && unitLabels[unit] == quote.unit) return QuoteChangeKind.changed;
  return QuoteChangeKind.priorOnly;
}

/// The "per X" unit key of the last price said in [text], or null. The same
/// price said twice ("62 rupaye, haan 62 rupaye kilo") has the unit of either.
String? liveUnit(String text) {
  final talk = QuoteMatcher.talkOf(text);
  if (talk.amounts.isEmpty) return null;
  final last = talk.amounts.last;
  for (final a in talk.amounts.reversed) {
    if (a.paise != last.paise) continue;
    if (talk.basis(a, talk.ownWords(a)).perUnit case final unit?) return unit;
  }
  return null;
}

// ---------------------------------------------------------------------------
// Local lookup
// ---------------------------------------------------------------------------

/// Answers a question from one Person's Memory, on the phone, in one
/// synchronous pass of plain SQLite reads. Never another Person's rows, never
/// the current Call, never a write.
///
/// [AssistLookup.others] reads everyone but this Person instead, for "who
/// told me about the Baner slab?". Its answers always name who said it and
/// carry [AssistSource.topic], and it asks for two shared words, not one.
class AssistLookup {
  AssistLookup(this._m, {required this.personId, required this.callId, this.pitch = const []}) : others = false;
  AssistLookup.others(this._m, {required this.personId, required this.callId}) : pitch = const [], others = true;

  final bool others;
  static const othersDays = 60;
  String get _whose => others ? othersCalls(othersDays) : 'c.person_id = ?1';

  final MemoryDatabase _m;
  final int personId;
  final int callId;

  /// Approved Pitch Note sections (pitch mode on), from PitchMatcher.
  final List<PitchSection> pitch;

  /// How many past Passages to read, newest first.
  static const maxPassages = 200;

  late final List<Term> _names = [
    for (final r in _m.db.select('SELECT display_name, aliases_json FROM person WHERE id = ?', [personId]))
      for (final w in Talk(cleanText('${r['display_name'] ?? ''} ${r['aliases_json'] ?? ''}'), const []).words) w.term,
  ];

  /// The Person's own name words (never an item).
  List<String> get nameWords => [for (final t in _names) t.stem];

  AssistAnswer? answer(String question) {
    final q = _terms(question).where((t) => !_names.any(t.same)).toList();
    if (q.isEmpty) return null;
    final tokens = assistTokens(question);
    final priced = tokens.any(_priceWords.contains) || tokens.any(_howMuch.contains);
    final grades = {...gradesIn(question)};
    final quote = priced ? _quote(q, grades) : null;
    if (!others) {
      final a = _promise(q) ?? quote ?? _passage(q, grades) ?? _pitch(q);
      // The User's own notes are read, never spoken.
      return a == null || a.source == AssistSource.pitch
          ? a
          : a._spoken(spokenLine('On ${AssistAnswer.dayOf(a.sourceAtMs!)}: ${a.text}'));
    }
    final found = (q.length < 2 ? null : _promise(q)) ?? quote ?? (q.length < 2 ? null : _passage(q, grades));
    return found == null ? null : _named(found);
  }

  /// [a] with who said it.
  AssistAnswer? _named(AssistAnswer a) {
    final who = personOfCall(_m, a.callId!);
    if (who == null) return null;
    return AssistAnswer(
      source: AssistSource.topic,
      text: '$who: ${a.text}',
      detail: a.detail,
      sourceAtMs: a.sourceAtMs,
      callId: a.callId,
      atMs: a.atMs,
      passageId: a.passageId,
      promiseId: a.promiseId,
      spoken: spokenLine('$who, on ${AssistAnswer.dayOf(a.sourceAtMs!)}: ${a.text}'),
    );
  }

  static List<Term> _terms(String text) {
    final out = <Term>[];
    for (final w in Talk(cleanText(text), const []).words) {
      if (!w.isContent && !_itemWords.contains(w.text)) continue;
      if (_askWords.contains(w.text) || _whatWords.contains(w.text) || _tellWords.contains(w.text)) continue;
      if (out.any(w.term.same)) continue;
      out.add(w.term);
    }
    return out;
  }

  /// Same, or one spelling starts the other ("deliver", "delivery").
  static bool _like(Term a, Term b) {
    if (a.same(b)) return true;
    final x = a.stem, y = b.stem;
    if (x.length < 5 || y.length < 5) return false;
    return x.startsWith(y) || y.startsWith(x);
  }

  static int _shared(List<Term> q, List<Term> other) => q.where((t) => other.any((o) => _like(t, o))).length;

  /// Every question word must be in a Promise for it to count: an exact match.
  AssistAnswer? _promise(List<Term> q) {
    final rows = _m.db.select(
      'SELECT p.id, p.call_id, p.owed_by, p.what, p.amount_paise, p.due_phrase, p.turn_idx, c.started_at '
      "FROM promise p JOIN call c ON c.id = p.call_id WHERE $_whose AND p.person_id = c.person_id AND p.status = 'open' "
      'AND (p.user_confirmed = 1 OR (p.confidence >= ?3 AND p.needs_review = 0)) '
      'AND p.call_id <> ?2 ORDER BY c.started_at DESC, p.id DESC LIMIT 50',
      [personId, callId, firmPromiseConfidence],
    );
    final need = min(2, q.length);
    for (final r in rows) {
      final what = r['what'] as String;
      final terms = _terms('$what ${r['due_phrase'] ?? ''}');
      if (_shared(q, terms) < need) continue;
      final amount = r['amount_paise'] as int?;
      final due = r['due_phrase'] as String?;
      return AssistAnswer(
        source: AssistSource.promise,
        text: _clip(what, 90),
        detail: [
          r['owed_by'] == 'user' ? 'You promised this' : 'They promised this',
          ?(amount == null ? null : formatRupees(amount)),
          if (due != null && due.trim().isNotEmpty) _clip(due, 30),
        ].join(' · '),
        sourceAtMs: r['started_at'] as int,
        callId: r['call_id'] as int,
        atMs: _turnAt(r['call_id'] as int, r['turn_idx'] as int?),
        promiseId: r['id'] as int,
      );
    }
    return null;
  }

  int _turnAt(int call, int? idx) {
    if (idx == null) return 0;
    final rows = _m.db.select('SELECT t_start_ms FROM turn WHERE call_id = ? AND idx = ?', [call, idx]);
    return rows.isEmpty ? 0 : rows.first['t_start_ms'] as int;
  }

  late final List<_Past> _past = [
    for (final r in _m.db.select(
      'SELECT p.id, p.call_id, p.t_start_ms, p.text_original, p.rewrite_en, p.keywords_en, c.started_at '
      'FROM passage p JOIN call c ON c.id = p.call_id WHERE $_whose AND c.id <> ?2 '
      'ORDER BY c.started_at DESC, p.id DESC LIMIT ?3',
      [personId, callId, maxPassages],
    ))
      _Past(r),
  ];

  late final Map<int, List<({String kind, String raw, num? value, bool byUser})>> _entities = () {
    final out = <int, List<({String kind, String raw, num? value, bool byUser})>>{};
    if (_past.isEmpty) return out;
    for (final e in _m.db.select(
      'SELECT e.passage_id, e.kind, e.raw_text, e.value_num, t.speaker FROM entity e '
      'LEFT JOIN turn t ON t.call_id = e.call_id AND t.idx = e.turn_idx WHERE e.passage_id IN '
      "(SELECT value FROM json_each(?)) AND (e.kind = 'item' OR (e.kind = 'amount' AND e.unit = 'paise' AND e.value_num > 0)) "
      'ORDER BY e.t_ms, e.id',
      ['[${_past.map((p) => p.id).join(',')}]'],
    )) {
      out.putIfAbsent(e['passage_id'] as int, () => []).add((
        kind: e['kind'] as String,
        raw: e['raw_text'] as String,
        value: e['value_num'] as num?,
        byUser: e['speaker'] == 'user',
      ));
    }
    return out;
  }();

  /// The latest quote for what is asked about: the amount as recorded, its
  /// unit when the words say it, and the rewrite's line as detail. Old quotes
  /// stay old: the label carries the date. Among equal matches the Other
  /// party's price comes before one the User named.
  AssistAnswer? _quote(List<Term> q, Set<String> grades) {
    _Past? best;
    var bestScore = 0, bestByUser = false, paise = 0;
    String? unit;
    for (final p in _past) {
      final entities = _entities[p.id] ?? const [];
      final said = [for (final e in entities) if (e.kind == 'amount') e];
      final amounts = {for (final e in said) e.value!.round()};
      if (amounts.isEmpty) continue;
      final items = [for (final e in entities) if (e.kind == 'item') ..._terms(e.raw)];
      final naming = [...items, ...p.keywords];
      final score = _shared(q, naming);
      final byUser = said.every((e) => e.byUser);
      if (score == 0 || score < bestScore || (score == bestScore && (byUser || !bestByUser))) continue;
      // Several amounts and several items: which price is whose is unclear.
      if (amounts.length > 1) continue;
      // What the User offers one supplier is not a supplier's price.
      if (others && byUser) continue;
      final past = {...gradesIn('${p.original} ${p.rewrite}')};
      if (gradesConflict(grades, past)) continue;
      final basis = _priceBasis(p, amounts.single);
      if (basis == null) continue;
      best = p;
      bestScore = score;
      bestByUser = byUser;
      paise = amounts.single;
      unit = basis.perUnit;
    }
    if (best == null) return null;
    final line = _sentenceWith(best.rewrite, (s) => rupeesIn(s, {paise}).any((a) => a.paise == paise));
    return AssistAnswer(
      source: AssistSource.quote,
      text: '${formatRupees(paise)}${unit == null ? '' : ' per ${unitLabels[unit]}'}',
      detail: line == null ? null : _clip(line, 120),
      sourceAtMs: best.startedAt,
      callId: best.callId,
      atMs: best.startMs,
      passageId: best.id,
    );
  }

  /// What [paise] was for in [p], or null when it was a payment.
  static PriceBasis? _priceBasis(_Past p, int paise) {
    final bases = <PriceBasis>[];
    var payment = false;
    for (final talk in [QuoteMatcher.talkOf(p.original), Talk(p.rewrite, rupeesIn(p.rewrite, {paise}))]) {
      for (final a in talk.amounts.where((a) => a.paise == paise)) {
        final own = talk.ownWords(a);
        bases.add(talk.basis(a, own));
        payment |= talk.followsPayment(a, own);
      }
    }
    final basis = PriceBasis.agreed(bases);
    return payment && basis.perUnit == null ? null : basis;
  }

  /// The past Passage that shares the most words with the question: at
  /// least two, or the only one when the question has one.
  AssistAnswer? _passage(List<Term> q, Set<String> grades) {
    final need = min(2, q.length);
    _Past? best;
    var bestScore = 0;
    for (final p in _past) {
      final score = _shared(q, p.all);
      if (score < need || score <= bestScore) continue;
      final past = {...gradesIn('${p.original} ${p.rewrite}')};
      if (gradesConflict(grades, past)) continue;
      best = p;
      bestScore = score;
    }
    if (best == null) return null;
    final p = best;
    String? line = _sentenceWith(p.rewrite, (s) => _shared(q, _terms(s)) > 0);
    line ??= p.original.split('\n').firstWhere((l) => _shared(q, _terms(l)) > 0, orElse: () => p.original.split('\n').first);
    return AssistAnswer(
      source: AssistSource.memory,
      text: _clip(line, 140),
      sourceAtMs: p.startedAt,
      callId: p.callId,
      atMs: p.startMs,
      passageId: p.id,
    );
  }

  AssistAnswer? _pitch(List<Term> q) {
    final need = min(2, q.length);
    PitchSection? best;
    var bestScore = 0;
    for (final s in pitch) {
      final score = _shared(q, _terms('${s.heading ?? ''} ${s.title ?? ''} ${s.body}'));
      if (score < need || score <= bestScore) continue;
      best = s;
      bestScore = score;
    }
    if (best == null) return null;
    final heading = best.heading ?? best.title;
    return AssistAnswer(
      source: AssistSource.pitch,
      text: _clip(best.body.trim().split('\n').first, 120),
      detail: null,
      noteId: best.noteId,
      heading: heading == null ? null : _clip(heading, 40),
    );
  }

  static String? _sentenceWith(String text, bool Function(String) test) {
    if (text.trim().isEmpty) return null;
    return text.split(RegExp(r'(?<=[.!?])\s+')).where(test).firstOrNull;
  }

  static String _clip(String s, int n) {
    final t = s.trim().replaceAll(RegExp(r'\s+'), ' ');
    final r = t.runes.toList();
    return r.length <= n ? t : '${String.fromCharCodes(r.take(n - 1)).trimRight()}…';
  }
}

/// Who a past Call was with, by the app's name rule. Null when it is gone.
String? personOfCall(MemoryDatabase m, int callId) {
  final rows = m.db.select('SELECT p.* FROM person p JOIN call c ON c.person_id = p.id WHERE c.id = ?', [callId]);
  return rows.isEmpty ? null : shownPersonName(PersonRow.fromRow(rows.first));
}

const _spokenScale =
    r'(?:k|lakhs?|lacs?|crores?|cr|hazaar|hazar|hajar|thousand|hundred|sau|ह(?:ज़|ज़|ज)ार|लाख|करो(?:ड़|ड़|ड)|सौ)(?![\p{L}\p{M}\p{N}])';

/// "₹1.5 lakh" and "₹1 lakh 20 hazaar" are one amount.
final _spokenRupees = RegExp(
  '₹\\s?([\\d,]*\\d(?:\\.\\d+)?(?:\\s?$_spokenScale(?:\\s\\d{1,2}\\s?$_spokenScale)*)?)',
  caseSensitive: false,
  unicode: true,
);

/// [text] for the earbuds: rupee signs and short units as words, at most 110
/// characters.
String spokenLine(String text) => AssistLookup._clip(
  text
      .replaceAllMapped(_spokenRupees, (m) => '${m[1]!.replaceAll(',', '')} rupees')
      .replaceAll(RegExp(r'(?<![A-Za-z])sq ft\b'), 'square foot')
      .replaceAll(RegExp(r'(?<![A-Za-z])sq m\b'), 'square metre')
      .replaceAll(RegExp(r'(?<![A-Za-z])sq (?=[a-z])'), 'square ')
      .replaceAll(' · ', ', '),
  110,
);

class _Past {
  _Past(Map<String, Object?> r)
    : id = r['id']! as int,
      callId = r['call_id']! as int,
      startMs = r['t_start_ms']! as int,
      startedAt = r['started_at']! as int,
      original = cleanText(r['text_original']! as String),
      rewrite = cleanText(r['rewrite_en'] as String? ?? ''),
      keywords = AssistLookup._terms(r['keywords_en'] as String? ?? '');
  final int id, callId, startMs, startedAt;
  final String original, rewrite;
  final List<Term> keywords;
  late final List<Term> all = AssistLookup._terms('$original\n$rewrite\n${keywords.map((k) => k.stem).join(' ')}');
}

/// An opaque random id for a [ResearchSuggestion].
String newAssistId([Random? random]) {
  final r = random ?? Random.secure();
  const hex = '0123456789abcdef';
  return List.generate(20, (_) => hex[r.nextInt(16)]).join();
}
