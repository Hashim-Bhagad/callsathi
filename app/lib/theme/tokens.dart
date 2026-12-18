/// BRAND.md "Signal" tokens. The OKLCH values in BRAND.md are the source of
/// truth; these are their hex conversions.
library;

import 'dart:ui';

abstract final class Palette {
  static const ink0 = Color(0xFF050505);
  static const ink1 = Color(0xFF111111);
  static const ink2 = Color(0xFF1A1A1A);
  static const ink3 = Color(0xFF222222);
  static const ink4 = Color(0xFF2B2B2B);

  /// A held row or card: the pressed highlight (Android shows a highlight on
  /// rows; only buttons shrink, see [Shape.pressedScale]).
  static const pressed = ink3;
  static const line = Color(0xFF262626);
  static const paper = Color(0xFFEDEDED);
  static const grey500 = Color(0xFF8F8F8F);

  /// Decorative only, never text.
  static const grey700 = Color(0xFF5E5E5E);

  /// The accent: main action, focus, links, live meters. Never a warning.
  static const amber500 = Color(0xFFFFB224);

  /// The hot top of a meter only.
  static const amber600 = Color(0xFFFF7A1A);
  static const amberInk = Color(0xFF2A2108);

  static const red500 = Color(0xFFFF4D4D);
  static const yellow400 = Color(0xFFF5E663);
  static const mint400 = Color(0xFF7FD1B9);

  /// Borders: white at 9%.
  static const hairline = Color(0x17FFFFFF);

  /// Separators: white at 7%.
  static const separator = Color(0x12FFFFFF);

  /// Glass edge (10%) and top highlight (9%).
  static const glassEdge = Color(0x1AFFFFFF);
  static const glassHighlight = Color(0x17FFFFFF);

  /// Glass fill: white at 4.5%.
  static const glassFill = Color(0x0BFFFFFF);
}

abstract final class Shape {
  /// Cards and fields (BRAND: 10px).
  static const radius = 10.0;

  /// Tags, badges and other small controls inside a card.
  static const radiusSmall = 6.0;

  /// The floating overlay card: its own surface, so not nested-concentric.
  static const radiusOverlay = 16.0;
  static const hairlineWidth = 1.0;
  static const pressedScale = 0.97;

  /// Android minimum touch target (48 dp).
  static const minTouch = 48.0;
}

/// The spacing scale (4 dp base). Use these instead of ad hoc numbers.
abstract final class Space {
  static const xxs = 2.0;
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 20.0;
  static const xxl = 24.0;
  static const xxxl = 32.0;

  /// Horizontal page gutter on phone screens.
  static const gutter = 20.0;
}

/// Motion durations. Animate only transform, opacity, clip-path and filter.
abstract final class Motion {
  static const press = Duration(milliseconds: 90);
  static const quick = Duration(milliseconds: 160);
  static const step = Duration(milliseconds: 220);
}

abstract final class Fonts {
  static const text = 'Geist';
  static const mono = 'GeistMono';
  static const pixel = 'GeistPixelSquare';
  static const pixelGrid = 'GeistPixelGrid';

  static const features = [FontFeature.enable('ss01'), FontFeature.enable('cv11')];
  static const numericFeatures = [FontFeature.enable('ss01'), FontFeature.enable('cv11'), FontFeature.tabularFigures()];
}
