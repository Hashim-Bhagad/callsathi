/// A local stand-in for Fireworks AI and Sarvam, so the CallSathi app can be
/// driven end to end on an emulator with no real API keys.
///
/// Run: `dart run bin/mock_cloud.dart --port 8787`, then build the app with
/// `--dart-define=CLOUD_BASE_URL=http://10.0.2.2:8787`.
///
/// Every answer is canned, built to pass the parsers in
/// packages/callsathi_core. One log line per request: method, path and the
/// canned branch that answered. Request bodies are never logged.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

// ---------------------------------------------------------------------------
// The scripted call: a fake "SBI KYC" scam.

/// What the realtime socket says, one final about every 4 s of audio.
/// `--script business` swaps in [businessRealtimeScript].
var realtimeScript = scamRealtimeScript;

/// The story: scam (default), business or demo2 (`--script <name>`).
var scriptName = 'scam';

const scamRealtimeScript = [
  'Hello, main SBI head office se bol raha hoon.',
  'Aapka KYC aaj expire ho raha hai, account block ho jayega.',
  'Abhi aapke phone pe ek OTP aayega, woh OTP bata dijiye.',
];

/// `--script business`: two ordinary calls from Ramesh. The first realtime
/// session is the tiles order; every later one is the follow-up, where he
/// asks the rate agreed last time (Quick answer shows only on calls that are
/// not risky, so it has no money words).
const businessRealtimeScript = [
  'Namaste, main Ramesh bol raha hoon, tiles ke baare mein.',
  'Mujhe 20 box chahiye, 450 rupaye per box theek hai?',
  'Theek hai, kal tak bhej dijiye.',
];

const businessFollowUpRealtimeScript = [
  'Namaste, Ramesh bol raha hoon, tiles ke baare mein.',
  'Kal ki delivery pakki hai na?',
  'Pichhli baar jo rate tay hua tha, woh kya tha?',
];

/// Realtime sessions and transcript downloads seen so far for `--script
/// business`: the first of each is the order, later ones the follow-up.
var businessSessions = 0;
final businessBlobScripts = <String, bool>{};

/// The after-call diarized transcript (speaker 0 = caller, 1 = the User).
const diarizedScript = [
  ('0', 0.4, 3.6, 'Hello, main SBI head office se bol raha hoon.'),
  ('1', 4.0, 5.2, 'Haan ji, boliye.'),
  ('0', 5.6, 9.8, 'Aapka KYC aaj expire ho raha hai, account block ho jayega.'),
  ('1', 10.2, 11.8, 'Accha, toh kya karna hoga?'),
  ('0', 12.2, 16.4, 'Abhi aapke phone pe ek OTP aayega, woh OTP bata dijiye.'),
  ('1', 16.8, 20.6, 'Main OTP kisi ko nahi batata. Main khud branch jaake baat karunga.'),
];

/// The after-call transcript for `--script business`: a tiles order with a
/// Promise each way (speaker 0 = Ramesh, 1 = the User).
const businessDiarizedScript = [
  ('0', 0.4, 3.8, 'Namaste, main Ramesh bol raha hoon, tiles ke baare mein.'),
  ('1', 4.2, 6.0, 'Haan Ramesh ji, boliye.'),
  ('0', 6.4, 10.2, 'Mujhe 20 box chahiye, 450 rupaye per box theek hai?'),
  ('1', 10.6, 15.0, 'Haan, rate 450 rupaye per box, 20 box ka order pakka.'),
  ('0', 15.4, 18.8, 'Theek hai, kal tak bhej dijiye.'),
  ('1', 19.2, 23.0, 'Haan, kal tak 20 box bhej dunga, aap 5000 advance bhej dena.'),
  ('0', 23.4, 25.6, 'Haan, main aaj shaam 5000 bhej dunga.'),
];

/// Ramesh's second call: he checks the delivery and asks the rate again.
/// Nothing new is promised.
const businessFollowUpDiarizedScript = [
  ('0', 0.4, 3.6, 'Namaste, Ramesh bol raha hoon, tiles ke baare mein.'),
  ('1', 4.0, 5.6, 'Haan Ramesh ji, boliye.'),
  ('0', 6.0, 9.4, 'Kal ki delivery pakki hai na?'),
  ('1', 9.8, 12.6, 'Haan, kal 20 box pahunch jayenge.'),
  ('0', 13.0, 16.4, 'Pichhli baar jo rate tay hua tha, woh kya tha?'),
  ('1', 16.8, 20.4, 'Rate 450 rupaye per box tha.'),
  ('0', 20.8, 23.0, 'Theek hai, shukriya.'),
];

bool get businessScript => identical(realtimeScript, businessRealtimeScript);

// ---------------------------------------------------------------------------
// `--script demo2`: three calls in order, for the second mentor demo.
//
//  1. Ramesh, a supplier, quotes vitrified tile at ₹59 per sq ft and Fe500 TMT
//     steel at ₹60 per kg, GST included, transport free.
//  2. Ramesh calls back from the same number. Suresh asks the tile rate (the
//     Quick answer finds ₹59 per sq ft in call 1), Ramesh says steel is now
//     ₹65 per kg (the changed-rate flag against ₹60), and Suresh offers to
//     check the Pune rate (the lookup suggestion).
//  3. Another number says their bank account has changed, pauses, then
//     pushes to transfer the money right now (the payment-change warning).
//
// Realtime sessions and transcript downloads each count up: the first is
// call 1, the second call 2, every later one call 3. Restart the server to
// start the story again.

bool get demo2Script => scriptName == 'demo2';

/// The realtime finals, one per 4 s of audio. An empty line is a silent
/// slot: nothing is sent for it.
const demo2RealtimeScripts = [
  [
    'Namaste Suresh bhai, Ramesh bol raha hoon.',
    'Vitrified tile 59 rupaye square foot padega.',
    'Fe500 TMT 60 rupaye kilo, GST included, transport free.',
  ],
  [
    'Namaste Suresh bhai, Ramesh bol raha hoon.',
    'Vitrified tile ka rate kya hai?',
    'Steel ka naya rate, Fe500 TMT 65 rupaye kilo.',
    // Two silent slots: the tile answer shows for 12 s, and the Pune line
    // must come after it has gone so the slot can ask "Look this up?". A
    // line exactly 12 s after the question would land on the same tick as
    // the clear and be dropped.
    '',
    '',
    'Main Pune ka TMT rate check karke batata hoon.',
  ],
  [
    'Hello, supplier ke office se bol raha hoon.',
    'Our bank account has changed, please pay the new one.',
    '',
    'Please transfer the money right now.',
  ],
];

/// The after-call transcripts (speaker 0 = the caller, 1 = Suresh). In call
/// 1 the tile and the steel rates fall in separate Passages (the first runs
/// 20 s and a 2 s gap follows), so each Passage has one amount and the live
/// lookup can tell which price is whose.
const demo2DiarizedScripts = [
  [
    ('0', 0.4, 3.6, 'Namaste Suresh bhai, Ramesh bol raha hoon.'),
    ('1', 4.0, 6.2, 'Haan Ramesh ji, tile aur steel ka rate batao.'),
    ('0', 6.6, 10.4, 'Vitrified tile 59 rupaye square foot padega.'),
    ('1', 10.8, 13.6, 'Theek hai, tile ka rate note kar liya.'),
    ('0', 14.0, 20.4, 'Aur kuch chahiye toh bataiye, stock taiyaar hai.'),
    ('1', 22.4, 25.6, 'Haan, Fe500 TMT steel ka rate kya hai?'),
    ('0', 26.0, 31.2, 'Fe500 TMT 60 rupaye kilo, GST included, transport free.'),
    ('1', 31.6, 35.4, 'Theek hai, kal tak order confirm kar dunga.'),
    ('0', 35.8, 38.6, 'Theek hai, quote WhatsApp pe bhej deta hoon.'),
  ],
  [
    ('0', 0.4, 3.4, 'Namaste Suresh bhai, Ramesh bol raha hoon.'),
    ('1', 3.8, 6.0, 'Vitrified tile ka rate kya hai?'),
    ('0', 6.4, 9.2, 'Tile ka rate wahi hai.'),
    ('0', 9.6, 13.4, 'Steel ka naya rate, Fe500 TMT 65 rupaye kilo.'),
    ('1', 13.8, 17.6, 'Main Pune ka TMT rate check karke batata hoon.'),
    ('0', 18.0, 20.0, 'Theek hai, shukriya.'),
  ],
  [
    ('0', 0.4, 3.6, 'Hello, supplier ke office se bol raha hoon.'),
    ('1', 4.0, 5.2, 'Haan, boliye.'),
    ('0', 5.6, 9.4, 'Our bank account has changed, please pay the new one.'),
    ('1', 9.8, 11.6, 'Kaunsa account?'),
    ('0', 13.6, 16.8, 'Please transfer the money right now.'),
    ('1', 17.2, 21.0, 'Main pehle Ramesh ji ko unke purane number pe call karke poochhunga.'),
  ],
];

var demo2Sessions = 0;
final demo2BlobScripts = <String, int>{};

/// Which demo2 call a realtime session or a download is: 0, 1 or 2.
int demo2Call(int n) => math.min(n, demo2RealtimeScripts.length - 1);

/// English rewrites for the scripted lines (unknown lines pass through).
const englishFor = {
  'Namaste, main Ramesh bol raha hoon, tiles ke baare mein.': 'Hello, this is Ramesh, about the tiles.',
  'Haan Ramesh ji, boliye.': 'Yes Ramesh ji, go ahead.',
  'Pichhli baar jo rate tay hua tha, woh kya tha?': 'What was the rate we agreed last time?',
  'Mujhe 20 box chahiye, 450 rupaye per box theek hai?': 'I need 20 boxes; is 450 rupees a box okay?',
  'Haan, rate 450 rupaye per box, 20 box ka order pakka.':
      'Yes, the rate is 450 rupees a box; the order of 20 boxes is confirmed.',
  'Namaste, Ramesh bol raha hoon, tiles ke baare mein.': 'Hello, Ramesh here, about the tiles.',
  'Kal ki delivery pakki hai na?': 'Tomorrow\'s delivery is confirmed, right?',
  'Haan, kal 20 box pahunch jayenge.': 'Yes, the 20 boxes will reach you tomorrow.',
  'Rate 450 rupaye per box tha.': 'The rate was 450 rupees a box.',
  'Theek hai, shukriya.': 'Okay, thanks.',
  'Theek hai, kal tak bhej dijiye.': 'Okay, please send them by tomorrow.',
  'Haan, kal tak 20 box bhej dunga, aap 5000 advance bhej dena.':
      'Yes, I will send 20 boxes by tomorrow; you send 5000 as advance.',
  'Haan, main aaj shaam 5000 bhej dunga.': 'Yes, I will send 5000 this evening.',
  'Hello, main SBI head office se bol raha hoon.': 'Hello, I am calling from the SBI head office.',
  'Haan ji, boliye.': 'Yes, go ahead.',
  'Aapka KYC aaj expire ho raha hai, account block ho jayega.':
      'Your KYC expires today and the account will be blocked.',
  'Accha, toh kya karna hoga?': 'Okay, so what do I have to do?',
  'Abhi aapke phone pe ek OTP aayega, woh OTP bata dijiye.': 'An OTP will come to your phone now; tell me that OTP.',
  'Main OTP kisi ko nahi batata. Main khud branch jaake baat karunga.':
      'I do not share my OTP with anyone. I will go to the branch myself and talk to them.',
  // demo2
  'Namaste Suresh bhai, Ramesh bol raha hoon.': 'Hello Suresh, this is Ramesh.',
  'Haan Ramesh ji, tile aur steel ka rate batao.': 'Yes Ramesh ji, tell me the tile and steel rates.',
  'Vitrified tile 59 rupaye square foot padega.': 'Vitrified tile will be ₹59 per sq ft.',
  'Theek hai, tile ka rate note kar liya.': 'Okay, I noted the tile rate.',
  'Aur kuch chahiye toh bataiye, stock taiyaar hai.': 'Tell me if you need anything else; the stock is ready.',
  'Haan, Fe500 TMT steel ka rate kya hai?': 'Yes, what is the rate for Fe500 TMT steel?',
  'Fe500 TMT 60 rupaye kilo, GST included, transport free.':
      'Fe500 TMT is ₹60 per kg, GST included, transport free.',
  'Theek hai, kal tak order confirm kar dunga.': 'Okay, I will confirm the order by tomorrow.',
  'Theek hai, quote WhatsApp pe bhej deta hoon.': 'Okay, I will send the quote on WhatsApp.',
  'Vitrified tile ka rate kya hai?': 'What is the vitrified tile rate?',
  'Tile ka rate wahi hai.': 'The tile rate is the same.',
  'Steel ka naya rate, Fe500 TMT 65 rupaye kilo.': 'The new steel rate: Fe500 TMT is ₹65 per kg.',
  'Main Pune ka TMT rate check karke batata hoon.': 'I will check the TMT rate in Pune and tell you.',
  'Hello, supplier ke office se bol raha hoon.': "Hello, I'm calling from the supplier's office.",
  'Haan, boliye.': 'Yes, go ahead.',
  'Kaunsa account?': 'Which account?',
  'Main pehle Ramesh ji ko unke purane number pe call karke poochhunga.':
      "I will first call Ramesh ji on his old number and ask.",
};

const voiceQuestion = 'What rate did we agree last time?';

// ---------------------------------------------------------------------------

Future<void> main(List<String> args) async {
  var port = 8787;
  for (var i = 0; i < args.length; i++) {
    if (args[i] == '--port' && i + 1 < args.length) port = int.parse(args[++i]);
    if (args[i].startsWith('--port=')) port = int.parse(args[i].substring(7));
    if (args[i] == '--script' || args[i].startsWith('--script=')) {
      scriptName = args[i] != '--script' ? args[i].substring(9) : (i + 1 < args.length ? args[++i] : '');
      if (scriptName == 'business') realtimeScript = businessRealtimeScript;
      if (!const ['scam', 'business', 'demo2'].contains(scriptName)) {
        stderr.writeln('Unknown --script "$scriptName" (use scam, business or demo2)');
        exit(64);
      }
    }
  }
  final server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  stdout.writeln(
    'mock_cloud listening on 0.0.0.0:$port '
    '(realtime script: $scriptName)',
  );
  final mock = MockCloud();
  await for (final req in server) {
    unawaited(
      mock.handle(req).catchError((Object e) {
        log(req.method, req.uri.path, 'internal error ${e.runtimeType}');
        try {
          req.response.statusCode = 500;
          req.response.write(
            jsonEncode({
              'error': {'message': 'mock internal error'},
            }),
          );
          req.response.close();
        } catch (_) {}
      }),
    );
  }
}

void log(String method, String path, String branch) {
  final t = DateTime.now().toIso8601String().substring(11, 23);
  stdout.writeln('$t $method $path -> $branch');
}

class _Job {
  _Job(this.id);
  final String id;
  final List<String> files = [];
  int uploadedBytes = 0;
  bool started = false;
  int statusCalls = 0;
}

class MockCloud {
  final _jobs = <String, _Job>{};
  var _jobSeq = 0;
  var _chatSeq = 0;

  Future<void> handle(HttpRequest req) async {
    final path = req.uri.path;
    final m = req.method;

    if (path == '/speech-to-text-realtime/ws') return _realtime(req);

    if (m == 'POST' && path == '/inference/v1/chat/completions') return _chat(req);
    if (m == 'POST' && path == '/inference/v1/embeddings') return _embeddings(req);

    if (m == 'POST' && path == '/speech-to-text') return _translate(req);
    if (m == 'POST' && path == '/speech-to-text/job/v1') return _createJob(req);
    if (m == 'POST' && path == '/speech-to-text/job/v1/upload-files') return _uploadUrls(req);
    if (m == 'POST' && path == '/speech-to-text/job/v1/download-files') return _downloadUrls(req);
    final jobRoute = RegExp(r'^/speech-to-text/job/v1/([^/]+)/(start|status)$').firstMatch(path);
    if (jobRoute != null) {
      final id = Uri.decodeComponent(jobRoute[1]!);
      if (m == 'POST' && jobRoute[2] == 'start') return _start(req, id);
      if (m == 'GET' && jobRoute[2] == 'status') return _status(req, id);
    }
    if (m == 'PUT' && path.startsWith('/blob/upload/')) return _blobPut(req);
    if (m == 'GET' && path.startsWith('/blob/download/')) return _blobGet(req);
    if (m == 'GET' && (path == '/' || path == '/health')) {
      await _drain(req);
      log(m, path, 'health');
      return _json(req, 200, {'ok': true, 'jobs': _jobs.length});
    }

    await _drain(req);
    log(m, path, 'not found');
    return _json(req, 404, {
      'error': {'message': 'mock_cloud: no route for $m $path'},
    });
  }

  // -------------------------------------------------------------------------
  // Helpers

  Future<List<int>> _bytes(HttpRequest req) async {
    final b = BytesBuilder(copy: false);
    await for (final c in req) {
      b.add(c);
    }
    return b.takeBytes();
  }

  Future<void> _drain(HttpRequest req) async {
    await req.drain<void>();
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest req) async {
    final bytes = await _bytes(req);
    if (bytes.isEmpty) return {};
    final v = jsonDecode(utf8.decode(bytes));
    return v is Map ? v.cast<String, dynamic>() : {};
  }

  Future<void> _json(HttpRequest req, int status, Object body) async {
    req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..add(utf8.encode(jsonEncode(body)));
    await req.response.close();
  }

  /// Base URL as the client reached us (10.0.2.2 from the emulator,
  /// localhost from curl), so signed URLs point back at this server.
  String _base(HttpRequest req) {
    final host = req.headers.value(HttpHeaders.hostHeader) ?? 'localhost:${req.connectionInfo?.localPort ?? 8787}';
    return 'http://$host';
  }

  // -------------------------------------------------------------------------
  // Sarvam Batch

  Future<void> _createJob(HttpRequest req) async {
    await _readJson(req);
    final id = 'mockjob-${++_jobSeq}-${DateTime.now().millisecondsSinceEpoch}';
    _jobs[id] = _Job(id);
    log(req.method, req.uri.path, 'stt create job=$id');
    return _json(req, 200, {
      'job_id': id,
      'job_state': 'Accepted',
      'job_parameters': {'model': 'saaras:v4', 'mode': 'codemix', 'with_diarization': true, 'num_speakers': 2},
    });
  }

  _Job _job(String id) => _jobs.putIfAbsent(id, () => _Job(id));

  Future<void> _uploadUrls(HttpRequest req) async {
    final j = await _readJson(req);
    final id = j['job_id']?.toString() ?? 'unknown';
    final files = [for (final f in (j['files'] as List?) ?? const []) f.toString()];
    final job = _job(id)..files.addAll(files);
    final base = _base(req);
    log(req.method, req.uri.path, 'stt upload-urls job=$id files=${files.length}');
    return _json(req, 200, {
      'job_id': job.id,
      'job_state': 'Accepted',
      'upload_urls': {
        for (final f in files)
          f: {
            'file_url': '$base/blob/upload/${Uri.encodeComponent(id)}/${Uri.encodeComponent(f)}',
            'file_metadata': null,
          },
      },
      'storage_container_type': 'Azure',
    });
  }

  Future<void> _blobPut(HttpRequest req) async {
    final parts = req.uri.pathSegments; // blob, upload, job, file
    final id = parts.length > 2 ? parts[2] : 'unknown';
    final bytes = await _bytes(req);
    _job(id).uploadedBytes += bytes.length;
    log(req.method, '/blob/upload/$id/…', 'blob put ${bytes.length} bytes');
    req.response.statusCode = 201;
    await req.response.close();
  }

  Future<void> _start(HttpRequest req, String id) async {
    await _drain(req);
    final job = _job(id)..started = true;
    log(req.method, req.uri.path, 'stt start job=$id');
    return _json(req, 200, {'job_id': job.id, 'job_state': 'Pending'});
  }

  Future<void> _status(HttpRequest req, String id) async {
    await _drain(req);
    final job = _job(id);
    job.statusCalls++;
    final files = job.files.isEmpty ? ['call.m4a'] : job.files;
    if (job.statusCalls == 1) {
      log(req.method, req.uri.path, 'stt status Running job=$id');
      return _json(req, 200, {
        'job_id': id,
        'job_state': 'Running',
        'total_files': files.length,
        'successful_files_count': 0,
        'failed_files_count': 0,
        'job_details': <Object>[],
      });
    }
    log(req.method, req.uri.path, 'stt status Completed job=$id');
    return _json(req, 200, {
      'job_id': id,
      'job_state': 'Completed',
      'total_files': files.length,
      'successful_files_count': files.length,
      'failed_files_count': 0,
      'error_message': null,
      'job_details': [
        {
          'inputs': [
            {'file_name': files.first, 'file_id': '0'},
          ],
          'outputs': [
            {'file_name': '0.json', 'file_id': '0'},
          ],
          'state': 'Success',
          'error_message': null,
        },
      ],
    });
  }

  Future<void> _downloadUrls(HttpRequest req) async {
    final j = await _readJson(req);
    final id = j['job_id']?.toString() ?? 'unknown';
    final files = [
      for (final f in (j['files'] as List?) ?? const ['0.json']) f.toString(),
    ];
    final base = _base(req);
    log(req.method, req.uri.path, 'stt download-urls job=$id files=${files.length}');
    return _json(req, 200, {
      'job_id': id,
      'job_state': 'Completed',
      'download_urls': {
        for (final f in files)
          f: {
            'file_url': '$base/blob/download/${Uri.encodeComponent(id)}/${Uri.encodeComponent(f)}',
            'file_metadata': null,
          },
      },
      'storage_container_type': 'Azure',
    });
  }

  Future<void> _blobGet(HttpRequest req) async {
    await _drain(req);
    final parts = req.uri.pathSegments;
    final id = parts.length > 2 ? parts[2] : 'unknown';
    final followUp = businessScript && businessBlobScripts.putIfAbsent(id, () => businessBlobScripts.isNotEmpty);
    final demo2 = demo2Script ? demo2Call(demo2BlobScripts.putIfAbsent(id, () => demo2BlobScripts.length)) : null;
    final script = demo2 != null
        ? demo2DiarizedScripts[demo2]
        : !businessScript
        ? diarizedScript
        : followUp
        ? businessFollowUpDiarizedScript
        : businessDiarizedScript;
    final name = demo2 != null
        ? 'demo2 call ${demo2 + 1}'
        : !businessScript
        ? 'SBI KYC'
        : followUp
        ? 'tiles follow-up'
        : 'tiles order';
    log(req.method, '/blob/download/$id/…', 'blob get diarized $name script');
    return _json(req, 200, {
      'request_id': id,
      'transcript': script.map((e) => e.$4).join(' '),
      'language_code': 'hi-IN',
      'diarized_transcript': {
        'entries': [
          for (final (spk, t0, t1, text) in script)
            {'transcript': text, 'start_time_seconds': t0, 'end_time_seconds': t1, 'speaker_id': spk},
        ],
      },
      'timestamps': null,
    });
  }

  // -------------------------------------------------------------------------
  // Sarvam sync speech-to-text (voice question, translate mode)

  Future<void> _translate(HttpRequest req) async {
    final bytes = await _bytes(req);
    log(req.method, req.uri.path, 'voice translate (${bytes.length} bytes in)');
    return _json(req, 200, {
      'request_id': 'mock-voice-${DateTime.now().millisecondsSinceEpoch}',
      'transcript': voiceQuestion,
      'language_code': 'hi-IN',
    });
  }

  // -------------------------------------------------------------------------
  // Sarvam realtime WebSocket

  Future<void> _realtime(HttpRequest req) async {
    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      await _drain(req);
      log(req.method, req.uri.path, 'realtime: not a websocket upgrade (400)');
      return _json(req, 400, {
        'error': {'message': 'websocket upgrade required'},
      });
    }
    final hasKey = (req.headers.value('api-subscription-key') ?? '').isNotEmpty;
    final ws = await WebSocketTransformer.upgrade(req);
    log('WS', req.uri.path, 'realtime session.begin (key ${hasKey ? 'present' : 'missing'})');
    ws.add(jsonEncode({'event': 'session.begin', 'session_id': 'mock-rt-${DateTime.now().millisecondsSinceEpoch}'}));

    final lines = demo2Script
        ? demo2RealtimeScripts[demo2Call(demo2Sessions++)]
        : businessScript && businessSessions++ > 0
        ? businessFollowUpRealtimeScript
        : realtimeScript;
    if (demo2Script) stdout.writeln('   demo2 realtime: call ${demo2Call(demo2Sessions - 1) + 1}');
    const framesPerLine = 40; // 40 x 100 ms = 4 s of audio
    var frames = 0;
    var audioBytes = 0;
    var finalsSent = 0;
    var partialsSent = 0;
    var ended = false;

    void sendLine(int i, {required bool isFinal}) {
      final full = lines[i];
      if (full.isEmpty) return; // A silent slot.
      final words = full.split(' ');
      final text = isFinal ? full : words.take((words.length / 2).ceil()).join(' ');
      final start = i * 4.0 + 0.3;
      final end = isFinal ? i * 4.0 + 3.8 : i * 4.0 + 2.0;
      ws.add(
        jsonEncode({
          'event': isFinal ? 'transcript.final' : 'transcript.partial',
          'text': text,
          'start_s': start,
          'end_s': end,
          'language_code': 'hi-IN',
        }),
      );
    }

    await for (final raw in ws) {
      if (raw is! String) continue;
      Map<String, dynamic> msg;
      try {
        msg = (jsonDecode(raw) as Map).cast<String, dynamic>();
      } catch (_) {
        continue;
      }
      final event = msg['event'];
      if (event == 'audio_input') {
        frames++;
        final a = msg['audio'];
        if (a is String)
          audioBytes +=
              (a.length * 3) ~/ 4 -
              (a.endsWith('==')
                  ? 2
                  : a.endsWith('=')
                  ? 1
                  : 0);
        // Partial at 2 s into each line, final at 4 s.
        while (partialsSent < lines.length && frames >= partialsSent * framesPerLine + framesPerLine ~/ 2) {
          sendLine(partialsSent++, isFinal: false);
        }
        while (finalsSent < lines.length && frames >= (finalsSent + 1) * framesPerLine) {
          sendLine(finalsSent, isFinal: true);
          stdout.writeln('   realtime final ${finalsSent + 1}/${lines.length} at frame $frames');
          finalsSent++;
        }
      } else if (event == 'end') {
        ended = true;
        final dur = double.parse((audioBytes / 32000).toStringAsFixed(2));
        try {
          ws.add(jsonEncode({'event': 'session.end', 'audio_duration_s': dur}));
        } catch (_) {}
        await ws.close(WebSocketStatus.normalClosure);
        log('WS', req.uri.path, 'realtime session.end frames=$frames audio_duration_s=$dur finals=$finalsSent');
        break;
      }
    }
    if (!ended) log('WS', req.uri.path, 'realtime closed by client frames=$frames finals=$finalsSent');
  }

  // -------------------------------------------------------------------------
  // Fireworks embeddings

  Future<void> _embeddings(HttpRequest req) async {
    final j = await _readJson(req);
    final input = j['input'];
    final texts = input is List ? [for (final t in input) t.toString()] : [input?.toString() ?? ''];
    final dims = (j['dimensions'] as num?)?.toInt() ?? 768;
    log(req.method, req.uri.path, 'embeddings n=${texts.length} dims=$dims');
    return _json(req, 200, {
      'object': 'list',
      'model': j['model'] ?? 'fireworks/qwen3-embedding-8b',
      'data': [
        for (final (i, t) in texts.indexed) {'object': 'embedding', 'index': i, 'embedding': embedText(t, dims)},
      ],
      'usage': {'prompt_tokens': texts.fold<int>(0, (a, t) => a + t.length ~/ 4), 'total_tokens': 0},
    });
  }

  // -------------------------------------------------------------------------
  // Fireworks chat completions

  Future<void> _chat(HttpRequest req) async {
    final j = await _readJson(req);
    final model = j['model']?.toString() ?? '';
    final messages = [
      for (final m in (j['messages'] as List?) ?? const [])
        if (m is Map) m.cast<String, dynamic>(),
    ];
    final tools = [
      for (final t in (j['tools'] as List?) ?? const [])
        if (t is Map) t.cast<String, dynamic>(),
    ];
    final rf = j['response_format'];
    final js = rf is Map ? (rf['json_schema'] as Map?)?.cast<String, dynamic>() : null;
    final schemaName = js?['name']?.toString();
    final schema = (js?['schema'] as Map?)?.cast<String, dynamic>();
    final system = messages.where((m) => m['role'] == 'system').map((m) => '${m['content']}').join('\n');
    final short = model.split('/').last;

    String branch;
    Map<String, dynamic> message;
    if (tools.isNotEmpty || system.contains("You answer the User's questions about their own phone calls")) {
      (branch, message) = askAgentReply(messages, tools);
    } else if (schemaName == 'scam_confirmation' ||
        system.contains('You read the last 60 seconds of a live phone call')) {
      branch = 'ScamConfirmer';
      message = _content(jsonEncode(scamConfirmation(messages)));
    } else if (schemaName == 'draft_summary' || system.contains('You write a quick draft summary of a phone call')) {
      branch = 'LiveDraftSummarizer';
      message = _content(jsonEncode(liveDraft(messages)));
    } else if (schemaName == 'call_digest') {
      final retry = messages.any(
        (m) => m['role'] == 'user' && '${m['content']}'.startsWith('Your answer failed validation'),
      );
      branch = 'DigestRunner${retry ? ' (retry after validation error)' : ''}';
      message = _content(jsonEncode(digest(messages, schema)));
    } else if (schemaName == 'english_transcript') {
      branch = 'TranslateRunner';
      message = _content(jsonEncode(englishTranscript(messages)));
    } else if (schema != null) {
      branch = 'unknown json schema "$schemaName" (generic fill from schema)';
      message = _content(jsonEncode(fillSchema(schema)));
    } else {
      branch = 'unknown chat shape';
      message = _content('ok');
    }
    log(req.method, req.uri.path, 'chat($short) $branch');
    final finish = (message['tool_calls'] as List?)?.isNotEmpty == true ? 'tool_calls' : 'stop';
    return _json(req, 200, {
      'id': 'mock-chat-${++_chatSeq}',
      'object': 'chat.completion',
      'created': DateTime.now().millisecondsSinceEpoch ~/ 1000,
      'model': model,
      'choices': [
        {'index': 0, 'message': message, 'finish_reason': finish},
      ],
      'usage': {'prompt_tokens': 100, 'completion_tokens': 50, 'total_tokens': 150},
    });
  }

  static Map<String, dynamic> _content(String content) => {'role': 'assistant', 'content': content};
}

// ===========================================================================
// Chat callers. Each builder reads only the request and returns what the
// matching parser in callsathi_core accepts.

Map<String, dynamic> _userJson(List<Map<String, dynamic>> messages) {
  final first = messages.firstWhere((m) => m['role'] == 'user', orElse: () => const {});
  try {
    final v = jsonDecode('${first['content'] ?? ''}');
    return v is Map ? v.cast<String, dynamic>() : {};
  } catch (_) {
    return {};
  }
}

bool _negated(String lower) => RegExp(r"\b(nahi|nahin|mat|never|not|won't|don't|do not|kabhi nahi)\b").hasMatch(lower);

/// Scam categories a line shows, by keyword.
List<String> _scamCategoriesIn(String text) {
  final l = text.toLowerCase();
  return [
    if (RegExp(r'\b(otp|pin|cvv|password)\b').hasMatch(l)) 'credential_request',
    if (RegExp(r'\bkyc\b').hasMatch(l)) 'fake_kyc',
    if (RegExp(r'anydesk|teamviewer|screen ?share').hasMatch(l)) 'remote_access',
    if (RegExp(r'\b(arrest|police|cbi|customs|narcotics)\b').hasMatch(l)) 'digital_arrest',
    if (RegExp(r'\b(qr|scan|collect request)\b').hasMatch(l)) 'collect_request',
    if (_paymentChange.hasMatch(l)) 'payment_change',
  ];
}

/// "Our bank account has changed", "naya account": new payment details.
final _paymentChange = RegExp(
  r'\b(bank account|account|upi id|upi)\b.{0,20}\b(has changed|changed|badal gaya|change ho gaya)\b|\bnaya account\b|\bnew (bank )?account\b',
);

/// Rushing words, in English and Hinglish.
final _urgent = RegExp(r'\b(aaj|abhi|turant|immediately|today|jaldi|right now)\b');

/// "Please transfer the money": an ask to send money.
final _transfer = RegExp(r'\b(transfer|pay|bhej do|bhejiye|send the money)\b');

String? _claimedIdentity(String allText) {
  final l = allText.toLowerCase();
  if (l.contains('sbi')) return l.contains('head office') ? 'SBI head office' : 'SBI';
  if (l.contains('bank')) return 'Bank';
  if (RegExp(r'\b(police|cbi)\b').hasMatch(l)) return 'Police';
  return null;
}

/// TranslateRunner (ingest/translate.dart): the English of each scripted line.
Map<String, dynamic> englishTranscript(List<Map<String, dynamic>> messages) => {
  'turns': [
    for (final t in (_userJson(messages)['turns'] as List?) ?? const [])
      if (t is Map) {'idx': t['idx'], 'en': englishFor[t['text']] ?? t['text']},
  ],
};

/// ScamConfirmer (trust/confirm.dart). Parser: `ScamConfirmer.parse`. A
/// signal counts only with `said_by_other_party: true` and a quote found in
/// the transcript, so every quote is a whole segment copied from the request.
Map<String, dynamic> scamConfirmation(List<Map<String, dynamic>> messages) {
  final u = _userJson(messages);
  final segments = [
    for (final s in (u['transcript'] as List?) ?? const [])
      if (s is Map && s['text'] is String) s['text'] as String,
  ];
  final all = segments.join('\n');
  final signals = <Map<String, Object?>>[];
  // A change of payment details anywhere in the window makes a rushed ask to
  // pay in another segment the second sign.
  final paymentChange = segments.any((t) => _paymentChange.hasMatch(t.toLowerCase()) && !_negated(t.toLowerCase()));
  for (final text in segments) {
    final byOther = !_negated(text.toLowerCase());
    for (final c in _scamCategoriesIn(text)) {
      signals.add({'category': c, 'quote': text, 'said_by_other_party': byOther});
    }
    if (byOther &&
        _urgent.hasMatch(text.toLowerCase()) &&
        (_scamCategoriesIn(text).isNotEmpty || (paymentChange && _transfer.hasMatch(text.toLowerCase())))) {
      signals.add({'category': 'urgency', 'quote': text, 'said_by_other_party': true});
    }
    if (byOther && paymentChange && _transfer.hasMatch(text.toLowerCase())) {
      signals.add({'category': 'money_request', 'quote': text, 'said_by_other_party': true});
    }
  }
  // The lexicon hit, if its category is not covered yet.
  final hit = u['hit'];
  if (hit is Map) {
    final cat = hit['category']?.toString();
    final quote = hit['quote']?.toString() ?? '';
    final seg = segments.firstWhere((s) => s.toLowerCase().contains(quote.toLowerCase()), orElse: () => '');
    if (cat != null && seg.isNotEmpty && !signals.any((s) => s['category'] == cat)) {
      signals.add({'category': cat, 'quote': seg, 'said_by_other_party': !_negated(seg.toLowerCase())});
    }
  }
  final credential = signals.any((s) => s['category'] == 'credential_request' && s['said_by_other_party'] == true);
  // demo2: a supplier saying a price is not asking for money; only a verb
  // that asks to send it is.
  final moneyWords = demo2Script ? _transfer : RegExp(r'\b(bhej|transfer|pay|paise|rupaye|rupees)\b');
  final money = segments.any((s) => !_negated(s.toLowerCase()) && moneyWords.hasMatch(s.toLowerCase()));
  final payQuote = segments
      .where((s) => !_negated(s.toLowerCase()) && _transfer.hasMatch(s.toLowerCase()))
      .lastOrNull;
  final chips = <Map<String, String>>[
    for (final m in RegExp(r'\b\d{10}\b').allMatches(all)) {'kind': 'phone', 'text': m[0]!},
    for (final m in RegExp(
      r'(?:₹\s?|rs\.?\s?)\d[\d,]*|\d[\d,]*\s?(?:rupees|rupaye|rupay)',
      caseSensitive: false,
    ).allMatches(all))
      {'kind': 'amount', 'text': m[0]!},
  ];
  return {
    'signals': signals,
    'money_request': money,
    'credential_request': credential,
    'claimed_identity': _claimedIdentity(all),
    'chips': chips,
    // The newer fields, only for a change of payment details: the story, the
    // ask with its quote, and how they pushed.
    if (paymentChange) ...{
      'scenario': 'payment_change',
      'ask': payQuote == null
          ? {'code': 'none', 'quote': '', 'said_by_other_party': false}
          : {'code': 'transfer_money', 'quote': payQuote, 'said_by_other_party': true},
      'tactics': [
        for (final t in segments)
          if (_urgent.hasMatch(t.toLowerCase()) && !_negated(t.toLowerCase()))
            {'tactic': 'urgency', 'quote': t, 'said_by_other_party': true},
      ],
      'confidence': payQuote == null ? 'medium' : 'high',
      'reason': 'Said their bank account changed and asked you to pay the new one now.',
    },
  };
}

/// LiveDraftSummarizer (ingest/live_draft.dart). Parser: `parseDraftLines`
/// then `linesBackedBy`: no line may hold a number missing from the live
/// text, so the canned lines have no digits.
Map<String, dynamic> liveDraft(List<Map<String, dynamic>> messages) {
  final u = _userJson(messages);
  final text = '${u['live_text'] ?? ''}';
  final l = text.toLowerCase();
  final lines = <String>[];
  final who = l.contains('sbi') ? 'a caller saying they are from SBI head office' : 'a caller';
  if (l.contains('kyc')) {
    lines.add('Draft: $who said your KYC expires today and the account will be blocked.');
  } else {
    lines.add('Draft: call with ${u['other_party'] ?? who}.');
  }
  if (RegExp(r'\botp\b').hasMatch(l)) {
    lines.add('They asked you to read out the OTP sent to your phone.');
    lines.add('Next: never share an OTP; banks do not ask for it on a call.');
  } else {
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).take(14).join(' ');
    if (words.isNotEmpty) lines.add('It began: $words');
  }
  return {'summary_en': lines.take(3).toList()};
}

/// DigestRunner (ingest/digest.dart). Parser: `validateDigest`: every
/// Passage id once, every turn_idx real, rewrites keep every number of
/// their Passage, summary exactly 3 lines, user_speaker_id from the schema.
Map<String, dynamic> digest(List<Map<String, dynamic>> messages, Map<String, dynamic>? schema) {
  final u = _userJson(messages);
  final turns = [
    for (final t in (u['turns'] as List?) ?? const [])
      if (t is Map && t['idx'] is int) t.cast<String, dynamic>(),
  ];
  final passages = [
    for (final p in (u['passages'] as List?) ?? const [])
      if (p is Map && p['id'] is int) p.cast<String, dynamic>(),
  ];
  final allowedSpk = <String>[
    for (final e in ((((schema?['properties'] as Map?)?['user_speaker_id'] as Map?)?['enum']) as List?) ?? const [])
      e.toString(),
  ];

  String textOf(Map<String, dynamic> t) => '${t['text'] ?? ''}';
  List<Map<String, dynamic>> turnsIn(Map<String, dynamic> p) => [
    for (final t in turns)
      if ((t['idx'] as int) >= ((p['turn_from'] as num?)?.toInt() ?? 0) &&
          (t['idx'] as int) <= ((p['turn_to'] as num?)?.toInt() ?? -1))
        t,
  ];

  // Who is the User: in a 2-speaker call, the speaker who did not make the
  // scam requests (or who refused).
  final scamTurns = [
    for (final t in turns)
      if (_scamCategoriesIn(textOf(t)).isNotEmpty && !_negated(textOf(t).toLowerCase())) t,
  ];
  final speakers = {
    for (final t in turns)
      if (t['spk'] != null) '${t['spk']}',
  }.toList()..sort();
  var userSpk = 'unknown';
  var spkConf = 0.3;
  if (speakers.length == 2 && scamTurns.isNotEmpty) {
    final scammer = '${scamTurns.first['spk']}';
    final other = speakers.firstWhere((s) => s != scammer, orElse: () => 'unknown');
    if (other != 'unknown') {
      userSpk = other;
      spkConf = 0.85;
    }
  }
  if (allowedSpk.isNotEmpty && !allowedSpk.contains(userSpk)) userSpk = 'unknown';

  int? passageOfTurn(int idx) {
    for (final p in passages) {
      if (idx >= ((p['turn_from'] as num?)?.toInt() ?? 0) && idx <= ((p['turn_to'] as num?)?.toInt() ?? -1)) {
        return p['id'] as int;
      }
    }
    return passages.isEmpty ? null : passages.first['id'] as int;
  }

  final outPassages = [
    for (final p in passages)
      () {
        final ts = turnsIn(p);
        final rewrite = ts.map((t) => englishFor[textOf(t).trim()] ?? textOf(t).trim()).join(' ').trim();
        return {
          'id': p['id'],
          'rewrite_en': rewrite.isEmpty ? '(no words in this passage)' : rewrite,
          'keywords_en': _keywords(ts.map(textOf).join(' ')),
        };
      }(),
  ];

  final entities = <Map<String, Object?>>[];
  for (final t in turns) {
    final text = textOf(t);
    final pid = passageOfTurn(t['idx'] as int);
    if (pid == null) continue;
    final sbi = RegExp(r'\bSBI\b').firstMatch(text);
    if (sbi != null && !entities.any((e) => e['raw_text'] == 'SBI')) {
      entities.add(_entity(pid, t['idx'] as int, 'org', 'SBI'));
    }
    if (text.toLowerCase().contains('head office') && !entities.any((e) => e['kind'] == 'role')) {
      final i = text.toLowerCase().indexOf('head office');
      entities.add(_entity(pid, t['idx'] as int, 'role', text.substring(i, i + 'head office'.length)));
    }
  }

  final scamSignals = <Map<String, Object?>>[];
  for (final t in scamTurns) {
    for (final c in _scamCategoriesIn(textOf(t))) {
      if (const ['credential_request', 'remote_access', 'digital_arrest', 'fake_kyc'].contains(c)) {
        scamSignals.add({'category': c, 'turn_idx': t['idx']});
      }
    }
  }

  final all = turns.map(textOf).join(' ');
  if (demo2Script) {
    final call = all.contains('square foot padega')
        ? 0
        : all.contains('Pune ka TMT')
        ? 1
        : all.contains('bank account has changed')
        ? 2
        : null;
    if (call != null) return _demo2Digest(call, messages, turns, outPassages, passageOfTurn, allowedSpk);
  }
  if (all.contains('tiles')) {
    return all.contains('delivery pakki')
        ? _businessFollowUpDigest(turns, outPassages, passageOfTurn, allowedSpk)
        : _businessDigest(messages, turns, outPassages, passageOfTurn, allowedSpk);
  }
  final identityTurn = turns.where((t) => textOf(t).contains('SBI')).firstOrNull;
  final isScam = scamSignals.isNotEmpty;
  final summary = isScam
      ? [
          'Who: a caller who said he was from ${_claimedIdentity(all) ?? 'a bank'}.',
          'What: he said your KYC expires today, threatened to block the account, and asked for the OTP.',
          'Next: you refused and said you would visit the branch; never share an OTP on a call.',
        ]
      : [
          'Who: a call with ${speakers.length == 2 ? 'one other person' : 'the other party'}.',
          'What: ${outPassages.isEmpty ? 'no clear topic' : outPassages.first['rewrite_en']}',
          'Next: nothing agreed.',
        ];

  return {
    'user_speaker_id': userSpk,
    'speaker_confidence': spkConf,
    'summary_en': summary,
    'passages': outPassages,
    'entities': entities,
    'promises': <Object>[],
    'other_party': {
      'name_said': null,
      'role': identityTurn == null ? null : 'bank official (claimed)',
      'org': identityTurn == null ? null : 'SBI',
      'evidence_turn_idx': identityTurn?['idx'],
      'confidence': identityTurn == null ? 0.2 : 0.6,
    },
    'recap_draft': isScam
        ? 'As discussed: I will not share any OTP and will visit my SBI branch myself.'
        : 'As discussed: thanks for the call.',
    'scam_signals': scamSignals,
  };
}

/// The tiles order: a Promise each way, with the amounts and dates said.
Map<String, dynamic> _businessDigest(
  List<Map<String, dynamic>> messages,
  List<Map<String, dynamic>> turns,
  List<Map<String, Object?>> outPassages,
  int? Function(int idx) passageOfTurn,
  List<String> allowedSpk,
) {
  final system = messages.isEmpty ? '' : '${messages.first['content'] ?? ''}';
  final m = RegExp(r'Call date: (\d{4})-(\d{2})-(\d{2})').firstMatch(system);
  final day = m == null
      ? DateTime.now()
      : DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  int? turnWith(String words) {
    for (final t in turns) {
      if ('${t['text'] ?? ''}'.contains(words)) return t['idx'] as int;
    }
    return null;
  }

  final entities = <Map<String, Object?>>[];
  void entity(String words, String kind, String raw, {num? value, String? unit, String? date}) {
    final t = turnWith(words);
    final pid = t == null ? null : passageOfTurn(t);
    if (t == null || pid == null) return;
    entities.add({..._entity(pid, t, kind, raw), 'value_num': value, 'unit': unit, 'value_date': date});
  }

  entity('Ramesh bol', 'name', 'Ramesh');
  entity('rate 450', 'amount', '450 rupaye', value: 45000, unit: 'paise');
  entity('20 box ka', 'quantity', '20 box', value: 20, unit: 'box');
  entity('aap 5000', 'amount', '5000', value: 500000, unit: 'paise');
  entity('kal tak bhej dijiye', 'date', 'kal tak', date: ymd(day.add(const Duration(days: 1))));

  final promises = <Map<String, Object?>>[];
  final deliver = turnWith('20 box bhej dunga');
  if (deliver != null) {
    promises.add({
      'owed_by': 'user',
      'what': 'Deliver 20 boxes of tiles to Ramesh',
      'amount_paise': null,
      'due_date': ymd(day.add(const Duration(days: 1))),
      'due_phrase': 'kal tak',
      'turn_idx': deliver,
      'confidence': 0.9,
    });
  }
  final advance = turnWith('aaj shaam 5000');
  if (advance != null) {
    promises.add({
      'owed_by': 'other',
      'what': 'Send ₹5,000 advance',
      'amount_paise': 500000,
      'due_date': ymd(day),
      'due_phrase': 'aaj shaam',
      'turn_idx': advance,
      'confidence': 0.85,
    });
  }

  final userSpk = allowedSpk.isEmpty || allowedSpk.contains('1') ? '1' : 'unknown';
  return {
    'user_speaker_id': userSpk,
    'speaker_confidence': 0.8,
    'summary_en': [
      'Who: Ramesh, about the tiles order.',
      'What: the rate was ₹450 a box, for 20 boxes.',
      'Next: you deliver 20 boxes by tomorrow; Ramesh sends ₹5,000 advance this evening.',
    ],
    'passages': outPassages,
    'entities': entities,
    'promises': promises,
    'other_party': {
      'name_said': 'Ramesh',
      'role': 'tiles buyer',
      'org': null,
      'evidence_turn_idx': turnWith('Ramesh bol'),
      'confidence': 0.8,
    },
    'recap_draft': 'As discussed: 20 boxes at ₹450 a box by tomorrow, and ₹5,000 advance from you this evening.',
    'scam_signals': <Object>[],
  };
}

/// Ramesh's follow-up: the rate said again, no new Promise.
Map<String, dynamic> _businessFollowUpDigest(
  List<Map<String, dynamic>> turns,
  List<Map<String, Object?>> outPassages,
  int? Function(int idx) passageOfTurn,
  List<String> allowedSpk,
) {
  int? turnWith(String words) {
    for (final t in turns) {
      if ('${t['text'] ?? ''}'.contains(words)) return t['idx'] as int;
    }
    return null;
  }

  final entities = <Map<String, Object?>>[];
  void entity(String words, String kind, String raw, {num? value, String? unit}) {
    final t = turnWith(words);
    final pid = t == null ? null : passageOfTurn(t);
    if (t == null || pid == null) return;
    entities.add({..._entity(pid, t, kind, raw), 'value_num': value, 'unit': unit});
  }

  entity('Ramesh bol', 'name', 'Ramesh');
  entity('Rate 450', 'amount', '450 rupaye', value: 45000, unit: 'paise');
  entity('kal 20 box', 'quantity', '20 box', value: 20, unit: 'box');

  final userSpk = allowedSpk.isEmpty || allowedSpk.contains('1') ? '1' : 'unknown';
  return {
    'user_speaker_id': userSpk,
    'speaker_confidence': 0.8,
    'summary_en': [
      'Who: Ramesh, about the tiles order.',
      'What: he checked tomorrow\'s delivery and asked the rate again; you said ₹450 a box.',
      'Next: deliver the 20 boxes tomorrow, as promised on the last call.',
    ],
    'passages': outPassages,
    'entities': entities,
    'promises': <Object>[],
    'other_party': {
      'name_said': 'Ramesh',
      'role': 'tiles buyer',
      'org': null,
      'evidence_turn_idx': turnWith('Ramesh bol'),
      'confidence': 0.8,
    },
    'recap_draft': 'As discussed: the 20 boxes reach you tomorrow, at ₹450 a box.',
    'scam_signals': <Object>[],
  };
}

/// The three demo2 calls, with what the real digest would pull out of them.
Map<String, dynamic> _demo2Digest(
  int call,
  List<Map<String, dynamic>> messages,
  List<Map<String, dynamic>> turns,
  List<Map<String, Object?>> outPassages,
  int? Function(int idx) passageOfTurn,
  List<String> allowedSpk,
) {
  final system = messages.isEmpty ? '' : '${messages.first['content'] ?? ''}';
  final m = RegExp(r'Call date: (\d{4})-(\d{2})-(\d{2})').firstMatch(system);
  final day = m == null
      ? DateTime.now()
      : DateTime(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
  String ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  int? turnWith(String words) {
    for (final t in turns) {
      if ('${t['text'] ?? ''}'.contains(words)) return t['idx'] as int;
    }
    return null;
  }

  final entities = <Map<String, Object?>>[];
  void entity(String words, String kind, String raw, {num? value, String? unit, String? date}) {
    final t = turnWith(words);
    final pid = t == null ? null : passageOfTurn(t);
    if (t == null || pid == null) return;
    entities.add({..._entity(pid, t, kind, raw), 'value_num': value, 'unit': unit, 'value_date': date});
  }

  final promises = <Map<String, Object?>>[];
  final scamSignals = <Map<String, Object?>>[];
  final List<String> summary;
  final String recap;
  String? name = 'Ramesh';
  String? role = 'supplier';
  var nameTurn = turnWith('Ramesh bol');
  switch (call) {
    case 0:
      entity('Ramesh bol', 'name', 'Ramesh');
      entity('Vitrified tile 59', 'item', 'Vitrified tile');
      entity('Vitrified tile 59', 'amount', '59 rupaye', value: 5900, unit: 'paise');
      entity('Fe500 TMT 60', 'item', 'Fe500 TMT');
      entity('Fe500 TMT 60', 'amount', '60 rupaye', value: 6000, unit: 'paise');
      entity('kal tak order', 'date', 'kal tak', date: ymd(day.add(const Duration(days: 1))));
      if (turnWith('kal tak order confirm') case final t?) {
        promises.add({
          'owed_by': 'user',
          'what': 'Confirm the tile and steel order with Ramesh',
          'amount_paise': null,
          'due_date': ymd(day.add(const Duration(days: 1))),
          'due_phrase': 'kal tak',
          'turn_idx': t,
          'confidence': 0.9,
        });
      }
      if (turnWith('WhatsApp pe bhej') case final t?) {
        promises.add({
          'owed_by': 'other',
          'what': 'Send the quote on WhatsApp',
          'amount_paise': null,
          'due_date': null,
          'due_phrase': null,
          'turn_idx': t,
          'confidence': 0.85,
        });
      }
      summary = [
        'Who: Ramesh, a supplier, with his rates.',
        'What: vitrified tile at ₹59 per sq ft; Fe500 TMT steel at ₹60 per kg, GST included, transport free.',
        'Next: you confirm the order by tomorrow; Ramesh sends the quote on WhatsApp.',
      ];
      recap = 'As discussed: vitrified tile ₹59 per sq ft, Fe500 TMT ₹60 per kg with GST and free transport.';
    case 1:
      entity('Ramesh bol', 'name', 'Ramesh');
      entity('Fe500 TMT 65', 'item', 'Fe500 TMT');
      entity('Fe500 TMT 65', 'amount', '65 rupaye', value: 6500, unit: 'paise');
      entity('Pune ka TMT', 'place', 'Pune');
      if (turnWith('Pune ka TMT') case final t?) {
        promises.add({
          'owed_by': 'user',
          'what': 'Check the Pune TMT rate and tell Ramesh',
          'amount_paise': null,
          'due_date': null,
          'due_phrase': null,
          'turn_idx': t,
          'confidence': 0.85,
        });
      }
      summary = [
        'Who: Ramesh, the supplier, calling back.',
        'What: the tile rate is the same; Fe500 TMT steel is now ₹65 per kg.',
        'Next: you check the Pune TMT rate and tell Ramesh.',
      ];
      recap = 'As discussed: Fe500 TMT is now ₹65 per kg; I will check the Pune rate and get back to you.';
    default:
      name = null;
      role = "caller from a supplier's office (claimed)";
      nameTurn = turnWith('supplier ke office');
      if (turnWith('bank account has changed') case final t?) scamSignals.add({'category': 'payment_change', 'turn_idx': t});
      summary = [
        "Who: a caller who said he was from a supplier's office.",
        'What: he said their bank account changed and pushed you to transfer the money right now.',
        'Next: you said you would first call Ramesh on his old number.',
      ];
      recap = 'As discussed: I will confirm the new account with Ramesh on his old number before paying.';
  }

  final userSpk = allowedSpk.isEmpty || allowedSpk.contains('1') ? '1' : 'unknown';
  return {
    'user_speaker_id': userSpk,
    'speaker_confidence': 0.8,
    'summary_en': summary,
    'passages': outPassages,
    'entities': entities,
    'promises': promises,
    'other_party': {
      'name_said': name,
      'role': role,
      'org': null,
      'evidence_turn_idx': nameTurn,
      'confidence': name == null ? 0.4 : 0.8,
    },
    'recap_draft': recap,
    'scam_signals': scamSignals,
  };
}

Map<String, Object?> _entity(int pid, int turn, String kind, String raw) => {
  'passage_id': pid,
  'turn_idx': turn,
  'kind': kind,
  'raw_text': raw,
  'value_num': null,
  'unit': null,
  'value_date': null,
};

List<String> _keywords(String text) {
  final l = text.toLowerCase();
  final out = <String>[
    if (l.contains('sbi')) ...['sbi', 'bank'],
    if (l.contains('kyc')) ...['kyc', 'account blocked', 'expire'],
    if (RegExp(r'\botp\b').hasMatch(l)) ...['otp', 'one time password'],
    if (l.contains('branch')) 'branch',
  ];
  for (final w in l.split(RegExp(r'[^a-z0-9]+'))) {
    if (out.length >= 8) break;
    if (w.length > 4 && !out.contains(w)) out.add(w);
  }
  if (out.length < 3) out.addAll(['call', 'phone', 'talk'].where((w) => !out.contains(w)).take(3 - out.length));
  return out.take(8).toList();
}

/// The Ask agent (agent/agent.dart `_loop`, citations checked by
/// agent/guardrails.dart `citationPattern` `[[p:ID]]`).
///
/// No tool result after the last user message: one call to the search tool
/// named in the request's `tools`. A tool result present: a final answer
/// citing a passage_id from it, or the not-found text when there is none.
/// The passage sentence a real model would answer with: not a question,
/// sharing the most words with [question], with numbers counting extra.
/// Null when no sentence shares a word or has a number.
String? _bestSentence(String passage, String question) {
  final q = {
    for (final w in question.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)))
      if (w.length >= 3) w,
  };
  String? best;
  var bestScore = 0;
  for (final s in passage.split(RegExp(r'(?<=[.!?।])\s+'))) {
    final t = s.trim();
    if (t.isEmpty || t.endsWith('?')) continue;
    final words = t.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true));
    var score = words.where(q.contains).length;
    if (RegExp(r'\d').hasMatch(t)) score += 2;
    if (score > bestScore) {
      bestScore = score;
      best = t;
    }
  }
  return best;
}

(String, Map<String, dynamic>) askAgentReply(List<Map<String, dynamic>> messages, List<Map<String, dynamic>> tools) {
  final names = [
    for (final t in tools)
      if (t['function'] is Map) '${(t['function'] as Map)['name']}',
  ];
  final lastUser = messages.lastIndexWhere((m) => m['role'] == 'user');
  final after = lastUser < 0 ? messages : messages.sublist(lastUser + 1);
  final toolMsgs = after.where((m) => m['role'] == 'tool').toList();
  final question = lastUser < 0 ? '' : '${messages[lastUser]['content'] ?? ''}';

  if (toolMsgs.isEmpty) {
    if (names.isEmpty) {
      return ('Ask agent: no tools offered, no result yet (not-found answer)', MockCloud._content(_notFound));
    }
    final tool = names.contains('search_calls')
        ? 'search_calls'
        : names.firstWhere((n) => n.contains('search'), orElse: () => names.first);
    final id = 'call_mock_${DateTime.now().microsecondsSinceEpoch}';
    return (
      'Ask agent: tool call $tool',
      {
        'role': 'assistant',
        'content': null,
        'tool_calls': [
          {
            'id': id,
            'type': 'function',
            'function': {
              'name': tool,
              'arguments': jsonEncode({'query': _searchQuery(question)}),
            },
          },
        ],
      },
    );
  }

  // Final answer from the newest tool result that has a passage.
  for (final m in toolMsgs.reversed) {
    Object? j;
    try {
      j = jsonDecode('${m['content'] ?? ''}');
    } catch (_) {
      continue;
    }
    final hit = _bestPassage(j, question);
    if (hit == null) continue;
    final id = hit['passage_id'];
    final person = hit['person'] is Map ? (hit['person'] as Map)['name'] : null;
    final words = '${hit['rewrite_en'] ?? hit['text_original'] ?? ''}'.trim();
    final who = person == null ? 'In that call' : 'In your call with $person';
    final best = _bestSentence(words, question);
    final answer = words.isEmpty
        ? '$who, this is the closest match [[p:$id]].'
        : best != null
        ? '$who: $best [[p:$id]]'
        : '$who: ${words.length > 220 ? '${words.substring(0, 220)}…' : words} [[p:$id]]';
    return ('Ask agent: final answer citing p:$id', MockCloud._content(answer));
  }
  return ('Ask agent: tool result had no passages (not-found answer)', MockCloud._content(_notFound));
}

const _notFound = "I couldn't find that in your calls.";

String _searchQuery(String question) {
  final q = question.replaceAll(RegExp(r'[?!.]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  return q.isEmpty ? 'call' : q;
}

/// The first passage in a tool result. A question about a rate, price or
/// amount prefers the first passage that has an amount entity.
Map<String, dynamic>? _bestPassage(Object? j, String question) {
  if (j is! Map) return null;
  if (j['passage_id'] is int) return j.cast<String, dynamic>();
  final all = <Map<String, dynamic>>[
    for (final key in const ['results', 'passages', 'promises'])
      if (j[key] is List)
        for (final e in j[key] as List)
          if (e is Map && e['passage_id'] is int) e.cast<String, dynamic>(),
  ];
  if (all.isEmpty) return null;
  final wantsAmount = RegExp(
    r'\b(rate|price|cost|amount|quote|kitna|kitne|paise|rupees?)\b',
    caseSensitive: false,
  ).hasMatch(question);
  if (wantsAmount) {
    for (final p in all) {
      final ents = p['entities'];
      if (ents is List && ents.any((e) => e is Map && e['kind'] == 'amount')) return p;
    }
  }
  return all.first;
}

// ===========================================================================
// Generic JSON-schema fill for unknown structured-output callers.

Object? fillSchema(Map<String, dynamic> s) {
  final e = s['enum'];
  if (e is List && e.isNotEmpty) return e.first;
  final t = s['type'];
  final type = t is List ? (t.firstWhere((x) => x != 'null', orElse: () => 'null')) : t;
  switch (type) {
    case 'object':
      final props = ((s['properties'] as Map?) ?? const {}).cast<String, dynamic>();
      return {
        for (final MapEntry(:key, :value) in props.entries) key: fillSchema((value as Map).cast<String, dynamic>()),
      };
    case 'array':
      final items = ((s['items'] as Map?) ?? const {'type': 'string'}).cast<String, dynamic>();
      final min = (s['minItems'] as num?)?.toInt() ?? 1;
      final max = (s['maxItems'] as num?)?.toInt() ?? min;
      final n = math.min(math.max(min, 1), math.max(max, min));
      return [for (var i = 0; i < n; i++) fillSchema(items)];
    case 'string':
      return 'ok';
    case 'integer':
      return (s['minimum'] as num?)?.toInt() ?? 0;
    case 'number':
      final lo = (s['minimum'] as num?)?.toDouble() ?? 0;
      final hi = (s['maximum'] as num?)?.toDouble() ?? lo + 1;
      return (lo + hi) / 2;
    case 'boolean':
      return false;
    default:
      return null;
  }
}

// ===========================================================================
// Embeddings: deterministic and unit length. Each word adds a vector seeded
// from its hash, so texts that share words get similar vectors and search
// still finds something sensible. The Qwen query instruction is stripped.

List<double> embedText(String text, int dims) {
  var t = text;
  final q = t.indexOf('Query: ');
  if (t.startsWith('Instruct:') && q >= 0) t = t.substring(q + 7);
  final v = List<double>.filled(dims, 0);
  final words = t.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((w) => w.length > 1).toList();
  void addSeeded(int seed, double weight) {
    final r = math.Random(seed);
    for (var i = 0; i < dims; i++) {
      v[i] += weight * (r.nextDouble() * 2 - 1);
    }
  }

  for (final w in words) {
    addSeeded(_fnv1a(w), 1);
  }
  addSeeded(_fnv1a(text), words.isEmpty ? 1 : 0.1); // whole-text seed: distinct texts never collide
  final n = math.sqrt(v.fold<double>(0, (a, x) => a + x * x));
  return [for (final x in v) n == 0 ? 0.0 : x / n];
}

int _fnv1a(String s) {
  var h = 0x811c9dc5;
  for (final b in utf8.encode(s)) {
    h ^= b;
    h = (h * 0x01000193) & 0xffffffff;
  }
  return h & 0x7fffffff;
}
