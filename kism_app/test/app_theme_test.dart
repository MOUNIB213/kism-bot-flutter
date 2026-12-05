// 3AM3 — «3AM3 Classroom» theme token tests (v3.0).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kism_app/theme/app_theme.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('AppTokens', () {
    test('light palette matches the 3AM3 Classroom design system', () {
      expect(AppTokens.primary, const Color(0xFF780026));
      expect(AppTokens.primaryContainer, const Color(0xFF9F1239));
      expect(AppTokens.secondary, const Color(0xFF006A63));
      expect(AppTokens.secondaryContainer, const Color(0xFF99EFE5));
      expect(AppTokens.background, const Color(0xFFFBF9F9));
      expect(AppTokens.surfaceLowest, const Color(0xFFFFFFFF));
      expect(AppTokens.onSurface, const Color(0xFF1B1C1C));
      expect(AppTokens.onSurfaceVariant, const Color(0xFF594143));
      expect(AppTokens.outlineVariant, const Color(0xFFE0BEC1));
      expect(AppTokens.error, const Color(0xFFBA1A1A));
    });

    test('dark palette matches the design system dark mode', () {
      expect(AppTokens.darkPrimary, const Color(0xFFFFB2BA));
      expect(AppTokens.darkSecondary, const Color(0xFF80D5CB));
      expect(AppTokens.darkBackground, const Color(0xFF131314));
      expect(AppTokens.darkOnSurface, const Color(0xFFE4E2E2));
      expect(AppTokens.darkError, const Color(0xFFFFB4AB));
    });

    test('classroom radii are 12px cards / 8px buttons and fields', () {
      expect(AppTokens.radiusCard, 12);
      expect(AppTokens.radiusButton, 8);
      expect(AppTokens.radiusField, 8);
      expect(AppTokens.radiusChip, 999);
    });

    test('motion tokens are 120ms state / 220ms surface', () {
      expect(AppTokens.stateChange, const Duration(milliseconds: 120));
      expect(AppTokens.surfaceEnter, const Duration(milliseconds: 220));
    });

    test('score colors use the original thresholds (teal/crimson/error)', () {
      expect(
        AppTokens.scoreColor(0.8, Brightness.light),
        AppTokens.success,
      );
      expect(
        AppTokens.scoreColor(0.6, Brightness.light),
        AppTokens.primary,
      );
      expect(
        AppTokens.scoreColor(0.3, Brightness.light),
        AppTokens.error,
      );
    });
  });

  group('AppTheme', () {
    testWidgets('light theme uses the palette and Classroom fonts',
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
      expect(theme.colorScheme.primary, const Color(0xFF780026));
      expect(theme.colorScheme.secondary, const Color(0xFF006A63));
      expect(theme.scaffoldBackgroundColor, const Color(0xFFFBF9F9));
      expect(theme.brightness, Brightness.light);
      expect(theme.useMaterial3, isTrue);
      expect(theme.textTheme.displayLarge?.fontFamily, contains('Almarai'));
      expect(theme.textTheme.bodyMedium?.fontFamily, contains('Tajawal'));
      expect(
        AppTheme.monoMetric().fontFamily,
        contains('JetBrainsMono'),
      );
    });

    testWidgets('dark theme keeps the Classroom identity', (tester) async {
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
      expect(theme.colorScheme.primary, const Color(0xFFFFB2BA));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF131314));
      expect(theme.brightness, Brightness.dark);
      expect(theme.textTheme.displayLarge?.fontFamily, contains('Almarai'));
    });
  });
}
