// 3AM3 — splash + login smoke tests.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kism_app/screens/login_screen.dart';
import 'package:kism_app/screens/splash_screen.dart';
import 'package:kism_app/services/api_service.dart';
import 'package:kism_app/theme/app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  testWidgets('Splash shows the 3AM3 brand and finishes', (tester) async {
    var finished = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ar'),
        home: SplashScreen(onFinished: () => finished = true),
      ),
    );
    expect(find.text('3AM3'), findsOneWidget);
    expect(find.text('تسيير القسم'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 2200));
    expect(finished, isTrue);
  });

  testWidgets('Login screen shows the Telegram login form', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = KismApiService();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ar'),
        home: LoginScreen(
          api: api,
          onAuthenticated: () {},
          onToggleTheme: () {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('تسجيل الدخول عبر تلغرام'), findsOneWidget);
    expect(find.text('متابعة عبر تلغرام'), findsOneWidget);
    expect(find.text('3AM3'), findsWidgets);
    expect(
      find.text('معرّف تلغرام (@username أو ID)'),
      findsOneWidget,
    );
  });

  testWidgets('Login shows an error when the identifier is empty',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final api = KismApiService();
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ar'),
        home: LoginScreen(
          api: api,
          onAuthenticated: () {},
          onToggleTheme: () {},
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 800));
    await tester.ensureVisible(find.text('متابعة عبر تلغرام'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('متابعة عبر تلغرام'));
    await tester.pump();
    expect(
      find.text('يرجى إدخال معرّف تلغرام (@username) أو الـ User ID.'),
      findsOneWidget,
    );
  });
}
