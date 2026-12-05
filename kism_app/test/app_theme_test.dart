// 3AM3 — «3AM3 Aqua» theme token tests (v3.1).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kism_app/theme/app_theme.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('AppTokens', () {
    test('light palette is white ground + aqua', () {
      expect(AppTokens.primary, const Color(0xFF0077B6));
      expect(AppTokens.primaryContainer, const Color(0xFF00A6C8));
      expect(AppTokens.secondary, const Color(0xFF00B4D8));
      expect(AppTokens.secondaryContainer, const Color(0xFF48CAE4));
      expect(AppTokens.background, const Color(0xFFFFFFFF));
      expect(AppTokens.surface, const Color(0xFFFFFFFF));
      expect(AppTokens.surfaceLowest, const Color(0xFFFFFFFF));
      expect(AppTokens.surfaceLow, const Color(0xFFF2FAFD));
      expect(AppTokens.surfaceContainer, const Color(0xFFE8F5FA));
      expect(AppTokens.surfaceHigh, const Color(0xFFDDF0F8));
      expect(AppTokens.onSurface, const Color(0xFF062A38));
      expect(AppTokens.surfaceVariant, const Color(0xFFE3F3FA));
      expect(AppTokens.onSurfaceVariant, const Color(0xFF3D6474));
      expect(AppTokens.outline, const Color(0xFF7A9BA8));
      expect(AppTokens.outlineVariant, const Color(0xFFCBE6F0));
      expect(AppTokens.success, const Color(0xFF00A6C8));
      expect(AppTokens.warning, const Color(0xFFB7791F));
      expect(AppTokens.error, const Color(0xFFBA1A1A));
    });

    test('dark palette is black ground + aqua', () {
      expect(AppTokens.darkPrimary, const Color(0xFF00B4D8));
      expect(AppTokens.darkPrimaryContainer, const Color(0xFF0077B6));
      expect(AppTokens.darkSecondary, const Color(0xFF48CAE4));
      expect(AppTokens.darkBackground, const Color(0xFF000000));
      expect(AppTokens.darkSurface, const Color(0xFF0A0F12));
      expect(AppTokens.darkSurfaceLowest, const Color(0xFF000000));
      expect(AppTokens.darkSurfaceLow, const Color(0xFF10181D));
      expect(AppTokens.darkSurfaceContainer, const Color(0xFF152028));
      expect(AppTokens.darkSurfaceHigh, const Color(0xFF1B2830));
      expect(AppTokens.darkSurfaceHighest, const Color(0xFF22323C));
      expect(AppTokens.darkOnSurface, const Color(0xFFEAF7FB));
      expect(AppTokens.darkOnSurfaceVariant, const Color(0xFFA8C9D6));
      expect(AppTokens.darkOutline, const Color(0xFF4E6B78));
      expect(AppTokens.darkOutlineVariant, const Color(0xFF24404D));
      expect(AppTokens.darkSuccess, const Color(0xFF48CAE4));
      expect(AppTokens.darkWarning, const Color(0xFFE8B25A));
      expect(AppTokens.darkError, const Color(0xFFFFB4AB));
    });

    test('no old Classroom palette value remains in the tokens', () {
      // Crimson / alabaster / teal must be gone: only error red
      // (#BA1A1A) keeps a red, and it is the error token.
      const oldHexes = <int>[
        0xFF780026,
        0xFF9F1239,
        0xFF006A63,
        0xFFFBF9F9,
        0xFF99EFE5,
        0xFFFDDADC,
        0xFF594143,
        0xFF8C7072,
        0xFFE0BEC1,
        0xFFFFB2BA,
        0xFF80D5CB,
        0xFF007068,
        0xFF004231,
      ];
      final oldColors = oldHexes.map(Color.new).toList();
      final tokenColors = <Color>[
        AppTokens.primary,
        AppTokens.primaryContainer,
        AppTokens.secondary,
        AppTokens.secondaryContainer,
        AppTokens.tertiary,
        AppTokens.background,
        AppTokens.surface,
        AppTokens.surfaceLowest,
        AppTokens.surfaceLow,
        AppTokens.surfaceContainer,
        AppTokens.surfaceHigh,
        AppTokens.surfaceHighest,
        AppTokens.onSurface,
        AppTokens.surfaceVariant,
        AppTokens.onSurfaceVariant,
        AppTokens.outline,
        AppTokens.outlineVariant,
        AppTokens.success,
        AppTokens.warning,
        AppTokens.darkPrimary,
        AppTokens.darkPrimaryContainer,
        AppTokens.darkSecondary,
        AppTokens.darkSecondaryContainer,
        AppTokens.darkTertiary,
        AppTokens.darkBackground,
        AppTokens.darkSurface,
        AppTokens.darkSurfaceLowest,
        AppTokens.darkSurfaceLow,
        AppTokens.darkSurfaceContainer,
        AppTokens.darkSurfaceHigh,
        AppTokens.darkSurfaceHighest,
        AppTokens.darkOnSurface,
        AppTokens.darkSurfaceVariant,
        AppTokens.darkOnSurfaceVariant,
        AppTokens.darkOutline,
        AppTokens.darkOutlineVariant,
        AppTokens.darkSuccess,
        AppTokens.darkWarning,
      ];
      for (final color in tokenColors) {
        expect(oldColors, isNot(contains(color)));
      }
    });

    test('classroom radii are 12px cards / 8px buttons and fields', () {
      expect(AppTokens.radiusCard, 12);
      expect(AppTokens.radiusButton, 8);
      expect(AppTokens.radiusField, 8);
      expect(AppTokens.radiusChip, 999);
    });

    test('motion tokens are 120ms state / 220ms surface / 350ms entrance',
        () {
      expect(AppTokens.stateChange, const Duration(milliseconds: 120));
      expect(AppTokens.surfaceEnter, const Duration(milliseconds: 220));
      expect(AppTokens.entrance, const Duration(milliseconds: 350));
      expect(AppTokens.staggerStep, const Duration(milliseconds: 70));
    });

    test('score colors use the aqua/amber/error thresholds', () {
      expect(
        AppTokens.scoreColor(0.8, Brightness.light),
        AppTokens.success,
      );
      expect(
        AppTokens.scoreColor(0.8, Brightness.dark),
        AppTokens.darkSuccess,
      );
      expect(
        AppTokens.scoreColor(0.6, Brightness.light),
        AppTokens.warning,
      );
      expect(
        AppTokens.scoreColor(0.6, Brightness.dark),
        AppTokens.darkWarning,
      );
      expect(
        AppTokens.scoreColor(0.3, Brightness.light),
        AppTokens.error,
      );
      expect(
        AppTokens.scoreColor(0.3, Brightness.dark),
        AppTokens.darkError,
      );
    });

    test('light card shadow is aqua-tinted', () {
      final shadows = AppTokens.cardShadow(
        const ColorScheme.light(primary: Colors.blue),
      );
      expect(shadows, hasLength(1));
      expect(
        shadows.first.color,
        const Color(0xFF0077B6).withValues(alpha: 0.08),
      );
      expect(shadows.first.blurRadius, 12);
    });
  });

  group('AppTheme', () {
    testWidgets('light theme uses the white + aqua palette and fonts',
        (tester) async {
      late ThemeData theme;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.light(),
          home: Builder(
            builder: (context) {
              theme = Theme.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(theme.colorScheme.primary, const Color(0xFF0077B6));
      expect(theme.colorScheme.secondary, const Color(0xFF00B4D8));
      expect(theme.colorScheme.onPrimary, const Color(0xFFFFFFFF));
      expect(theme.scaffoldBackgroundColor, const Color(0xFFFFFFFF));
      expect(theme.brightness, Brightness.light);
      expect(theme.useMaterial3, isTrue);
      expect(theme.textTheme.displayLarge?.fontFamily, contains('Almarai'));
      expect(theme.textTheme.bodyMedium?.fontFamily, contains('Tajawal'));
      expect(
        AppTheme.monoMetric().fontFamily,
        contains('JetBrainsMono'),
      );
    });

    testWidgets('dark theme is black ground + bright aqua', (tester) async {
      late ThemeData theme;
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Builder(
            builder: (context) {
              theme = Theme.of(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(theme.colorScheme.primary, const Color(0xFF00B4D8));
      expect(theme.colorScheme.secondary, const Color(0xFF48CAE4));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(theme.brightness, Brightness.dark);
      expect(theme.textTheme.displayLarge?.fontFamily, contains('Almarai'));
    });
  });
}
