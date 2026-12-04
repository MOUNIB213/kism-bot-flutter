// 3AM3 — Claymorphism design system (UI/UX Pro Max).
//
// Style: Claymorphism (styles.csv #9, rtl_level: full)
// Palette: "Educational App" (colors.csv #9) — playful indigo + energetic orange.
// Fonts: Baloo Bhaijaan 2 (headings — the Arabic Baloo 2, google-fonts.csv)
//        + Cairo (body — clean modern Arabic sans, google-fonts.csv).
//        The skill's Latin pairing (Baloo 2 + Comic Neue) has no Arabic glyphs,
//        so it was replaced with its Arabic equivalents from the same catalog.
// Dark mode: derived from the same hues (the skill lists "no dark modes" as an
// anti-pattern, but the app keeps light/dark switching per product requirement).
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// Design tokens for 3AM3. All colors come from the UI/UX Pro Max
/// "Educational App" palette (colors.csv row 9) or its dark derivation.
abstract final class AppTokens {
  // --- Light palette (verbatim from the skill) ---
  static const Color primary = Color(0xFF4F46E5);
  static const Color primarySoft = Color(0xFF6366F1);
  static const Color secondary = Color(0xFF818CF8);
  static const Color accent = Color(0xFFEA580C);
  static const Color accentSoft = Color(0xFFFB923C);
  static const Color background = Color(0xFFEEF2FF);
  static const Color foreground = Color(0xFF1E1B4B);
  static const Color card = Color(0xFFFFFFFF);
  static const Color muted = Color(0xFFEBEEF8);
  static const Color mutedForeground = Color(0xFF475569);
  static const Color border = Color(0xFFC7D2FE);
  static const Color destructive = Color(0xFFDC2626);
  static const Color success = Color(0xFF10B981);
  static const Color warning = Color(0xFFF59E0B);

  // --- Dark palette (same hues, derived) ---
  static const Color darkBackground = Color(0xFF12102B);
  static const Color darkSurface = Color(0xFF1C1940);
  static const Color darkCard = Color(0xFF221E4E);
  static const Color darkForeground = Color(0xFFEEF2FF);
  static const Color darkMuted = Color(0xFF262154);
  static const Color darkMutedForeground = Color(0xFFA5B4FC);
  static const Color darkBorder = Color(0xFF3730A3);
  static const Color darkPrimary = Color(0xFF818CF8);
  static const Color darkAccent = Color(0xFFFB923C);
  static const Color darkSuccess = Color(0xFF34D399);
  static const Color darkDestructive = Color(0xFFF87171);
  static const Color darkWarning = Color(0xFFFBBF24);

  // --- Radii (Claymorphism: 16-24px, nested) ---
  static const double radiusOuter = 28;
  static const double radiusCard = 24;
  static const double radiusButton = 20;
  static const double radiusField = 16;
  static const double radiusChip = 999;
  static const double radiusSheet = 28;

  // --- Clay shadows ---
  static List<BoxShadow> clayShadow(ColorScheme scheme) {
    if (scheme.brightness == Brightness.dark) {
      return [
        BoxShadow(
          color: Colors.black.withValues(alpha: 0.45),
          blurRadius: 20,
          offset: const Offset(0, 8),
        ),
        BoxShadow(
          color: Colors.white.withValues(alpha: 0.06),
          blurRadius: 1,
          offset: const Offset(0, -1),
        ),
      ];
    }
    return [
      BoxShadow(
        color: primary.withValues(alpha: 0.12),
        blurRadius: 20,
        offset: const Offset(0, 8),
      ),
      BoxShadow(
        color: Colors.white.withValues(alpha: 0.9),
        blurRadius: 2,
        offset: const Offset(0, -1),
      ),
    ];
  }

  static List<BoxShadow> clayShadowPressed(ColorScheme scheme) {
    return [
      BoxShadow(
        color: (scheme.brightness == Brightness.dark ? Colors.black : primary)
            .withValues(alpha: 0.10),
        blurRadius: 8,
        offset: const Offset(0, 3),
      ),
    ];
  }

  /// Gradient for primary clay buttons (indigo light -> base).
  static const LinearGradient primaryGradient = LinearGradient(
    colors: [Color(0xFF6366F1), Color(0xFF4F46E5)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// Gradient for accent clay buttons (orange light -> base).
  static const LinearGradient accentGradient = LinearGradient(
    colors: [Color(0xFFFB923C), Color(0xFFEA580C)],
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
  );

  /// Gradient for the hero/welcome card.
  static const LinearGradient heroGradient = LinearGradient(
    colors: [Color(0xFF4F46E5), Color(0xFF7C3AED), Color(0xFFEA580C)],
    begin: Alignment.topRight,
    end: Alignment.bottomLeft,
  );

  /// Score color by ratio (same thresholds as before: >= .7 good, >= .5 ok).
  static Color scoreColor(double ratio, Brightness brightness) {
    if (ratio >= 0.7) {
      return brightness == Brightness.dark ? darkSuccess : success;
    }
    if (ratio >= 0.5) return primary;
    return brightness == Brightness.dark ? darkDestructive : destructive;
  }
}

abstract final class AppTheme {
  static TextTheme _textTheme(Color baseColor) {
    return TextTheme(
      displayLarge: GoogleFonts.balooBhaijaan2(
          fontSize: 32, fontWeight: FontWeight.w800, color: baseColor, height: 1.25),
      displayMedium: GoogleFonts.balooBhaijaan2(
          fontSize: 28, fontWeight: FontWeight.w800, color: baseColor, height: 1.25),
      displaySmall: GoogleFonts.balooBhaijaan2(
          fontSize: 24, fontWeight: FontWeight.w800, color: baseColor, height: 1.3),
      headlineLarge: GoogleFonts.balooBhaijaan2(
          fontSize: 22, fontWeight: FontWeight.w700, color: baseColor, height: 1.3),
      headlineMedium: GoogleFonts.balooBhaijaan2(
          fontSize: 20, fontWeight: FontWeight.w700, color: baseColor, height: 1.35),
      headlineSmall: GoogleFonts.balooBhaijaan2(
          fontSize: 18, fontWeight: FontWeight.w700, color: baseColor, height: 1.35),
      titleLarge: GoogleFonts.balooBhaijaan2(
          fontSize: 17, fontWeight: FontWeight.w700, color: baseColor, height: 1.4),
      titleMedium: GoogleFonts.balooBhaijaan2(
          fontSize: 16, fontWeight: FontWeight.w700, color: baseColor, height: 1.4),
      titleSmall: GoogleFonts.balooBhaijaan2(
          fontSize: 14, fontWeight: FontWeight.w700, color: baseColor, height: 1.4),
      bodyLarge: GoogleFonts.cairo(
          fontSize: 16, fontWeight: FontWeight.w500, color: baseColor, height: 1.6),
      bodyMedium: GoogleFonts.cairo(
          fontSize: 15, fontWeight: FontWeight.w500, color: baseColor, height: 1.6),
      bodySmall: GoogleFonts.cairo(
          fontSize: 13, fontWeight: FontWeight.w500, color: baseColor, height: 1.6),
      labelLarge: GoogleFonts.cairo(
          fontSize: 15, fontWeight: FontWeight.w700, color: baseColor, height: 1.5),
      labelMedium: GoogleFonts.cairo(
          fontSize: 13, fontWeight: FontWeight.w700, color: baseColor, height: 1.5),
      labelSmall: GoogleFonts.cairo(
          fontSize: 12, fontWeight: FontWeight.w700, color: baseColor, height: 1.5),
    );
  }

  static ThemeData light() {
    const scheme = ColorScheme.light(
      primary: AppTokens.primary,
      onPrimary: Colors.white,
      secondary: AppTokens.secondary,
      onSecondary: Color(0xFF0F172A),
      tertiary: AppTokens.accent,
      onTertiary: Colors.white,
      surface: AppTokens.card,
      onSurface: AppTokens.foreground,
      surfaceContainerHighest: AppTokens.muted,
      onSurfaceVariant: AppTokens.mutedForeground,
      outline: AppTokens.border,
      error: AppTokens.destructive,
      onError: Colors.white,
    );
    return _build(scheme, AppTokens.background);
  }

  static ThemeData dark() {
    const scheme = ColorScheme.dark(
      primary: AppTokens.darkPrimary,
      onPrimary: Color(0xFF1E1B4B),
      secondary: AppTokens.secondary,
      onSecondary: Color(0xFF0F172A),
      tertiary: AppTokens.darkAccent,
      onTertiary: Color(0xFF431407),
      surface: AppTokens.darkCard,
      onSurface: AppTokens.darkForeground,
      surfaceContainerHighest: AppTokens.darkMuted,
      onSurfaceVariant: AppTokens.darkMutedForeground,
      outline: AppTokens.darkBorder,
      error: AppTokens.darkDestructive,
      onError: Color(0xFF450A0A),
    );
    return _build(scheme, AppTokens.darkBackground);
  }

  static ThemeData _build(ColorScheme scheme, Color scaffoldBg) {
    final isDark = scheme.brightness == Brightness.dark;
    final textTheme = _textTheme(scheme.onSurface);
    final fieldBorder = OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppTokens.radiusField),
      borderSide: BorderSide(color: scheme.outline, width: 1.5),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: scheme.brightness,
      colorScheme: scheme,
      scaffoldBackgroundColor: scaffoldBg,
      cardColor: scheme.surface,
      textTheme: textTheme,
      appBarTheme: AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleTextStyle: textTheme.titleLarge,
        iconTheme: IconThemeData(color: scheme.onSurface),
      ),
      cardTheme: CardThemeData(
        color: scheme.surface,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusCard),
          side: BorderSide(color: scheme.outline, width: 1.5),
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
          foregroundColor: scheme.primary,
          minimumSize: const Size.fromHeight(52),
          side: BorderSide(color: scheme.primary, width: 1.5),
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
        fillColor: isDark ? AppTokens.darkMuted : AppTokens.muted,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: fieldBorder,
        enabledBorder: fieldBorder,
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
          borderSide: BorderSide(color: scheme.error, width: 1.5),
        ),
        labelStyle: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        hintStyle: textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: isDark ? AppTokens.darkMuted : AppTokens.muted,
        selectedColor: scheme.primary,
        labelStyle: textTheme.labelMedium,
        secondaryLabelStyle: textTheme.labelMedium?.copyWith(color: scheme.onPrimary),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusChip),
          side: BorderSide(color: scheme.outline, width: 1.5),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surface,
        elevation: 0,
        height: 72,
        indicatorColor: scheme.primary.withValues(alpha: 0.16),
        indicatorShape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusChip),
        ),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return textTheme.labelSmall?.copyWith(color: scheme.primary);
          }
          return textTheme.labelSmall?.copyWith(color: scheme.onSurfaceVariant);
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return IconThemeData(color: scheme.primary, size: 24);
          }
          return IconThemeData(color: scheme.onSurfaceVariant, size: 24);
        }),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusButton),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusSheet),
          side: BorderSide(color: scheme.outline, width: 1.5),
        ),
        titleTextStyle: textTheme.headlineSmall,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppTokens.radiusSheet),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? AppTokens.darkCard : AppTokens.foreground,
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
      dividerTheme: DividerThemeData(color: scheme.outline, thickness: 1),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.primary,
        linearTrackColor: scheme.outline.withValues(alpha: 0.5),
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

/// Fade + slight upward slide page transition (used on all platforms).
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
    final curved =
        CurvedAnimation(parent: animation, curve: Curves.easeOutCubic);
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
