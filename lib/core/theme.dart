import 'package:material_ui/material_ui.dart';

const podavioRed = Color(0xFFED2939);
const podavioGreen = Color(0xFF2E895D);

/// Gris sans teinte : le thème reste neutre tant que le fond d’écran
/// ne fournit pas ses propres couleurs.
const _neutralSeed = Color(0xFF6E6E6E);

ThemeData buildLightTheme() {
  return _theme(_neutralScheme(Brightness.light));
}

ThemeData buildDarkTheme({bool pureBlack = false}) {
  return themeFromScheme(_neutralScheme(Brightness.dark), pureBlack: pureBlack);
}

ColorScheme _neutralScheme(Brightness brightness) {
  return ColorScheme.fromSeed(
    seedColor: _neutralSeed,
    brightness: brightness,
    dynamicSchemeVariant: DynamicSchemeVariant.neutral,
  );
}

ThemeData themeFromScheme(ColorScheme scheme, {bool pureBlack = false}) {
  final resolved = pureBlack && scheme.brightness == Brightness.dark
      ? _pureBlack(scheme)
      : scheme;
  return _theme(resolved);
}

/// Contour léger des éléments flottants, seulement en noir pur
/// (sinon ils se fondent dans le fond).
BorderSide pureBlackOutline(ColorScheme scheme) {
  final pureBlack =
      scheme.brightness == Brightness.dark &&
      scheme.surfaceContainer == Colors.black;
  if (!pureBlack) return BorderSide.none;
  return BorderSide(color: Colors.white.withValues(alpha: 0.16));
}

ColorScheme _pureBlack(ColorScheme scheme) {
  return scheme.copyWith(
    surface: Colors.black,
    surfaceDim: Colors.black,
    surfaceBright: const Color(0xFF1A1A1A),
    surfaceContainerLowest: Colors.black,
    surfaceContainerLow: Colors.black,
    surfaceContainer: Colors.black,
    surfaceContainerHigh: const Color(0xFF141414),
    surfaceContainerHighest: const Color(0xFF1C1C1C),
  );
}

ThemeData _theme(ColorScheme scheme) {
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    canvasColor: scheme.surface,
    useMaterial3: true,
    appBarTheme: AppBarTheme(
      centerTitle: false,
      backgroundColor: scheme.surface,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      indicatorColor: scheme.primaryContainer,
      labelTextStyle: WidgetStateProperty.all(
        const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
      ),
    ),
    cardTheme: CardThemeData(
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}
