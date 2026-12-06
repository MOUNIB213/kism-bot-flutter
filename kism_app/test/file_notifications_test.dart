// 3AM3 — FileNotificationsService tests (v3.1; v4 backend writes).
//
// FakeFirebaseFirestore + MockFirebaseAuth, same doubles as the
// FirestoreDataService tests.
//
// Ecosystem v4: reads still come from the Firestore projection
// (seeded directly here), but notifyAdmin / mark read go through
// the central backend — tests assert the exact `/api/v1` request
// and that the fake Firestore projection is left untouched.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/file_notifications_service.dart';

import 'backend_test_helpers.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late MockFirebaseAuth auth;
  late FileNotificationsService service;
  late BackendStub backend;

  Future<void> signInAs({
    required String uid,
    required String email,
  }) async {
    auth = MockFirebaseAuth(
      mockUser: MockUser(uid: uid, email: email),
    );
    // MockFirebaseAuth only exposes currentUser after a sign-in call.
    await auth.signInWithEmailAndPassword(
      email: email,
      password: 'password123',
    );
    service = FileNotificationsService(
      firestore: firestore,
      auth: auth,
      api: backend.api(),
    );
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    backend = BackendStub();
    await signInAs(uid: 'uid-student', email: 'student@test.com');
    await firestore.collection('users').doc('uid-student').set({
      'uid': 'uid-student',
      'email': 'student@test.com',
      'realName': 'أمين بن علي',
      'role': 'student',
      'stream': '3AM3',
      'subject': '',
      'status': 'ok',
    });
    // The admin the notification is addressed to: the doc id is
    // the admin's backend user id (v4 projection).
    await firestore.collection('users').doc('42').set({
      'uid': '42',
      'email': 'admin@test.com',
      'realName': 'الأدمن',
      'role': 'admin',
      'stream': '',
      'subject': '',
      'status': 'ok',
    });
  });

  Future<List<Map<String, dynamic>>> allDocs() async {
    final snap = await firestore.collection('fileNotifications').get();
    return snap.docs.map((d) {
      final data = Map<String, dynamic>.from(d.data());
      data['id'] = d.id;
      return data;
    }).toList();
  }

  Future<String> seedNotification({
    required String fileId,
    required String fileTitle,
    String type = 'request',
    String message = 'رسالة.',
    bool read = false,
    DateTime? createdAt,
  }) async {
    final ref = await firestore.collection('fileNotifications').add({
      'fileId': fileId,
      'fileTitle': fileTitle,
      'fromUid': 'uid-student',
      'fromName': 'أمين بن علي',
      'type': type,
      'message': message,
      'createdAt': Timestamp.fromDate(
        createdAt ?? DateTime(2026, 12, 5, 10, 0),
      ),
      'read': read,
    });
    return ref.id;
  }

  group('notifyAdmin', () {
    test('posts to the backend; the server stamps the sender',
        () async {
      await service.notifyAdmin(
        fileId: 'doc-123',
        fileTitle: 'درس الرياضيات',
        type: 'request',
        message: 'أريد هذا الملف من فضلك.',
      );

      expect(backend.calls, ['POST /api/v1/notifications']);
      // Gap-1 fix: the canonical NotificationCreate body — the old
      // {fileId, fileTitle, type, message} body was a 422 (no
      // user_id/title). The admin id comes from the `users`
      // projection (doc '42' seeded in setUp).
      expect(backend.bodies.single, {
        'user_id': 42,
        'title': 'درس الرياضيات',
        'body': 'أريد هذا الملف من فضلك.',
        'kind': 'request',
        'payload': {'fileId': 'doc-123', 'fromUid': 'uid-student'},
      });
      expect(
        backend.requests.single.headers['Authorization'],
        'Bearer firebase-id-token-test',
      );
      // No direct Firestore write was attempted.
      expect(await allDocs(), isEmpty);
    });

    test('works without a profile document (server derives the name)',
        () async {
      await firestore.collection('users').doc('uid-student').delete();
      await service.notifyAdmin(
        fileId: '7',
        fileTitle: 'ملف بلا اسم',
        type: 'report',
        message: 'الرابط لا يعمل.',
      );

      expect(backend.calls, ['POST /api/v1/notifications']);
      expect(backend.bodies.single['user_id'], 42);
      expect(backend.bodies.single['title'], 'ملف بلا اسم');
      expect(backend.bodies.single['kind'], 'report');
      expect(backend.bodies.single['payload'], {
        'fileId': '7',
        'fromUid': 'uid-student',
      });
      expect(await allDocs(), isEmpty);
    });

    test('throws a clear error when no admin exists (no HTTP call)',
        () async {
      await firestore.collection('users').doc('42').delete();
      await expectLater(
        service.notifyAdmin(
          fileId: 'doc-1',
          fileTitle: 'درس',
          type: 'request',
          message: 'رسالة.',
        ),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('الأدمن'),
          ),
        ),
      );
      expect(backend.requests, isEmpty);
      expect(await allDocs(), isEmpty);
    });

    test('rejects an empty message', () async {
      await expectLater(
        service.notifyAdmin(
          fileId: 'doc-1',
          fileTitle: 'درس',
          type: 'request',
          message: '   ',
        ),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
      expect(await allDocs(), isEmpty);
    });

    test('rejects an unknown type', () async {
      await expectLater(
        service.notifyAdmin(
          fileId: 'doc-1',
          fileTitle: 'درس',
          type: 'other',
          message: 'رسالة.',
        ),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
      expect(await allDocs(), isEmpty);
    });

    test('requires a signed-in user', () async {
      final signedOut = MockFirebaseAuth();
      final noUser = FileNotificationsService(
        firestore: firestore,
        auth: signedOut,
        api: backend.api(),
      );
      await expectLater(
        noUser.notifyAdmin(
          fileId: 'doc-1',
          fileTitle: 'درس',
          type: 'request',
          message: 'رسالة.',
        ),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
    });
  });

  group('watchAdminNotifications', () {
    test('emits newest first', () async {
      await seedNotification(
        fileId: 'old',
        fileTitle: 'قديم',
        message: 'الأول.',
        read: true,
        createdAt: DateTime(2026, 12, 1, 10, 0),
      );
      await seedNotification(
        fileId: 'new',
        fileTitle: 'جديد',
        type: 'report',
        message: 'الثاني.',
        createdAt: DateTime(2026, 12, 5, 10, 0),
      );

      final first = await service.watchAdminNotifications().first;
      expect(first.map((d) => d['fileId']).toList(), ['new', 'old']);
    });
  });

  group('unread count and mark read', () {
    test('counts unread from the projection', () async {
      await seedNotification(fileId: 'a', fileTitle: 'ملف أ');
      await seedNotification(
        fileId: 'b',
        fileTitle: 'ملف ب',
        type: 'report',
        message: 'بلاغ.',
      );

      expect(await service.unreadNotificationsCount().first, 2);
    });

    test('markNotificationRead posts to the backend', () async {
      final id = await seedNotification(fileId: 'a', fileTitle: 'ملف أ');
      await seedNotification(fileId: 'b', fileTitle: 'ملف ب');

      await service.markNotificationRead(id);
      expect(
        backend.calls,
        ['POST /api/v1/notifications/$id/read'],
      );
      // The projection is untouched by the client; once the backend
      // write lands, the count drops.
      await firestore
          .collection('fileNotifications')
          .doc(id)
          .update({'read': true});
      expect(await service.unreadNotificationsCount().first, 1);
    });

    test('markAllRead posts to the backend', () async {
      await seedNotification(fileId: 'a', fileTitle: 'ملف أ');
      await seedNotification(fileId: 'b', fileTitle: 'ملف ب');

      await service.markAllRead();
      expect(backend.calls, ['POST /api/v1/notifications/read-all']);
    });

    test('markAllRead posts even when there is nothing unread',
        () async {
      await service.markAllRead();
      expect(backend.calls, ['POST /api/v1/notifications/read-all']);
      expect(await service.unreadNotificationsCount().first, 0);
    });
  });
}
