// 3AM3 — ProfileScreen tests (v3.0.1).
//
// Email/Google users have no Telegram session token, so saving the
// name must go to Firestore (not the bot's /api/onboarding/name,
// which answers 401 for them), and stream/subject — empty for
// Google registrations — must be editable here too.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/screens/profile_screen.dart';
import 'package:kism_app/services/api_service.dart';
import 'package:kism_app/services/firebase_auth_service.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late MockFirebaseAuth auth;
  late FirebaseAuthService service;

  const uid = 'uid-prof';
  const email = 'prof@test.com';

  Map<String, dynamic> emailUser({
    String realName = 'أمين بن علي',
    String stream = '',
    String subject = '',
  }) {
    return {
      'uid': uid,
      'email': email,
      'realName': realName,
      'role': 'student',
      'stream': stream,
      'subject': subject,
      'status': 'ok',
    };
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    await firestore.collection('users').doc(uid).set({
      'uid': uid,
      'email': email,
      'realName': 'أمين بن علي',
      'role': 'student',
      'stream': '',
      'subject': '',
      'status': 'ok',
      'provider': 'google',
      'telegramId': null,
      'createdAt': FieldValue.serverTimestamp(),
    });
    auth = MockFirebaseAuth(
      mockUser: MockUser(uid: uid, email: email),
    );
    // MockFirebaseAuth only exposes currentUser after a sign-in call.
    await auth.signInWithEmailAndPassword(
      email: email,
      password: 'password123',
    );
    service = FirebaseAuthService(auth: auth, firestore: firestore);
    await service.refreshCurrentEmailUser();
    expect(service.currentEmailUser?['uid'], uid);
  });

  tearDown(() async {
    await service.signOut();
  });

  Future<void> pumpProfile(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ProfileScreen(
          user: const {},
          emailUser: emailUser(),
          api: KismApiService(),
          onLogout: () {},
          onToggleTheme: () {},
          firebase: service,
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<Map<String, dynamic>> profileDoc() async {
    final doc = await firestore.collection('users').doc(uid).get();
    return doc.data()!;
  }

  testWidgets('email user saves the name to Firestore (no bot call)',
      (tester) async {
    await pumpProfile(tester);
    expect(find.text('أمين بن علي'), findsOneWidget);

    await tester.tap(find.text('تعديل الاسم'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'اسم جديد');
    await tester.tap(find.text('حفظ الاسم'));
    await tester.pumpAndSettle();

    expect((await profileDoc())['realName'], 'اسم جديد');
    expect(service.currentEmailUser?['realName'], 'اسم جديد');
    expect(find.text('تم حفظ اسمك الحقيقي بنجاح!'), findsOneWidget);
    expect(find.text('اسم جديد'), findsOneWidget);
  });

  testWidgets('email user sets stream and subject from the profile',
      (tester) async {
    await pumpProfile(tester);
    expect(find.text('—'), findsWidgets);

    await tester.tap(find.text('تعديل الشعبة والمادة'));
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), '2AS');
    await tester.enterText(fields.at(1), 'الفيزياء');
    await tester.tap(find.text('حفظ الشعبة والمادة'));
    await tester.pumpAndSettle();

    final data = await profileDoc();
    expect(data['stream'], '2AS');
    expect(data['subject'], 'الفيزياء');
    expect(service.currentEmailUser?['stream'], '2AS');
    expect(find.text('تم حفظ الشعبة والمادة بنجاح!'), findsOneWidget);
    expect(find.text('2AS'), findsOneWidget);
    expect(find.text('الفيزياء'), findsOneWidget);
  });
}
