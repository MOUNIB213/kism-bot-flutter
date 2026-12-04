// 3AM3 — shared clay widget tests.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kism_app/theme/app_theme.dart';
import 'package:kism_app/widgets/clay_widgets.dart';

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

  testWidgets('ClayCard renders its child', (tester) async {
    await tester.pumpWidget(
      wrap(const ClayCard(child: Text('بطاقة اختبار'))),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('بطاقة اختبار'), findsOneWidget);
  });

  testWidgets('ClayButton shows label and fires onPressed', (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      wrap(ClayButton(
        label: 'اضغط هنا',
        onPressed: () => pressed = true,
      )),
    );
    expect(find.text('اضغط هنا'), findsOneWidget);
    await tester.tap(find.text('اضغط هنا'));
    await tester.pump();
    expect(pressed, isTrue);
  });

  testWidgets('ClayButton is disabled without onPressed', (tester) async {
    await tester.pumpWidget(
      wrap(const ClayButton(label: 'معطّل')),
    );
    final opacity = tester.widget<AnimatedOpacity>(
      find.byType(AnimatedOpacity),
    );
    expect(opacity.opacity, lessThan(1.0));
  });

  testWidgets('StatusChip shows label with its color dot', (tester) async {
    await tester.pumpWidget(
      wrap(const StatusChip(label: 'ممتاز', color: Color(0xFF10B981))),
    );
    expect(find.text('ممتاز'), findsOneWidget);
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

  testWidgets('ScoreRing shows the score value', (tester) async {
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
}
