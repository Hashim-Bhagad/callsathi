/// The sample Memory: Raju the dakiya, Ramesh the tile supplier (20 boxes at
/// ₹12,000), Mehta ji, Sunita, Vikram (a new inquiry) and one scam call. Every row has
/// `is_sample = 1` and the screens label it "Sample". Used when Memory is
/// empty, and by Debug "Seed sample Memory".
library;

import 'dart:convert';

import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart' show LiveLine, liveTranscriptKey, splitNoteSections, writeLiveTranscript;

import '../ui/format.dart' show formatDayMonth;
import 'clock.dart';

/// Source keys of the sample calls (stable, so the sample Ask backend can cite them).
abstract final class SampleKeys {
  static const raju = 'sample:raju-1';
  static const rajuOld = 'sample:raju-2';
  static const ramesh = 'sample:ramesh-1';
  static const rameshPending = 'sample:ramesh-2';
  static const mehta = 'sample:mehta-1';
  static const sunita = 'sample:sunita-1';
  static const sunitaMissed = 'sample:sunita-2';
  static const scam = 'sample:scam-1';
  static const replay = 'sample:replay-1';
  static const inquiry = 'sample:vikram-1';
}

/// True when the sample is already in [db].
bool hasSampleMemory(MemoryDatabase db) =>
    db.db.select('SELECT 1 FROM call WHERE source_key = ?', [SampleKeys.raju]).isNotEmpty;

void seedSampleMemory(MemoryDatabase db, {DateTime? now}) {
  if (hasSampleMemory(db)) return;
  final n = now ?? appNow();
  final today = DateTime(n.year, n.month, n.day);
  // The sample's latest "today" call ends at 13:11. Before that it would sit
  // in the future, so the whole sample timeline moves back one day.
  final day0 = n.isBefore(today.add(const Duration(hours: 13, minutes: 15)))
      ? today.subtract(const Duration(days: 1))
      : today;
  int at(int daysAgo, int h, [int m = 0]) =>
      day0.subtract(Duration(days: daysAgo)).add(Duration(hours: h, minutes: m)).millisecondsSinceEpoch;
  int next(int weekday, int h) {
    var d = today.add(const Duration(days: 1));
    while (d.weekday != weekday) {
      d = d.add(const Duration(days: 1));
    }
    return d.add(Duration(hours: h)).millisecondsSinceEpoch;
  }

  final nowMs = n.millisecondsSinceEpoch;
  final x = db.db;

  db.transaction(() {
    int person({
      String? name,
      required String source,
      String? evidence,
      String? lookup,
      String? role,
      String? org,
      List<String> aliases = const [],
      String? profile,
      required List<String> phones,
    }) {
      x.execute(
        '''INSERT INTO person(display_name, name_source, name_confidence, contact_lookup_key, role, role_confidence,
             role_source, org, aliases_json, name_evidence, profile_text, is_sample, updated_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?)''',
        [
          name,
          source,
          name == null ? null : 0.9,
          lookup,
          role,
          role == null ? null : 0.8,
          role == null ? null : 'inferred',
          org,
          jsonEncode(aliases),
          evidence,
          profile,
          nowMs,
        ],
      );
      final id = x.lastInsertRowId;
      for (final p in phones) {
        x.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [p, id]);
      }
      x.execute(
        'INSERT INTO person_fts(rowid, display_name, role, org, aliases, profile_text) VALUES (?, ?, ?, ?, ?, ?)',
        [id, name, role, org, aliases.join(' '), profile],
      );
      return id;
    }

    final raju = person(
      name: 'Raju',
      source: 'inferred',
      evidence: 'self_intro',
      role: 'courier (dakiya)',
      org: 'India Post',
      aliases: ['dakiya', 'postman', 'mailman', 'courier'],
      profile: 'Raju, the India Post courier (dakiya). Brings parcels in the morning.',
      phones: ['+919812345601'],
    );
    final ramesh = person(
      name: 'Ramesh',
      source: 'saved',
      lookup: 'sample-ramesh',
      role: 'tile supplier',
      org: 'Shree Tiles',
      aliases: ['tile guy', 'tiles'],
      profile: 'Ramesh from Shree Tiles supplies vitrified tiles and cement.',
      phones: ['+919812345602'],
    );
    final mehta = person(
      name: 'Mehta ji',
      source: 'saved',
      lookup: 'mehta',
      role: 'customer',
      profile: 'Mehta ji, a customer renovating his bathroom.',
      phones: ['+919800000002'],
    );
    final sunita = person(
      name: 'Sunita',
      source: 'inferred',
      evidence: 'self_intro',
      role: 'customer',
      profile: 'Sunita, a customer waiting for a tile delivery.',
      phones: ['+919812345604'],
    );
    final scammer = person(source: 'inferred', phones: ['+919004521132']);
    final demo = person(source: 'inferred', phones: ['+919998887776']);

    int call({
      required int personId,
      required String key,
      required String e164,
      required String dir,
      required int started,
      required int durationS,
      String trust = 'looks_real',
      List<TrustReason> reasons = const [],
      List<String>? summary,
      String? recap,
      String ingest = 'indexed',
      bool pinned = false,
      bool replay = false,
      bool streamed = false,
    }) {
      x.execute(
        '''INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, live_streamed,
             speaker_on_s, trust_level, trust_reasons_json, model_id, audio_source, pinned, speaker_confidence,
             summary_en, recap_draft, ingest_state, is_sample, is_replay)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'aasist-l-indic-v0.1', 'none', ?, 0.86, ?, ?, ?, 1, ?)''',
        [
          personId,
          key,
          e164,
          dir,
          started,
          started + durationS * 1000,
          durationS,
          streamed ? 1 : 0,
          streamed ? durationS : 0,
          trust,
          jsonEncode([for (final r in reasons) r.toJson()]),
          pinned ? 1 : 0,
          summary == null ? null : jsonEncode(summary),
          recap,
          ingest,
          replay ? 1 : 0,
        ],
      );
      return x.lastInsertRowId;
    }

    void turns(int callId, List<(String, int, int, String)> ts) {
      for (var i = 0; i < ts.length; i++) {
        final (who, a, b, text) = ts[i];
        x.execute(
          'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, ?, ?, ?, ?)',
          [callId, i, who, a, b, text],
        );
      }
    }

    /// [item] and [paise] are what a digest finds in a Passage, each with the
    /// Turn that says it: they put calls about the same thing in one topic.
    void passage(
      int callId,
      int personId,
      String personText,
      int idx,
      int from,
      int to,
      String en,
      String keywords, {
      (int, String)? item,
      (int, String, int)? paise,
    }) {
      final rows = x.select(
        'SELECT MIN(t_start_ms) AS a, MAX(t_end_ms) AS b, group_concat(text_original, \' \') AS t FROM turn WHERE call_id = ? AND idx BETWEEN ? AND ?',
        [callId, from, to],
      );
      final r = rows.first;
      x.execute(
        '''INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en, embed_ver)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'sample')''',
        [callId, personId, idx, from, to, r['a'], r['b'], r['t'], en, keywords],
      );
      final id = x.lastInsertRowId;
      x.execute(
        'INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) VALUES (?, ?, ?, ?, ?)',
        [id, en, keywords, personText, r['t']],
      );
      if (item case (final turn, final raw)) {
        x.execute("INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text) VALUES (?, ?, ?, 'item', ?)", [id, callId, turn, raw]);
      }
      if (paise case (final turn, final raw, final value)) {
        x.execute(
          "INSERT INTO entity(passage_id, call_id, turn_idx, kind, raw_text, value_num, unit) VALUES (?, ?, ?, 'amount', ?, ?, 'paise')",
          [id, callId, turn, raw, value],
        );
      }
    }

    void promise(
      int callId,
      int personId,
      int turnIdx,
      String owedBy,
      String what, {
      int? amountPaise,
      int? due,
      String? phrase,
      double confidence = 0.9,
      bool review = false,
      String status = 'open',
    }) {
      x.execute(
        '''INSERT INTO promise(call_id, person_id, turn_idx, owed_by, what, amount_paise, due_at, due_phrase, status,
             confidence, needs_review, extraction_key) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)''',
        [
          callId,
          personId,
          turnIdx,
          owedBy,
          what,
          amountPaise,
          due,
          phrase,
          status,
          confidence,
          review ? 1 : 0,
          'sample:$callId:$turnIdx:$owedBy',
        ],
      );
      final id = x.lastInsertRowId;
      if (owedBy == 'user') {
        x.execute("INSERT INTO task(promise_id, title, due_at, state) VALUES (?, ?, ?, 'draft')", [id, what, due]);
      }
    }

    // Like the Guard's TrustSession: `value` is the voice state after each
    // window, the window's p(AI) and thresholds are in detail_json.
    const tLo = 0.5, tHi = 0.8;
    void voice(int callId, List<double> scores) {
      for (var i = 0; i < scores.length; i++) {
        final seen = scores.sublist(0, i + 1);
        final last3 = seen.skip(seen.length < 3 ? 0 : seen.length - 3);
        final last5 = (seen.skip(seen.length < 5 ? 0 : seen.length - 5).toList()..sort());
        final state = seen.length < 3
            ? 'unknown'
            : last3.where((p) => p >= tHi).length >= 2
            ? 'ai'
            : last5[last5.length ~/ 2] >= tLo
            ? 'unsure'
            : 'human';
        // Like the Guard: clock time, not time into the call.
        x.execute(
          "INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) SELECT id, started_at + ?, 'voice', ?, ? FROM call WHERE id = ?",
          [
            2000 + i * 2000,
            state,
            jsonEncode({'p': scores[i], 't_lo': tLo, 't_hi': tHi}),
            callId,
          ],
        );
      }
    }

    void event(int callId, int t, String kind, String value, [Map<String, Object?>? detail]) {
      x.execute(
        'INSERT INTO trust_event(call_id, t_ms, kind, value, detail_json) SELECT id, started_at + ?, ?, ?, ? FROM call WHERE id = ?',
        [t, kind, value, detail == null ? null : jsonEncode(detail), callId],
      );
    }

    // Raju, today: parcel.
    final c1 = call(
      personId: raju,
      key: SampleKeys.raju,
      e164: '+919812345601',
      dir: 'in',
      started: at(0, 8, 40),
      durationS: 58,
      summary: [
        'Raju, the India Post courier (dakiya), called about a parcel.',
        'A parcel from Jaipur is waiting for you.',
        'He will bring it today by 12 noon.',
      ],
      recap: 'Thank you Raju ji. Please bring the Jaipur parcel today by 12.',
    );
    turns(c1, [
      ('other', 1400, 5200, 'Namaste ji, main Raju bol raha hoon, dakiya. Aapka ek parcel aaya hai Jaipur se.'),
      ('user', 5400, 8000, 'Haan Raju ji, aaj de jaana.'),
      ('other', 8200, 14000, 'Theek hai, aaj dopahar 12 baje tak aa jaunga.'),
      ('user', 14200, 16000, 'Dhanyavaad.'),
    ]);
    passage(
      c1,
      raju,
      'Raju courier dakiya India Post',
      0,
      0,
      3,
      'Raju the courier (dakiya) says a parcel arrived from Jaipur. He will deliver it today by 12 noon.',
      'courier dakiya postman mailman parcel delivery jaipur noon',
      item: (0, 'parcel'),
    );
    promise(c1, raju, 2, 'other', 'Bring the Jaipur parcel', due: at(0, 12), phrase: 'aaj dopahar 12 baje tak');
    voice(c1, [0.04, 0.07, 0.03, 0.11, 0.06, 0.05]);
    event(c1, 12000, 'level', 'looks_real');

    // Raju, 12 days ago.
    final c2 = call(
      personId: raju,
      key: SampleKeys.rajuOld,
      e164: '+919812345601',
      dir: 'out',
      started: at(12, 10, 15),
      durationS: 41,
      summary: [
        'You called Raju, the courier.',
        'You asked him to leave parcels with the shop next door.',
        'Nothing is pending.',
      ],
    );
    turns(c2, [
      ('user', 1600, 6000, 'Raju ji, agar main nahi hoon toh parcel bagal wali dukaan pe de dena.'),
      ('other', 6200, 9000, 'Haan ji, de dunga. Koi baat nahi.'),
    ]);
    passage(
      c2,
      raju,
      'Raju courier dakiya India Post',
      0,
      0,
      1,
      'You asked Raju the courier to leave parcels with the shop next door when you are out.',
      'courier dakiya parcel neighbour shop leave',
      item: (0, 'parcel'),
    );
    voice(c2, [0.05, 0.09, 0.06]);

    // Ramesh, yesterday: the tile quote.
    final c3 = call(
      personId: ramesh,
      key: SampleKeys.ramesh,
      e164: '+919812345602',
      dir: 'in',
      started: at(1, 16, 20),
      durationS: 251,
      pinned: true,
      summary: [
        'Ramesh from Shree Tiles called about your tile order.',
        '20 boxes of 2x2 vitrified tiles cost ₹12,000 in total, loading free.',
        'He delivers by Friday; you send a ₹5,000 advance today.',
      ],
      recap:
          'As discussed:\n'
          'Item: 2x2 vitrified tiles\n'
          'Quantity: 20 boxes\n'
          'Total: ₹12,000, loading free\n'
          'Delivery: by Friday\n'
          'Payment: ₹5,000 advance today',
    );
    turns(c3, [
      (
        'other',
        1800,
        6000,
        'Haan bhai, Ramesh bol raha hoon Shree Tiles se. Aapne jo 2x2 vitrified tiles maange the, woh aa gaye.',
      ),
      ('user', 6200, 9500, 'Achha. 20 boxes ka kitna hoga?'),
      ('other', 9700, 16500, '20 boxes ka total 12,000 rupaye padega, loading free.'),
      ('user', 16700, 21000, 'Theek hai. Delivery kab tak?'),
      ('other', 21200, 27000, 'Friday tak site pe delivery kar dunga.'),
      ('user', 27200, 33000, 'Done. Main kal 5,000 advance bhej deta hoon.'),
      ('other', 33200, 36000, 'Haan, bhej dena. Shayad Saturday ko baaki cement bhi bhej doon.'),
    ]);
    passage(
      c3,
      ramesh,
      'Ramesh tile supplier Shree Tiles',
      0,
      0,
      2,
      'Ramesh from Shree Tiles says the 2x2 vitrified tiles have arrived. 20 boxes cost ₹12,000 in total, loading free.',
      'tile tiles quote rate price cost boxes vitrified supplier 12000',
      item: (0, 'vitrified tiles'),
      paise: (2, '12,000 rupaye', 1200000),
    );
    passage(
      c3,
      ramesh,
      'Ramesh tile supplier Shree Tiles',
      1,
      3,
      6,
      'Ramesh will deliver to the site by Friday. You will send a ₹5,000 advance. He may send the remaining cement on Saturday.',
      'delivery friday advance payment cement saturday',
    );
    promise(
      c3,
      ramesh,
      4,
      'other',
      'Deliver 20 boxes of tiles to the site',
      amountPaise: 1200000,
      due: next(DateTime.friday, 18),
      phrase: 'Friday tak',
    );
    promise(c3, ramesh, 5, 'user', 'Send ₹5,000 advance to Ramesh', amountPaise: 500000, due: at(0, 18), phrase: 'kal');
    promise(
      c3,
      ramesh,
      6,
      'other',
      'Send the remaining cement',
      due: next(DateTime.saturday, 12),
      phrase: 'shayad Saturday ko',
      confidence: 0.45,
      review: true,
    );
    voice(c3, [0.03, 0.05, 0.08, 0.04, 0.12, 0.06, 0.09]);

    // Ramesh, today: waiting for the dialer recording.
    final c8 = call(
      personId: ramesh,
      key: SampleKeys.rameshPending,
      e164: '+919812345602',
      dir: 'out',
      started: at(0, 12, 30),
      durationS: 34,
      trust: 'unchecked',
      ingest: 'awaiting_recording',
    );

    // Mehta ji, 2 days ago.
    final c4 = call(
      personId: mehta,
      key: SampleKeys.mehta,
      e164: '+919800000002',
      dir: 'out',
      started: at(2, 11, 5),
      durationS: 180,
      summary: [
        'You called Mehta ji about his bathroom tiles.',
        'You send the tile quote by Thursday and a fitter on Friday morning.',
        'He pays ₹8,000 on Saturday.',
      ],
      recap:
          'As discussed:\n'
          'Item: bathroom tiles, quote by Thursday\n'
          'Fitting: Friday morning\n'
          'Payment: ₹8,000 on Saturday',
    );
    turns(c4, [
      ('user', 2400, 7000, 'Mehta ji, namaste. Bathroom ka tile quote aapko Thursday tak bhej deta hoon.'),
      ('other', 7200, 12000, 'Theek hai. Aur Friday ko fitting ke liye aadmi bhej dena.'),
      ('user', 12200, 15500, 'Haan ji, Friday subah aadmi pahunch jayega.'),
      ('other', 15700, 20000, 'Payment main Saturday ko 8,000 kar dunga.'),
    ]);
    passage(
      c4,
      mehta,
      'Mehta ji customer',
      0,
      0,
      3,
      'You will send Mehta ji the bathroom tile quote by Thursday and a fitter on Friday morning. Mehta ji will pay ₹8,000 on Saturday.',
      'quote bathroom tiles fitter fitting friday thursday payment 8000 saturday',
      item: (0, 'bathroom tiles'),
    );
    promise(
      c4,
      mehta,
      0,
      'user',
      'Send Mehta ji the bathroom tile quote',
      due: next(DateTime.thursday, 18),
      phrase: 'Thursday tak',
    );
    promise(c4, mehta, 2, 'user', 'Send a fitter to Mehta ji', due: next(DateTime.friday, 10), phrase: 'Friday subah');
    promise(
      c4,
      mehta,
      3,
      'other',
      'Pay ₹8,000',
      amountPaise: 800000,
      due: next(DateTime.saturday, 12),
      phrase: 'Saturday ko',
    );
    voice(c4, [0.06, 0.04, 0.10, 0.05]);

    // Sunita, yesterday.
    final c5 = call(
      personId: sunita,
      key: SampleKeys.sunita,
      e164: '+919812345604',
      dir: 'in',
      started: at(1, 18, 30),
      durationS: 96,
      summary: [
        'Sunita, a customer, asked about her tiles.',
        'You promised delivery on Friday.',
        'Nothing else is pending.',
      ],
    );
    turns(c5, [
      ('other', 1200, 5000, 'Bhaiya, main Sunita. Friday ko hamari tiles aa jayengi na?'),
      ('user', 5200, 9000, 'Haan didi, Friday ko pakka delivery ho jayegi.'),
    ]);
    passage(
      c5,
      sunita,
      'Sunita customer',
      0,
      0,
      1,
      'You promised Sunita her tiles will be delivered on Friday.',
      'delivery tiles friday customer',
      item: (0, 'tiles'),
    );
    promise(
      c5,
      sunita,
      1,
      'user',
      'Deliver tiles to Sunita',
      due: next(DateTime.friday, 12),
      phrase: 'Friday ko pakka',
    );
    voice(c5, [0.08, 0.05, 0.07]);

    // Sunita again, 50 minutes ago: missed. You owe her a delivery, so she
    // tops "Call back first".
    call(
      personId: sunita,
      key: SampleKeys.sunitaMissed,
      e164: '+919812345604',
      dir: 'missed',
      started: nowMs - 50 * 60000,
      durationS: 0,
      trust: 'unchecked',
      ingest: 'metadata_only',
    );

    // The scam call, today.
    const kyc = TrustReason(
      code: 'fake_kyc',
      text: 'Says your KYC expires today',
      quote: 'Aapka KYC aaj expire ho raha hai',
      strong: true,
    );
    const otp = TrustReason(
      code: 'credential_request',
      text: 'Asked for your OTP',
      quote: 'OTP bata dijiye',
      strong: true,
    );
    const bank = TrustReason(
      code: 'authority',
      text: 'Claims to be from your bank',
      quote: 'main SBI head office se bol raha hoon',
    );
    const urgency = TrustReason(code: 'urgency', text: 'Rushes you', quote: 'Sir jaldi kijiye');
    final c6 = call(
      personId: scammer,
      key: SampleKeys.scam,
      e164: '+919004521132',
      dir: 'in',
      started: at(0, 11, 42),
      durationS: 74,
      trust: 'likely_scam',
      reasons: [otp, kyc, bank, urgency],
      streamed: true,
      summary: [
        'An Unsaved person claiming to be from SBI called.',
        'They said your KYC expires today and asked for your OTP.',
        'You refused. If you shared a code, call your bank on its official number now.',
      ],
      // The digest drafts a recap for every call; the page keeps it hidden here.
      recap: 'As discussed: I will not share any OTP and will visit my SBI branch myself.',
    );
    turns(c6, [
      ('other', 1500, 6200, 'Hello sir, main SBI head office se bol raha hoon. Aapka KYC aaj expire ho raha hai.'),
      ('user', 6400, 8000, 'Kaun bol raha hai?'),
      (
        'other',
        8200,
        15600,
        'Sir jaldi kijiye, account block ho jayega. Aapke phone pe ek OTP aaya hoga, OTP bata dijiye.',
      ),
      ('user', 15800, 20000, 'Main OTP nahi dunga. Main bank khud call karunga.'),
    ]);
    passage(
      c6,
      scammer,
      'unsaved bank caller',
      0,
      0,
      3,
      'A caller claiming to be from SBI said your KYC expires today and asked for your OTP. You refused.',
      'scam bank sbi kyc otp account block',
    );
    voice(c6, [0.42, 0.61, 0.77, 0.83, 0.71, 0.88, 0.69]);
    // Like the Guard: a call opens at Not checked, then the check starts.
    event(c6, 3000, 'level', 'unchecked');
    event(c6, 3000, 'level', 'checking');
    event(c6, 6000, 'lexicon', 'fake_kyc', kyc.toJson());
    event(c6, 6500, 'level', 'be_careful', {'text': 'Be careful'});
    event(c6, 8500, 'lexicon', 'urgency', urgency.toJson());
    event(c6, 15000, 'lexicon', 'credential_request', otp.toJson());
    event(c6, 16400, 'llm', 'confirmed', {
      'text': 'What was said confirmed: a request for your OTP',
      'code': 'credential_request',
    });
    event(c6, 16500, 'level', 'likely_scam');
    event(c6, 21500, 'alert', 'sent', {'text': 'SMS sent to your Emergency contact'});
    event(c6, 24000, 'otp', 'shield_shown', {'text': 'OTP shield shown when a bank SMS arrived'});
    // Like the Guard: the call ends by stamping its final level.
    event(c6, 74000, 'level', 'likely_scam', {'final': true});

    // A labelled demo replay.
    const ai = TrustReason(code: 'ai_voice', text: 'The voice sounds AI-made. Many genuine businesses use AI voices');
    final c7 = call(
      personId: demo,
      key: SampleKeys.replay,
      e164: '+919998887776',
      dir: 'in',
      started: at(0, 13, 10),
      durationS: 45,
      trust: 'be_careful',
      reasons: [ai],
      replay: true,
      streamed: true,
      ingest: 'transcribing',
    );
    voice(c7, [0.72, 0.81, 0.86, 0.79, 0.9]);
    event(c7, 9000, 'voice', 'ai', ai.toJson());
    event(c7, 9500, 'level', 'be_careful');

    // A new inquiry, yesterday: an Unsaved interior designer who found the User on Instagram.
    final vikram = person(
      name: 'Vikram',
      source: 'inferred',
      evidence: 'self_intro',
      role: 'interior designer',
      org: 'Kapoor Interiors',
      profile: 'Vikram from Kapoor Interiors asked about floor tiling for a 3BHK flat.',
      phones: ['+919812345605'],
    );
    final c9 = call(
      personId: vikram,
      key: SampleKeys.inquiry,
      e164: '+919812345605',
      dir: 'in',
      started: at(1, 17, 20),
      durationS: 96,
      summary: [
        'Vikram from Kapoor Interiors called. He found you on Instagram.',
        'He wants floor tiling for a 3BHK flat, about 1,400 sq ft, up to ₹2.5 lakh.',
        'You said you would send a quote on WhatsApp by tomorrow.',
      ],
      recap: 'Thanks for calling, Vikram. I will send the quote for the 3BHK flooring on WhatsApp by tomorrow.',
    );
    turns(c9, [
      ('other', 1200, 6800, 'Hello, aap tiles ka kaam karte ho na? Main Vikram bol raha hoon, Kapoor Interiors se.'),
      ('user', 7000, 8200, 'Haan ji, boliye.'),
      ('other', 8400, 14000, 'Instagram pe aapka page dekha, aapka kaam bahut accha laga.'),
      ('other', 14200, 22500, 'Mujhe ek 3BHK flat ke liye flooring chahiye, around 1400 square feet.'),
      ('user', 22700, 25000, 'Ho jayega. Budget kya soch rahe ho?'),
      ('other', 25200, 34000, 'Material aur labour milake 2.5 lakh tak. Aur mahine ke end tak kaam khatam hona chahiye.'),
      ('user', 34200, 39000, 'Theek hai, main kal tak WhatsApp pe quote bhej deta hoon.'),
      ('other', 39200, 41500, 'Perfect, kal baat karte hain.'),
    ]);
    passage(
      c9,
      vikram,
      'Vikram, interior designer, Kapoor Interiors, unsaved',
      0,
      0,
      7,
      'Vikram from Kapoor Interiors, who found you on Instagram, wants floor tiling for a 3BHK flat of about '
          '1,400 sq ft, up to 2.5 lakh for material and labour, done by the end of the month. You will send a '
          'quote on WhatsApp by tomorrow.',
      'inquiry new client flooring 3bhk quote whatsapp budget lakh instagram kapoor interiors',
    );
    x.execute(
      "INSERT INTO inquiry(call_id, brief_json, state, proc_version, created_at, updated_at) VALUES (?, ?, 'new', 'sample', ?, ?)",
      [
        c9,
        jsonEncode({
          'want': {'text': 'Floor tiling for a 3BHK flat, about 1,400 sq ft', 'turn_idx': 3},
          'budget': {'text': 'Up to ₹2.5 lakh for material and labour', 'turn_idx': 5},
          'timing': {'text': 'Work finished by the end of the month', 'turn_idx': 5},
          'source': {'text': 'Found you on Instagram', 'turn_idx': 2},
          'next_step': {'text': 'You send a quote on WhatsApp by tomorrow', 'turn_idx': 6},
          'caller_name': {'text': 'Vikram', 'turn_idx': 0},
          'company': {'text': 'Kapoor Interiors', 'turn_idx': 0},
        }),
        nowMs,
        nowMs,
      ],
    );

    // Notes, with their sections in note_section and note_fts as the core's
    // NoteRepository writes them, so sample Ask and Pitch can find them. No
    // embedding job: the sample store has no vectors.
    void note(int? personId, String kind, String title, String body, int updatedAt) {
      x.execute('INSERT INTO note(person_id, kind, title, body, updated_at) VALUES (?, ?, ?, ?, ?)', [
        personId,
        kind,
        title,
        body,
        updatedAt,
      ]);
      final noteId = x.lastInsertRowId;
      final parts = splitNoteSections(body);
      for (var i = 0; i < parts.length; i++) {
        x.execute('INSERT INTO note_section(note_id, idx, heading, body) VALUES (?, ?, ?, ?)', [
          noteId,
          i,
          parts[i].heading,
          parts[i].body,
        ]);
        x.execute('INSERT INTO note_fts(rowid, heading, body) VALUES (?, ?, ?)', [
          x.lastInsertRowId,
          parts[i].heading ?? '',
          parts[i].body,
        ]);
      }
    }

    note(
      null,
      'pitch',
      'Tile pitch',
      'Kajaria GVT 2x2: ₹48 per sq ft.\nSomany Duragres: ₹42 per sq ft, 10 year warranty.\nFree site visit within 5 km.',
      at(5, 9),
    );
    note(ramesh, 'general', 'Discount', 'Ramesh gives 5% off on 50 boxes or more.', at(3, 19));

    // Jobs.
    x.execute(
      "INSERT INTO job(kind, call_id, state, attempts, next_run_at, created_at) VALUES ('match_recording', ?, 'queued', 0, ?, ?)",
      [c8, nowMs + 60000, nowMs],
    );
    x.execute(
      "INSERT INTO job(kind, call_id, state, attempts, next_run_at, created_at) VALUES ('transcribe', ?, 'running', 1, ?, ?)",
      [c7, nowMs, nowMs - 30000],
    );
    x.execute(
      "INSERT INTO job(kind, call_id, state, attempts, next_run_at, created_at) VALUES ('digest', ?, 'done', 1, ?, ?)",
      [c6, nowMs - 600000, nowMs - 900000],
    );

    // Person counters and briefs.
    for (final pid in [raju, ramesh, mehta, sunita, scammer, demo, vikram]) {
      x.execute(
        '''UPDATE person SET
          call_count = (SELECT COUNT(*) FROM call WHERE person_id = ?1),
          first_call_at = (SELECT MIN(started_at) FROM call WHERE person_id = ?1),
          last_call_at = (SELECT MAX(started_at) FROM call WHERE person_id = ?1)
        WHERE id = ?1''',
        [pid],
      );
    }
    // The whole timeline shifts before 13:15, including the quoted amounts.
    final shifted = day0 != today;
    final latestDay = shifted ? 'Yesterday' : 'Today';
    final priorDay = shifted ? formatDayMonth(at(1, 0)) : 'Yesterday';
    void brief(int pid, CallerBrief b) =>
        x.execute('UPDATE person SET brief_json = ? WHERE id = ?', [jsonEncode(b.toJson()), pid]);
    brief(
      raju,
      CallerBrief(
        kind: BriefKind.probably,
        personId: raju,
        title: 'Probably: Raju, courier',
        subtitle: '2 calls, last ${latestDay.toLowerCase()}',
        lastCallLine: '$latestDay: a parcel from Jaipur, coming by 12 noon',
        owedToYou: const ['Bring the Jaipur parcel'],
        callCount: 2,
        lastCallAtMs: at(0, 8, 40),
      ),
    );
    brief(
      ramesh,
      CallerBrief(
        kind: BriefKind.known,
        personId: ramesh,
        title: 'Ramesh, tile supplier',
        subtitle: '2 calls',
        lastCallLine: '$priorDay: 20 boxes of tiles quoted at ₹12,000',
        youOwe: const ['Send ₹5,000 advance'],
        owedToYou: const ['Deliver 20 boxes by Friday'],
        lastAmountLine: shifted ? '₹12,000 on $priorDay' : '₹12,000 yesterday',
        callCount: 2,
        lastCallAtMs: at(0, 12, 30),
        isSavedContact: true,
      ),
    );
    brief(
      mehta,
      CallerBrief(
        kind: BriefKind.known,
        personId: mehta,
        title: 'Mehta ji, customer',
        subtitle: '1 call',
        lastCallLine: 'Bathroom tile quote due Thursday',
        youOwe: const ['Tile quote by Thursday', 'Fitter on Friday'],
        owedToYou: const ['₹8,000 on Saturday'],
        lastAmountLine: '₹8,000',
        callCount: 1,
        lastCallAtMs: at(2, 11, 5),
        isSavedContact: true,
      ),
    );
    brief(
      sunita,
      CallerBrief(
        kind: BriefKind.probably,
        personId: sunita,
        title: 'Probably: Sunita, customer',
        subtitle: '2 calls',
        lastCallLine: '$priorDay: tiles promised for Friday',
        youOwe: const ['Deliver tiles on Friday'],
        callCount: 2,
        lastCallAtMs: at(1, 18, 30),
      ),
    );
    brief(scammer, CallerBrief.newNumber);
    brief(demo, CallerBrief.newNumber);
  });
}

/// Debug "Add supplier examples": two finished Sample calls in which two
/// steel suppliers quote the same Fe500 TMT for the same 2 tons, so Compare
/// quotes has a matched pair. One includes transport, the other does not
/// say. Only into the throwaway sample store; every row has `is_sample = 1`.
/// Returns the calls added: 0 when they are already there.
abstract final class SupplierExampleKeys {
  static const first = 'sample:steel-1';
  static const second = 'sample:steel-2';
}

int addSampleSupplierExamples(MemoryDatabase db, {DateTime? now}) {
  if (db.db.select('SELECT 1 FROM call WHERE source_key = ?', [SupplierExampleKeys.first]).isNotEmpty) return 0;
  final nowMs = (now ?? appNow()).millisecondsSinceEpoch;
  final x = db.db;
  const ask = 'Fe500 TMT ka rate batao, 2 ton chahiye.';
  final examples = [
    (
      key: SupplierExampleKeys.first,
      name: 'Balaji Steel',
      e164: '+12025550131',
      agoMin: 50,
      turns: [
        ('other', 'Namaste ji, Balaji Steel se bol raha hoon.'),
        ('user', ask),
        ('other', 'Fe500 TMT 65 rupaye kilo, GST included. Transport free.'),
      ],
      summary: ['Balaji Steel quoted Fe500 TMT steel.', '₹65 per kg, GST included, transport free.'],
      rewrite: 'Balaji Steel quotes Fe500 TMT at ₹65 per kg for 2 tons, GST included, transport free.',
    ),
    (
      key: SupplierExampleKeys.second,
      name: 'Om Steel Traders',
      e164: '+12025550132',
      agoMin: 35,
      turns: [
        ('other', 'Haan ji, Om Steel Traders.'),
        ('user', ask),
        ('other', 'Fe500 TMT 63 rupaye kilo, GST included.'),
      ],
      summary: ['Om Steel Traders quoted Fe500 TMT steel.', '₹63 per kg, GST included.'],
      rewrite: 'Om Steel Traders quotes Fe500 TMT at ₹63 per kg for 2 tons, GST included.',
    ),
  ];
  db.transaction(() {
    for (final e in examples) {
      const role = 'steel supplier';
      x.execute(
        '''INSERT INTO person(display_name, name_source, name_confidence, role, role_confidence, role_source,
             aliases_json, profile_text, is_sample, updated_at)
           VALUES (?, 'inferred', 0.9, ?, 0.8, 'inferred', '[]', ?, 1, ?)''',
        [e.name, role, '${e.name}, a steel supplier.', nowMs],
      );
      final person = x.lastInsertRowId;
      x.execute('INSERT INTO person_phone(e164, person_id) VALUES (?, ?)', [e.e164, person]);
      x.execute(
        'INSERT INTO person_fts(rowid, display_name, role, org, aliases, profile_text) VALUES (?, ?, ?, ?, ?, ?)',
        [person, e.name, role, null, '', '${e.name}, a steel supplier.'],
      );
      final started = nowMs - e.agoMin * 60000;
      const durationS = 15;
      x.execute(
        '''INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, trust_level,
             trust_reasons_json, audio_source, speaker_confidence, summary_en, ingest_state, is_sample, is_replay)
           VALUES (?, ?, ?, 'in', ?, ?, ?, 'looks_real', '[]', 'none', 0.86, ?, 'indexed', 1, 0)''',
        [person, e.key, e.e164, started, started + durationS * 1000, durationS, jsonEncode(e.summary)],
      );
      final call = x.lastInsertRowId;
      x.execute(
        '''UPDATE person SET
          call_count = (SELECT COUNT(*) FROM call WHERE person_id = ?1),
          first_call_at = (SELECT MIN(started_at) FROM call WHERE person_id = ?1),
          last_call_at = (SELECT MAX(started_at) FROM call WHERE person_id = ?1)
        WHERE id = ?1''',
        [person],
      );
      for (final (i, (who, text)) in e.turns.indexed) {
        x.execute(
          'INSERT INTO turn(call_id, idx, speaker, t_start_ms, t_end_ms, text_original) VALUES (?, ?, ?, ?, ?, ?)',
          [call, i, who, i * 5000, i * 5000 + 4000, text],
        );
      }
      final said = e.turns.map((t) => t.$2).join(' ');
      x.execute(
        '''INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en, embed_ver)
           VALUES (?, ?, 0, 0, ?, 0, ?, ?, ?, 'steel tmt fe500 rate', 'sample')''',
        [call, person, e.turns.length - 1, (e.turns.length - 1) * 5000 + 4000, said, e.rewrite],
      );
      x.execute(
        'INSERT INTO passage_fts(rowid, rewrite_en, keywords_en, person_text, text_original) VALUES (?, ?, ?, ?, ?)',
        [x.lastInsertRowId, e.rewrite, 'steel tmt fe500 rate', e.name, said],
      );
      x.execute("INSERT INTO entity(call_id, turn_idx, kind, raw_text) VALUES (?, 2, 'item', 'Fe500 TMT')", [call]);
    }
  });
  return examples.length;
}

/// Debug "Preview pending inquiry": a copy of Vikram's Sample inquiry as it
/// looks while the recording is still being processed: live text only, no
/// transcript, no summary yet. Only in the throwaway sample store, marked
/// Sample. The finished Vikram call stays as it was. Returns the copy's id,
/// or null when the Sample has no Vikram call.
const samplePendingInquiryKey = 'sample:vikram-pending';

int? addSamplePendingInquiry(MemoryDatabase db, {DateTime? now}) {
  final x = db.db;
  final had = x.select('SELECT id FROM call WHERE source_key = ?', [samplePendingInquiryKey]);
  if (had.isNotEmpty) return had.first['id'] as int;
  final from = x.select('SELECT id, person_id, e164 FROM call WHERE source_key = ?', [SampleKeys.inquiry]);
  if (from.isEmpty) return null;
  final source = from.first['id'] as int;
  final lines = [
    for (final r in x.select(
      'SELECT t_start_ms, t_end_ms, text_original FROM turn WHERE call_id = ? ORDER BY idx LIMIT 5',
      [source],
    ))
      LiveLine(startMs: r['t_start_ms'] as int, endMs: r['t_end_ms'] as int, text: r['text_original'] as String),
  ];
  final started = (now ?? appNow()).millisecondsSinceEpoch - 3 * 60000;
  late int id;
  db.transaction(() {
    x.execute(
      '''INSERT INTO call(person_id, source_key, e164, direction, started_at, ended_at, duration_s, live_streamed,
           speaker_on_s, trust_level, trust_reasons_json, audio_source, ingest_state, is_sample, is_replay)
         VALUES (?, ?, ?, 'in', ?, ?, 96, 1, 96, 'looks_real', '[]', 'none', 'transcribing', 1, 0)''',
      [from.first['person_id'], samplePendingInquiryKey, from.first['e164'], started, started + 96000],
    );
    id = x.lastInsertRowId;
    writeLiveTranscript(db, id, lines);
  });
  return id;
}

/// Takes the pending copy away again. True when there was one.
bool removeSamplePendingInquiry(MemoryDatabase db) {
  final had = db.db.select('SELECT id FROM call WHERE source_key = ?', [samplePendingInquiryKey]);
  if (had.isEmpty) return false;
  final id = had.first['id'] as int;
  db.transaction(() {
    db.db.execute('DELETE FROM call WHERE id = ?', [id]);
    db.setMeta(liveTranscriptKey(id), null);
  });
  return true;
}
