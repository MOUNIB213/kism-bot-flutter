// 3AM3 — «3AM3 Aqua» design system (v3.1).
//
// Palette: LIGHT = pure white ground + deep aqua primary
// / bright aqua secondary; DARK = pure black ground
// + bright aqua primary. Replaces the v3.0
// «3AM3 Classroom» palette entirely — no crimson, no
// alabaster, no teal remains anywhere in the app.
// Fonts: Almarai (headings/labels), Tajawal (body), JetBrains Mono
// (grades /20, counts, Chat IDs — Latin numerals always).
// Shapes: cards radius 12, buttons/fields radius 8, chips full pill.
// Motion: 120ms state changes, 220ms surface transitions
// (cubic-bezier(0.2, 0, 0, 1)); entrances ~350ms with the
// surface curve; stagger 60–80ms. Page margin 16px, 8px rhythm.
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Design tokens for 3AM3 Aqua. Light + dark token sets are the
/// single source of truth — components read them via the
/// [ColorScheme], never as raw hex.
abstract final class AppTokens {
  // --- Light palette: white ground + aqua ---
  static const Color primary = Color(0xFF0077B6);
  static const Color primaryContainer = Color(0xFF00A6C8);
  static const Color secondary = Color(0xFF00B4D8);
  static const Color secondaryContainer = Color(0xFF48CAE4);
  static const Color tertiary = Color(0xFF023E8A);
  static const Color background = Color(0xFFFFFFFF);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color surfaceLowest = Color(0xFFFFFFFF);
  static const Color surfaceLow = Color(0xFFF2FAFD);
  static const Color surfaceContainer = Color(0xFFE8F5FA);
  static const Color surfaceHigh = Color(0xFFDDF0F8);
  static const Color surfaceHighest = Color(0xFFDDF0F8);
  static const Color onSurface = Color(0xFF062A38);
  static const Color surfaceVariant = Color(0xFFE3F3FA);
  static const Color onSurfaceVariant = Color(0xFF3D6474);
  static const Color outline = Color(0xFF7A9BA8);
  static const Color outlineVariant = Color(0xFFCBE6F0);
  static const Color error = Color(0xFFBA1A1A);
  static const Color success = Color(0xFF00A6C8);
  static const Color warning = Color(0xFFB7791F);

  // --- Dark palette: black ground + aqua ---
  static const Color darkPrimary = Color(0xFF00B4D8);
  static const Color darkPrimaryContainer = Color(0xFF0077B6);
  static const Color darkSecondary = Color(0xFF48CAE4);
  static const Color darkSecondaryContainer = Color(0xFF00A6C8);
  static const Color darkTertiary = Color(0xFF90E0EF);
  static const Color darkBackground = Color(0xFF000000);
  static const Color darkSurface = Color(0xFF0A0F12);
  static const Color darkSurfaceLowest = Color(0xFF000000);
  static const Color darkSurfaceLow = Color(0xFF10181D);
  static const Color darkSurfaceContainer = Color(0xFF152028);
  static const Color darkSurfaceHigh = Color(0xFF1B2830);
  static const Color darkSurfaceHighest = Color(0xFF22323C);
  static const Color darkOnSurface = Color(0xFFEAF7FB);
  static const Color darkSurfaceVariant = Color(0xFF152028);
  static const Color darkOnSurfaceVariant = Color(0xFFA8C9D6);
  static const Color darkOutline = Color(0xFF4E6B78);
  static const Color darkOutlineVariant = Color(0xFF24404D);
  static const Color darkError = Color(0xFFFFB4AB);
  static const Color darkSuccess = Color(0xFF48CAE4);
  static const Color darkWarning = Color(0xFFE8B25A);

  // --- Radii ---
  static const double radiusCard = 12;
  static const double radiusButton = 8;
  static const double radiusField = 8;
  static const double radiusChip = 999;
  static const double radiusSmall = 4;

  // --- Spacing (8px rhythm, 16px page margin) ---
  static const double pageMargin = 16;
  static const double gapXs = 4;
  static const double gapSm = 8;
  static const double gapMd = 12;
  static const double gapLg = 16;
  static const double gapXl = 24;
  static const double sectionGap = 32;

  // --- Motion ---
  static const Duration stateChange = Duration(milliseconds: 120);
  static const Duration surfaceEnter = Duration(milliseconds: 220);
  static const Duration surfaceExit = Duration(milliseconds: 150);
  static const Curve surfaceCurve = Cubic(0.2, 0, 0, 1);

  /// Entrance motion: fade + slight rise, ~350ms on the surface
  /// curve (see motion_widgets.dart). Stagger steps are 60–80ms.
  static const Duration entrance = Duration(milliseconds: 350);
  static const Duration staggerStep = Duration(milliseconds: 70);

  /// Soft ambient shadow for elevated cards / FAB. Aqua-tinted in
  /// light mode so the shadow reads as part of the palette, not grey.
  static List<BoxShadow> cardShadow(ColorScheme scheme) {
    if (scheme.brightness == Brightness.dark) {
      return [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.35),
          blurRadius: 12,
          offset: const Offset(0, 4),
        ),
      ];
    }
    return [
      BoxShadow(
        color: const Color(0xFF0077B6).withValues(alpha: 0.08),
        blurRadius: 12,
        offset: const Offset(0, 4),
      ),
    ];
  }

  /// Score color by ratio (same thresholds as before: >= .7 good, >= .5 ok).
  /// Good = aqua, ok = amber, low = error red.
  static Color scoreColor(double ratio, Brightness brightness) {
    if (ratio >= 0.7) {
      return brightness == Brightness.dark ? darkSuccess : success;
    }
    if (ratio >= 0.5) {
      return brightness == Brightness.dark ? darkWarning : warning;
    }
    return brightness == Brightness.dark ? darkError : error;
  }
}

abstract final class AppTheme {
  static TextTheme _textTheme(Color baseColor) {
    return TextTheme(
      displayLarge: GoogleFonts.almarai(
          fontSize: 36,
          fontWeight: FontWeight.w800,
          color: baseColor,
          height: 44 / 36),
      displayMedium: GoogleFonts.almarai(
          fontSize: 28,
          fontWeight: FontWeight.w800,
          color: baseColor,
          height: 36 / 28),
      displaySmall: GoogleFonts.almarai(
          fontSize: 28,
          fontWeight: FontWeight.w800,
          color: baseColor,
          height: 36 / 28),
      headlineLarge: GoogleFonts.almarai(
          fontSize: 24,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 32 / 24),
      headlineMedium: GoogleFonts.almarai(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 28 / 20),
      headlineSmall: GoogleFonts.almarai(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 28 / 20),
      titleLarge: GoogleFonts.almarai(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 24 / 16),
      titleMedium: GoogleFonts.almarai(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 24 / 16),
      titleSmall: GoogleFonts.almarai(
          fontSize: 16,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 24 / 16),
      bodyLarge: GoogleFonts.tajawal(
          fontSize: 16,
          fontWeight: FontWeight.w500,
          color: baseColor,
          height: 24 / 16),
      bodyMedium: GoogleFonts.tajawal(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: baseColor,
          height: 22 / 14),
      bodySmall: GoogleFonts.tajawal(
          fontSize: 14,
          fontWeight: FontWeight.w400,
          color: baseColor,
          height: 22 / 14),
      labelLarge: GoogleFonts.almarai(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 20 / 14),
      labelMedium: GoogleFonts.almarai(
          fontSize: 14,
          fontWeight: FontWeight.w700,
          color: baseColor,
          height: 20 / 14),
      labelSmall: GoogleFonts.tajawal(
          fontSize: 12,
          fontWeight: FontWeight.w500,
          color: baseColor,
          height: 16 / 12),
    );
  }

  /// Mono text style for grades (/20), counts and Chat IDs.
  /// Latin numerals always.
  static TextStyle monoMetric([Color? color]) => GoogleFonts.jetBrainsMono(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: color,
        height: 22 / 16,
      );

  static TextStyle monoSmall([Color? color]) => GoogleFonts.jetBrainsMono(
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: color,
        height: 16 / 12,
      );

  static ThemeData light() {
    const scheme = ColorScheme.light(
      primary: AppTokens.primary,
      onPrimary: Color(0xFFFFFFFF),
      primaryContainer: AppTokens.primaryContainer,
      onPrimaryContainer: Color(0xFF023E8A),
      secondary: AppTokens.secondary,
      onSecondary: Color(0xFF001318),
      secondaryContainer: AppTokens.secondaryContainer,
      onSecondaryContainer: Color(0xFF023E8A),
      tertiary: AppTokens.tertiary,
      onTertiary: Color(0xFFFFFFFF),
      tertiaryContainer: Color(0xFF90E0EF),
      onTertiaryContainer: Color(0xFF023E8A),
      error: AppTokens.error,
      onError: Color(0xFFFFFFFF),
      errorContainer: Color(0xFFFFDAD6),
      onErrorContainer: Color(0xFF93000A),
      surface: AppTokens.surface,
      onSurface: AppTokens.onSurface,
      surfaceDim: Color(0xFFDDF0F8),
      surfaceBright: Color(0xFFFFFFFF),
      surfaceContainerLowest: AppTokens.surfaceLowest,
      surfaceContainerLow: AppTokens.surfaceLow,
      surfaceContainer: AppTokens.surfaceContainer,
      surfaceContainerHigh: AppTokens.surfaceHigh,
      surfaceContainerHighest: AppTokens.surfaceHighest,
      onSurfaceVariant: AppTokens.onSurfaceVariant,
      surfaceVariant: AppTokens.surfaceVariant,
      outline: AppTokens.outline,
      outlineVariant: AppTokens.outlineVariant,
      inverseSurface: Color(0xFF062A38),
      onInverseSurface: Color(0xFFEAF7FB),
      inversePrimary: Color(0xFF00B4D8),
    );
    return _build(scheme, AppTokens.background);
  }

  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: AppTokens.darkPrimary,
      onPrimary: Color(0xFF001318),
      primaryContainer: AppTokens.darkPrimaryContainer,
      onPrimaryContainer: Color(0xFFEAF7FB),
      secondary: AppTokens.darkSecondary,
      onSecondary: Color(0xFF001318),
      secondaryContainer: AppTokens.darkSecondaryContainer,
      onSecondaryContainer: Color(0xFFEAF7FB),
      tertiary: AppTokens.darkTertiary,
      onTertiary: Color(0xFF001318),
      tertiaryContainer: Color(0xFF0077B6),
      onTertiaryContainer: Color(0xFFEAF7FB),
      error: AppTokens.darkError,
      onError: Color(0xFF690005),
      errorContainer: Color(0xFF93000A),
      onErrorContainer: Color(0xFFFFDAD6),
      surface: AppTokens.darkSurface,
      onSurface: AppTokens.darkOnSurface,
      surfaceDim: Color(0xFF000000),
      surfaceBright: Color(0xFF22323C),
      surfaceContainerLowest: AppTokens.darkSurfaceLowest,
      surfaceContainerLow: AppTokens.darkSurfaceLow,
      surfaceContainer: AppTokens.darkSurfaceContainer,
      surfaceContainerHigh: AppTokens.darkSurfaceHigh,
      surfaceContainerHighest: AppTokens.darkSurfaceHighest,
      onSurfaceVariant: AppTokens.darkOnSurfaceVariant,
      surfaceVariant: AppTokens.darkSurfaceVariant,
      outline: AppTokens.darkOutline,
      outlineVariant: AppTokens.darkOutlineVariant,
      inverseSurface: Color(0xFFEAF7FB),
      onInverseSurface: Color(0xFF062A38),
      inversePrimary: Color(0xFF0077B6),
    );
    return _build(scheme, AppTokens.darkBackground);
  }

  static ThemeData _build(ColorScheme scheme, Color scaffoldBg) {
    final textTheme = _textTheme(scheme.onSurface);
    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppTokens.radiusField),
      borderSide: BorderSide(color: scheme.outline, width: 1),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: scheme.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffoldBg,
      cardColor: scheme.surfaceContainerLowest,
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: scaffoldBg,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
        iconTheme: IconThemeData(color: scheme.onSurface),
      ),
      cardTheme: CardThemeData(
        color: scheme.surfaceContainerLowest,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusCard),
          side: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: scheme.onPrimary,
          minimumSize: const Size.fromHeight(52),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusButton),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: scheme.onSurface,
          minimumSize: const Size.fromHeight(52),
          side: BorderSide(color: scheme.outline, width: 1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusButton),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: scheme.primary,
          textStyle: textTheme.labelLarge,
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: scheme.surfaceContainerLowest,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: fieldBorder,
        enabledBorder: fieldBorder,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
          borderSide: BorderSide(color: scheme.error, width: 1),
        ),
        labelStyle:
            textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        hintStyle:
            textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainer,
        selectedColor: scheme.primary,
        labelStyle: textTheme.labelMedium,
        secondaryLabelStyle:
            textTheme.labelMedium?.copyWith(color: scheme.onPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusChip),
          side: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusButton),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusCard),
          side: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        titleTextStyle: textTheme.headlineSmall,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLowest,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTokens.radiusCard),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: textTheme.bodyMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTokens.radiusField),
            ),
          ),
        ),
      ),
      dividerTheme:
          DividerThemeData(color: scheme.outlineVariant, thickness: 1),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.outlineVariant,
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeSlidePageTransitionsBuilder(),
          TargetPlatform.iOS: FadeSlidePageTransitionsBuilder(),
        },
      ),
    );
  }
}

/// Fade + slight upward slide page transition (220ms, design-system curve).
class FadeSlidePageTransitionsBuilder extends PageTransitionsBuilder {
  const FadeSlidePageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: AppTokens.surfaceCurve,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.04),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}
