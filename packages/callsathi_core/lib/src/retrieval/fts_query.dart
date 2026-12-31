/// Safe FTS5 MATCH expressions from free text.
///
/// Every token is wrapped in double quotes (with inner quotes doubled), so
/// FTS5 operators and column filters in user text (`AND`, `NEAR`, `col:`,
/// `*`, `^`, parentheses) are always searched as plain words.
library;

final _word = RegExp(r'[\p{L}\p{M}\p{N}]+', unicode: true);

/// Words that carry no search signal in questions (English and common
/// romanised Hindi question words).
const ftsStopWords = {
  'a', 'an', 'the', 'and', 'or', 'of', 'to', 'in', 'on', 'for', 'at', 'by', 'with', 'from', 'about',
  'is', 'are', 'was', 'were', 'be', 'been', 'do', 'does', 'did', 'done', 'has', 'have', 'had',
  'i', 'me', 'my', 'we', 'our', 'you', 'your', 'he', 'she', 'it', 'they', 'them', 'his', 'her', 'their',
  'what', 'who', 'whom', 'when', 'where', 'why', 'how', 'which', 'whose', 'that', 'this', 'these', 'those',
  'can', 'could', 'would', 'should', 'will', 'shall', 'may', 'might', 'must',
  'tell', 'say', 'said', 'ask', 'asked', 'get', 'got', 'any', 'some', 'all', 'last', 'time',
  'call', 'calls', 'called', 'phone',
  'kya', 'kab', 'kaun', 'kitna', 'kitne', 'kahan', 'kyun', 'kaise', 'tha', 'thi', 'hai', 'ka', 'ki', 'ke',
  'ne', 'se', 'ko', 'mein', 'aur',
};

/// More of the same, in the languages of the calls. They are in most calls
/// and say nothing about which one is meant, so they are left out when the
/// question has other words.
const _weakWords = {
  'am', 'not', 'no', 'so', 'if', 'as', 'than', 'then', 'there', 'here', 'us', 'him', 'mine', 's', 't', 'm', 're', 'll', 've', 'd',
  'much', 'many', 'more', 'most', 'just', 'also', 'each', 'one', 'someone', 'anyone', 'something', 'anything',
  'told', 'says', 'spoke', 'talk', 'talked', 'mention', 'mentioned', 'heard',
  'latest', 'recent', 'recently', 'going',
  'kitni', 'kahaan', 'kaisa', 'kaisi', 'kyu', 'kyon', 'kaunsa', 'kaunsi', 'thee', 'hain', 'ho', 'hua', 'hui', 'hoga', 'hogi',
  'kaha', 'bola', 'boli', 'bole', 'bataya', 'raha', 'rahi', 'rahe', 'karna', 'karne', 'baar', 'pichli', 'pichhli', 'aakhri', 'akhri',
  'par', 'pe', 'bhi', 'toh', 'mera', 'meri', 'mere', 'uska', 'uski', 'unka', 'unki', 'kisne', 'kis',
  'क्या', 'कब', 'कौन', 'कितना', 'कितनी', 'कितने', 'कहाँ', 'कहां', 'क्यों', 'कैसे', 'कैसा', 'कैसी', 'है', 'हैं', 'था', 'थी', 'थे', 'हो', 'होगा', 'होगी',
  'का', 'की', 'के', 'ने', 'से', 'को', 'में', 'और', 'पर', 'भी', 'तो', 'तक', 'यह', 'वह', 'वो', 'मेरा', 'मेरी', 'मेरे', 'मुझे', 'कहा', 'बोला', 'बोली', 'बताया',
  'पिछली', 'आखिरी', 'बार',
  'काय', 'कधी', 'कोण', 'किती', 'कुठे', 'कसा', 'कशी', 'कसे', 'कसं', 'आहे', 'आहेत', 'होता', 'होती', 'होते', 'आणि', 'माझा', 'माझी', 'माझे', 'मला', 'म्हणाला', 'म्हणाली',
  'सांगितलं', 'सांगितले', 'शेवटच्या', 'मागच्या', 'वेळी',
  'என்ன', 'எப்போது', 'எப்போ', 'யார்', 'எவ்வளவு', 'எங்கே', 'ஏன்', 'எப்படி', 'எந்த', 'என்', 'என்னோட', 'ஒரு', 'அவர்', 'சொன்னார்', 'சொன்னாங்க', 'கடைசியா', 'கடைசியாக',
};

/// Whether [token] is only more of the same, as in [_weakWords].
bool isWeakWord(String token) => _weakWords.contains(token);

/// Lower-cased word tokens of [text], stop words removed, in first-seen
/// order without duplicates.
List<String> ftsTokens(String text, {bool dropStopWords = true}) {
  final seen = <String>{};
  final out = <String>[];
  for (final m in _word.allMatches(text.toLowerCase())) {
    final w = m.group(0)!;
    if (dropStopWords && ftsStopWords.contains(w)) continue;
    if (seen.add(w)) out.add(w);
  }
  if (dropStopWords && out.any((w) => !_weakWords.contains(w))) out.removeWhere(_weakWords.contains);
  return out;
}

String quoteFts(String token) => '"${token.replaceAll('"', '""')}"';

/// An OR query over the tokens of all [texts] (BM25 ranks documents that
/// match more of them higher). Null when there is nothing to search.
///
/// With [prefixLast], the final token of the last text also matches as a
/// prefix (`"mail"*`), for as-you-type search.
String? ftsOrQuery(Iterable<String> texts, {bool prefixLast = false}) {
  final tokens = <String>[];
  final seen = <String>{};
  String? lastToken;
  for (final t in texts) {
    final ts = ftsTokens(t);
    for (final w in ts) {
      if (seen.add(w)) tokens.add(w);
    }
    if (ts.isNotEmpty) lastToken = ts.last;
  }
  if (tokens.isEmpty) return null;
  final parts = [for (final w in tokens) quoteFts(w)];
  if (prefixLast && lastToken != null && lastToken.length >= 2) {
    parts.add('${quoteFts(lastToken)}*');
  }
  return parts.join(' OR ');
}
