// 3AM3 — backend write-path tests (ecosystem v4).
//
// The core guarantees of the v4 rewire, tested with a mocked HTTP
// client (no network, no live backend, no live Firestore):
//   * a write counts as done ONLY on HTTP 2xx;
//   * a failure surfaces an error and never claims success;
//   * a transport failure is flagged offline ([ApiException.
//     isOffline]) so the UI can show the degraded state;
//   * no direct Firestore write is ever attempted for a write;
//   * the Firebase ID token authenticates every backend call.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/config/api_config.dart';
import 'package:kism_app/services/api_service.dart';
import 'package:kism_app/services/firestore_content_service.dart';
import 'package:kism_app/services/firestore_data_service.dart';

import 'backend_test_helpers.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late BackendStub backend;

  Future<MockFirebaseAuth> signedInAuth(MockUser user) async {
    final auth = MockFirebaseAuth(mockUser: user);
    await auth.signInWithEmailAndPassword(
      email: user.email ?? 'u@test.com',
      password: 'password123',
    );
    return auth;
  }

  Future<void> seedTeacher() async {
    await firestore.collection('users').doc('uid-teacher').set({
      'uid': 'uid-teacher',
      'email': 't@test.com',
      'realName': 'الأستاذ محمد',
      'role': 'teacher',
      'stream': '3AM3',
      'subject': 'الرياضيات',
      'status': 'ok',
      'provider': 'email',
      'telegramId': null,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    backend = BackendStub();
    await seedTeacher();
  });

  GradesService gradesFor(MockFirebaseAuth auth) => GradesService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );

  Future<String> addGrade(MockFirebaseAuth auth) => gradesFor(auth).addGrade(
        studentUid: 'uid-student',
        studentName: 'التلميذ أمين',
        subject: 'الرياضيات',
        stream: '3AM3',
        examTitle: 'فرض 1',
        score: 15,
      );

  group('write succeeds only on 2xx', () {
    test('201 creates the grade and returns the backend id', () async {
      backend.handler = BackendStub.created;
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final id = await addGrade(auth);
      expect(id, 'backend-id');
      expect(backend.calls, ['POST /api/v1/grades']);
    });

    test('500 surfaces the server error and writes nothing', () async {
      backend.handler = (request) => BackendStub.error(
            request,
            status: 500,
            message: 'خطأ داخلي',
          );
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        addGrade(auth),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            contains('خطأ داخلي'),
          ),
        ),
      );
      // No success was claimed and nothing was written anywhere.
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });

    test('403 surfaces the server message', () async {
      backend.handler = (request) => BackendStub.error(
            request,
            status: 403,
            message: 'غير مصرح لك بهذه العملية.',
          );
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        addGrade(auth),
        throwsA(
          isA<ApiException>().having(
            (e) => e.message,
            'message',
            'غير مصرح لك بهذه العملية.',
          ),
        ),
      );
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });

    test('a 2xx without an id is NOT a success', () async {
      backend.handler =
          (request) => BackendStub.jsonResponse({}, 200);
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        addGrade(auth),
        throwsA(isA<Exception>()),
      );
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });
  });

  group('offline / degraded state', () {
    test('a transport failure throws an offline ApiException',
        () async {
      backend.handler = BackendStub.offline;
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        addGrade(auth),
        throwsA(
          isA<ApiException>()
              .having((e) => e.isOffline, 'isOffline', isTrue)
              .having(
                (e) => e.message,
                'message',
                contains('تعذر الاتصال بالخادم المركزي'),
              ),
        ),
      );
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });

    test('the health probe reports false when offline, true on 200',
        () async {
      backend.handler = BackendStub.offline;
      expect(await backend.api().checkBackendHealth(), isFalse);

      backend.handler =
          (request) => BackendStub.jsonResponse({'status': 'ok'}, 200);
      expect(await backend.api().checkBackendHealth(), isTrue);
    });
  });

  group('no direct Firestore write is attempted', () {
    test('grades: the projection stays empty after a backend write',
        () async {
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await addGrade(auth);
      expect((await firestore.collection('grades').get()).docs, isEmpty);
      expect(backend.calls, ['POST /api/v1/grades']);
    });

    test('an unwired service throws before touching Firestore',
        () async {
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final unwired = GradesService(firestore: firestore, auth: auth);
      await expectLater(
        unwired.addGrade(
          studentUid: 'uid-student',
          studentName: 'التلميذ أمين',
          subject: 'الرياضيات',
          stream: '3AM3',
          examTitle: 'فرض 1',
          score: 15,
        ),
        throwsA(isA<Exception>()),
      );
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });
  });

  group('Firebase ID-token auth on backend calls', () {
    test('the Firebase token wins over the Telegram token', () async {
      final api = backend.api()..token = 'telegram-token-123';
      await api.backendPost('/grades', {'score': 15});
      expect(
        backend.requests.single.headers['Authorization'],
        'Bearer firebase-id-token-test',
      );
    });

    test('the Telegram token is the fallback when no provider exists',
        () async {
      final stub = BackendStub(firebaseToken: null);
      final api = stub.api()..token = 'telegram-token-123';
      await api.backendPost('/grades', {'score': 15});
      expect(
        stub.requests.single.headers['Authorization'],
        'Bearer telegram-token-123',
      );
    });

    test('no Authorization header when neither token exists', () async {
      final stub = BackendStub(firebaseToken: null);
      await stub.api().backendPost('/grades', {'score': 15});
      expect(
        stub.requests.single.headers.containsKey('Authorization'),
        isFalse,
      );
    });
  });

  group('backend URL', () {
    test('defaults to ApiConfig.backendUrl (the bot API host)',
        () async {
      expect(ApiConfig.backendUrl, ApiConfig.baseUrl);
      final api = KismApiService();
      expect(api.backendUrl, ApiConfig.backendUrl);
    });

    test('requests target /api/v1 under the configured backend URL',
        () async {
      final api = backend.api()
        ..backendUrl = 'https://kism-backend.example.com';
      await api.backendPost('/grades', {'score': 15});
      expect(
        backend.requests.single.url.toString(),
        'https://kism-backend.example.com/api/v1/grades',
      );
    });
  });

  group('other writes go through the same path', () {
    test('chat message + markRead post to the backend', () async {
      final auth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final dataSvc = FirestoreDataService(
        firestore: firestore,
        auth: auth,
        api: backend.api(),
      );
      await dataSvc.sendMessage('chat_a_b', 'مرحباً');
      expect(
        backend.calls,
        ['POST /api/v1/chats/chat_a_b/messages'],
      );
      expect(backend.bodies.single, {'text': 'مرحباً'});
      await dataSvc.markRead('chat_a_b');
      expect(
        backend.calls.last,
        'POST /api/v1/chats/chat_a_b/read',
      );
      expect(
        (await firestore.collection('chats').get()).docs,
        isEmpty,
      );
    });

    test('admin approve posts role/stream/subject to the backend',
        () async {
      await firestore.collection('users').doc('uid-admin').set({
        'uid': 'uid-admin',
        'email': 'admin@test.com',
        'realName': 'الأدمن',
        'role': 'admin',
        'status': 'ok',
      });
      final auth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final dataSvc = FirestoreDataService(
        firestore: firestore,
        auth: auth,
        api: backend.api(),
      );
      await dataSvc.approveUser(
        'uid-p',
        role: 'teacher',
        stream: '3AM3',
        subject: 'الرياضيات',
      );
      expect(
        backend.calls,
        ['POST /api/v1/admin/users/uid-p/approve'],
      );
      expect(backend.bodies.single['role'], 'teacher');
    });
  });
}
