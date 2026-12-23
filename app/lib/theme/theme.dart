import 'package:callsathi_core/callsathi_core.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// Trust level colours (BRAND.md "Flutter mapping"). Always shown with an icon
/// and words, never colour alone.
@immutable
class TrustColors extends ThemeExtension<TrustColors> {
  const TrustColors({required this.looksReal, required this.beCareful, required this.likelyScam, required this.neutral});

  static const signal =
      TrustColors(looksReal: Palette.mint400, beCareful: Palette.yellow400, likelyScam: Palette.red500, neutral: Palette.grey500);

  final Color looksReal;
  final Color beCareful;
  final Color likelyScam;

  /// Checking / Not checked.
  final Color neutral;

  Color forLevel(TrustLevel level) => switch (level) {
        TrustLevel.looksReal => looksReal,
        TrustLevel.beCareful => beCareful,
        TrustLevel.likelyScam => likelyScam,
        TrustLevel.checking || TrustLevel.notChecked => neutral,
      };

  static TrustColors of(BuildContext context) => Theme.of(context).extension<TrustColors>() ?? signal;

  @override
  TrustColors copyWith({Color? looksReal, Color? beCareful, Color? likelyScam, Color? neutral}) => TrustColors(
        looksReal: looksReal ?? this.looksReal,
        beCareful: beCareful ?? this.beCareful,
        likelyScam: likelyScam ?? this.likelyScam,
        neutral: neutral ?? this.neutral,
      );

  @override
  TrustColors lerp(TrustColors? other, double t) {
    if (other == null) return this;
    return TrustColors(
      looksReal: Color.lerp(looksReal, other.looksReal, t)!,
      beCareful: Color.lerp(beCareful, other.beCareful, t)!,
      likelyScam: Color.lerp(likelyScam, other.likelyScam, t)!,
      neutral: Color.lerp(neutral, other.neutral, t)!,
    );
  }
}

/// The brand's non-Material text roles: data (mono), labels, readouts and the
/// onboarding hero.
@immutable
class CsType extends ThemeExtension<CsType> {
  const CsType({required this.label, required this.mono, required this.readout, required this.hero});

  static final signal = CsType(
    label: const TextStyle(
      fontFamily: Fonts.mono,
      fontSize: 11,
      height: 1.3,
      letterSpacing: 0.88,
      color: Palette.grey500,
      fontFeatures: Fonts.numericFeatures,
    ),
    mono: const TextStyle(
      fontFamily: Fonts.mono,
      fontSize: 13,
      height: 1.4,
      color: Palette.paper,
      fontFeatures: Fonts.numericFeatures,
    ),
    readout: const TextStyle(
      fontFamily: Fonts.pixel,
      fontSize: 40,
      height: 1.0,
      color: Palette.paper,
      fontFeatures: Fonts.numericFeatures,
    ),
    hero: const TextStyle(
      fontFamily: Fonts.pixelGrid,
      fontSize: 44,
      height: 1.05,
      color: Palette.paper,
    ),
  );

  /// Geist Mono 11, 0.08em tracking, uppercase (apply with [Eyebrow]), grey-500.
  final TextStyle label;

  /// Numbers, phone numbers, timestamps, amounts.
  final TextStyle mono;

  /// Geist Pixel Square: liveness digits, meter readouts.
  final TextStyle readout;

  /// Geist Pixel Grid: the onboarding hero only.
  final TextStyle hero;

  static CsType of(BuildContext context) => Theme.of(context).extension<CsType>() ?? signal;

  @override
  CsType copyWith({TextStyle? label, TextStyle? mono, TextStyle? readout, TextStyle? hero}) => CsType(
        label: label ?? this.label,
        mono: mono ?? this.mono,
        readout: readout ?? this.readout,
        hero: hero ?? this.hero,
      );

  @override
  CsType lerp(CsType? other, double t) => t < 0.5 || other == null ? this : other;
}

TextStyle _geist(double size, FontWeight weight, {double? height, double letterSpacing = 0, Color color = Palette.paper}) =>
    TextStyle(
      fontFamily: Fonts.text,
      fontSize: size,
      fontWeight: weight,
      fontVariations: [FontVariation.weight(weight.value.toDouble())],
      height: height,
      letterSpacing: letterSpacing,
      color: color,
      fontFeatures: Fonts.features,
    );

/// Builds the one theme. Dark only.
ThemeData buildCallSathiTheme() {
  const scheme = ColorScheme.dark(
    surface: Palette.ink1,
    onSurface: Palette.paper,
    onSurfaceVariant: Palette.grey500,
    primary: Palette.amber500,
    onPrimary: Palette.amberInk,
    primaryContainer: Palette.ink3,
    onPrimaryContainer: Palette.amber500,
    secondary: Palette.paper,
    onSecondary: Palette.ink0,
    secondaryContainer: Palette.ink4,
    onSecondaryContainer: Palette.paper,
    tertiary: Palette.paper,
    onTertiary: Palette.ink0,
    error: Palette.red500,
    onError: Palette.ink0,
    outline: Palette.hairline,
    outlineVariant: Palette.separator,
    surfaceContainerLowest: Palette.ink0,
    surfaceContainerLow: Palette.ink1,
    surfaceContainer: Palette.ink1,
    surfaceContainerHigh: Palette.ink2,
    surfaceContainerHighest: Palette.ink3,
    surfaceTint: Colors.transparent,
    inverseSurface: Palette.paper,
    onInverseSurface: Palette.ink0,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  final textTheme = TextTheme(
    displayLarge: _geist(48, FontWeight.w600, height: 1.05, letterSpacing: -1),
    displayMedium: _geist(36, FontWeight.w600, height: 1.1, letterSpacing: -0.6),
    displaySmall: _geist(30, FontWeight.w600, height: 1.15, letterSpacing: -0.4),
    headlineLarge: _geist(28, FontWeight.w600, height: 1.2, letterSpacing: -0.3),
    headlineMedium: _geist(24, FontWeight.w600, height: 1.2, letterSpacing: -0.2),
    headlineSmall: _geist(20, FontWeight.w600, height: 1.25),
    titleLarge: _geist(18, FontWeight.w600, height: 1.3),
    titleMedium: _geist(16, FontWeight.w500, height: 1.35),
    titleSmall: _geist(14, FontWeight.w500, height: 1.35),
    bodyLarge: _geist(16, FontWeight.w400, height: 1.45),
    bodyMedium: _geist(14, FontWeight.w400, height: 1.45),
    bodySmall: _geist(12.5, FontWeight.w400, height: 1.4, color: Palette.grey500),
    labelLarge: _geist(14, FontWeight.w600, height: 1.2),
    labelMedium: _geist(12.5, FontWeight.w500, height: 1.2),
    labelSmall: _geist(11, FontWeight.w500, height: 1.2, color: Palette.grey500),
  );

  final radius = BorderRadius.circular(Shape.radius);
  const hairline = BorderSide(color: Palette.hairline, width: Shape.hairlineWidth);
  final rounded = RoundedRectangleBorder(borderRadius: radius);

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    scaffoldBackgroundColor: Palette.ink0,
    canvasColor: Palette.ink0,
    fontFamily: Fonts.text,
    textTheme: textTheme,
    // No ripple; a held row or card shows the pressed colour instead, so
    // every tap still answers (rows never scale, BRAND "Touch").
    splashFactory: NoSplash.splashFactory,
    highlightColor: Palette.pressed,
    hoverColor: Colors.white.withValues(alpha: 0.04),
    focusColor: Palette.amber500.withValues(alpha: 0.16),
    materialTapTargetSize: MaterialTapTargetSize.padded,
    // Android's own back gesture shows the page underneath while it is held.
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {TargetPlatform.android: PredictiveBackPageTransitionsBuilder()},
    ),
    extensions: [TrustColors.signal, CsType.signal],
    appBarTheme: AppBarTheme(
      backgroundColor: Palette.ink0,
      surfaceTintColor: Colors.transparent,
      foregroundColor: Palette.paper,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      // The title sits by the back arrow, not a column away from it.
      // Tab screens, with no arrow, set their own page padding.
      titleSpacing: 0,
      titleTextStyle: textTheme.headlineSmall,
    ),
    cardTheme: CardThemeData(
      color: Palette.ink1,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: radius, side: hairline),
    ),
    dividerTheme: const DividerThemeData(color: Palette.separator, thickness: 1, space: 1),
    listTileTheme: ListTileThemeData(
      iconColor: Palette.grey500,
      // No textColor: it would paint the quiet second line white as well.
      titleTextStyle: textTheme.titleSmall,
      subtitleTextStyle: textTheme.bodySmall,
      shape: rounded,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: Palette.amber500,
        foregroundColor: Palette.amberInk,
        disabledBackgroundColor: Palette.ink3,
        disabledForegroundColor: Palette.grey500,
        minimumSize: const Size(64, Shape.minTouch),
        padding: const EdgeInsets.symmetric(horizontal: Space.xl),
        shape: rounded,
        textStyle: textTheme.labelLarge,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        // Filled, not only outlined: a secondary action reads as something
        // to press, on the page and inside a card.
        backgroundColor: Palette.ink2,
        foregroundColor: Palette.paper,
        disabledForegroundColor: Palette.grey500,
        side: const BorderSide(color: Palette.hairline),
        minimumSize: const Size(64, Shape.minTouch),
        padding: const EdgeInsets.symmetric(horizontal: Space.lg),
        shape: rounded,
        textStyle: textTheme.labelLarge,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: Palette.amber500,
        disabledForegroundColor: Palette.grey500,
        minimumSize: const Size(48, Shape.minTouch),
        shape: rounded,
        textStyle: textTheme.labelLarge,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: Palette.paper,
        disabledForegroundColor: Palette.grey700,
        minimumSize: const Size.square(Shape.minTouch),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Palette.ink2,
      hintStyle: textTheme.bodyMedium?.copyWith(color: Palette.grey500),
      labelStyle: textTheme.bodyMedium?.copyWith(color: Palette.grey500),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: Palette.line)),
      enabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: Palette.line)),
      focusedBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: Palette.amber500, width: 1.5)),
      disabledBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: Palette.separator)),
      errorBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: Palette.red500)),
      focusedErrorBorder: OutlineInputBorder(borderRadius: radius, borderSide: const BorderSide(color: Palette.red500, width: 1.5)),
      floatingLabelStyle: WidgetStateTextStyle.resolveWith((s) => textTheme.bodyMedium!.copyWith(
            color: s.contains(WidgetState.error)
                ? Palette.red500
                : s.contains(WidgetState.focused)
                    ? Palette.amber500
                    : Palette.grey500,
          )),
      helperStyle: textTheme.bodySmall,
      errorStyle: textTheme.bodySmall?.copyWith(color: Palette.red500),
      suffixIconColor: Palette.grey500,
      prefixIconColor: Palette.grey500,
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      textStyle: textTheme.bodyLarge,
      menuStyle: MenuStyle(
        backgroundColor: const WidgetStatePropertyAll(Palette.ink2),
        surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
        side: const WidgetStatePropertyAll(hairline),
        shape: WidgetStatePropertyAll(rounded),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Palette.ink2,
      selectedColor: Palette.ink4,
      side: hairline,
      shape: rounded,
      labelStyle: textTheme.labelMedium,
      checkmarkColor: Palette.amber500,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.ink4 : Palette.ink1),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.paper : Palette.grey500),
        side: const WidgetStatePropertyAll(hairline),
        shape: WidgetStatePropertyAll(rounded),
        textStyle: WidgetStatePropertyAll(textTheme.labelMedium),
        // Standard density keeps the 48 dp touch area (compact gave 40 dp).
        visualDensity: VisualDensity.standard,
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Palette.glassFill,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      height: 68,
      indicatorColor: Palette.ink4,
      indicatorShape: rounded,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => textTheme.labelMedium!.copyWith(color: s.contains(WidgetState.selected) ? Palette.paper : Palette.grey500),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(color: s.contains(WidgetState.selected) ? Palette.amber500 : Palette.grey500),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.amberInk : Palette.grey500),
      // On/off is shown by shape too, never colour alone.
      thumbIcon: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected)
          ? const Icon(Icons.check, size: 16, color: Palette.amber500)
          : const Icon(Icons.close, size: 16, color: Palette.ink3)),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.amber500 : Palette.ink3),
      trackOutlineColor: const WidgetStatePropertyAll(Palette.hairline),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.amber500 : Colors.transparent),
      checkColor: const WidgetStatePropertyAll(Palette.amberInk),
      side: const BorderSide(color: Palette.grey500, width: 1.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Palette.amber500 : Palette.grey500),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: Palette.amber500,
      inactiveTrackColor: Palette.ink4,
      thumbColor: Palette.amber500,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Palette.amber500,
      linearTrackColor: Palette.ink3,
      circularTrackColor: Colors.transparent,
      linearMinHeight: 3,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Palette.ink1,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      dragHandleColor: Palette.grey700,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(Shape.radius * 1.6)),
        side: hairline,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Palette.ink2,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: radius, side: hairline),
      titleTextStyle: textTheme.titleLarge,
      contentTextStyle: textTheme.bodyMedium,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Palette.ink3,
      contentTextStyle: textTheme.bodyMedium,
      actionTextColor: Palette.amber500,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: radius, side: hairline),
    ),
    badgeTheme: const BadgeThemeData(backgroundColor: Palette.amber500, textColor: Palette.amberInk),
    expansionTileTheme: const ExpansionTileThemeData(
      iconColor: Palette.grey500,
      collapsedIconColor: Palette.grey500,
      shape: Border(),
      collapsedShape: Border(),
    ),
    searchBarTheme: SearchBarThemeData(
      backgroundColor: const WidgetStatePropertyAll(Palette.ink2),
      surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
      elevation: const WidgetStatePropertyAll(0),
      constraints: const BoxConstraints(minHeight: Shape.minTouch, maxWidth: 800),
      side: const WidgetStatePropertyAll(BorderSide(color: Palette.line)),
      shape: WidgetStatePropertyAll(rounded),
      hintStyle: WidgetStatePropertyAll(textTheme.bodyMedium?.copyWith(color: Palette.grey500)),
      textStyle: WidgetStatePropertyAll(textTheme.bodyLarge),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: Palette.ink3, borderRadius: radius, border: Border.all(color: Palette.hairline)),
      textStyle: textTheme.bodySmall?.copyWith(color: Palette.paper),
    ),
  );
}
