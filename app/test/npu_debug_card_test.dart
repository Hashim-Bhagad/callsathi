import 'package:callsathi/features/debug/debug_screen.dart';
import 'package:callsathi/platform/adapters/npu_voiceguard_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

class _Prefs implements SharedPreferencesAsync {
  final values = <String, Object>{};
  @override
  Future<bool?> getBool(String key) async => values[key] as bool?;
  @override
  Future<void> setBool(String key, bool value) async => values[key] = value;
  @override
  Future<String?> getString(String key) async => values[key] as String?;
  @override
  Future<void> setString(String key, String value) async => values[key] = value;
  @override
  Future<void> remove(String key) async => values.remove(key);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const _build = 'vivo/iqoo16/fp:17|42';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(NpuChannel.name);
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'probe') return null;
      return {
        'sdkInt': 36,
        'socManufacturer': 'QTI',
        'socModel': 'SM8975',
        'providers': ['QNN', 'CPU'],
        'buildKey': _build,
      };
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('Debug shows the remembered NPU failure and can clear it', (tester) async {
    final settings = NpuSettings(prefs: _Prefs());
    await settings.rememberFailure(NpuSettings.keyFor(_build), 'ort: Failed to create context from binary. 5000');
    var changed = 0;
    await tester.pumpWidget(themed(NpuDebugCard(settings: settings, onChanged: () => changed++)));
    await tester.pumpAndSettle();

    expect(find.text('This phone can run it (SM8975).'), findsOneWidget);
    expect(find.text('The NPU failed on this phone, so VoiceGuard uses the CPU:'), findsOneWidget);
    expect(find.textContaining('5000'), findsOneWidget);

    await tester.tap(find.byKey(const Key('npuTryAgain')));
    await tester.pumpAndSettle();
    expect(await settings.stored(), isNull);
    expect(changed, 1, reason: 'the Guard is told');
    expect(find.byKey(const Key('npuTryAgain')), findsNothing);
    expectNoFakeWord(tester);
  });

  testWidgets('a failure from an earlier build says this build tries again', (tester) async {
    final settings = NpuSettings(prefs: _Prefs());
    await settings.rememberFailure(NpuSettings.keyFor('older/build|41'), 'ort: 5000');
    await tester.pumpWidget(themed(NpuDebugCard(settings: settings, onChanged: () {})));
    await tester.pumpAndSettle();
    expect(find.textContaining('earlier app or system build'), findsOneWidget);
  });

  testWidgets('Debug says when a switch takes effect', (tester) async {
    await tester.pumpWidget(
      themed(
        NpuDebugCard(
          settings: NpuSettings(prefs: _Prefs()),
          onChanged: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Changes apply from the next model load. The model stays loaded for 30 s after a call.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('npuFailureTitle')), findsNothing);
  });

  // Recheck L9.
  testWidgets('with no build from the probe, the failure is not called an earlier build', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async => {'ok': false, 'code': 'host', 'error': 'x'});
    final settings = NpuSettings(prefs: _Prefs());
    await settings.rememberFailure(NpuSettings.keyFor(_build), 'ort: 5000');
    await tester.pumpWidget(themed(NpuDebugCard(settings: settings, onChanged: () {})));
    await tester.pumpAndSettle();
    expect(find.text('The NPU failed on this phone before:'), findsOneWidget);
    expect(find.textContaining('earlier app or system build'), findsNothing);
  });
}
