// 3AM3 — shared classroom widget tests (v3.0).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kism_app/theme/app_theme.dart';
import 'package:kism_app/widgets/classroom_widgets.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  Widget wrap(Widget child, {bool dark = false}) {
    return MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      locale: const Locale('ar'),
      home: Scaffold(body: child),
    );
  }

  testWidgets('ClassroomCard renders its child', (tester) async {
    await tester.pumpWidget(
      wrap(const ClassroomCard(child: Text('بطاقة اختبار'))),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('بطاقة اختبار'), findsOneWidget);
  });

  testWidgets('PrimaryButton shows label and fires onPressed', (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      wrap(PrimaryButton(
        label: 'اضغط هنا',
        onPressed: () => pressed = true,
      )),
    );
    expect(find.text('اضغط هنا'), findsOneWidget);
    await tester.tap(find.text('اضغط هنا'));
    await tester.pump();
    expect(pressed, isTrue);
  });

  testWidgets('SecondaryButton shows label and fires onPressed',
      (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      wrap(SecondaryButton(
        label: 'ثانوي',
        onPressed: () => pressed = true,
      )),
    );
    await tester.tap(find.text('ثانوي'));
    await tester.pump();
    expect(pressed, isTrue);
  });

  testWidgets('PillChip shows label and toggles', (tester) async {
    var selected = false;
    await tester.pumpWidget(
      wrap(PillChip(
        label: 'الكل',
        selected: false,
        onSelected: (v) => selected = v,
      )),
    );
    expect(find.text('الكل'), findsOneWidget);
    await tester.tap(find.text('الكل'));
    await tester.pump();
    expect(selected, isTrue);
  });

  testWidgets('RolePill shows the Arabic role label', (tester) async {
    await tester.pumpWidget(
      wrap(const Column(
        children: [
          RolePill(role: 'student'),
          RolePill(role: 'teacher'),
          RolePill(role: 'admin'),
        ],
      )),
    );
    expect(find.text('التلميذ'), findsOneWidget);
    expect(find.text('الأستاذ'), findsOneWidget);
    expect(find.text('الأدمن'), findsOneWidget);
  });

  testWidgets('Entrance reveals its child after the stagger delay',
      (tester) async {
    await tester.pumpWidget(
      wrap(const Entrance(index: 2, child: Text('ظهور متدرج'))),
    );
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('ظهور متدرج'), findsOneWidget);
    final fades = tester.widgetList<FadeTransition>(
      find.byType(FadeTransition),
    );
    expect(fades, isNotEmpty);
    expect(fades.first.opacity.value, 1.0);
  });

  testWidgets('ScoreRing shows the score value in mono', (tester) async {
    await tester.pumpWidget(
      wrap(const ScoreRing(score: 15, maxScore: 20)),
    );
    expect(find.text('15'), findsOneWidget);
  });

  testWidgets('EmptyState shows title and icon', (tester) async {
    await tester.pumpWidget(
      wrap(const EmptyState(
        icon: Icons.folder_outlined,
        title: 'لا توجد ملفات',
      )),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('لا توجد ملفات'), findsOneWidget);
    expect(find.byIcon(Icons.folder_outlined), findsOneWidget);
  });

  testWidgets('GoogleGIcon renders the vector G mark', (tester) async {
    await tester.pumpWidget(
      wrap(const GoogleGIcon(size: 20)),
    );
    expect(find.byType(GoogleGIcon), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
  });
}
