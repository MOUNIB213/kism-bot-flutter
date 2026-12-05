// 3AM3 — FirebaseAuthService tests (v3.0, Stage 2a).
//
// Two layers:
//   (1) Stub mode (no Firebase values pasted): local validation runs
//       before anything else, and every entry point answers
//       `not_configured` / `error` with the Arabic guidance message
//       without touching Firebase or the Google chooser.
//   (2) Configured mode with test doubles (MockFirebaseAuth +
//       FakeFirebaseFirestore + an injected Google token supplier):
//       status mapping, Arabic error translation, Google sign-in
//       without a duplicate profile, anonymous auth, and identity
//       registration.
//
// The real Google account chooser cannot run in a test (it needs a
// real device), so Google tests inject fake tokens through the
// [GoogleTokenSupplier] seam instead.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/config/firebase_options.dart';
import 'package:kism_app/services/firebase_auth_service.dart';
import 'package:mock_exceptions/mock_exceptions.dart';

const _notConfiguredGuidance =
    'لم يتم إعداد Firebase بعد — أكمل خطوات الدليل ثم ألصق القيم';

Map<String, dynamic> _profile({
  required String uid,
  required String email,
  required String status,
  String realName = 'أمين بن علي',
  String role = 'student',
  String stream = '3AM3',
  String subject = '',
  String provider = 'email',
}) {
  return {
    'uid': uid,
    'email': email,
    'realName': realName,
    'role': role,
    'stream': stream,
    'subject': subject,
    'status': status,
    'provider': provider,
    'telegramId': null,
    'createdAt': FieldValue.serverTimestamp(),
  };
}

void main() {
  group('FirebaseOptionsConfig', () {
    test('placeholder values are not configured', () {
      expect(FirebaseOptionsConfig.isConfigured, isFalse);
      expect(FirebaseOptionsConfig.apiKey, startsWith('PASTE_YOUR'));
    });
  });

  group('stub mode (Firebase not configured)', () {
    final service = FirebaseAuthService();

    test('isConfigured is false', () {
      expect(FirebaseAuthService.isConfigured, isFalse);
    });

    test('init is a no-op', () async {
      await service.init();
    });

    test('signIn returns not_configured for valid input', () async {
      final res = await service.signIn('a@b.com', 'password123');
      expect(res.status, 'not_configured');
      expect(res.message, _notConfiguredGuidance);
    });

    test('register returns not_configured for valid input', () async {
      final res = await service.register(
        email: 'a@b.com',
        password: 'password123',
        realName: 'أمين بن علي',
        stream: '3AM3',
      );
      expect(res.status, 'not_configured');
      expect(res.message, _notConfiguredGuidance);
    });

    test('signInWithGoogle returns not_configured without opening the '
        'Google chooser', () async {
      var chooserOpened = false;
      final withSupplier = FirebaseAuthService(
        googleTokenSupplier: () async {
          chooserOpened = true;
          return const GoogleTokens(idToken: 'x', accessToken: 'y');
        },
      );
      final res = await withSupplier.signInWithGoogle();
      expect(res.status, 'not_configured');
      expect(res.message, contains('لم يتم إعداد Firebase بعد'));
      expect(chooserOpened, isFalse);
    });

    test('checkStatus returns error with the guidance message', () async {
      final res = await service.checkStatus();
      expect(res.status, 'error');
      expect(res.message, _notConfiguredGuidance);
    });

    test('signOut is a no-op and currentEmailUser is null', () async {
      await service.signOut();
      expect(service.currentEmailUser, isNull);
      expect(service.hasNonAnonymousUser, isFalse);
      expect(service.isGoogleLinked, isFalse);
    });

    test('ensureAnonymousAuth returns false and registerIdentity is a '
        'no-op', () async {
      expect(await service.ensureAnonymousAuth(), isFalse);
      await service.registerIdentity(
        telegramId: 123,
        realName: 'أمين',
        role: 'student',
      );
    });

    test('updateProfileFields throws the not-configured message', () async {
      await expectLater(
        service.updateProfileFields({'realName': 'اسم'}),
        throwsA(
          predicate(
            (e) =>
                e is Exception &&
                e.toString().contains('لم يتم إعداد Firebase بعد'),
          ),
        ),
      );
    });
  });

  group('local validation (runs before any Firebase call)', () {
    final service = FirebaseAuthService();

    test('signIn rejects a malformed email in Arabic', () async {
      for (final bad in ['plain', 'a@b', '@b.com', 'a b@c.com', '']) {
        final res = await service.signIn(bad, 'password123');
        expect(res.status, 'error');
        expect(res.message, 'أدخل بريداً إلكترونياً صحيحاً.');
      }
    });

    test('signIn rejects a short password in Arabic', () async {
      final res = await service.signIn('a@b.com', 'short');
      expect(res.status, 'error');
      expect(res.message, 'كلمة السر قصيرة — 8 أحرف على الأقل.');
    });

    test('register rejects a malformed email, a short password, a '
        'missing real name and a missing stream', () async {
      var res = await service.register(
        email: 'not-an-email',
        password: 'password123',
        realName: 'أمين',
        stream: '3AM3',
      );
      expect(res.status, 'error');
      expect(res.message, 'أدخل بريداً إلكترونياً صحيحاً.');

      res = await service.register(
        email: 'a@b.com',
        password: 'short',
        realName: 'أمين',
        stream: '3AM3',
      );
      expect(res.status, 'error');
      expect(res.message, 'كلمة السر قصيرة — 8 أحرف على الأقل.');

      res = await service.register(
        email: 'a@b.com',
        password: 'password123',
        realName: '   ',
        stream: '3AM3',
      );
      expect(res.status, 'error');
      expect(res.message, 'أدخل اسمك الحقيقي.');

      res = await service.register(
        email: 'a@b.com',
        password: 'password123',
        realName: 'أمين',
        stream: '  ',
      );
      expect(res.status, 'error');
      expect(res.message, 'اختر الشعبة.');
    });

    test('validation runs even when Firebase is not configured', () async {
      // Invalid input answers 'error', never 'not_configured'.
      final res = await service.signIn('bad', 'short');
      expect(res.status, 'error');
    });
  });

  group('configured mode with mocks', () {
    late FakeFirebaseFirestore firestore;
    late MockFirebaseAuth auth;
    late FirebaseAuthService service;

    setUp(() {
      firestore = FakeFirebaseFirestore();
      auth = MockFirebaseAuth();
      service = FirebaseAuthService(auth: auth, firestore: firestore);
    });

    tearDown(() async {
      await service.signOut();
    });

    Future<void> seedUser(Map<String, dynamic> profile) async {
      await firestore
          .collection('users')
          .doc(profile['uid'] as String)
          .set(profile);
    }

    FirebaseAuthService serviceForUser(MockUser user) {
      final mockAuth = MockFirebaseAuth(mockUser: user);
      return FirebaseAuthService(auth: mockAuth, firestore: firestore);
    }

    test('signIn maps every profile status with Arabic messages', () async {
      const cases = {
        'ok': 'ok',
        'pending': 'pending',
        'rejected': 'rejected',
        'banned': 'banned',
      };
      for (final entry in cases.entries) {
        final uid = 'uid-${entry.key}';
        await seedUser(
          _profile(uid: uid, email: '${entry.key}@test.com', status: entry.key),
        );
        final svc = serviceForUser(
          MockUser(uid: uid, email: '${entry.key}@test.com'),
        );
        final res = await svc.signIn('${entry.key}@test.com', 'password123');
        expect(res.status, entry.value, reason: entry.key);
        expect(res.user?['uid'], uid);
        expect(res.user?['status'], entry.key);
        expect(res.user?['realName'], 'أمين بن علي');
        expect(svc.currentEmailUser?['uid'], uid);
        await svc.signOut();
        expect(svc.currentEmailUser, isNull);
      }
    });

    test('signIn reports a missing profile document as an error',
        () async {
      final svc = serviceForUser(
        MockUser(uid: 'uid-nodoc', email: 'nodoc@test.com'),
      );
      final res = await svc.signIn('nodoc@test.com', 'password123');
      expect(res.status, 'error');
      expect(res.message, contains('لم يتم العثور على ملف حسابك'));
    });

    test('signIn translates Firebase errors to Arabic', () async {
      // One throwing auth per code: a second whenCalling for the same
      // invocation does not override the first.
      Future<EmailAuthResult> signInThrowing(String code) async {
        final throwingAuth = MockFirebaseAuth();
        whenCalling(Invocation.method(#signInWithEmailAndPassword, null))
            .on(throwingAuth)
            .thenThrow(FirebaseAuthException(code: code));
        final throwingService = FirebaseAuthService(
          auth: throwingAuth,
          firestore: firestore,
        );
        return throwingService.signIn('a@b.com', 'password123');
      }

      var res = await signInThrowing('wrong-password');
      expect(res.status, 'error');
      expect(res.message, 'البريد الإلكتروني أو كلمة السر غير صحيحة.');

      res = await signInThrowing('user-not-found');
      expect(res.status, 'error');
      expect(res.message, 'لا يوجد حساب بهذا البريد الإلكتروني.');

      res = await signInThrowing('network-request-failed');
      expect(res.status, 'error');
      expect(res.message, contains('تعذّر الاتصال'));
    });

    test('register creates a pending profile document', () async {
      final res = await service.register(
        email: 'new@test.com',
        password: 'password123',
        realName: 'سارة بنت أحمد',
        stream: '3AM3',
        role: 'student',
      );
      expect(res.status, 'pending');
      expect(res.user?['email'], 'new@test.com');
      expect(res.user?['realName'], 'سارة بنت أحمد');
      expect(res.user?['status'], 'pending');

      final uid = auth.currentUser!.uid;
      final doc =
          await firestore.collection('users').doc(uid).get();
      final data = doc.data()!;
      expect(data['email'], 'new@test.com');
      expect(data['realName'], 'سارة بنت أحمد');
      expect(data['role'], 'student');
      expect(data['stream'], '3AM3');
      expect(data['subject'], '');
      expect(data['status'], 'pending');
      expect(data['provider'], 'email');
      expect(data['telegramId'], isNull);
      expect(data['createdAt'], isNotNull);
      expect(service.currentEmailUser?['uid'], uid);
    });

    test('register translates email-already-in-use to Arabic', () async {
      whenCalling(Invocation.method(#createUserWithEmailAndPassword, null))
          .on(auth)
          .thenThrow(FirebaseAuthException(code: 'email-already-in-use'));
      final res = await service.register(
        email: 'taken@test.com',
        password: 'password123',
        realName: 'أمين',
        stream: '3AM3',
      );
      expect(res.status, 'error');
      expect(res.message, 'هذا البريد الإلكتروني مسجل مسبقاً.');
    });

    test('checkStatus re-reads the profile and follows status changes',
        () async {
      const uid = 'uid-check';
      await seedUser(
        _profile(uid: uid, email: 'check@test.com', status: 'pending'),
      );
      final svc = serviceForUser(
        MockUser(uid: uid, email: 'check@test.com'),
      );
      var res = await svc.signIn('check@test.com', 'password123');
      expect(res.status, 'pending');

      await firestore.collection('users').doc(uid).update({'status': 'ok'});
      res = await svc.checkStatus();
      expect(res.status, 'ok');
      expect(res.user?['status'], 'ok');

      await firestore
          .collection('users')
          .doc(uid)
          .update({'status': 'banned'});
      res = await svc.checkStatus();
      expect(res.status, 'banned');
      expect(res.message, contains('تم حظر حسابك'));
      await svc.signOut();
    });

    test('checkStatus without a signed-in user is an error', () async {
      final res = await service.checkStatus();
      expect(res.status, 'error');
      expect(res.message, contains('لا يوجد مستخدم مسجّل حالياً'));
    });

    group('signInWithGoogle', () {
      const tokens = GoogleTokens(idToken: 'fake-id', accessToken: 'fake-at');

      test('new Google user gets a pending google profile', () async {
        final svc = FirebaseAuthService(
          auth: MockFirebaseAuth(
            mockUser: MockUser(uid: 'uid-g', email: 'g@test.com'),
          ),
          firestore: firestore,
          googleTokenSupplier: () async => tokens,
        );
        final res = await svc.signInWithGoogle();
        expect(res.status, 'pending');
        expect(res.user?['email'], 'g@test.com');
        final doc =
            await firestore.collection('users').doc('uid-g').get();
        expect(doc.data()?['status'], 'pending');
        expect(doc.data()?['provider'], 'google');
        await svc.signOut();
      });

      test('approved Google user signs in directly', () async {
        await seedUser(
          _profile(
            uid: 'uid-g-ok',
            email: 'ok-g@test.com',
            status: 'ok',
            provider: 'google',
          ),
        );
        final svc = FirebaseAuthService(
          auth: MockFirebaseAuth(
            mockUser: MockUser(uid: 'uid-g-ok', email: 'ok-g@test.com'),
          ),
          firestore: firestore,
          googleTokenSupplier: () async => tokens,
        );
        final res = await svc.signInWithGoogle();
        expect(res.status, 'ok');
        expect(res.user?['uid'], 'uid-g-ok');
        await svc.signOut();
      });

      test('does not create a second profile when the email already '
          'has an email account', () async {
        await seedUser(
          _profile(
            uid: 'uid-email-owner',
            email: 'dup@test.com',
            status: 'ok',
            provider: 'email',
          ),
        );
        final mockAuth = MockFirebaseAuth(
          mockUser: MockUser(uid: 'uid-g-dup', email: 'dup@test.com'),
        );
        final svc = FirebaseAuthService(
          auth: mockAuth,
          firestore: firestore,
          googleTokenSupplier: () async => tokens,
        );
        final res = await svc.signInWithGoogle();
        expect(res.status, 'error');
        expect(
          res.message,
          'هذا الإيميل مسجل بحساب إيميل — سجّل دخولك بالإيميل أولاً ثم اربط حساب Google من الملف الشخصي.',
        );
        final duplicateDoc =
            await firestore.collection('users').doc('uid-g-dup').get();
        expect(duplicateDoc.exists, isFalse);
        final originalDoc = await firestore
            .collection('users')
            .doc('uid-email-owner')
            .get();
        expect(originalDoc.exists, isTrue);
        expect(mockAuth.currentUser, isNull);
      });

      test('cancelled chooser returns an Arabic error', () async {
        final svc = FirebaseAuthService(
          auth: auth,
          firestore: firestore,
          googleTokenSupplier: () async => null,
        );
        final res = await svc.signInWithGoogle();
        expect(res.status, 'error');
        expect(res.message, 'تم إلغاء تسجيل الدخول عبر Google.');
      });
    });

    group('updateProfileFields', () {
      Future<FirebaseAuthService> signedInService({
        String uid = 'uid-prof',
        String email = 'prof@test.com',
        String status = 'ok',
      }) async {
        await seedUser(
          _profile(uid: uid, email: email, status: status),
        );
        final svc = serviceForUser(MockUser(uid: uid, email: email));
        final res = await svc.signIn(email, 'password123');
        expect(res.status, status);
        return svc;
      }

      test('updates realName/stream/subject and refreshes the cache',
          () async {
        final svc = await signedInService();
        final updated = await svc.updateProfileFields({
          'realName': 'اسم جديد',
          'stream': '2AS',
          'subject': 'الفيزياء',
        });
        expect(updated['realName'], 'اسم جديد');
        expect(updated['stream'], '2AS');
        expect(updated['subject'], 'الفيزياء');
        expect(updated['status'], 'ok');
        final doc = await firestore
            .collection('users')
            .doc('uid-prof')
            .get();
        final data = doc.data()!;
        expect(data['realName'], 'اسم جديد');
        expect(data['stream'], '2AS');
        expect(data['subject'], 'الفيزياء');
        expect(svc.currentEmailUser?['realName'], 'اسم جديد');
        expect(svc.currentEmailUser?['stream'], '2AS');
        await svc.signOut();
      });

      test('drops status/role keys instead of writing them', () async {
        final svc = await signedInService();
        await svc.updateProfileFields({
          'realName': 'اسم جديد',
          'status': 'banned',
          'role': 'admin',
        });
        final doc = await firestore
            .collection('users')
            .doc('uid-prof')
            .get();
        final data = doc.data()!;
        expect(data['realName'], 'اسم جديد');
        expect(data['status'], 'ok');
        expect(data['role'], 'student');
        await svc.signOut();
      });

      test('throws when no user is signed in', () async {
        expect(
          service.updateProfileFields({'realName': 'اسم'}),
          throwsA(isA<Exception>()),
        );
      });
    });

    group('anonymous auth and identities', () {
      test('ensureAnonymousAuth signs in anonymously when nobody is '
          'signed in', () async {
        expect(auth.currentUser, isNull);
        expect(await service.ensureAnonymousAuth(), isTrue);
        expect(auth.currentUser, isNotNull);
        expect(auth.currentUser!.isAnonymous, isTrue);
        // Already signed in: stays true without a second sign-in.
        expect(await service.ensureAnonymousAuth(), isTrue);
      });

      test('registerIdentity writes identities/tg_<id> (merge)', () async {
        await service.ensureAnonymousAuth();
        final uid = auth.currentUser!.uid;
        await service.registerIdentity(
          telegramId: 987654,
          realName: 'أمين بن علي',
          role: 'teacher',
        );
        final doc = await firestore
            .collection('identities')
            .doc('tg_987654')
            .get();
        final data = doc.data()!;
        expect(data['firebaseUid'], uid);
        expect(data['telegramId'], 987654);
        expect(data['realName'], 'أمين بن علي');
        expect(data['role'], 'teacher');
        expect(data['updatedAt'], isNotNull);
      });

      test('registerIdentity without a signed-in user is a no-op',
          () async {
        await service.registerIdentity(
          telegramId: 111,
          realName: 'أمين',
          role: 'student',
        );
        final doc =
            await firestore.collection('identities').doc('tg_111').get();
        expect(doc.exists, isFalse);
      });

      test('signOut clears the user and the cached profile', () async {
        await seedUser(
          _profile(uid: 'uid-out', email: 'out@test.com', status: 'ok'),
        );
        final svc = serviceForUser(
          MockUser(uid: 'uid-out', email: 'out@test.com'),
        );
        final res = await svc.signIn('out@test.com', 'password123');
        expect(res.status, 'ok');
        expect(svc.currentEmailUser, isNotNull);
        expect(svc.hasNonAnonymousUser, isTrue);
        await svc.signOut();
        expect(svc.currentEmailUser, isNull);
        expect(svc.hasNonAnonymousUser, isFalse);
      });
    });
  });
}
