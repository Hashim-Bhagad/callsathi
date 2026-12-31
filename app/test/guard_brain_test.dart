import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/guard/call_audio.dart';
import 'package:callsathi/guard/call_back.dart';
import 'package:callsathi/guard/guard_brain.dart';
import 'package:callsathi/guard/guard_protocol.dart';
import 'package:callsathi/guard/mic_capture.dart';
import 'package:callsathi/guard/sms_listener.dart';
import 'package:callsathi/guard/speaker_watch.dart';
import 'package:callsathi/overlay/overlay_protocol.dart';
import 'package:callsathi/research/handoff.dart' show prefillFromSuggestion, researchOpenLink, suggestionFromLink;
import 'package:callsathi_core/ask.dart' show OffScope;
import 'package:callsathi_core/brain.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:callsathi_core/memory.dart';
import 'package:callsathi_core/testing.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const number = '+919812345678';

class _Mic implements PcmSource {
  final streams = <StreamController<Uint8List>>[];
  int stops = 0;
  Completer<void>? opening;
  bool fail = false;
  bool disposed = false;
  @override
  Future<Stream<Uint8List>> start() async {
    final stream = StreamController<Uint8List>.broadcast(sync: true);
    streams.add(stream);
    await opening?.future;
    if (fail) throw StateError('busy');
    return stream.stream;
  }

  @override
  Future<void> stop() async {
    stops++;
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    for (final s in streams) {
      await s.close();
    }
  }
}

class _Speaker implements SpeakerWatch {
  @override
  Duration get interval => const Duration(seconds: 1);
  void Function(bool)? route;

  /// The first reading.
  bool on = true;
  @override
  void start(void Function(bool) onChange) {
    route = onChange;
    onChange(on);
  }

  @override
  Future<bool> isOn() async => on;

  @override
  void stop() => route = null;
}

class _Rig {
  final clock = FakeClock();
  late final scheduler = FakeScheduler(clock);
  final db = MemoryDatabase.inMemory();
  final mic = _Mic();
  final speaker = _Speaker();
  final files = FakeCaptureFiles();
  final overlay = RecordingOverlay();
  final callLog = FakeCallLogSource();
  final contacts = FakeContactsSource();
  final sockets = <FakeRealtimeTranscriber>[];
  final messages = <Map<String, Object?>>[];
  final sms = FakeSmsGateway();
  final stt = FakeSttBatch();
  final llm = FakeLlmClient();
  final voiceGuard = FakeVoiceGuardEngine();
  final overlayMessages = <Map<String, Object?>>[];
  late final PrivateGate gate;
  late final GuardBrain guard;
  GuardSettings settings = (
    brain: const BrainSettings(userName: 'Asha', allowSavedOptIn: true),
    recordingAllowed: true,
  );
  int get now => clock.nowMs();

  Future<void> start({PhoneSnapshot phone = PhoneSnapshot.idle, PcmSource? source}) async {
    gate = await PrivateGate.open(db, FakeSecretStore());
    final network = FakeConnectivity();
    guard = GuardBrain(
      pipeline: AfterCallPipeline(
        store: MemoryStore(db, gate: gate, clock: clock),
        recordings: FakeRecordingSource(),
        stt: stt,
        llm: llm,
        embeddings: FakeEmbeddingApi(),
        vectors: RecordingVectorIndex(),
        connectivity: network,
        notifier: RecordingNotifier(),
        widget: RecordingWidgetRefresher(),
        files: files,
      ),
      scheduler: scheduler,
      contacts: contacts,
      callLog: callLog,
      files: files,
      voiceGuard: voiceGuard,
      realtimeFactory: () {
        final socket = FakeRealtimeTranscriber(clock: clock);
        sockets.add(socket);
        return socket;
      },
      llm: llm,
      sms: sms,
      overlay: overlay,
      connectivity: network,
      settings: settings,
      readSettings: () async => settings,
      pcm: source ?? mic,
      speaker: speaker,
      sendToApp: messages.add,
      sendToOverlay: overlayMessages.add,
    );
    await guard.startGuard(phone);
    await flush();
  }

  Future<void> flush([int ms = 0]) async {
    if (ms > 0) scheduler.advance(Duration(milliseconds: ms));
    await Future<void>.delayed(Duration.zero);
  }

  void ring() => guard.onCallEvent(CallEvent.detected(e164: number, direction: CallDirection.incoming, tsMs: now));
  void off() => guard.onCallEvent(CallEvent.offHook(tsMs: now));
  void idle() => guard.onCallEvent(CallEvent.hungUp(tsMs: now));
  Future<void> close() async {
    await guard.dispose();
    db.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Feat L6: only a matching replay reply counts and a timeout drops the listener', () async {
    final replies = StreamController<Map<String, Object?>>.broadcast(sync: true);
    final result = requestReplay('/demo.wav', messages: replies.stream, send: (message) {
      expect(message[GuardMsg.replayPath], '/demo.wav');
      expect(message[GuardMsg.replayId], isNotNull);
      replies.add({
        GuardMsg.type: GuardMsg.replayResult,
        GuardMsg.replayId: 'earlier',
        GuardMsg.replayOutcome: 'started',
      });
      replies.add({
        GuardMsg.type: GuardMsg.replayResult,
        GuardMsg.replayId: message[GuardMsg.replayId],
        GuardMsg.replayOutcome: 'busy',
      });
    });
    expect(await result, ReplayOutcome.busy);
    expect(replies.hasListener, isFalse);

    final missing = requestReplay('/lost.wav', messages: replies.stream, send: (_) {}, timeout: Duration.zero);
    expect(await missing, ReplayOutcome.noReply);
    expect(replies.hasListener, isFalse);
    await replies.close();
  });

  late _Rig h;
  group('Guard wiring', () {
    setUp(() async {
      h = _Rig();
      await h.start();
    });
    tearDown(() => h.close());

    test('numberless OFFHOOK followed by a Private identity: the mic opens only for the voice check, nothing kept',
        () async {
      h.gate.addNumbers([number]);
      h.off();
      await h.flush();
      expect(h.mic.streams, isEmpty, reason: 'never before the caller is known');
      h.ring();
      await h.flush();
      h.idle();
      await h.flush();
      expect(h.mic.streams, hasLength(1), reason: 'a Private call still gets the on-phone voice check');
      expect(h.files.opened, isEmpty);
      expect(h.sockets, isEmpty);
      expect(h.overlay.shows, isEmpty);
      expect(h.db.db.select('SELECT id FROM call'), isEmpty);
    });

    test('call back on a trusted number works on a Private call, never on a replay or stale token', () async {
      // Private by number (not in Contacts): schedules the contact picker.
      h.gate.addNumbers([number]);
      h.ring();
      h.off();
      await h.flush();
      final privateToken = h.guard.token!;
      expect(h.guard.voiceOnly, isTrue);
      h.guard.onAction({'action': OverlayActions.callBackTrusted, 'token': 'previous'});
      await h.flush();
      expect(h.guard.callBack.pending, isNull, reason: 'a stale token does nothing');
      h.guard.onAction({'action': OverlayActions.callBackTrusted, 'token': privateToken});
      await h.flush();
      expect(h.guard.callBack.pending, const PickTrusted());
      // Chips still never write to Memory on a Private call.
      h.guard.onAction({
        'action': OverlayActions.saveChip,
        'token': privateToken,
        'data': {'kind': 'amount', 'rawText': '₹12,000'},
      });
      expect(h.db.db.select('SELECT id FROM note'), isEmpty);
      h.idle();
      await h.flush(10);

      // Private Saved contact (lookupKey in private_contact): schedules the saved number.
      const raju = SavedContactInfo(lookupKey: 'raju', displayName: 'Raju', numbersE164: ['+919800000099']);
      h.contacts.contacts.add(raju);
      h.db.db.execute('INSERT INTO private_contact(lookup_key) VALUES (?)', [raju.lookupKey]);
      h.guard.onCallEvent(CallEvent.detected(e164: raju.numbersE164.single, direction: CallDirection.incoming, tsMs: h.now));
      h.off();
      await h.flush();
      expect(h.guard.voiceOnly, isTrue);
      h.guard.onAction({'action': OverlayActions.callBackTrusted, 'token': h.guard.token!});
      await h.flush();
      expect(h.guard.callBack.pending, DialSaved(raju.numbersE164.single));
      h.idle();
      await h.flush(10);

      // Non-Private Saved contact: still works, and voiceOnly is false.
      const ramesh = SavedContactInfo(lookupKey: 'ramesh', displayName: 'Ramesh', numbersE164: ['+919800000088']);
      h.contacts.contacts.add(ramesh);
      h.guard.onCallEvent(CallEvent.detected(e164: ramesh.numbersE164.single, direction: CallDirection.incoming, tsMs: h.now));
      h.off();
      await h.flush();
      expect(h.guard.voiceOnly, isFalse);
      h.guard.onAction({'action': OverlayActions.callBackTrusted, 'token': h.guard.token!});
      await h.flush();
      expect(h.guard.callBack.pending, DialSaved(ramesh.numbersE164.single));
      h.idle();
      await h.flush(10);

      // Replay call: callBackTrusted is ignored.
      final dir = await Directory.systemTemp.createTemp('guard-replay-callback');
      addTearDown(() => dir.delete(recursive: true));
      final wav = File('${dir.path}/sample.wav');
      await wav.writeAsBytes([...IoCaptureFiles.wavHeader(6400), ...Uint8List(6400)]);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.replay, GuardMsg.replayPath: wav.path});
      await h.flush();
      h.guard.onAction({'action': OverlayActions.callBackTrusted, 'token': h.guard.token!});
      await h.flush();
      expect(h.guard.callBack.pending, isNull);
    });

    test('one tagged stream, route gating, hang-up and stale callbacks', () async {
      h.ring();
      await h.flush();
      expect(h.mic.streams, isEmpty);
      h.off();
      h.off();
      await h.flush();
      final stream = h.mic.streams.single;
      final oldRoute = h.speaker.route!;
      final token = h.guard.token!;
      stream.add(Uint8List(3200));
      expect(h.sockets.single.audioBytes, 3200);
      expect(h.files.paths.values.single, 3200);
      oldRoute(false);
      await h.flush(100);
      stream.add(Uint8List(3200));
      expect(h.sockets.single.stopped, isTrue);
      expect(h.sockets.single.audioBytes, 3200);
      h.idle();
      await h.flush();
      expect(h.mic.stops, 1);
      expect(h.speaker.route, isNull);
      await h.flush(10);
      h.ring();
      h.off();
      await h.flush();
      expect(h.guard.token, isNot(token));
      oldRoute(false);
      stream.add(Uint8List(3200));
      expect(h.sockets.last.audioBytes, 0);
      h.mic.streams.last.add(Uint8List(3200));
      expect(h.sockets.last.audioBytes, 3200);
      await h.guard.dispose();
      expect(h.mic.stops, 2);
      expect(h.mic.disposed, isTrue);
    });

    test('a tapped Saved contact: the card may offer every call, and the yes starts the next one', () async {
      h.contacts.contacts.add(const SavedContactInfo(lookupKey: 'ramesh', displayName: 'Ramesh', numbersE164: [number]));
      h.ring();
      h.off();
      await h.flush();
      final token = h.guard.token!;
      expect(h.sockets, isEmpty);
      expect(h.guard.helpOffer, isFalse, reason: 'only after a tap');
      h.guard.onAction({'action': OverlayActions.checkWhatTheyAreSaying, 'token': token});
      await h.flush();
      expect(h.sockets, hasLength(1));
      expect(h.guard.helpOffer, isTrue);
      h.guard.onAction({'action': OverlayActions.helpEveryCall, 'token': 'previous'});
      expect(h.guard.helpOffer, isTrue, reason: 'a stale tap stores nothing');
      h.guard.onAction({'action': OverlayActions.helpEveryCall, 'token': token});
      await h.flush();
      expect(h.guard.helpOffer, isFalse);
      h.idle();
      await h.flush(10);
      h.ring();
      h.off();
      await h.flush();
      expect(h.sockets, hasLength(2), reason: 'no tap this time');
      // The app turned it off during the call.
      final person = h.db.db.select('SELECT person_id FROM call LIMIT 1').single['person_id'] as int;
      LiveHelp(h.db).set(person, on: false);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.settingsChanged});
      await h.flush();
      expect(h.sockets.last.stopped, isTrue);
    });

    test('privacy revocation stops a running mic and removes the temporary WAV', () async {
      h.ring();
      h.off();
      await h.flush();
      expect(h.mic.streams, hasLength(1));
      h.gate.addNumbers([number]);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.privacyChanged});
      await h.flush();
      expect(h.mic.stops, 1);
      expect(h.files.paths, isEmpty);
      expect(h.overlay.dismissals, 1);
      expect(h.db.db.select('SELECT id FROM call'), isEmpty);
    });

    test('a delayed mic open cannot leak audio after hang-up', () async {
      final opening = h.mic.opening = Completer<void>();
      h.ring();
      h.off();
      await h.flush();
      expect(h.mic.streams, hasLength(1));
      h.idle();
      opening.complete();
      await h.flush();
      expect(h.mic.stops, 1);
      expect(h.mic.streams.single.hasListener, isFalse);
      expect(h.sockets, isEmpty);
    });

    test('a microphone stream that ends mid-call drops Looks real to Not checked', () async {
      h.voiceGuard.defaultLogit = -3.0;
      h.ring();
      h.off();
      await h.flush();
      h.guard.onCallEvent(CallEvent.speaker(on: true, tsMs: h.now));
      final stream = h.mic.streams.single;
      int talk(int i, int j) => (i * 1600 + j) % 3840 < 2560 ? ((j % 73) - 36) * 90 : (j % 9) - 4;
      for (var i = 0; i < 100; i++) {
        stream.add(Uint8List.sublistView(Int16List.fromList([for (var j = 0; j < 1600; j++) talk(i, j)])));
        await h.flush(100);
      }
      await h.flush(300);
      expect(h.overlay.updates.last.trust.level, TrustLevel.looksReal);
      stream.addError(StateError('read failed'));
      await stream.close();
      await h.flush(300);
      final last = h.overlay.updates.last.trust;
      expect(last.level, TrustLevel.notChecked);
      expect(last.reasons.map((r) => r.code), ['mic_unavailable']);
      expect(h.mic.stops, 1);
    });

    test('the same financial OTP signal from both engines fires one shield', () async {
      h.ring();
      h.off();
      await h.flush();
      final signal = SmsSignal.classify('Bank OTP 123456', eventId: 'sms:1', receivedAtMs: h.now);
      h.guard.onSms(signal);
      h.guard.onSms(signal);
      await h.flush();
      expect(h.overlay.shields, 1);
      expect(h.sms.sent, isEmpty);
    });

    test('the core drains recording discovery and notifies the app on STT completion', () async {
      h.ring();
      h.off();
      await h.flush();
      h.mic.streams.single.add(Uint8List(3200));
      await h.flush(11000);
      h.idle();
      await h.flush();
      // Time moves on in steps, as on a phone: a poll that runs late still
      // waits minRecordingPollGap before the next, so one 46 s jump would
      // leave the later polls queued.
      for (var i = 0; i < 23; i++) {
        await h.flush(2000);
      }
      expect(h.stt.uploads.single.path, endsWith('.wav'));
      await h.flush(1500);
      h.messages.clear();
      await h.flush(5000);
      expect(h.stt.polled, hasLength(1));
      // The fake returned no utterances, so this ingest ends at metadata.
      expect(h.db.db.select('SELECT ingest_state FROM call').single['ingest_state'], 'metadata_only');
      expect(h.messages, [
        {GuardMsg.type: GuardMsg.memoryChanged},
      ]);
    });

    test('settings reload disables recording and app-open reconciles the log', () async {
      h.settings = (brain: h.settings.brain, recordingAllowed: false);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.settingsChanged});
      final before = h.callLog.asked.length;
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.appOpened});
      await h.flush();
      expect(h.callLog.asked, hasLength(before + 1));
      h.ring();
      h.off();
      await h.flush();
      expect(h.mic.streams, isEmpty);
      expect(h.sockets, isEmpty);
    });

    test('only the rendered token and current challenge can answer a manual Live check', () async {
      h.contacts.contacts.add(const SavedContactInfo(lookupKey: 'a', displayName: 'A', numbersE164: [number]));
      h.ring();
      h.off();
      await h.flush();
      h.guard.onAction({'action': OverlayActions.startLiveCheck, 'token': 'previous'});
      expect(h.guard.challengeId, 0);
      final token = h.guard.token!;
      h.guard.onAction({'action': OverlayActions.startLiveCheck, 'token': token});
      await h.flush();
      await h.flush(200);
      expect(h.guard.challengeId, 1);
      expect(h.overlay.updates.last.liveness?.manual, isTrue);
      void submit(int id) => h.guard.onAction({
        'action': OverlayActions.livenessResult,
        'token': token,
        'challengeId': id,
        'data': {'passed': true},
      });
      submit(0);
      await h.flush();
      await h.flush(200);
      expect(h.overlay.updates.last.liveness?.status, LivenessStatus.pending);
      submit(1);
      await h.flush();
      await h.flush(200);
      expect(h.overlay.updates.last.liveness?.status, LivenessStatus.passed);
      expect(h.sockets, isEmpty);
      h.guard.onAction({'action': OverlayActions.checkWhatTheyAreSaying, 'token': token});
      expect(h.sockets.single.started, isTrue);
    });

    test('a chip saved from the overlay becomes one chip Note on the live call', () async {
      h.ring();
      h.off();
      await h.flush();
      final token = h.guard.token!;
      void save(String t, String raw) => h.guard.onAction({
        'action': OverlayActions.saveChip,
        'token': t,
        'data': {'kind': 'amount', 'rawText': raw, 'tsMs': 5000},
      });
      save(token, '₹12,000');
      save(token, '₹12,000'); // A second tap adds nothing.
      save('previous', '₹1'); // Not the call on screen.
      final notes = h.db.db.select("SELECT person_id, call_id, title, body FROM note WHERE kind = 'chip'");
      expect(notes, hasLength(1));
      expect(notes.single['body'], '₹12,000');
      expect(notes.single['title'], 'Amount from the call');
      // A date is saved with the day it means, so the Note reads right later.
      h.guard.onAction({
        'action': OverlayActions.saveChip,
        'token': token,
        'data': {'kind': 'date', 'rawText': 'kal', 'label': 'kal · 16 Dec', 'tsMs': 6000},
      });
      final dates = h.db.db.select("SELECT title, body FROM note WHERE kind = 'chip' AND title = 'Date from the call'");
      expect(dates.single['body'], 'kal · 16 Dec');
      final call = h.db.db.select('SELECT person_id FROM call WHERE id = ?', [notes.single['call_id']]).single;
      expect(notes.single['person_id'], call['person_id']);
    });

    test('commits refresh immediately and coalesce a trailing change after one second', () async {
      await h.flush(2500);
      h.messages.clear();
      h.ring();
      h.off();
      await h.flush();
      expect(h.messages, [
        {GuardMsg.type: GuardMsg.memoryChanged},
      ]);
      h.idle();
      await h.flush();
      await h.flush(999);
      expect(h.messages, hasLength(1));
      await h.flush(1);
      expect(h.messages, hasLength(2));
      await h.flush(1000);
      expect(h.messages, hasLength(2));
    });

    test('WAV replay uses its own database and a real numberless ring interrupts it', () async {
      final dir = await Directory.systemTemp.createTemp('guard-replay');
      addTearDown(() => dir.delete(recursive: true));
      final wav = File('${dir.path}/sample.wav');
      await wav.writeAsBytes([...IoCaptureFiles.wavHeader(6400), ...Uint8List(6400)]);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.replay, GuardMsg.replayPath: wav.path});
      await h.flush();
      expect(h.overlay.shows.single.replay, isTrue);
      expect(h.sockets.single.audioBytes, 3200);
      h.guard.onCallEvent(CallEvent(kind: CallEventKind.detected, tsMs: h.now));
      await h.flush(300);
      expect(h.overlay.dismissals, 1);
      expect(h.sockets.single.audioBytes, 3200);
      expect(h.mic.streams, isEmpty);
      expect(h.sms.sent, isEmpty);
      expect(h.db.db.select('SELECT id FROM call'), isEmpty);
    });

    test('Feat L6: every replay request gets a reply that says what the Guard did', () async {
      final dir = await Directory.systemTemp.createTemp('guard-replay-reply');
      addTearDown(() => dir.delete(recursive: true));
      Map<String, Object?> replyTo(String id) =>
          h.messages.lastWhere((m) => m[GuardMsg.type] == GuardMsg.replayResult && m[GuardMsg.replayId] == id);
      Future<String> replay(String path, String id) async {
        await h.guard.onAppMessage({GuardMsg.type: GuardMsg.replay, GuardMsg.replayPath: path, GuardMsg.replayId: id});
        await h.flush();
        return replyTo(id)[GuardMsg.replayOutcome]! as String;
      }

      // 44.1 kHz stereo: the brain cannot play it.
      final stereo = File('${dir.path}/stereo.wav');
      final header = IoCaptureFiles.wavHeader(6400);
      ByteData.sublistView(header)
        ..setUint16(22, 2, Endian.little)
        ..setUint32(24, 44100, Endian.little);
      await stereo.writeAsBytes([...header, ...Uint8List(6400)]);
      expect(await replay(stereo.path, 'a'), ReplayOutcome.badFormat.name);
      expect(h.overlay.shows, isEmpty);

      expect(await replay('${dir.path}/gone.wav', 'b'), ReplayOutcome.unreadable.name);

      final wav = File('${dir.path}/sample.wav');
      await wav.writeAsBytes([...IoCaptureFiles.wavHeader(6400), ...Uint8List(6400)]);
      expect(await replay(wav.path, 'c'), ReplayOutcome.started.name);
      expect(h.overlay.shows.single.replay, isTrue);
      // A second replay while the first plays is dropped, and says so.
      expect(await replay(wav.path, 'd'), ReplayOutcome.busy.name);
      expect(h.messages.where((m) => m[GuardMsg.type] == GuardMsg.replayResult), hasLength(4));
    });

    test('Feat L6: a replay during a real call replies busy', () async {
      h.ring();
      h.off();
      await h.flush();
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.replay, GuardMsg.replayPath: '/x.wav', GuardMsg.replayId: 'e'});
      final reply = h.messages.lastWhere((m) => m[GuardMsg.type] == GuardMsg.replayResult);
      expect(reply[GuardMsg.replayId], 'e');
      expect(reply[GuardMsg.replayOutcome], ReplayOutcome.busy.name);
    });

    test('Demo: Prepare supplier replay fills only the replay Memory, and says so', () async {
      Future<String> demo(String id) async {
        await h.guard.onAppMessage({GuardMsg.type: GuardMsg.demo, GuardMsg.demoAction: GuardDemo.supplier.name, GuardMsg.replayId: id});
        await h.flush();
        return h.messages.lastWhere((m) => m[GuardMsg.type] == GuardMsg.replayResult && m[GuardMsg.replayId] == id)[GuardMsg.replayOutcome]!
            as String;
      }

      expect(await demo('s1'), ReplayOutcome.started.name);
      expect(await demo('s2'), ReplayOutcome.started.name, reason: 'pressing it again is fine');
      expect(h.db.db.select('SELECT id FROM call'), isEmpty, reason: "the User's Memory is untouched");
      expect(h.sms.sent, isEmpty);
      h.ring();
      h.off();
      await h.flush();
      expect(await demo('s3'), ReplayOutcome.busy.name, reason: 'never during a real call');
    });
  });

  test('Debug can request the active source mid-call and sees it turn off on hang-up', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final rig = _Rig();
    await rig.start(source: GuardPcmSource(prefs, plugin: rig.mic));
    addTearDown(rig.close);
    rig.ring();
    rig.off();
    await rig.flush();
    expect(rig.mic.streams, hasLength(1));

    await prefs.setBool(MicInput.prefKey, true);
    await rig.guard.onAppMessage({GuardMsg.type: GuardMsg.settingsChanged});
    rig.messages.clear();
    await rig.guard.onAppMessage({GuardMsg.type: GuardMsg.micStatus});
    expect(rig.messages.single['source'], MicInput.plugin.label);

    rig.idle();
    await rig.flush();
    expect(rig.messages.last, {GuardMsg.type: GuardMsg.micStatus, 'source': null});
    expect(rig.mic.stops, 1);
  });

  group('call audio', () {
    const methods = MethodChannel('callsathi/call_audio');
    const events = EventChannel('callsathi/call_pcm');
    late _Rig rig;
    late GuardPcmSource source;
    late MockStreamHandlerEventSink sink;
    late Map<String, String> status;
    var closes = 0;

    // 50 ms: the Other party at 1000 on the left, the User at 500 on the right.
    final both = Uint8List.sublistView(Int16List.fromList([for (var i = 0; i < 800; i++) ...[1000, 500]]));

    setUp(() async {
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      status = {'state': 'ready', 'via': 'shizuku'};
      closes = 0;
      messenger.setMockMethodCallHandler(methods, (_) async => status);
      messenger.setMockStreamHandler(
        events,
        MockStreamHandler.inline(onListen: (_, s) => sink = s, onCancel: (_) => closes++),
      );
      addTearDown(() {
        messenger.setMockMethodCallHandler(methods, null);
        messenger.setMockStreamHandler(events, null);
      });
      SharedPreferences.setMockInitialValues({CallAudio.prefKey: true});
      rig = _Rig();
      source = GuardPcmSource(await SharedPreferences.getInstance(), plugin: rig.mic);
      // The real speaker is off all along.
      rig.speaker.on = false;
      await rig.start(source: source);
      addTearDown(rig.close);
    });

    Future<void> call() async {
      rig.ring();
      await pumpEventQueue();
      rig.off();
      await pumpEventQueue();
    }

    Iterable<LiveCallView> views() => [...rig.overlay.shows, ...rig.overlay.updates];

    test('counts as speaker on from the first view, without watching the speaker', () async {
      await call();
      expect(rig.mic.streams, isEmpty);
      expect(rig.speaker.route, isNull);
      await rig.flush(300);
      expect(views().last.speakerOn, isTrue);
      expect(views().expand((v) => v.trust.reasons).map((r) => r.code), isNot(contains('speaker_off')));
      expect(views().map((v) => v.trust.banner), isNot(contains(TrustBanner.turnOnSpeaker)));

      sink.success(both);
      await pumpEventQueue();
      expect(rig.files.paths.values.single, 1600);
      expect(rig.sockets.single.audioBytes, 1600);

      rig.messages.clear();
      await rig.guard.onAppMessage({GuardMsg.type: GuardMsg.micStatus});
      expect(rig.messages.single['source'], 'Call audio (Shizuku), Other party on the left (auto)');
      rig.idle();
      await pumpEventQueue();
      expect(rig.messages.last['source'], isNull);
      expect(closes, 1);
      expect(source.usesCallAudio, isFalse);
    });

    test('after a failure the mic takes over and the real speaker counts again', () async {
      await call();
      sink.error(code: 'ended');
      await pumpEventQueue();
      expect(rig.mic.streams, hasLength(1));
      expect(rig.speaker.route, isNotNull);
      await rig.flush(300);
      expect(views().last.speakerOn, isFalse);
      expect(rig.messages.last['source'], MicInput.plugin.label);

      rig.speaker.route!(true);
      await rig.flush(300);
      rig.mic.streams.single.add(Uint8List(3200));
      await pumpEventQueue();
      expect(rig.sockets.last.audioBytes, 3200);
      rig.idle();
      await pumpEventQueue();
      expect(rig.mic.stops, 1);
      expect(rig.speaker.route, isNull);
    });

    test('turned off during the call: the mic, and the real speaker counts', () async {
      await call();
      sink.success(both);
      await pumpEventQueue();
      await source.prefs.setBool(CallAudio.prefKey, false);
      await rig.guard.onAppMessage({GuardMsg.type: GuardMsg.settingsChanged});
      await pumpEventQueue();
      expect((closes, rig.mic.streams.length), (1, 1));
      await rig.flush(300);
      expect(views().last.speakerOn, isFalse);
      expect(rig.messages.last['source'], MicInput.plugin.label);
    });

    test('all call audio turned off during the call: the view says so, with no Live check and no file', () async {
      await call();
      sink.success(both);
      await pumpEventQueue();
      rig.settings = (brain: rig.settings.brain, recordingAllowed: false);
      await rig.guard.onAppMessage({GuardMsg.type: GuardMsg.settingsChanged});
      await pumpEventQueue();
      await rig.flush(300);
      expect((closes, rig.mic.streams.length), (1, 0));
      expect(views().last.speakerOn, isFalse);
      expect(views().last.trust.reasons.map((r) => r.code), ['audio_off']);
      expect(rig.files.paths, isEmpty);
      rig.guard.onAction({'action': OverlayActions.startLiveCheck, 'token': rig.guard.token});
      await rig.flush(300);
      expect(views().last.liveness, isNull);
    });

    test('when the mic cannot replace it, the view says so and the recording stays', () async {
      await call();
      sink.success(both);
      await pumpEventQueue();
      rig.mic.fail = true;
      sink.error(code: 'ended');
      await pumpEventQueue();
      await rig.flush(300);
      expect(views().last.speakerOn, isFalse);
      expect(views().last.trust.reasons.map((r) => r.code), contains('mic_unavailable'));
      expect(rig.files.paths.values.single, 1600);
      expect(rig.messages.last['source'], isNull);
    });

    test('moving the chosen side mid-call drops Looks real and recording sides', () async {
      await source.prefs.setInt(CallAudio.sideVotesPrefKey, -2);
      rig.voiceGuard.defaultLogit = -3.0;
      await call();
      int talk(int i, int j) => (i * 1600 + j) % 3840 < 2560 ? ((j % 73) - 36) * 90 : (j % 9) - 4;
      int quiet(int j) => (j % 9) - 4;
      Uint8List stereoChunk(int i, {required bool onRight}) => Uint8List.sublistView(
        Int16List.fromList([
          for (var j = 0; j < 1600; j++) ...[onRight ? quiet(j) : talk(i, j), onRight ? talk(i, j) : quiet(j)],
        ]),
      );

      // Left talks first (learned side = left -> sidesKnown is true): earns Looks real.
      for (var i = 0; i < 100; i++) {
        sink.success(stereoChunk(i, onRight: false));
        await rig.flush(100);
      }
      await rig.flush(300);
      expect(views().last.trust.level, TrustLevel.looksReal);

      // Right then talks until auto moves from left to right; stop right on the move.
      var moved = false;
      for (var i = 0; i < 250 && !moved; i++) {
        sink.success(stereoChunk(i, onRight: true));
        await rig.flush(100);
        if (source.activeLabel?.contains('right') == true) moved = true;
      }
      expect(moved, isTrue);
      await rig.flush(300);
      expect(views().last.trust.level, TrustLevel.checking);

      rig.idle();
      await rig.flush(100);
      final callRow = rig.db.db.select('SELECT id, trust_level FROM call ORDER BY id DESC LIMIT 1').single;
      expect(callRow['trust_level'], TrustLevel.notChecked.dbValue);
      expect(rig.db.getMeta(callSidesKey(callRow['id'] as int)), isNull);
    });

    test('not ready: the mic and the real speaker, as without it', () async {
      status = {'state': 'notRunning', 'via': 'shizuku'};
      await call();
      expect(rig.mic.streams, hasLength(1));
      expect(rig.speaker.route, isNotNull);
      await rig.flush(300);
      expect(views().last.speakerOn, isFalse);
    });

    test('a helper lost between the ring and the answer does not leave the speaker on', () async {
      rig.ring();
      await pumpEventQueue();
      status = {'state': 'notRunning', 'via': 'shizuku'};
      rig.off();
      await pumpEventQueue();
      expect(rig.mic.streams, hasLength(1));
      await rig.flush(300);
      expect(views().last.speakerOn, isFalse);
    });
  });

  test('a busy phone snapshot blocks capture until aggregate IDLE', () async {
    final rig = _Rig();
    await rig.start(phone: const PhoneSnapshot(offHook: true));
    addTearDown(rig.close);
    rig.ring();
    rig.off();
    await rig.flush();
    expect(rig.mic.streams, isEmpty);
    rig.idle();
    await rig.flush(10);
    rig.ring();
    rig.off();
    await rig.flush();
    expect(rig.mic.streams, hasLength(1));
  });

  test('incoming SMS: only flags, an opaque id and the arrival time reach the brain', () async {
    const channel = EventChannel('callsathi/sms_events');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockStreamHandler(
      channel,
      MockStreamHandler.inline(
        onListen: (args, sink) {
          sink.success({'body': 'Bank OTP 123456', 'sentAt': 900, 'at': 1000, 'sub': 1});
          sink.success({'body': '', 'at': 1001}); // nothing to read
          sink.success('junk');
          sink.success({'body': 'Your order is out for delivery, OTP 4321', 'at': 1002});
          sink.endOfStream();
        },
      ),
    );
    addTearDown(() => messenger.setMockStreamHandler(channel, null));

    final signals = await SmsEvents.signals().toList();
    expect(signals, hasLength(2));
    final bank = signals.first;
    expect(bank.isOtp && bank.isFinancial && !bank.isDelivery, isTrue);
    // The id comes from the network's time stamp, so a repeat delivery is one
    // sighting; the age check uses when this phone got it.
    expect(bank.eventId, startsWith('rx:1:900:'));
    expect(bank.receivedAtMs, 1000);
    expect(bank.toJson().values.whereType<String>(), isNot(contains(contains('123456'))));
    expect(signals.last.isDelivery, isTrue);
    expect(signals.last.eventId, startsWith('rx:-1:1002:'));
  });

  test('M3: two different SMS in the same second get two ids; a repeat keeps its id', () {
    Map<String, Object?> sms(String body, {String from = 'VM-HDFCBK'}) => {
      'body': body,
      'from': from,
      'sentAt': 5000,
      'at': 5100,
      'sub': 1,
    };
    final bank = SmsEvents.parse(sms('HDFC Bank OTP 123456'))!;
    final again = SmsEvents.parse(sms('HDFC Bank OTP 123456'))!;
    final other = SmsEvents.parse(sms('Your UPI OTP is 654321', from: 'AX-PAYTMB'))!;
    expect(again.eventId, bank.eventId, reason: 'a repeated delivery is one sighting');
    expect(other.eventId, isNot(bank.eventId));
    for (final s in [bank, other]) {
      expect(s.eventId, isNot(contains('123456')));
      expect(s.eventId, isNot(contains('654321')));
      expect(s.eventId, isNot(contains('HDFC')));
    }
  });

  group('Quick answer', () {
    tearDown(() => h.close());

    Future<String> liveCall({required bool pitch, String said = 'aapke tiles ka rate kya hai'}) async {
      h = _Rig();
      h.settings = (
        brain: BrainSettings(userName: 'Asha', allowSavedOptIn: true, pitchMode: pitch),
        recordingAllowed: true,
      );
      await h.start();
      h.ring();
      h.off();
      await h.flush();
      h.mic.streams.single.add(Uint8List(3200));
      h.sockets.single.emitFinal(said, startS: 0);
      await h.flush();
      return h.guard.token!;
    }

    List<String?> states(String token) => [
      for (final m in h.overlayMessages)
        if (m[OverlayMsg.type] == OverlayMsg.quickAnswer && m['token'] == token)
          QuickAnswerView.fromJson(m['answer'])?.state.name,
    ];

    test('pitch mode off: unavailable, and the agent is never asked', () async {
      final token = await liveCall(pitch: false);
      expect(h.guard.pitchMode, isFalse);
      await h.guard.quickAnswer(token);
      expect(states(token), ['unavailable']);
      expect(h.llm.requests, isEmpty);
    });

    test('working, then the answer, for the call on screen only', () async {
      final token = await liveCall(pitch: true);
      h.llm.enqueueText('I could not find that.');
      final asking = h.guard.quickAnswer(token);
      await h.guard.quickAnswer(token); // A second tap while asking is ignored.
      await asking;
      expect(states(token), ['working', 'notFound']);
      final req = h.llm.requests.single;
      expect(req.messages.last['content'], contains('aapke tiles ka rate kya hai'));

      await h.guard.quickAnswer('an-older-call');
      expect(states('an-older-call'), isEmpty);
    });

    test('an interview question is not answered for the User', () async {
      final token = await liveCall(pitch: true, said: 'So tell me about yourself');
      await h.guard.quickAnswer(token);
      final shown = [
        for (final m in h.overlayMessages)
          if (m[OverlayMsg.type] == OverlayMsg.quickAnswer) QuickAnswerView.fromJson(m['answer'])!,
      ].single;
      expect((shown.state, shown.text, shown.source), (QuickAnswerState.answered, OffScope.study.line, null));
      expect(h.llm.requests, isEmpty);
    });

    test("the caller's words go to Ask as theirs, with nothing to draft", () async {
      final token = await liveCall(pitch: true, said: 'mujhe message bhejo ki 12,000 pakka hai');
      h.llm.enqueueText('I could not find that.');
      await h.guard.quickAnswer(token);
      final req = h.llm.requests.single;
      expect(req.messages.last['content'], startsWith('The Other party just said on the call: '));
      expect('${req.tools}', isNot(contains('draft_message')));
    });
  });

  group('in-call assist', () {
    tearDown(() => h.close());

    Future<String> liveCall({bool pitch = false}) async {
      h = _Rig();
      h.settings = (
        brain: BrainSettings(userName: 'Asha', allowSavedOptIn: true, pitchMode: pitch),
        recordingAllowed: true,
      );
      await h.start();
      h.ring();
      h.off();
      await h.flush();
      h.mic.streams.single.add(Uint8List(3200));
      await h.flush();
      return h.guard.token!;
    }

    var at = 0.0;
    Future<void> say(String text) async {
      at += 3;
      h.sockets.single.emitFinal(text, startS: at);
      await h.flush();
      await h.flush(CallBrain.assistDebounceMs);
    }

    /// One past quote of the Person on the live call.
    void pastQuote() {
      final person = h.db.db.select('SELECT person_id FROM call').single['person_id'] as int;
      h.db.db.execute(
        'INSERT INTO call(person_id, source_key, e164, direction, started_at) '
        "VALUES (?, 'past', ?, 'in', ?)",
        [person, number, h.now - 7 * 86400000],
      );
      final call = h.db.db.lastInsertRowId;
      h.db.db.execute(
        'INSERT INTO passage(call_id, person_id, idx, turn_from, turn_to, t_start_ms, t_end_ms, text_original, rewrite_en, keywords_en) '
        "VALUES (?, ?, 0, 0, 0, 4000, 6000, '62 rupaye square foot', 'Ramesh quotes ₹62 per sq ft for tiles.', 'tiles rate')",
        [call, person],
      );
      final passage = h.db.db.lastInsertRowId;
      h.db.db.execute(
        "INSERT INTO entity(passage_id, call_id, kind, raw_text, value_num, unit) VALUES (?, ?, 'amount', '62 rupaye', 6200, 'paise')",
        [passage, call],
      );
    }

    test('a research need reaches the app, and Look this up only for its own call', () async {
      final token = await liveCall();
      await say('Main Pune ka TMT rate check karke batata hoon');
      final found = h.messages.where((m) => m[GuardMsg.type] == ResearchSuggestion.messageType).toList();
      final s = ResearchSuggestion.fromJson(found.single['suggestion'])!;
      expect((s.item, s.location, s.callToken), ('TMT', 'Pune', token));
      expect('${found.single}', isNot(contains('check karke')), reason: 'typed fields, never the words');
      final slot = h.overlayMessages.where((m) => m[OverlayMsg.type] == OverlayMsg.assist).toList();
      expect(LiveAssist.fromJson(slot.single['assist'])?.research?.id, s.id);

      List<Map<String, Object?>> opened() =>
          h.messages.where((m) => m[GuardMsg.type] == ResearchSuggestion.openMessageType).toList();
      h.guard.onAction({'action': OverlayActions.research, 'token': 'another-call', 'data': {'id': s.id}});
      h.guard.onAction({'action': OverlayActions.research, 'token': token, 'data': {'id': 'unknown'}});
      expect(opened(), isEmpty);
      h.guard.onAction({'action': OverlayActions.research, 'token': token, 'data': {'id': s.id}});
      expect(ResearchSuggestion.fromJson(opened().single['suggestion'])?.id, s.id);

      // What the task handler launches the app with: only for this call's own
      // suggestion, carrying its typed fields to the same form.
      expect(h.guard.openResearch({'token': 'another-call', 'data': {'id': s.id}}), isNull);
      final open = h.guard.openResearch({'token': token, 'data': {'id': s.id}})!;
      final link = researchOpenLink(open);
      expect(link, isNot(contains('check')));
      final prefill = prefillFromSuggestion(suggestionFromLink(Uri.parse(link))!);
      expect((prefill.item, prefill.city, prefill.words), ('TMT', 'Pune', null));
    });

    test('a question gets a local answer on the overlay, with no model call', () async {
      await liveCall();
      pastQuote();
      await say('tiles ka rate kya hai?');
      final slot = [
        for (final m in h.overlayMessages)
          if (m[OverlayMsg.type] == OverlayMsg.assist) LiveAssist.fromJson(m['assist'])!,
      ];
      expect(slot.single.answer?.text, '₹62 per sq ft');
      expect(h.llm.requests, isEmpty);
    });

    test('a tapped Quick answer keeps the local answer when Ask finds nothing', () async {
      final token = await liveCall(pitch: true);
      pastQuote();
      await say('tiles ka rate');
      h.llm.enqueueText('I could not find that.');
      await h.guard.quickAnswer(token);
      final last = [
        for (final m in h.overlayMessages)
          if (m[OverlayMsg.type] == OverlayMsg.quickAnswer) QuickAnswerView.fromJson(m['answer'])!,
      ].last;
      expect(last.state, QuickAnswerState.answered);
      expect(last.text, startsWith('₹62 per sq ft'));
      expect(last.source, startsWith('Memory · '));
    });
  });

  group('retention sweep on app open', () {
    setUp(() async {
      h = _Rig();
      await h.start();
    });
    tearDown(() => h.close());

    int expiredCall(int id) {
      h.db.db.execute("INSERT OR IGNORE INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
      h.db.db.execute(
        'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, audio_path, audio_expires_at, pinned) '
        "VALUES (?, 1, ?, ?, 'in', 0, ?, 1, 0)",
        [id, 'k$id', number, '/nonexistent/$id.m4a'],
      );
      return id;
    }

    String? audioOf(int id) =>
        h.db.db.select('SELECT audio_path FROM call WHERE id = ?', [id]).single['audio_path'] as String?;

    test('the Guard deletes expired audio when the app asks, at most once an hour', () async {
      final first = expiredCall(1);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.sweepRetention});
      expect(audioOf(first), isNull);

      final second = expiredCall(2);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.sweepRetention});
      expect(audioOf(second), isNotNull, reason: 'asked again within the hour');

      await h.flush(const Duration(hours: 1).inMilliseconds);
      await h.guard.onAppMessage({GuardMsg.type: GuardMsg.sweepRetention});
      expect(audioOf(second), isNull);
    });

    test('the Guard also sweeps once when it starts, without using up the app turn', () async {
      final early = _Rig();
      addTearDown(early.close);
      early.db.db.execute("INSERT INTO person(id, display_name, updated_at) VALUES (1, 'Raju', 0)");
      early.db.db.execute(
        'INSERT INTO call(id, person_id, source_key, e164, direction, started_at, audio_path, audio_expires_at, pinned) '
        "VALUES (1, 1, 'k1', ?, 'in', 0, '/nonexistent/1.m4a', 1, 0)",
        [number],
      );
      await early.start();
      await early.flush();
      expect(
        early.db.db.select('SELECT audio_path FROM call WHERE id = 1').single['audio_path'],
        isNull,
        reason: 'a sweep the app sent while the Guard was starting would be lost',
      );
      expect(await early.guard.sweepRetention(), isNotNull, reason: 'the app still gets its sweep');
    });

    test('never during a call', () async {
      final id = expiredCall(1);
      h.ring();
      await h.flush();
      expect(await h.guard.sweepRetention(), isNull);
      expect(audioOf(id), isNotNull);
    });
  });
}
