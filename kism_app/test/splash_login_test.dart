// 3AM3 — splash + login smoke tests (v3.0).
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

  testWidgets('Splash types «مرحباً» then shows the brand and finishes',
      (tester) async {
    var finished = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ar'),
        home: SplashScreen(onFinished: () => finished = true),
      ),
    );
    expect(find.text('مرحباً'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1600));
    expect(find.text('3AM3'), findsOneWidget);
    expect(find.text('تسيير القسم'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1200));
    expect(finished, isTrue);
  });

  Widget loginWidget() {
    SharedPreferences.setMockInitialValues({});
    final api = KismApiService();
    return MaterialApp(
      theme: AppTheme.light(),
      locale: const Locale('ar'),
      home: LoginScreen(
        api: api,
        onAuthenticated: () {},
        onToggleTheme: () {},
      ),
    );
  }

  testWidgets('Login screen shows the header, Telegram tab and Google button',
      (tester) async {
    await tester.pumpWidget(loginWidget());
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('منصة تسيير القسم'), findsOneWidget);
    expect(find.text('تسجيل الدخول عبر تلغرام'), findsOneWidget);
    expect(find.text('متابعة عبر تلغرام'), findsOneWidget);
    expect(find.text('المتابعة عبر Google'), findsOneWidget);
    expect(find.text('الأقسام حسب الصلاحية'), findsOneWidget);
    expect(find.text('التلميذ (4 أقسام)'), findsOneWidget);
    expect(find.text('الأستاذ (3 أقسام)'), findsOneWidget);
    expect(find.text('الأدمن (3 أقسام)'), findsOneWidget);
    expect(
      find.text('معرّف تلغرام (@username أو ID)'),
      findsOneWidget,
    );
  });

  testWidgets('Login shows an error when the identifier is empty',
      (tester) async {
    await tester.pumpWidget(loginWidget());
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

  testWidgets('Email tab shows validation errors for bad email / short password',
      (tester) async {
    await tester.pumpWidget(loginWidget());
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('إيميل'));
    await tester.pumpAndSettle();
    expect(find.text('تسجيل الدخول بالإيميل'), findsOneWidget);
    await tester.ensureVisible(find.text('تسجيل الدخول'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تسجيل الدخول'));
    await tester.pump();
    expect(find.text('أدخل بريداً إلكترونياً صحيحاً.'), findsOneWidget);

    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.labelText == 'البريد الإلكتروني',
      ),
      'test@example.com',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField && w.decoration?.labelText == 'كلمة السر',
      ),
      'short',
    );
    await tester.ensureVisible(find.text('تسجيل الدخول'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تسجيل الدخول'));
    await tester.pump();
    expect(find.text('كلمة السر قصيرة — 8 أحرف على الأقل.'), findsOneWidget);
  });

  testWidgets(
      'Email tab with valid input shows the Firebase not-configured message',
      (tester) async {
    await tester.pumpWidget(loginWidget());
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('إيميل'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField &&
            w.decoration?.labelText == 'البريد الإلكتروني',
      ),
      'test@example.com',
    );
    await tester.enterText(
      find.byWidgetPredicate(
        (w) =>
            w is TextField && w.decoration?.labelText == 'كلمة السر',
      ),
      'password123',
    );
    await tester.ensureVisible(find.text('تسجيل الدخول'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تسجيل الدخول'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.text('لم يتم إعداد Firebase بعد — أكمل خطوات الدليل ثم ألصق القيم'),
      findsOneWidget,
    );
  });

  testWidgets('Register mode shows the extra fields', (tester) async {
    await tester.pumpWidget(loginWidget());
    await tester.pump(const Duration(milliseconds: 800));
    await tester.tap(find.text('إيميل'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.text('ليس لديك حساب؟ أنشئ حساباً جديداً'),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('ليس لديك حساب؟ أنشئ حساباً جديداً'));
    await tester.pumpAndSettle();
    expect(find.text('إنشاء حساب جديد'), findsOneWidget);
    expect(find.text('الاسم الحقيقي'), findsOneWidget);
    expect(find.text('الشعبة'), findsOneWidget);
    expect(find.text('الدور المطلوب'), findsOneWidget);
  });
}
