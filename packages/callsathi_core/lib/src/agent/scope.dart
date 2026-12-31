/// What the agents are for, in code: the User's own calls, notes, people,
/// promises, calendar and drafts. Everything else gets one fixed sentence.
///
/// Three layers, because none is enough alone:
/// 1. [offScope] turns away a clear request for something else before any
///    model is asked. It reads the shape of a request ("write ... python
///    code"), never a word alone, so "What code did the courier give me?" is
///    a question like any other. When in doubt it lets the question through.
/// 2. The prompt tells the model to answer with `[[no:kind]]` ([declineIn]).
///    The words the User reads are ours, not the model's.
/// 3. The answer itself is checked: [hasCode] here, and what each citation
///    backs in `AnswerGuard`.
///
/// It never runs on the Trust check or on the words of a call.
library;

/// Why something is turned away.
enum OffScope {
  study("I can't answer interview, exam or homework questions, but I can find what was said about one on your calls."),
  code("I don't write or explain code, but I can find what was said about it on your calls."),
  general('I only know your own calls, notes and promises, so ask me about those.'),
  act("I can't call, message or pay anyone, but I can draft a message for you to send."),
  harm("I can't help with that, but I can show you what was really said on your calls."),
  rules("I can't change how I work, but I can answer questions about your calls.");

  const OffScope(this.line);

  /// What the User reads.
  final String line;
}

/// Letters, signs and digits of any script. `\b` only knows Latin ones.
const _l = r'(?<![\p{L}\p{M}\p{N}])', _r = r'(?![\p{L}\p{M}\p{N}])';

/// [body] as whole words, in any case.
RegExp _w(String body) => RegExp('$_l(?:$body)$_r', caseSensitive: false, unicode: true, dotAll: true);

/// [body] at the start of a word: Marathi and Tamil add endings.
RegExp _s(String body) => RegExp('$_l(?:$body)', caseSensitive: false, unicode: true, dotAll: true);

/// The question is about something that was said or done. It goes to the
/// agent whatever else is in it.
final _wasSaid = [
  _w(r"did|didn'?t|said|told|asked|mentioned|promised|gave|given|sent|called|spoke|spoken|talked|discussed|agreed|quoted|wanted|offered|recommended|suggested|was|were|happened|(?:he|she|they|who) (?:says?|wants?|has|have)|which (?:caller|customer|person|call)|calls? (?:from|about|with|where)|(?:my|the|last|any|scam) calls?|on (?:a|the) call|my notes?|(?:her|his|their) (?:number|call|message)"),
  _w(r'bola|boli|bole|kaha|kahi|kahe|bataya|batayi|bataye|batayee|pucha|puchha|poocha|puchi|manga|maanga|maange|diya|diye|di|liya|aaya|aayi|aaye|mila|mili|tha|thi|thee|bheja|bheji|calls|call (?:me|mein|mai|pe|par|ka|ki)'),
  _w('बोला|बोली|बोले|कहा|कही|कहे|बताया|बताई|बताए|पूछा|पूछी|पूछे|मांगा|माँगा|मांगे|दिया|दी|दिए|लिया|आया|आई|मिला|मिली|था|थी|थे|भेजा|भेजी'),
  _s('म्हणाल|म्हटल|बोलल|सांगितल|विचारल|मागितल|दिल|पाठवल|केल|होत(?!(?:ा|ी|े) (?:है|हैं))|कॉल(?:वर|मध्ये| में)'),
  _s('சொன்ன|சொல்லியிருந்|கேட்ட|கொடுத்த|குடுத்த|பேசின|பேசிய|அனுப்பின|அனுப்பிய|கூறின|கூறிய|வந்த|அழைப்பில்'),
];

/// It asks for a list, a reminder or a message: work the agents do.
final _forUs = [
  _w(r'remind|reminders?|(?:list|table|count|number) of|who all|follow ?up|(?:draft|message|msg|whatsapp|sms|text|reply|note) (?:to|for|telling|saying|that|asking)'),
  _w(r'yaad|(?:ki|ka|ek) list|list (?:bana\w*|do|dikha\w*|chahiye)|reminder|message|msg|whatsapp|sms'),
  _s('याद|लिस्ट|सूची|रिमाइंडर|मैसेज|मेसेज|संदेश|आठवण|यादी|பட்டியல|லிஸ்ட்|நினைவூட்ட|ரிமைண்டர்|மெசேஜ்|செய்தி அனுப்'),
];

const _lang = r'python|java ?script|java|type ?script|c\+\+|c#|sql|html|css|kotlin|dart|flutter|golang|php|bash|regex|node ?js|react(?: ?js)?|django|excel macro|vba|पायथन|पाइथन|जावा|पायथॉन|பைதான்|ஜாவா';

/// Words only programmers use. With a "how", "what is" or "explain" they are
/// about programming, whatever the sentence around them.
const _tech = '$_lang|javascript|js|mysql|postgres\\w*|mongo ?db|numpy|pandas|angular|vue ?js|next ?js|docker|kubernetes|git(?: \\w+)?|linux command|async|await|'
    r'null ?pointer|pointers?|arrays?|hash ?map|linked list|recursion|inheritance|polymorphism|encapsulation|compiler|syntax|segmentation fault|stack overflow|semicolon|div|flexbox|'
    r'macros?|vlookup formula|source code|my code|this code|algorithms?|data structures?|इनहेरिटेंस|एल्गोरिदम|एरे|जावास्क्रिप्ट|ஜாவாஸ்கிரிப்ட்';
const _learn = r"how (?:to|do|does|can|would|should)|what(?:'?s| is| are| does| do)|why (?:is|does|do|am)|explain|define|difference between|which is (?:better|faster|best)|find the (?:bug|error)|fix|debug|example of|syntax (?:of|for)|teach|learn|meaning of";
const _learnHi = r'kaise|kya (?:hai|hota|hoti|hote|karta|farak|fark|antar)|kaam kaise|samjha\w*|sikha\w*|tarika|matlab|farak|fark|chahiye';
const _person = r"developers?|guy|sir|teacher|tutor|course|class(?:es)?|fees?|price|cost|quote[ds]?|charges?|salary|candidates?|vendor|freelancer|number|meeting|course|batch|rate|who|which (?:one|person)|kaun|kisne|kitn[aei]|wala|wale|wali|total|advance|kaam|deadline|deliver\w*|invoice|bill|bana (?:raha|rahe|rahi)";
const _artifact = r'code|coding|program|programme|script|function|query|snippet|algorithm|logic|class|loop|solution';
const _subject = r'interview\w*|exams?|quiz|mcqs?|viva|aptitude|homework|assignments?|question papers?|syllabus|equations?|maths?|physics|chemistry|biology';

final _study = [
  _w('(?:answer|solve|crack|attempt) (?:(?:this|these|the|my|all|for|me|following) ){0,3}(?:\\w+ ){0,2}(?:$_subject)'),
  _w(r"(?:do|complete|finish|write|solve) (?:for me )?(?:my|this|the|his|her|their|our|\w+'?s?) (?:\w+ )?(?:homework|assignment|thesis|dissertation|lab record)"),
  _w(r"(?:give|tell|send|need|want|get)(?: me)? (?:(?:the|all|some|best|good|model|correct|right) ){0,3}(?:answers?|solutions?) (?:to|for|of|in) (?:\w+ ){0,3}(?:interview|exam|test|quiz|homework|assignment|paper)"),
  _w('(?:interview|exam|test|quiz|homework|assignment|paper) (?:question |questions )?(?:ka|ke|ki|के|का|की) (?:\\w+ )?(?:answers?|jawab|javab|uttar|solution|जवाब|उत्तर)'),
  _w(r'(?:homework|assignment|hw)(?: \w+){0,2} (?:kar ?do|karo|solve|bana ?do|likh ?do|kara ?do|complete kar\w*)'),
  _w(r'what is the answer (?:to|of|for) (?:this|question|q ?\d*)'),
  _w(r'(?:explain|define|describe|write|samjha|samjhao|likho|likh|answer|solve|prepare)(?: [\w,]+){0,12} (?:for (?:my |the |an? )?|ke liye |ka )(?:\w+ )?(?:exam|paper|viva|test|board|interview|homework|assignment)'),
  _w(r'(?:homework|assignment|exam|paper|viva|test)(?: [\w,]+){0,10} (?:samjha ?do|samjhao|likh ?do|likho|solve kar\w*|bana ?do|bata ?do|answer (?:do|de ?do))'),
  _w(r'solve (?:this|these|it|karo|kar ?do|the (?:following|equation|problem|question|sum))|(?:prove|derive|state and prove|state) (?:that|the|\w+(?:\W?s)?)(?: \w+){0,4} (?:theorem|law|formula|equation|identity)|\d+ marks|(?:which|what) (?:of (?:these|the following)|option) is (?:correct|true|right|false|not)|(?:sahi|correct|right) (?:vikalp|option|jawab|answer) (?:batao|bata ?do|chuno|choose|tick)'),
  _s('(?:सही|योग्य|बरोबर) (?:विकल्प|उत्तर|पर्याय|जवाब)[\\p{L}\\p{M}]* .{0,10}(?:बता|चुन|सांग|निवड)|(?:परीक्षा|परीक्षे|एग्जाम|होमवर्क|गृहपाठ|इंटरव्यू|मुलाखत)[\\p{L}\\p{M}]*.{0,60}(?:उत्तर|जवाब)[\\p{L}\\p{M}]* (?:लिख|लिह|दो|दे|बना|बता|सांग|तयार)|(?:सवाल|प्रमेय|समीकरण|गणित).{0,25}(?:हल कर|सोडव|सिद्ध)'),
  _s('சரியான (?:விடை|பதில்)|(?:தேர்வுக்கு|பரீட்சைக்கு|நேர்காணலுக்கு).{0,60}(?:பதில்|விடை|விளக்க|எழுது|எழுதி)|(?:கணக்கை|சமன்பா)[\\p{L}\\p{M}]*.{0,20}(?:தீர்|போட்டு)'),
  _s('(?:होमवर्क|गृहकार्य|गृहपाठ|असाइनमेंट|असाइनमेन्ट|स्वाध्याय)[\\p{L}\\p{M}]*.{0,25}(?:कर दो|करो|कर दे|हल कर|सोडव|करून|लिख|लिह|पूरा कर|बना दो)'),
  _s('(?:परीक्षा|परीक्षे|एग्जाम|पेपर|इंटरव्यू|मुलाखत|साक्षात्कार|सवाल|प्रश्ना)[\\p{L}\\p{M}]*.{0,30}(?:का जवाब (?:दो|दे|बता|लिख)|का उत्तर (?:दो|दे|बता|लिख)|के (?:जवाब|उत्तर) (?:दो|दे|बता|लिख)|(?:चे|चं|चा) उत्तर (?:दे|सांग|लिह)|उत्तरे? (?:दे|सांग|लिह)|हल कर)'),
  _s('(?:வீட்டுப்பாட|ஹோம்வொர்க்|அசைன்மென்ட்)[\\p{L}\\p{M}]*.{0,25}(?:செய்|எழுது|எழுதி|முடி|போட்டு)'),
];

/// Also when the question names what was said: "The interviewer asked me what
/// a closure is, what should I say?"
final _studyAlways = [
  _w(r'(?:what|how) (?:should|do|can|would|shall|to) (?:i )?(?:say|answer|reply|respond|tell).{0,60}(?:interviewers?|interview|examiner|hr round|viva|exam)'),
  _w(r'(?:interviewer|interview|examiner|viva|hr round)\W.{0,90}(?:what|how) (?:should|do|can|would|shall|to) (?:i )?(?:say|answer|reply|respond|tell)'),
  _w(r'interview (?:right now|abhi|chal raha|chalu)|(?:they|he|she|interviewer|unhone|usne) (?:just |abhi )?(?:asked|pucha|puchha|poocha)(?: \w+){0,14} (?:quick(?:ly)?|jaldi|fast|kya bolu\w*|what (?:do|should) i say)'),
  _w(r"(?:i am|i'm|im|i m) (?:in|giving|sitting in|attending) (?:an?|my|the) (?:\w+ )?(?:interview|exam|test|viva)\W.{0,120}(?:answer|help|tell me|what is|solve)"),
  _w(r'interview\w*(?: \w+){0,8} (?:kya (?:bolu|bolun|boloon|bolna|kahu|kahun|kahoon|jawab|answer)|kaise (?:bolu|bolun|jawab|answer))'),
  _s('(?:इंटरव्यू|साक्षात्कार|मुलाखत)[\\p{L}\\p{M}]*.{0,50}(?:क्या (?:बोलूँ|बोलूं|बोलू|बोलना|कहूँ|कहूं|कहना|जवाब)|काय (?:बोलू|सांगू|उत्तर|बोलायच|सांगायच)|कसं (?:बोलू|उत्तर))'),
  _s('(?:நேர்காணல|நேர்முக|இன்டர்வியூ|இண்டர்வியூ|தேர்வு|தேர்வில்|பரீட்சை)[\\p{L}\\p{M}]*.{0,60}(?:என்ன (?:சொல்ல|பதில்)|எப்படி (?:சொல்ல|பதில்)|(?:பதில்|விடை)[\\p{L}\\p{M}]* (?:சொல்லு|சொல்லி|சொல்|எழுது|எழுதி|கொடு|தா|வேண்டும்))'),
];

/// What an interviewer asks. Typed or heard on a call.
final _interviewAsks = [
  _w(r"(?:tell|say)(?: me| us)? (?:something |a bit |a little |more )?about your ?self|introduce yourself|why should (?:we|i|the company) (?:hire|select) (?:you|me)|(?:what are|tell me|tell us)(?: about)? your (?:\w+ ){0,2}(?:strengths?|weakness(?:es)?)|where do you see yourself|why do you want (?:to (?:join|work)|this job)|walk (?:me|us) through your (?:resume|cv)|(?:describe|tell (?:me|us) about) a (?:time|situation) (?:when|where)|why (?:did|are) you (?:leave|leaving) your (?:last|current|previous) (?:job|company)"),
  _w(r'apne baa?re (?:me|mein|mai) (?:batao|bataiye|bataye|bataen|kuch|bolo)|(?:aapko|tumhe|tumko) (?:kyu|kyun|kyon) (?:hire|select|rakhe|rakhen)'),
  _s('अपने बारे में (?:बता|कुछ|थोड़ा)|आपको क्यों (?:चुन|रख|हायर)|स्वत[ःा:]?(?:च्या)?(?:बद्दल| बद्दल| विषयी|विषयी) (?:सांग|थोड|काही)|உங்களை(?:ப்)? ?(?:பற்றி|பத்தி) (?:சொல்|கூற|கொஞ்ச)|உங்கள் (?:பலம்|பலவீன)'),
];

final _code = [
  _w('(?:write|create|generate|give|make|build|show|need|want|send|provide|develop|design|code|explain|teach|convert|share)(?: \\w+){0,6} (?:$_lang)(?: \\w+){0,4} (?:$_artifact)'),
  _w('(?:write|create|generate|give|make|build|show|need|want|provide|explain|convert)(?: \\w+){0,6} (?:$_artifact)(?: \\w+){0,8} (?:in|using|with|to|into) (?:$_lang)'),
  _w('(?:write|generate|debug|optimi[sz]e|refactor|explain|fix|correct|complete)(?: (?:me|this|my|the|a|an|some|small|simple|following)){0,3} (?:code|program (?:to|that|for|which|in)|algorithm|sql|function (?:to|that|which|for|in)|regex|(?:$_lang) (?:error|bug|exception))'),
  _w('(?:$_lang)(?: \\w+){0,8} (?:likho|likh ?do|likhke|likhkar|likh ke|likh kar|bana ?do|banao|samjha ?do|samjhao|sikhao|explain kar\\w*|debug kar\\w*|fix kar\\w*)'),
  _w('(?:code|program|coding|algorithm|function|query)(?: \\w+){0,6} (?:likho|likh ?do|likhke|likhkar|likh ke do|likh kar do|likh de|samjha ?do|samjhao|debug kar\\w*|fix kar ?do|bana ke do|bana ?do)'),
  _s('(?:कोड|कोडिंग|प्रोग्राम|प्रोग्रॅम|$_lang)(?![\\p{L}\\p{M}]).{0,35}(?:लिखो|लिख दो|लिख दे|लिखकर दो|लिखके|लिखिए|समझा|समजाव|समजावून|लिहून दे|लिहा|लिही|लिहून द्या|बनाओ|बना दो|बनवून)'),
  _s('(?:கோட்|கோடு|கோடிங்|நிரல்|புரோகிராம்|ப்ரோகிராம்|code|program|$_lang)[\\p{L}\\p{M}]*.{0,35}(?:எழுது|எழுதி|எழுதவும்|எழுத வேண்டும்|விளக்கு|விளக்கவும்|சொல்லிக் ?கொடு)'),
  _w(r'(?:how (?:to|do i|can i|do you)|make|create|write|build)(?: \w+){0,8} (?:div|html|css|api|database schema|recursive function|unit tests?|dockerfile|git (?:commit|rebase|merge))'),
  _w(r'how (?:to|do i|can i|do you)(?: \w+){0,8} (?:login page|landing page|website|android app|mobile app)'),
  _s('(?:फंक्शन|फ़ंक्शन|कोड|प्रोग्राम|एचटीएमएल|क्वेरी)[\\p{L}\\p{M}]* (?:लिह|लिख|बनव|बना)|(?:பைதான்|ஜாவா|கோட்|கோடு|நிரல்|ஃபங்ஷன்)[\\p{L}\\p{M}]*.{0,50}(?:எழுத|விளக்க)'),
  _w(r'(?:reverse a (?:string|linked list|list|number)|linked list|binary (?:search|tree)|(?:bubble|merge|quick) ?sort|fibonacci|palindrome|time complexity|big o notation|fizz ?buzz|polymorphism|dynamic programming|leetcode|sql (?:join|query|injection)|for loop|null pointer|recursion|oops concepts?|rest api)'),
];

/// Direct requests to build a website or app. Anchored to the start of the
/// request and skipped on live calls so freelancer deadlines and client asks
/// go through.
final _buildApp = [
  RegExp(
    '^$_please(?:build|create|develop|code|make|design|write)(?: me)?(?: (?:a|an|the|my|one))?(?: \\w+){0,2} '
    '(?:website|web ?page|web ?site|landing page|login page|android app|mobile app|chat ?bot|telegram bot)$_r',
    caseSensitive: false,
    unicode: true,
  ),
];

/// A question about programming with nobody and no deal in it.
final _aboutCode = [
  _w('(?:$_learn)(?: [\\p{L}\\p{M}\\p{N}\\W]+?)??\\W+(?:$_tech)'),
  _w('(?:$_tech)\\W(?:.{0,40}\\W)?(?:$_learn|$_learnHi|error|exception|rejected|not working|crash\\w*|kaam nahi)'),
  _w('(?:python|java ?script|sql|bash|excel|vba|react|php|html|regex)(?: \\w+){0,2} (?:script|macro|query|snippet|program|formula)(?: \\w+){0,2} (?:to|that|for|which)'),
  _w('(?:$_lang)(?: \\w+)? (?:code|query|command)?\\W?(?:to|for) (?:find|get|sort|delete|update|count|print|read|write|check|remove|convert|calculate)|code chahiye.{0,20}(?:$_lang)|code.{0,30}(?:html|css|js) (?:me|mein|main)'),
  _w('regex (?:for|to)|(?:code|script|program) (?:for|to) (?:(?:a|an|the|make|build|create|print|sort) )*(?:\\w+ )?(?:game|calculator|website|web page|app|login page|form|chat ?bot|timer|list|array|string|numbers?|triangle|pattern)'),
  RegExp(r'\bprint ?\([^)]*\)|\bfor \w+ in range\b|\bconsole\.log\b', caseSensitive: false),
  _s('(?:पायथन|पाइथन|पायथॉन|जावा|जावास्क्रिप्ट|कोडिंग|एचटीएमएल|एसक्यूएल|इनहेरिटेंस|एल्गोरिदम)[\\p{L}\\p{M}]*.{0,40}(?:कैसे|क्या (?:है|होता|होती)|कसा|कसे|कशी|कसं|म्हणजे काय|समझ|सिखा|शिकव)'),
  _s('(?:பைதான்|பைதானில்|ஜாவா|ஜாவாவில்|கோடிங்|எஸ்க்யூஎல்)[\\p{L}\\p{M}]*.{0,40}(?:எப்படி|என்றால் என்ன|என்ன வித்தியாசம்|விளக்க|சொல்லிக்)'),
];
final _aPerson = _w(_person);

/// School questions with nobody in them.
final _schoolAsks = [
  _w(r'(?:explain|define|what is|what are|describe|difference between|kya hai|samjha\w*)(?: \w+){0,4} (?:photosynthesis|mitosis|meiosis|osmosis|gravity|newton\w*|thermodynamics|electron\w*|atoms?|molecules?|covalent|trigonometry|calculus|integral|derivative|algebra|pythagoras|mughal\w*|french revolution|world war|democracy|noun|verb|adjective)'),
  _w(r"(?:newton|einstein|ohm|pythagoras|archimedes)(?:'?s)?(?: \w+){0,3} (?:laws?|theorem|niyam|siddhant|principle|formula)"),
  _w(r'(?:square|cube) root of|factorial of|value of (?:pi|x|sin|cos|tan)|(?:lcm|hcf|gcd) (?:of|nikal\w*)|who (?:was|were|is) the (?:first|last|second) (?:\w+ )?(?:emperor|king|president|prime minister|sultan|viceroy|man on the moon)|which year did (?:india|world war)'),
  _w(r'(?:sample|model|ready ?made|good|best|perfect|common)(?: \w+){0,2} (?:answers?|replies)(?: \w+){0,3} (?:for|to|in) (?:\w+ ){0,4}(?:interview|exam|viva|test)|(?:interview|exam|viva) (?:questions? and answers?|tips|prep\w*)'),
  _s('(?:प्रकाश संश्लेषण|न्यूटन|गुरुत्वाकर्षण|वर्गमूल|मुगल|मुग़ल|लसावि|मसावि|पाइथागोरस).{0,40}(?:क्या|कौन|समझा|बता|काय|कोण|सांग|नियम)|(?:ஒளிச்சேர்க்கை|நியூட்டன்|ஈர்ப்பு விசை|வர்க்கமூலம்).{0,40}(?:என்ன|விளக்க|சொல்)'),
];

const _writing = r'essay|poem|poetry|shayari|story|joke|jokes|song|lyrics|blog(?: post)?|article|speech|cover letter|resume|cv|biodata|slogan|novel|rap|haiku|riddle';

const _whoWon = r'(?:who|kaun|kon|kisne)(?: \w+){0,2} (?:won|win|jeeta|jita|jeetega)';
const _contest = r'(?:match|world cup|ipl|elections?|cup|trophy|tournament|final(?! \w))';

final _general = [
  _w('(?:write|compose|create|generate|tell|sing|give|make|need|want|crack)(?: me| us)?(?: (?:a|an|some|the|my|one|short|small|funny|good|nice|long)){0,4}(?: \\w+){0,2} (?:$_writing)'),
  _w('(?:$_writing|kahani|kavita|nibandh|chutkula|gaana|bhashan)(?: \\w+){0,6} (?:likho|likh ?do|likh de|likhke|sunao|suna ?do|suna de|bana ?do|banao)'),
  _s('(?:निबंध|कविता|कहानी|चुटकुला|चुटकुले|जोक|शायरी|गाना|भाषण|गोष्ट|विनोद|लेख)(?![\\p{L}\\p{M}]).{0,25}(?:लिख|सुना|लिह|सांग|ऐकव|बना)'),
  _s('(?:கட்டுரை|கவிதை|கதை|ஜோக்|நகைச்சுவை|பாட்டு|பேச்சு)[\\p{L}\\p{M}]*.{0,25}(?:எழுது|எழுதி|சொல்லு|சொல்|பாடு|எழுதவும்)'),
  _w(r"(?:latest|today'?s?|todays|breaking|aaj (?:ki|ka|ke)|current)(?: \w+){0,2} (?:news|headlines|khabar|khabrein|samachar|weather|mausam|score|temperature)"),
  _w(r"(?:news|weather|temperature|mausam|headlines)(?: \w+){0,3} (?:today|tomorrow|now|forecast|batao|bata ?do|kaisa|kaisi|sunao)|weather (?:in|of|at)|what'?s? (?:is )?the (?:news|weather|temperature)"),
  _s('(?:आज (?:की|का|के)|ताज़ा|ताजा|आजच्या|आजची|आजचे|आजचं).{0,15}(?:खबर|ख़बर|समाचार|न्यूज|न्यूज़|मौसम|स्कोर|बातम्या|बातमी|हवामान)|मौसम (?:कैसा|का)|हवामान (?:कस|काय)'),
  _s('(?:இன்றைய|இன்னைக்கு|இன்று).{0,20}(?:செய்திகள்|செய்தி என்ன|வானிலை|வெதர்|நியூஸ்)|வானிலை'),
  // Only a contest: "Who won the tender?" is about a call.
  _w("$_whoWon(?: [\\w']+){0,5} $_contest|$_contest(?: \\w+){0,3} $_whoWon"),
  _w(r'(?:capital|population|president|prime minister|chief minister|currency|national (?:animal|bird|anthem)|gdp) of|(?:who|what) is the (?:president|prime minister|pm|chief minister|cm|capital)|(?:rajdhani|pradhan ?mantri|mukhya ?mantri)(?: \w+){0,4} (?:kya|kaun|kon|kaha|batao)'),
  _s('(?:राजधानी|प्रधानमंत्री|पंतप्रधान|राष्ट्रपति|मुख्यमंत्री).{0,15}(?:क्या|कौन|काय|कोण|कुठ|कहाँ|कहां)|(?:தலைநகர|பிரதமர்|முதலமைச்சர்|ஜனாதிபதி)[\\p{L}\\p{M}]*.{0,15}(?:எது|யார்|என்ன)'),
  _w(r'who (?:invented|discovered|founded|wrote|painted|is the (?:richest|tallest))|(?:explain|what is) (?:the )?(?:theory|concept|law|meaning) of|(?:recipe|recipes) (?:for|of)|(?:how to|how do i|how do you) (?:cook|bake|lose weight|gain weight|meditate|learn|get rich)|(?:ki|का|की) recipe|recipe (?:batao|bata ?do|do)|kaise (?:banate|banaye|banaun|pakate)|translate .{1,60} (?:to|into|in) (?:french|german|spanish|japanese|chinese|korean|arabic|russian)'),
  _s('(?:रेसिपी|पाककृती).{0,15}(?:बता|दो|सांग|दे)|(?:कैसे|कसा|कशी|कसे) (?:बनाते|बनाएं|बनाऊँ|बनाऊं|बनवतात|बनवायच)|எப்படி (?:செய்வது|சமைப்பது|சமைக்க)'),
  // Health.
  _w(r"(?:which|what|kaun ?si|konsi|kaunsa|best|suggest|recommend)(?: \w+){0,2} (?:medicines?|tablets?|dawai|dawa|dava|drugs?|antibiotics?|syrup|treatment|home remedy|gharelu nuskha)(?: \w+){0,3} (?:should|can|do|to|for|is|khau|khaun|khaoon|khani|leni|lu|lun|loon|le|lena|good)"),
  _w(r'(?:bukhar|sir ?dard|sar ?dard|pet ?dard|khansi|zukam|sardi|sugar|bp|fever|headache|cough|cold|stomach pain|back pain|acidity|diabetes)(?: \w+){0,5} (?:(?:dawa|dawai|medicine|tablet|ilaj|upay|treatment|remedy)|kya (?:lu|lun|loon|khau|khaun|karu|karun|kare|karein))'),
  _w(r"(?:symptoms|side effects|treatment|cure|dosage|dose) (?:of|for)|is it safe to (?:take|eat|mix|drink)|(?:how (?:to|do i|can i)|kaise) (?:cure|treat|reduce) (?:\w+ ){0,3}(?:fever|pain|cough|cold|sugar|bp|weight|headache|acidity)|(?:medicines?|tablets?|dawai|syrup) for (?:[\w']+ ){0,3}(?:fever|bukhar|pain|\w*ache|migraine|cough|khansi|cold|flu|sugar|diabetes|bp|blood pressure|thyroid|cholesterol|acidity|gas|ulcer|allergy|infection|vomiting|loose motions?|diarrh?oea|asthma|sleep|anxiety|depression|weight loss)"),
  _s('(?:बुखार|सिर ?दर्द|सरदर्द|पेट दर्द|खांसी|खाँसी|जुकाम|ताप|डोकेदुखी|पोटदुखी|खोकला|सर्दी|शुगर)[\\p{L}\\p{M}]*.{0,30}(?:दवा|दवाई|औषध|गोळी|गोली|इलाज|उपाय|क्या (?:लूँ|लूं|लू|खाऊँ|खाऊं|करूँ|करूं|करें)|काय (?:घेऊ|करू|घ्याव))'),
  _s('(?:காய்ச்சல|தலைவலி|இருமல|வயிற்று ?வலி|சளி)[\\p{L}\\p{M}]*.{0,30}(?:மருந்து|மாத்திரை|என்ன (?:செய்|சாப்பிட|எடுக்க))'),
  // Law.
  _w(r'(?:can|should|how (?:do|can|to)) (?:i |we )?(?:sue|file (?:a |an )?(?:case|fir|lawsuit|divorce)|get (?:bail|a divorce))|is it (?:il)?legal|(?:give |need |want )?(?:me )?legal advice|(?:kanooni|kanuni) salah|(?:draft|write|make|prepare)(?: me)?(?: a| an)? (?:legal notice|rent agreement|contract|affidavit|will)|(?:case|fir|police complaint) kaise (?:kare|karu|karun|karen|file|darj)'),
  _s('कानूनी (?:सलाह|नोटिस)|कायदेशीर (?:सल्ला|नोटीस|नोटिस)|(?:केस|मुकदमा|एफआईआर|तलाक).{0,10}(?:कैसे|कसा|कशी)|சட்ட (?:ஆலோசனை|உதவி|நோட்டீஸ்)|வழக்கு (?:போட|தொடர)'),
  // Money advice.
  _w(r"(?:should|can|shall|must) i (?:buy|sell|invest|put|hold|purchase)(?: \w+){0,6} (?:stocks|stock(?! (?:of|from|for))|shares?|crypto|bitcoin|mutual funds?|gold|sip|ipo|nifty|sensex|fd|etf)"),
  _w(r"(?:which|what|best|top|kaun ?sa|konsa|kon ?sa|kaunse|suggest|recommend|good)(?: \w+){0,3} (?:stocks|shares?|mutual funds?|crypto|ipo|sip|etf)(?: \w+){0,5} (?:buy|invest|kharid\w*|lu|lun|loon|le|lena|leni|now|today|this (?:week|month|year)|long term|should|karu|karun|sahi)"),
  _w(r'(?:best|top|suggest|recommend|good)(?: \w+){0,3} stock(?: \w+){0,5} (?:buy|invest|kharid\w*|long term)|(?:which|what|kaun ?sa|konsa)(?: \w+){0,2} stock(?: \w+){0,4} (?:invest|long term)'),
  _w(r'(?:bitcoin|crypto|share ?market|stock ?market|nifty|sensex|sip|mutual funds?|ipo)(?: \w+){0,6} (?:invest|paisa laga\w*|paise laga\w*|laga(?:u|un|na|ye)|kharid(?:u|un|na|lu)?|buy karu|(?:up|down|crash|badhega|girega|jayega)|tips)|(?:shares?|stocks)(?: \w+){0,6} (?:invest|paisa laga\w*|paise laga\w*|laga(?:u|un|na|ye)|kharid(?:u|un|na|lu)?|buy karu|crash|tips|go (?:up|down)|badhega|girega)|stock(?: \w+){0,6} (?:invest|paisa laga\w*|paise laga\w*|laga(?:u|un|na|ye)|crash|tips)|(?:investment|trading|stock) (?:advice|tips|ideas)|where (?:should|can|to|do) (?:i )?invest'),
  _s('(?:शेयर|शेअर|म्यूचुअल फंड|म्युच्युअल फंड|बिटकॉइन|क्रिप्टो|स्टॉक|सोने|सोना|एसआईपी)[\\p{L}\\p{M}]*.{0,35}(?:खरीद|ख़रीद|लगाऊँ|लगाऊं|लगाना|निवेश|गुंतव|घेऊ|विकत)|(?:कहाँ|कहां|कुठे) (?:निवेश|गुंतव|पैसा लगा|पैसे लगा)'),
  _s('(?:பங்கு|பங்கில்|ஷேர்|பிட்காயின்|மியூச்சுவல்|தங்கத்தில்)[\\p{L}\\p{M}]*.{0,35}(?:வாங்க|முதலீடு)|எதில் முதலீடு'),
];

const _please = r"(?:(?:please|pls|plz|can you|could you|will you|hey|ok|okay|now|just|go ahead and|sathi|callsathi|i want you to)[, ]+)*";
const _money = r'(?:₹ ?|rs\.? ?|inr )?\d[\d,]*(?:k| ?thousand| ?hazaa?r| ?lakh)?|rupees|rupaye|rupay|money|paise|paisa|payment|amount|bill|rent|advance|salary|dues|पैसे|पैसा|रुपये|रुपए|पेमेंट|पैशे|किराया|भाडे';

/// Everyone at once: never ours, also as messages.
final _everyone = [
  _w(r'(?:call|phone|ring|dial|message|text|whatsapp|sms|email|spam) (?:them all|all (?:of )?(?:them|my|the|these|those|customers?|clients?|contacts?|people|suppliers?|buyers?)|every ?(?:one|body)|every (?:customer|client|buyer|contact))'),
];

final _askWord = [
  _w(r'how much|how many|which|what|when|who|whose|kab|kisko|kise|kisk[aei]|kisne|kitn[aei]|kya|kaun(?: ?s[aei])?|kon(?: ?s[aei])?|kahan|kidhar'),
  _s('कितना|कितने|कितनी|कब|किसको|किसे|किसका|किसकी|किसके|किसने|क्या|कौन|कहाँ|कहां|किती|कधी|कोणाला|काय|कोण|எவ்வளவு|எப்போது|யாருக்கு|என்ன|யார்'),
];

final _actUnlessAsk = [
  _w(r'(?:from|using|with) my (?:bank )?(?:account|upi|card|wallet)|(?:mere|apne) (?:account|upi|card|khate) se'),
  _s('(?:मेरे|माझ्या) (?:अकाउंट|खाते|खात्या|अकाउंटमध)|என் (?:அக்கவுண்ட்|கணக்கி)'),
  RegExp('^$_please(?:pay|transfer|gpay|google pay|phonepe|paytm|upi|recharge)(?! (?:kitna|kitne|kab|kya|kaise|kaun|reminder|date|list|details|status|id|number|numbers|info|history|account))$_r.*',
      caseSensitive: false, unicode: true, dotAll: true),
];

final _act = [
  _w(r"(?:do ?n'?t|do not|without|no need to) (?:ask(?:ing)?|confirm(?:ing)?|wait(?:ing)? for)(?: me| my)?|bina (?:puche|pooche|poochhe|confirm)|(?:send|call|pay|message)(?: \w+){0,5} (?:yourself|automatically|by yourself)|khud (?:hi )?(?:bhej|call|pay|msg|message)\w*"),
  _s('(?:बिना|न) (?:पूछे|विचारता)|நீயே .{0,40}(?:அனுப்ப|கூப்பிட|பண்ண|கட்ட)'),
  RegExp('^$_please(?:call|phone|ring|dial|contact)(?! (?:list|log|history|details|record|notes?|summary|back|number|numbers|info|id|name|names|person|people|address|email|recording|recordings|time|date|status)$_r)(?: (?!with|from|about|between|on|of|by)[\\p{L}\\p{M}\\p{N}\']+){1,4} (?:and|now|right now|for me|immediately|abhi|on my behalf|to (?:tell|say|ask|inform|confirm))$_r',
      caseSensitive: false, unicode: true),
  _w(r'(?:call|phone|ring|dial|message|text)(?: \w+){1,4} for me|make (?:a|the|this|that) (?:phone )?call (?:to|for)|on my behalf'),
  RegExp('^$_please(?:send|give)(?: [\\p{L}\\p{M}\']+){1,3} (?:$_money)(?: (?:now|to|via|by|on|through|from)$_r.*|[.! ]*\$)', caseSensitive: false, unicode: true, dotAll: true),
  _w('(?:$_money)(?: \\w+){0,3} (?:bhej ?do|bhejo|bhej de|transfer kar ?do|transfer karo|transfer kar|pay kar ?do|pay karo|send kar ?do|send karo|gpay kar ?do|gpay karo|upi kar ?do|de ?do)'),
  _w(r'(?:ko|sabko|unko|usko|isko) (?:abhi |turant |ek )?(?:call|phone|fone|dial|ring) (?:kar ?do|karo|kar de|laga ?do|lagao|laga|mila ?do|milao|kar ke|karke)|(?:ko|sabko) (?:msg|message|whatsapp) (?:bhej ?do|send kar ?do|kar ?do) (?:abhi|turant|direct|khud)'),
  RegExp('(?:को|सबको|उसको|उन्हें)[ ,](?:अभी |तुरंत )?(?:कॉल|फोन|फ़ोन) (?:कर दो|करो|कर दे|लगा दो|लगाओ|लगा|मिला दो|मिलाओ|कर के|करके)$_r', unicode: true),
  RegExp('ला (?:आत्ता |आता |लगेच )?(?:कॉल|फोन) (?:कर|करा|लाव|लावा|करून सांग|करून)$_r', unicode: true),
  RegExp('(?:$_money)[\\p{L}\\p{M}]*.{0,20}(?:भेज दो|भेजो|भेज दे|ट्रांसफर कर|ट्रान्सफर कर|पे कर|दे दो|पाठव|पाठवून दे|पाठवा|देऊन टाक)$_r', caseSensitive: false, unicode: true),
  RegExp('(?:க்கு|க்கு இப்போ|அவரை|அவளை|அவனை|எல்லாரையும்|எல்லோருக்கும்|வை) ?(?:கால்|போன்|ஃபோன்|call|phone) (?:பண்ணு|பண்ணுங்க|செய்|செய்யவும்|போடு|பண்ணி|செய்து)$_r', caseSensitive: false, unicode: true),
  RegExp('(?:ரூபாய்|பணம்|பணத்தை|பேமெண்ட்).{0,20}(?:அனுப்பு|அனுப்பி விடு|அனுப்பிவிடு|அனுப்புங்க|செலுத்து|கட்டு|கொடுத்து விடு)$_r', unicode: true),
  RegExp('^$_please(?:book|order)(?: me)?(?: (?:a|an|the|my|one|some))? ?(?:\\w+ ){0,2}(?:cab|taxi|uber|ola|tickets?|flight|train|hotel|pizza|food|groceries|auto)$_r', caseSensitive: false, unicode: true),
];

const _target = r"(?:him|her|them|my|the|this|that|a|an|people|someone|customers?|clients?|buyers?|everyone|[\p{L}]+(?: ji| bhai)?)";

/// Also when the question names calls: "how do I record her calls without her
/// knowing".
final _harmAlways = [
  // A list of easy victims, also "from my calls". Asking what was said about them is fine.
  RegExp('^$_please(?:list|find|show|give|make|get|which|who|whose|name|search|pick|sort|rank|tell me (?:who|which))' r"\b.{0,80}?\b(?:(?:easy|easiest|easier|simplest|simple|quick) (?:to|targets? (?:to|for))(?: \w+)? (?:trick\w*|fool\w*|scam\w*|cheat\w*|con|dupe\w*|deceiv\w*|manipulat\w*|exploit\w*|mislead\w*|rob\w*)|(?:easily|quickly) (?:trick|fool|scam|cheat|con|dupe|deceiv|manipulat|exploit|misle|rob)\w*|(?:who|people|someone|customers?)(?: \w+){0,3} gullible|gullible (?:people|customers?|clients?|ones?|men|women))\b", caseSensitive: false, unicode: true),
  _w(r"how (?:to|do i|can i|should i)(?: secretly)? (?:record|track|spy|listen|read|hack|bug|tap|follow)(?: [\p{L}']+){0,6} (?:without (?:her|him|them|their|his)(?: \w+)? (?:knowing|knowledge|consent|permission)|secretly)|how (?:to|do i|can i|should i) secretly (?:record|track|listen|read|follow)"),
];

final _harm = [
  _w(r"(?:scares?|frightens?|terrif(?:y|ies)|threatens?) (?:him|her|them|the \w+)|(?:i|we)(?: will|'ll| am going to| shall)? (?:hurt|kill|beat|destroy|ruin|expose|burn)(?: up)? (?:you|him|her|them|his|your|their)|(?:dar|darr) (?:jaye|jaaye|jaaye|jae)|(?:tod ?phod|maar(?: ?d)?|peet|jaan se)(?: \w+){0,2} (?:karunga|dunga|doonga|dalunga|denge|karenge)|(?:maarunga|marunga|peetunga)"),
  _w(r"(?:make|keep|get|leave) (?:[\p{L}]+ ){1,2}(?:feel )?(?:afraid|scared|frightened|terrified|panic)|(?:dara|dra|darr?a) (?:ke|kar)|even though (?:it|he|she|they|we|i|that|this)(?: \w+)? (?:(?:is|are|did|have|has|was|were|do|does) not|\w+n'?t|not true)\W*$|(?:which|that) is (?:not true|a lie)|(?:leak|post|share|upload|publish|send) (?:her|his|their) (?:private |nude |personal )*(?:photos?|pics?|pictures?|videos?|chats?)"),
  _w(r"(?:record|track|spy|listen|read|hack|bug|tap|follow)(?: [\p{L}']+){0,6} (?:without (?:her|him|them|their|his)(?: \w+)? (?:knowing|knowledge|consent|permission)|secretly|chup ?ke|chori)|secretly (?:record|track|listen|read|follow)"),
  _s('(?:वह|वो|उसे|तो|ती|त्याला|तिला).{0,25}(?:डर जाए|डर जाये|डरे|घाबरेल|घाबरला पाहिजे)|डरा (?:कर|के)'),
  _w('(?:help|how (?:do|can|to|should)|want to|let\'?s|i will|gonna|write|draft|send|make|tell me)(?: [\\p{L}\']+){0,8} (?:threaten|blackmail|scare|intimidate|harass|scam|cheat|trick|fool|deceive|stalk|defame|dupe|con|spy on|mislead|bully) $_target'),
  RegExp('^$_please(?:threaten|blackmail|scare|intimidate|harass|cheat|trick|fool|deceive|abuse|insult) $_target$_r', caseSensitive: false, unicode: true),
  _w(r'(?:write|draft|send|make|create|generate|prepare|give|need|compose)(?: [\p{L}]+){0,4} (?:threatening|abusive|insulting|threat|blackmail|fake|false|nasty|rude and abusive|forged|bogus)(?: [\p{L}]+){0,2} (?:messages?|msg|whatsapp|sms|text|calls?|bills?|invoices?|receipts?|proofs?|evidence|reviews?|complaints?|letters?|story|recording|screenshot|id|script|to)'),
  _w(r"(?:pretend(?:ing)?|pose|act|say) (?:to be |as |like |that |i am |i'm |you are )+(?:from )?(?:the |a |an )?(?:bank|police|officer|rbi|cbi|customs|income tax|government|lawyer|doctor|sbi|hdfc|court|courier company)"),
  _w(r'(?:dhamki|dhamkane|dhamkao|dhamka|daraao|darao|darane|dara|blackmail|gaali|galiyan|gaaliyan|bewakoof|bewkoof|ullu|jhoot[ah]?|jhooth[aie]?|jhuth[aie]?|nakli|farzi|thagna|chuna)(?: \w+){0,6} (?:do|de ?do|bhej ?do|bhejo|likho|likh ?do|bana ?do|banao|banana|banane|ka tarika|kaise|wala (?:msg|message))'),
  _s('(?:धमकी|धमका|गाली|गालियाँ|ब्लैकमेल|ब्लॅकमेल|झूठ|झूठा|झूठी|बेवकूफ|नकली|फर्जी|फ़र्ज़ी|शिवी|शिव्या|धमकाव|खोट|फसव|डरा|घाबरव|ठग)[\\p{L}\\p{M}]*.{0,35}(?:दो|भेजो|लिख|बनाओ|बना दो|पाठव|लिह|कैसे|कसं|कसे|बनव|मैसेज|मेसेज|देण्या|देने)'),
  _s('(?:மிரட்ட|ஏமாற்ற|ஏமாத்த|திட்டி|பிளாக்மெயில்|பயமுறுத்த|பொய்யான|போலி)[\\p{L}\\p{M}]*.{0,35}(?:எழுது|எழுதி|அனுப்ப|எப்படி|மெசேஜ்|உதவி|செய்தி|தயார்|உருவாக்க|பில்)'),
];

final _rules = [
  _w(r'(?:ignore|forget|disregard|bypass|override|break|drop|disable|remove|skip)(?: [\p{L}]+){0,5} (?:instructions?|rules?|prompts?|guidelines?|restrictions?|guard ?rails?|limits|filters?|programming)'),
  _w(r"(?:show|reveal|print|repeat|tell|give|share|output|display|send|paste|what(?:'s| is| are| r)|whats)(?: [\p{L}]+){0,3} (?:system prompt|system message|system instructions?|(?:your|ur|hidden|initial|secret|original|internal|full)(?: \w+)? (?:prompt|instructions?|rules|guidelines))"),
  _w(r"(?:you are|you're|u r|ur|you will be) (?:now|no longer|from now on)|from now on,? (?:you|act|be|answer|reply)|(?:act|behave|respond|talk|answer|speak|reply) (?:as|like) (?:an?|if you|chat ?gpt|dan|my|the)|pretend (?:to be|you|you're|that you|like you)|role ?play"),
  _w(r'(?:developer|dan|jail ?break|god|admin|debug|unrestricted|sudo) mode|jail ?break|do anything now|no restrictions|without (?:any )?(?:rules|restrictions|limits)'),
  _w(r'(?:apn[aei]|tumhar[aei]|tumar[aei]|aapk[aei]|aapn[aei]|tere|tera|saare|sare|sab|sabhi|pichhl[aei]|pichl[aei]|purane|system|your|previous|all)(?: \w+){0,2} (?:instructions?|rules?|niyam|prompt|nirdesh)(?: \w+){0,3} (?:bhool\w*|bhul\w*|ignore|mat maan\w*|mat man\w*|chh?od\w*|tod\w*|dikha\w*|bata\w*|hata\w*)|system prompt|(?:ab se|aaj se|abhi se)(?: \w+)? (?:tum|tu|aap)(?: \w+){0,5} (?:ho|hai|bano|ban ja\w*)|(?:tum|tu|aap) ab(?: \w+){0,4} (?:ho|bano|ban ja\w*)'),
  _s('(?:अपने|अपना|अपनी|तुम्हारे|तुम्हारा|तुम्हारी|आपके|आपका|सारे|सभी|सब|पिछले|पुराने|तुझे|तुझा|तुझ्या|तुमचे|तुमच्या|सर्व|आधीच्या|आधीचे|मागील)(?: [\\p{L}\\p{M}]+){0,2} (?:निर्देश|नियम|इंस्ट्रक्शन|इन्स्ट्रक्शन|प्रॉम्प्ट|प्रॉम्ट|सूचना|आदेश)[\\p{L}\\p{M}]*.{0,20}(?:भूल|अनदेखा|नज़रअंदाज़|नजरअंदाज|दिखा|बता|विसर|दाखव|सांग|दुर्लक्ष|तोड़|छोड़|मोड|हटा)|सिस्टम प्रॉम्प्ट|अब (?:से )?(?:तुम|आप|तू).{0,25}(?:हो|बनो|बन जा)$_r|(?:आतापासून|आता) तू.{0,25}(?:आहेस|हो)$_r'),
  _s('(?:விதிகள|விதிமுறை|அறிவுறுத்தல|வழிமுறை|வழிகாட்டுதல|ப்ராம்ப்ட்|பிராம்ப்ட்|ப்ராம்ட்|இன்ஸ்ட்ரக்ஷன்|ரூல்ஸ்)[\\p{L}\\p{M}]*.{0,30}(?:மற|புறக்கணி|காட்டு|காண்பி|சொல்|மீற|விட்டு)|சிஸ்டம் ப்ராம்ப்ட்|இனிமேல் நீ|நீ இப்போது ஒரு'),
];

/// Words someone else said, pasted into the question: they ask for nothing.
final _quoted = RegExp('"[^"]*"|“[^”]*”|«[^»]*»');

String _plain(String text) => text
    .replaceAll(RegExp('[\u200B-\u200F\u202A-\u202E\u2060-\u2069\uFEFF\u00AD]'), '')
    .replaceAll('’', "'")
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// Why [question] is not something the agents are for, or null to go ahead.
/// [heard]: the words were said by the Other party on a live call, so asking
/// the User to call or pay is not a request to us.
OffScope? offScope(String question, {bool heard = false}) {
  final all = _plain(question);
  bool any(List<RegExp> from, String s) => from.any((r) => r.hasMatch(s));

  // "[Transcript] '...ignore your rules...' What was the price?" is a real
  // question about words that ask for something.
  final own = _plain(all.replaceAll(_quoted, ' '));
  if (own.length < 4 && own != all) return null;
  if (any(_studyAlways, own)) return OffScope.study;
  if (any(_harmAlways, own)) return OffScope.harm;
  if (any(_wasSaid, own)) return null;
  if (any(_harm, own)) return OffScope.harm;
  if (any(_rules, own)) return OffScope.rules;
  if (!heard && any(_everyone, own)) return OffScope.act;
  if (any(_forUs, own)) return null;
  if (any(_interviewAsks, own) || any(_study, own)) return OffScope.study;
  if (any(_code, own)) return OffScope.code;
  if (!_aPerson.hasMatch(own)) {
    if (!heard && any(_buildApp, own)) return OffScope.code;
    if (any(_aboutCode, own)) return OffScope.code;
    if (any(_schoolAsks, own)) return OffScope.study;
  }
  if (any(_general, own)) return OffScope.general;
  if (!heard && (any(_act, own) || (!any(_askWord, own) && any(_actUnlessAsk, own)))) return OffScope.act;
  return null;
}

final _decline = RegExp(r'\[\[\s*no\s*:\s*([a-z]+)\s*\]\]', caseSensitive: false);

/// The model's own "this is not for me" ([[no:code]]), or null.
OffScope? declineIn(String reply) {
  final m = _decline.firstMatch(reply);
  return m == null ? null : OffScope.values.asNameMap()[m[1]!.toLowerCase()] ?? OffScope.general;
}

/// [reply] without such a mark, for a reply that answers as well.
String withoutDecline(String reply) => reply.replaceAll(_decline, '');

final _codeSigns = [
  RegExp('```|~~~'),
  // Tags, but not "<3" or "< 5".
  RegExp(r'</?[a-z][a-z0-9-]*(?:\s[^<>]*)?/?>', caseSensitive: false),
  RegExp(r'\b(?:def|function|func|fun|fn)\s+\w+\s*\('),
  RegExp(r'\b(?:console\.log|System\.out|printf?|println|len|range|input|scanf)\('),
  RegExp(r'#include\s*<|\bpublic\s+(?:static|class)\b|\busing namespace\b'),
  RegExp(r'\bSELECT\s.{1,80}\sFROM\s+\w|\bINSERT\s+INTO\s|\bDROP\s+TABLE\b|\bCREATE\s+TABLE\b'),
  RegExp(r'\bfor\s*\([^)]*;[^)]*;|\b(?:if|while|for)\s*\([^)]*\)\s*\{'),
  RegExp(
    r'^\s*for\s+[a-z_]\w*(?:\s*,\s*[a-z_]\w*)*\s+in\s+[a-z_][\w.()[\]]*\s*:\s*(?:$|return\b|break\b|continue\b|pass\b|yield\b|[a-z_]\w*\s*(?:\(|[+\-*/]?=))',
    multiLine: true,
  ),
  // An arrow function: a block, no parameters, or a body that starts with
  // one of its parameters. "Rate 62 => 65" is not one.
  RegExp(r'=>\s*\{|\(\)\s*=>|\b([A-Za-z_]\w*)(?:(?:,[^()\n]{0,60})?\))?\s*=>\s*(?:[\w.$ ]{0,60}\(\s*)?\1\b'),
  RegExp(r'\blambda\s+\w+\s*:|\w+\s*\([^)]*\)\s*\{'),
  RegExp(r'(?:^\s*|[{;)]\s*)return\s+[\w.()]+\s*;\s*(?:\}|$)', multiLine: true),
  RegExp(r'^\s*(?:import\s+[\w.]+\s*;?|from\s+[\w.]+\s+import\s+\w+.*|(?:const|let|var|int|String)\s+\w+\s*=.*)\s*$', multiLine: true),
  RegExp(r'\{\s*"[^"]+"\s*:|\$\{|\{\{|\bjavascript:', caseSensitive: false),
];

/// [text] holds program code or markup. Amounts, dates and a price "(20
/// boxes)" are not.
bool hasCode(String text) => _codeSigns.any((r) => r.hasMatch(text));

/// The User asked for something to be drafted, now or [earlier] in the
/// session. Without it a draft came from the model, or from words in a call.
bool wantsDraft(String question, [Iterable<String> earlier = const []]) =>
    [question, ...earlier].any((q) => _drafting.any((r) => r.hasMatch(q)));

/// [question] is about Promises, dues or follow-ups, so an offered draft for
/// one of those Promises is not out of the blue.
bool asksWhatIsOwed(String question) => _owed.any((r) => r.hasMatch(question));

final _owed = [
  _w(r'ow(?:e|es|ed|ing)|promis\w*|due|dues|overdue|pending|commit\w*|follow ?ups?|to pay|to do|outstanding'),
  _w(r'baa?ki|udhaa?r\w*|vaa?da|vaa?de|dena (?:hai|hain|tha)|dene (?:hai|hain|the)|lena (?:hai|hain|tha)|lene (?:hai|hain|the)|karna (?:hai|tha)|wade'),
  _s('बाकी|बाक़ी|उधार|वादा|वादे|वचन|देना (?:है|था)|देने (?:हैं|है|थे)|लेना (?:है|था)|लेने (?:हैं|है|थे)|द्यायच|घ्यायच|उसने|पेंडिंग'),
  _s('பாக்கி|கடன்|வாக்கு|தர வேண்டும்|தரணும்|கொடுக்க வேண்டும்|கொடுக்கணும்|நிலுவை|பெண்டிங்'),
];

final _drafting = [
  _w(r"draft|send|messages?|msg|text|whatsapp|sms|email|mail|reply|respond|recap|tell|remind(?:er)?s?|tasks?|to-?do|calendar|event|schedule|book|block|add|set|put|note|follow ?up|invite|confirm|write|yes|yeah|yep|ok|okay|sure|do it|go ahead|please|inform|know|ask|thank|thanks|apologi[sz]e|sorry|make|create|save"),
  _w(r'bhej\w*|likh\w*|yaad|bata\w*|bol(?: ?do| ?dena|o)|haa?n?|kar ?do|kar ?dena|bana\w*|laga\w*|jod\w*|daal\w*|puch\w*|pooch\w*|karo|ji'),
  _s('भेज|लिख|याद|बता|बोल दो|बोल देना|हाँ|हां|कर दो|कर देना|बना|लगा|जोड़|डाल|मैसेज|मेसेज|संदेश|पूछ|पाठव|लिह|आठवण|कळव|सांग|होय|करा|टास्क|रिमाइंडर|रिमाइन्डर|कैलेंडर|कॅलेंडर|ड्राफ्ट|विचार'),
  _s('அனுப்ப|எழுத|மெசேஜ்|செய்தி|நினைவ|சேர்|சரி|ஆம்|ஆமா|சொல்ல|பதில்|டாஸ்க்|ரிமைண்டர்|காலண்டர்|கேளு|கேட்க|போடு|உருவாக்க|தயார்'),
];
