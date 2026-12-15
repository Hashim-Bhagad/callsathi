import 'dart:io';
import 'dart:typed_data';

import 'package:callsathi/platform/audio_vault.dart';
import 'package:callsathi/platform/locked_audio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers.dart';

/// In-memory list; the file side is covered in audio_vault_test.dart.
class _Locked extends LockedAudio {
  _Locked(SharedPreferences prefs, this.files)
    : super(prefs, AudioVault(key: () async => Uint8List(32), directory: () async => Directory.systemTemp));
  final List<String> files;
  int deletes = 0;

  @override
  Future<List<String>> pending() async => List.of(files);

  @override
  Future<int> deleteAll() async {
    deletes++;
    final n = files.length;
    files.clear();
    return n;
  }
}

Future<void> openSettings(WidgetTester tester, Finder target) async {
  await tester.tap(find.byTooltip('Settings').first);
  await tester.pumpAndSettle();
  await dragUntilFound(tester, target, find.byType(Scrollable).first);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('no tile when nothing is locked', (tester) async {
    await pumpApp(tester);
    await tester.tap(find.byTooltip('Settings').first);
    await tester.pumpAndSettle();
    await dragUntilFound(tester, find.text('Audio is deleted after 30 days'), find.byType(Scrollable).first);
    expect(find.byKey(const Key('lockedAudio')), findsNothing);
  });

  testWidgets('locked recordings show a count, and Delete asks first, then clears them', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final locked = _Locked(await SharedPreferences.getInstance(), ['/a/csa1_call_1.m4a', '/a/csa1_call_2.m4a']);
    await pumpApp(tester, overrides: [lockedAudioProvider.overrideWithValue(locked)]);
    final tile = find.byKey(const Key('lockedAudio'));
    await openSettings(tester, tile);
    expect(tile, findsOneWidget);
    expect(find.text('2 recordings are locked'), findsOneWidget);
    expect(find.text('This phone lost the key that opens them, so they cannot be played.'), findsOneWidget);
    expectNoFakeWord(tester);

    await tester.scrollUntilVisible(
      find.byKey(const Key('deleteLockedAudio')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('deleteLockedAudio')));
    await tester.pumpAndSettle();
    expect(find.text('Delete 2 locked recordings?'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(locked.deletes, 0);
    expect(tile, findsOneWidget);

    await tester.tap(find.byKey(const Key('deleteLockedAudio')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('confirmDeleteLockedAudio')));
    await tester.pumpAndSettle();
    expect(locked.deletes, 1);
    expect(find.text('Deleted 2 locked recordings'), findsOneWidget);
    expect(tile, findsNothing);
  });
}
