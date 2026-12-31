// Checks of the platform layer's pure logic (number normalising, SAF path
// mapping, CallDetector ordering). They need no phone features and run on the
// host with `flutter test`. Moved from integration_test/.

import 'dart:async';
import 'dart:io';

import 'package:callsathi/guard/call_detector.dart';
import 'package:callsathi/platform/android_platform_api.dart';
import 'package:callsathi/platform/phone_numbers.dart';
import 'package:callsathi_core/callsathi_core.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:phone_state/phone_state.dart';

// PhoneState has a private constructor, so tests implement it.
class FakePhoneState implements PhoneState {
  FakePhoneState(this.status, [this.number]);
  @override
  PhoneStateStatus status;
  @override
  String? number;
  @override
  Duration? duration;
}

void main() {
  test('toE164', () {
    expect(toE164('098765 43210'), '+919876543210');
    expect(toE164('+91 98765-43210'), '+919876543210');
    expect(toE164('VM-HDFCBK'), isNull);
    expect(toE164('121'), isNull);
  });

  test("dialForm: India's toll-free numbers lose +91, all others stay", () {
    expect(dialForm(toE164('1800 11 2211')!), '1800112211');
    expect(dialForm('+9118001234567'), '18001234567');
    expect(dialForm('+918601234567'), '+918601234567');
    expect(dialForm('+9118601234567'), '18601234567');
    for (final same in ['+919876543210', '+911140001800', '+18005550100', '1800 123 4567', '121']) {
      expect(dialForm(same), same);
    }
  });

  test('dialerFolder: the picked folder, else the first usual one that is there', () async {
    final root = await Directory.systemTemp.createTemp('storage');
    addTearDown(() => root.delete(recursive: true));
    String? found([String? picked]) =>
        AndroidPlatformApi.dialerFolder(picked == null ? null : '${root.path}/$picked', root: root.path);
    expect(found(), isNull);
    await Directory('${root.path}/Recordings/Record/Call').create(recursive: true);
    expect(found(), 'Recordings/Record/Call');
    await Directory('${root.path}/My calls').create();
    expect(found('My calls'), 'My calls');
    expect(found('Gone'), 'Recordings/Record/Call', reason: 'the picked folder was deleted');
    expect(AndroidPlatformApi.dialerFolder(root.path, root: root.path), 'Recordings/Record/Call');
    await Directory('${root.path}/Recordings/Call').create();
    expect(found(), 'Recordings/Call');
  });

  test('treeUriToPath', () {
    final u = Uri.parse('content://com.android.externalstorage.documents/tree/primary%3ARecordings%2FCall');
    expect(AndroidPlatformApi.treeUriToPath(u), '/storage/emulated/0/Recordings/Call');
    expect(AndroidPlatformApi.treeUriToPath(Uri.parse('content://com.android.externalstorage.documents/tree/1234-ABCD%3AMusic')), isNull);
  });

  test('whatsAppUri keeps line breaks and rupee symbols percent-encoded', () {
    const text = 'As discussed:\r\nItem: floor tiles\nRate: ₹68 per sq ft\nPayment: ₹10,000 advance';
    final uri = AndroidPlatformApi.whatsAppUri(e164: '+91 98200 11111', text: text);
    expect(uri.scheme, 'https');
    expect(uri.host, 'wa.me');
    expect(uri.path, '/919820011111');
    expect(uri.toString(), contains('%0A'));
    expect(uri.toString(), isNot(contains('%0D')));
    expect(
      uri.queryParameters['text'],
      'As discussed:\nItem: floor tiles\nRate: ₹68 per sq ft\nPayment: ₹10,000 advance',
    );
  });

  group('Guard phone edges', () {
    late StreamController<CallEvent> screening;
    late StreamController<PhoneState> phone;
    late CallDetector detector;
    late List<CallEvent> got;
    late PhoneStateStatus aggregate;
    late FakeClock clock;
    Future<void> flush() => Future<void>.delayed(Duration.zero);

    setUp(() {
      aggregate = PhoneStateStatus.CALL_ENDED;
      screening = StreamController<CallEvent>();
      phone = StreamController<PhoneState>.broadcast(onListen: () {
        phone.add(FakePhoneState(aggregate));
      });
      clock = FakeClock();
      detector = CallDetector(screening: screening.stream, phoneState: phone.stream, clock: clock);
      got = [];
      detector.events.listen(got.add);
    });

    tearDown(() async {
      await detector.stop();
      await screening.close();
      await phone.close();
    });

    test('startup reports an existing call, then forwards aggregate IDLE without a new detection', () async {
      aggregate = PhoneStateStatus.CALL_STARTED;
      expect((await detector.start())?.offHook, isTrue);
      aggregate = PhoneStateStatus.CALL_ENDED;
      phone.add(FakePhoneState(PhoneStateStatus.CALL_ENDED));
      await flush();
      expect(got.single.kind, CallEventKind.hungUp);
    });

    test('screening and numberless ringing reach the brain, duration updates do not repeat OFFHOOK', () async {
      expect((await detector.start())?.active, isFalse);
      screening.add(CallEvent.detected(e164: '+919876543210', direction: CallDirection.incoming, tsMs: clock.nowMs()));
      await flush();
      phone.add(FakePhoneState(PhoneStateStatus.CALL_INCOMING));
      phone.add(FakePhoneState(PhoneStateStatus.CALL_STARTED));
      phone.add(FakePhoneState(PhoneStateStatus.CALL_STARTED));
      await flush();
      expect(got.map((e) => e.kind), [CallEventKind.detected, CallEventKind.detected, CallEventKind.offHook]);
      expect(got.first.source, CallEventSource.screening);
      expect(got[1].e164, isNull);
      clock.advance(const Duration(seconds: 2));
      phone.add(FakePhoneState(PhoneStateStatus.CALL_INCOMING, '9876543211'));
      await flush();
      expect(got.last.e164, '+919876543211');
      aggregate = PhoneStateStatus.CALL_STARTED;
      phone.add(FakePhoneState(PhoneStateStatus.CALL_ENDED));
      await flush();
      expect(got.where((e) => e.kind == CallEventKind.hungUp), isEmpty);
      aggregate = PhoneStateStatus.CALL_ENDED;
      phone.add(FakePhoneState(PhoneStateStatus.CALL_ENDED));
      await flush();
      expect(got.last.kind, CallEventKind.hungUp);
    });

    test('outgoing fallback identifies before OFFHOOK without screening', () async {
      await detector.start();
      phone.add(FakePhoneState(PhoneStateStatus.CALL_OUTGOING, '09876543210'));
      await flush();
      expect(got.map((e) => e.kind), [CallEventKind.detected, CallEventKind.offHook]);
      expect(got.first.e164, '+919876543210');
      expect(got.first.direction, CallDirection.outgoing);
    });
  });
}
