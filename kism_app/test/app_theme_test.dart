// 3AM3 — theme token tests (UI/UX Pro Max design system).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kism_app/theme/app_theme.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('AppTokens', () {
    test('light palette matches the Educational App palette (colors.csv #9)',
        () {
      expect(AppTokens.primary, const Color(0xFF4F46E5));
      expect(AppTokens.secondary, const Color(0xFF818CF8));
      expect(AppTokens.accent, const Color(0xFFEA580C));
      expect(AppTokens.background, const Color(0xFFEEF2FF));
      expect(AppTokens.foreground, const Color(0xFF1E1B4B));
      expect(AppTokens.card, const Color(0xFFFFFFFF));
      expect(AppTokens.muted, const Color(0xFFEBEEF8));
      expect(AppTokens.mutedForeground, const Color(0xFF475569));
      expect(AppTokens.border, const Color(0xFFC7D2FE));
      expect(AppTokens.destructive, const Color(0xFFDC2626));
    });

    test('dark palette is derived from the same hues', () {
      expect(AppTokens.darkBackground, const Color(0xFF12102B));
      expect(AppTokens.darkCard, const Color(0xFF221E4E));
      expect(AppTokens.darkForeground, const Color(0xFFEEF2FF));
      expect(AppTokens.darkPrimary, const Color(0xFF818CF8));
      expect(AppTokens.darkAccent, const Color(0xFFFB923C));
    });

    test('clay radii follow the 16-24px Claymorphism rule', () {
      expect(AppTokens.radiusCard, 24);
      expect(AppTokens.radiusButton, 20);
      expect(AppTokens.radiusField, 16);
      expect(AppTokens.radiusOuter, 28);
    });

    test('score colors use the original thresholds', () {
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
        AppTokens.destructive,
      );
    });
  });

  group('AppTheme', () {
    testWidgets('light theme uses the palette and Arabic fonts',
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
      expect(theme.colorScheme.primary, const Color(0xFF4F46E5));
      expect(theme.scaffoldBackgroundColor, const Color(0xFFEEF2FF));
      expect(theme.brightness, Brightness.light);
      expect(theme.useMaterial3, isTrue);
      expect(
        theme.textTheme.displayLarge?.fontFamily,
        contains('BalooBhaijaan2'),
      );
      expect(theme.textTheme.bodyMedium?.fontFamily, contains('Cairo'));
    });

    testWidgets('dark theme keeps the same identity hues', (tester) async {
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
      expect(theme.colorScheme.primary, const Color(0xFF818CF8));
      expect(theme.scaffoldBackgroundColor, const Color(0xFF12102B));
      expect(theme.brightness, Brightness.dark);
      expect(
        theme.textTheme.displayLarge?.fontFamily,
        contains('BalooBhaijaan2'),
      );
    });
  });
}
