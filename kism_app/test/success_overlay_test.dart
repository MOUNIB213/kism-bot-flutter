// 3AM3 — animated success overlay tests (v3.1).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/theme/app_theme.dart';
import 'package:kism_app/widgets/success_overlay.dart';

void main() {
  Widget wrap(Widget child, {bool dark = false}) {
    return MaterialApp(
      theme: dark ? AppTheme.dark() : AppTheme.light(),
      home: Scaffold(body: child),
    );
  }

  testWidgets('overlay appears with the message and auto-dismisses',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showSuccessOverlay(
                context,
                message: 'تم الحفظ بنجاح!',
              ),
              child: const Text('حفظ'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('حفظ'));
    await tester.pump();
    // Overlay is on screen with the message.
    expect(find.text('تم الحفظ بنجاح!'), findsOneWidget);
    expect(find.byType(SuccessOverlay), findsOneWidget);
    // Still visible before the ~1600ms auto-dismiss.
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text('تم الحفظ بنجاح!'), findsOneWidget);
    // Gone after the auto-dismiss (plus the dialog pop animation).
    await tester.pump(const Duration(milliseconds: 900));
    await tester.pumpAndSettle();
    expect(find.text('تم الحفظ بنجاح!'), findsNothing);
    expect(find.byType(SuccessOverlay), findsNothing);
  });

  testWidgets('overlay uses the default message', (tester) async {
    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showSuccessOverlay(context),
              child: const Text('حفظ'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('حفظ'));
    await tester.pump();
    expect(find.text('تم بنجاح'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pumpAndSettle();
    expect(find.text('تم بنجاح'), findsNothing);
  });

  testWidgets('overlay renders in dark mode with bright aqua',
      (tester) async {
    await tester.pumpWidget(
      wrap(
        Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showSuccessOverlay(
                context,
                message: 'تم!',
              ),
              child: const Text('حفظ'),
            ),
          ),
        ),
        dark: true,
      ),
    );
    await tester.tap(find.text('حفظ'));
    await tester.pump();
    expect(find.text('تم!'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pumpAndSettle();
    expect(find.text('تم!'), findsNothing);
  });

  testWidgets('SuccessOverlay widget pumps directly', (tester) async {
    await tester.pumpWidget(
      wrap(const SuccessOverlay(message: 'مباشر')),
    );
    expect(find.text('مباشر'), findsOneWidget);
  });
}
