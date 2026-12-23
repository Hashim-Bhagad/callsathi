/// The app's own fonts, for tests that look at sizes or pixels. Without
/// them the test runner draws every letter as a wide square.
library;

import 'dart:io';

import 'package:flutter/services.dart';

/// pubspec.yaml `flutter: fonts:` families and their files.
const appFonts = {
  'Geist': 'assets/fonts/Geist-Variable.ttf',
  'GeistMono': 'assets/fonts/GeistMono-Variable.ttf',
  'GeistPixelSquare': 'assets/fonts/GeistPixel-Square.ttf',
  'GeistPixelGrid': 'assets/fonts/GeistPixel-Grid.ttf',
};

Future<void> loadAppFonts() async {
  for (final MapEntry(key: family, value: asset) in appFonts.entries) {
    await (FontLoader(family)..addFont(rootBundle.load(asset))).load();
  }
  // Icons come from the Flutter SDK's copy of the Material Icons font.
  final root = Platform.environment['FLUTTER_ROOT'];
  final icons = File('$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf');
  if (root == null || !icons.existsSync()) {
    throw StateError('Set FLUTTER_ROOT: without the icon font every icon is drawn as an empty box.');
  }
  final bytes = icons.readAsBytesSync();
  await (FontLoader('MaterialIcons')..addFont(Future.value(ByteData.sublistView(bytes)))).load();
}
