import 'package:callsathi/theme/theme.dart';
import 'package:callsathi/theme/tokens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final theme = buildCallSathiTheme();
  final s = theme.colorScheme;

  test('dark only, ColorScheme.dark mapped exactly as BRAND.md', () {
    expect(theme.brightness, Brightness.dark);
    expect(theme.scaffoldBackgroundColor, const Color(0xFF050505));
    expect(s.surface, const Color(0xFF111111));
    expect(s.onSurface, const Color(0xFFEDEDED));
    expect(s.primary, const Color(0xFFFFB224));
    expect(s.onPrimary, const Color(0xFF2A2108));
    expect(s.error, const Color(0xFFFF4D4D));
    expect(s.outline, Colors.white.withAlpha(0x17));
    expect((s.outline.a * 100).round(), 9);
  });

  test('TrustColors extension: mint, yellow, red; amber is not a Trust colour', () {
    final tc = theme.extension<TrustColors>()!;
    expect(tc.looksReal, const Color(0xFF7FD1B9));
    expect(tc.beCareful, const Color(0xFFF5E663));
    expect(tc.likelyScam, const Color(0xFFFF4D4D));
    for (final c in [tc.looksReal, tc.beCareful, tc.likelyScam, tc.neutral]) {
      expect(c, isNot(Palette.amber500));
    }
  });

  test('type: Geist with ss01 and cv11; mono tabular; label style', () {
    final body = theme.textTheme.bodyMedium!;
    expect(body.fontFamily, 'Geist');
    expect(body.fontFeatures, containsAll(const [FontFeature.enable('ss01'), FontFeature.enable('cv11')]));
    final type = theme.extension<CsType>()!;
    expect(type.mono.fontFamily, 'GeistMono');
    expect(type.mono.fontFeatures, contains(const FontFeature.tabularFigures()));
    expect(type.readout.fontFamily, 'GeistPixelSquare');
    expect(type.hero.fontFamily, 'GeistPixelGrid');
    expect(type.label.fontFamily, 'GeistMono');
    expect(type.label.fontSize, 11);
    expect(type.label.letterSpacing, 0.88);
    expect(type.label.color, Palette.grey500);
  });

  test('shape: radius 10, 1 px hairlines at white 9%, pressed scale 0.97', () {
    final card = theme.cardTheme.shape! as RoundedRectangleBorder;
    expect(card.borderRadius, BorderRadius.circular(10));
    expect(card.side.width, 1);
    expect(card.side.color, Palette.hairline);
    expect((Palette.hairline.a * 100).round(), 9);
    expect(Shape.pressedScale, 0.97);
  });

  test('filled buttons are the amber action', () {
    final bg = theme.filledButtonTheme.style!.backgroundColor!.resolve({});
    expect(bg, Palette.amber500);
  });

  test('touch targets: buttons are at least 48 dp tall', () {
    for (final style in [
      theme.filledButtonTheme.style!,
      theme.outlinedButtonTheme.style!,
      theme.textButtonTheme.style!,
      theme.iconButtonTheme.style!,
    ]) {
      expect(style.minimumSize!.resolve({})!.height, greaterThanOrEqualTo(Shape.minTouch));
    }
    expect(Shape.minTouch, 48);
  });

  test('switches show on and off by shape, not colour alone', () {
    expect(theme.switchTheme.thumbIcon?.resolve({WidgetState.selected}), isNotNull);
    expect(theme.switchTheme.thumbIcon?.resolve({}), isNotNull);
  });
}
