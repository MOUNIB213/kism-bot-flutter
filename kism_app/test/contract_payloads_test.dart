// 3AM3 — Flutter <-> backend contract tests (ecosystem v4, gap 1).
//
// The mirror image of backend/tests/test_contract.py's gap-fix
// section: every payload a Flutter service sends to `/api/v1` is
// asserted byte-for-byte against the backend's Pydantic schemas,
// and every backend-shaped response (snake_case GradeOut /
// AnnouncementOut / TeacherOut / FileOut / NotificationOut /
// UserOut) is fed back through the service that consumes it.
//
// A failure here means the app would 422 or silently drop fields
// at runtime — the exact class of bug this file pins.
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:cross_file/cross_file.dart';
import 'package:kism_app/services/file_notifications_service.dart';
import 'package:kism_app/services/firebase_auth_service.dart';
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

  Future<void> seedUser({
    required String docId,
    required String role,
    String realName = 'مستخدم',
  }) async {
    await firestore.collection('users').doc(docId).set({
      'uid': docId,
      'email': '$docId@test.com',
      'realName': realName,
      'role': role,
      'stream': 'علوم تجريبية',
      'subject': role == 'teacher' ? 'الرياضيات' : '',
      'status': 'ok',
    });
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    backend = BackendStub();
    // The `users` projection: doc ids are backend user ids in v4.
    await seedUser(docId: '42', role: 'admin', realName: 'الأدمن');
    await seedUser(docId: '7', role: 'teacher', realName: 'الأستاذ محمد');
    await seedUser(docId: '9', role: 'student', realName: 'التلميذ أمين');
    // Role checks resolve the caller by their Firebase uid doc.
    await seedUser(docId: 'uid-admin', role: 'admin', realName: 'الأدمن');
    await seedUser(
      docId: 'uid-teacher',
      role: 'teacher',
      realName: 'الأستاذ محمد',
    );
  });

  GradesService gradesFor(MockFirebaseAuth auth) => GradesService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );

  group('grades: POST /api/v1/grades', () {
    test('numeric studentUid sends studentUserId + snake_case fields',
        () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'id': 5,
            'student_id': 3,
            'teacher_id': 2,
            'subject_id': null,
            'subject': 'الرياضيات',
            'exam_title': 'فرض 1',
            'score': 15.0,
            'max_score': 20.0,
            'correction_file_id': '7',
            'correction_title': 'corr.pdf',
            'created_at': '2026-12-06T10:00:00Z',
          }, 201);
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final id = await gradesFor(auth).addGrade(
        studentUid: '9',
        studentName: 'التلميذ أمين',
        subject: 'الرياضيات',
        stream: 'علوم تجريبية',
        examTitle: 'فرض 1',
        score: 15,
        correctionBotFileId: 7,
        correctionFileName: 'corr.pdf',
      );
      expect(id, '5');
      expect(backend.calls, ['POST /api/v1/grades']);
      expect(backend.bodies.single, {
        'studentUserId': 9,
        'subject': 'الرياضيات',
        'exam_title': 'فرض 1',
        'score': 15,
        'max_score': 20,
        'correction_file_id': '7',
        'correction_title': 'corr.pdf',
      });
    });

    test('Firebase-uid studentUid sends studentUid (no numeric id)',
        () async {
      backend.handler = BackendStub.created;
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await gradesFor(auth).addGrade(
        studentUid: 'firebase-student-uid',
        studentName: 'التلميذ أمين',
        subject: 'الرياضيات',
        stream: 'علوم تجريبية',
        examTitle: 'فرض 1',
        score: 14,
      );
      final body = backend.bodies.single;
      expect(body['studentUid'], 'firebase-student-uid');
      expect(body.containsKey('studentUserId'), isFalse);
      expect(body['exam_title'], 'فرض 1');
      expect(body.containsKey('examTitle'), isFalse);
      expect(body.containsKey('studentName'), isFalse);
      expect(body.containsKey('stream'), isFalse);
      expect(body.containsKey('correctionBotFileId'), isFalse);
    });
  });

  group('announcements: POST /api/v1/announcements', () {
    test('stream targeting keeps the target/stream names', () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'id': 11,
            'teacher_id': 2,
            'title': 'إعلان',
            'body': 'نص',
            'target_type': 'stream',
            'target_ids': [3],
            'created_at': '2026-12-06T10:00:00Z',
          }, 201);
      final auth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final id = await AnnouncementsService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      ).postAnnouncement(
        title: 'إعلان',
        body: 'نص',
        target: 'علوم تجريبية',
        stream: 'علوم تجريبية',
      );
      expect(id, '11');
      expect(backend.calls, ['POST /api/v1/announcements']);
      expect(backend.bodies.single, {
        'title': 'إعلان',
        'body': 'نص',
        'target': 'علوم تجريبية',
        'stream': 'علوم تجريبية',
      });
    });
  });

  group('teachers: POST /api/v1/teachers/sync', () {
    test('addTeacher uses sync (never plain POST /teachers)', () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'id': 4,
            'user_id': 8,
            'subject': 'الرياضيات',
            'bio': null,
            'created_at': '2026-12-06T10:00:00Z',
          }, 200);
      final auth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final id = await TeachersService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      ).addTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
        stream: 'علوم تجريبية',
        telegramId: 777,
      );
      expect(id, '4');
      expect(backend.calls, ['POST /api/v1/teachers/sync']);
      expect(backend.bodies.single, {
        'name': 'الأستاذ محمد',
        'subject': 'الرياضيات',
        'stream': 'علوم تجريبية',
        'telegramId': 777,
      });
    });
  });

  group('files: POST /api/v1/files', () {
    test('uploadViaBot registers the canonical FileCreate body',
        () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'id': 21,
            'uploader_id': 1,
            'firebase_uid': null,
            'subject': 'الرياضيات',
            'title': 'ملخص الدرس',
            'file_id': '7',
            'storage_msg_id': 7,
            'file_name': 'notes.pdf',
            'category': 'shared',
            'mime_type': null,
            'size_bytes': null,
            'created_at': '2026-12-06T10:00:00Z',
          }, 201);
      final auth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final svc = FirestoreDataService(
        firestore: firestore,
        auth: auth,
        api: backend.api(),
        botUploadFn: ({
          required String title,
          required String subject,
          required String category,
          required PlatformFile file,
        }) async =>
            <String, dynamic>{'ok': true},
        botListFilesFn: () async => <dynamic>[
          {
            'id': 7,
            'title': 'ملخص الدرس',
            'subject': 'الرياضيات',
            'file_name': 'notes.pdf',
          },
        ],
      );
      final docId = await svc.uploadViaBot(
        title: 'ملخص الدرس',
        subject: 'الرياضيات',
        file: _FakePlatformFile(
          name: 'notes.pdf',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      expect(docId, '21');
      expect(backend.calls, ['POST /api/v1/files']);
      expect(backend.bodies.single, {
        'title': 'ملخص الدرس',
        'subject': 'الرياضيات',
        'category': 'shared',
        'file_id': '7',
        'storage_msg_id': 7,
        'file_name': 'notes.pdf',
      });
    });
  });

  group('notifications: POST /api/v1/notifications', () {
    test('notifyAdmin posts one canonical notification per admin',
        () async {
      backend.handler = BackendStub.created;
      final auth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      final svc = FileNotificationsService(
        firestore: firestore,
        auth: auth,
        api: backend.api(),
      );
      await svc.notifyAdmin(
        fileId: 'doc-123',
        fileTitle: 'درس الرياضيات',
        type: 'request',
        message: 'أريد هذا الملف.',
      );
      expect(backend.calls, ['POST /api/v1/notifications']);
      expect(backend.bodies.single, {
        'user_id': 42,
        'title': 'درس الرياضيات',
        'body': 'أريد هذا الملف.',
        'kind': 'request',
        'payload': {'fileId': 'doc-123', 'fromUid': 'uid-student'},
      });
    });

    test('a backend-shaped NotificationOut decodes (payload kept)',
        () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'id': 31,
            'user_id': 42,
            'title': 'درس الرياضيات',
            'body': 'أريد هذا الملف.',
            'kind': 'request',
            'payload': {'fileId': 'doc-123', 'fromUid': 'uid-student'},
            'read_at': null,
            'created_at': '2026-12-06T10:00:00Z',
          }, 201);
      final api = backend.api();
      final created = await api.backendNotifyAdmin({
        'user_id': 42,
        'title': 'درس الرياضيات',
        'body': 'أريد هذا الملف.',
        'kind': 'request',
        'payload': {'fileId': 'doc-123', 'fromUid': 'uid-student'},
      });
      expect(created['id'], 31);
      expect((created['payload'] as Map)['fileId'], 'doc-123');
    });
  });

  group('profile: PATCH /api/v1/users/me response', () {
    test('a snake_case UserOut refreshes the cached profile', () async {
      await seedUser(
        docId: 'uid-prof',
        role: 'student',
        realName: 'اسم قديم',
      );
      final mockAuth = MockFirebaseAuth(
        mockUser: MockUser(uid: 'uid-prof', email: 'prof@test.com'),
      );
      await mockAuth.signInWithEmailAndPassword(
        email: 'prof@test.com',
        password: 'password123',
      );
      backend.handler = (request) => BackendStub.jsonResponse({
            'id': 9,
            'email': 'prof@test.com',
            'real_name': 'اسم جديد من الخادم',
            'username': null,
            'stream': '2AS',
            'subject': 'الفيزياء',
            'status': 'ok',
            'roles': ['teacher'],
            'created_at': '2026-12-06T10:00:00Z',
          }, 200);
      final svc = FirebaseAuthService(
        auth: mockAuth,
        firestore: firestore,
        api: backend.api(),
      );
      final updated = await svc.updateProfileFields({
        'realName': 'اسم جديد من الخادم',
        'stream': '2AS',
        'subject': 'الفيزياء',
      });
      expect(backend.calls, ['PATCH /api/v1/users/me']);
      expect(backend.bodies.single['realName'], 'اسم جديد من الخادم');
      // The backend's snake_case answer must win over the stale
      // cached camelCase name — the pre-fix merge kept the old one.
      expect(updated['realName'], 'اسم جديد من الخادم');
      expect(updated['stream'], '2AS');
      expect(updated['subject'], 'الفيزياء');
      expect(updated['role'], 'teacher');
      await svc.signOut();
    });
  });
}

final class _FakePlatformFile extends PlatformFile {
  _FakePlatformFile({required this.name, required this.bytes});

  @override
  final String name;
  final Uint8List bytes;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Stream<Uint8List> readAsByteStream() => Stream.value(bytes);

  @override
  Future<int?> length() async => bytes.length;

  @override
  int? lengthSync() => bytes.length;

  @override
  Uri get uri => Uri.parse('file:///tmp/$name');

  @override
  XFile get xFile => XFile.fromData(bytes, name: name);
}
