// 3AM3 — FileNotificationsService tests (v3.1).
//
// FakeFirebaseFirestore + MockFirebaseAuth, same doubles as the
// FirestoreDataService tests. Covers notifyAdmin (doc shape +
// defaults + validation), unread count, watch order, mark read /
// mark all read.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/file_notifications_service.dart';

void main() {
  late FakeFirebaseFirestore firestore;
  late MockFirebaseAuth auth;
  late FileNotificationsService service;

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
    );
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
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
  });

  Future<List<Map<String, dynamic>>> allDocs() async {
    final snap = await firestore.collection('fileNotifications').get();
    return snap.docs.map((d) {
      final data = Map<String, dynamic>.from(d.data());
      data['id'] = d.id;
      return data;
    }).toList();
  }

  group('notifyAdmin', () {
    test('writes the doc with the exact schema and read:false',
        () async {
      await service.notifyAdmin(
        fileId: 'doc-123',
        fileTitle: 'درس الرياضيات',
        type: 'request',
        message: 'أريد هذا الملف من فضلك.',
      );

      final docs = await allDocs();
      expect(docs, hasLength(1));
      final doc = docs.first;
      expect(doc['fileId'], 'doc-123');
      expect(doc['fileTitle'], 'درس الرياضيات');
      expect(doc['fromUid'], 'uid-student');
      expect(doc['fromName'], 'أمين بن علي');
      expect(doc['type'], 'request');
      expect(doc['message'], 'أريد هذا الملف من فضلك.');
      expect(doc['read'], isFalse);
      expect(doc['createdAt'], isA<Timestamp>());
    });

    test('falls back to "مستخدم" when no profile name exists',
        () async {
      await firestore.collection('users').doc('uid-student').delete();
      await service.notifyAdmin(
        fileId: '7',
        fileTitle: 'ملف بلا اسم',
        type: 'report',
        message: 'الرابط لا يعمل.',
      );

      final docs = await allDocs();
      expect(docs.first['fromName'], 'مستخدم');
      expect(docs.first['fileId'], '7');
      expect(docs.first['type'], 'report');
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
      expect(await allDocs(), isEmpty);
    });

    test('requires a signed-in user', () async {
      final signedOut = MockFirebaseAuth();
      final noUser = FileNotificationsService(
        firestore: firestore,
        auth: signedOut,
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
    });
  });

  group('watchAdminNotifications', () {
    test('emits newest first', () async {
      await firestore.collection('fileNotifications').add({
        'fileId': 'old',
        'fileTitle': 'قديم',
        'fromUid': 'uid-student',
        'fromName': 'أمين بن علي',
        'type': 'request',
        'message': 'الأول.',
        'createdAt':
            Timestamp.fromDate(DateTime(2026, 12, 1, 10, 0)),
        'read': true,
      });
      await firestore.collection('fileNotifications').add({
        'fileId': 'new',
        'fileTitle': 'جديد',
        'fromUid': 'uid-student',
        'fromName': 'أمين بن علي',
        'type': 'report',
        'message': 'الثاني.',
        'createdAt':
            Timestamp.fromDate(DateTime(2026, 12, 5, 10, 0)),
        'read': false,
      });

      final first = await service.watchAdminNotifications().first;
      expect(first.map((d) => d['fileId']).toList(), ['new', 'old']);
    });
  });

  group('unread count and mark read', () {
    test('counts unread, then clears after mark read', () async {
      await service.notifyAdmin(
        fileId: 'a',
        fileTitle: 'ملف أ',
        type: 'request',
        message: 'أريده.',
      );
      await service.notifyAdmin(
        fileId: 'b',
        fileTitle: 'ملف ب',
        type: 'report',
        message: 'بلاغ.',
      );

      expect(await service.unreadNotificationsCount().first, 2);

      final docs = await allDocs();
      final firstId = docs.first['id'] as String;
      await service.markNotificationRead(firstId);
      expect(await service.unreadNotificationsCount().first, 1);

      await service.markAllRead();
      expect(await service.unreadNotificationsCount().first, 0);
      final after = await allDocs();
      expect(after.every((d) => d['read'] == true), isTrue);
    });

    test('markAllRead is a no-op when there is nothing unread',
        () async {
      await service.markAllRead();
      expect(await service.unreadNotificationsCount().first, 0);
    });
  });
}
