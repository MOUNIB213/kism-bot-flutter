// 3AM3 — Firestore content services tests (v3.1, bot-independence;
// v4 backend writes).
//
// FakeFirebaseFirestore + MockFirebaseAuth (same doubles as the
// Stage 2b data-service tests). Roles are established by seeding
// the `users` documents — the services read the role from the
// caller's users doc (cached email profile first, doc fallback).
//
// Ecosystem v4: reads still come from the Firestore projection
// (seeded directly here), but every WRITE goes through the central
// backend — tests assert the exact `/api/v1` request (path, method,
// JSON body, Firebase ID-token header) and that the fake Firestore
// projection is left untouched by the write (no direct write is
// ever attempted).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/firestore_content_service.dart';

import 'backend_test_helpers.dart';

Map<String, dynamic> _profile({
  required String uid,
  required String email,
  required String status,
  String realName = 'أمين بن علي',
  String role = 'student',
  String stream = '3AM3',
  String subject = '',
}) {
  return {
    'uid': uid,
    'email': email,
    'realName': realName,
    'role': role,
    'stream': stream,
    'subject': subject,
    'status': status,
    'provider': 'email',
    'telegramId': null,
    'createdAt': FieldValue.serverTimestamp(),
  };
}

void main() {
  late FakeFirebaseFirestore firestore;
  late BackendStub backend;

  Future<MockFirebaseAuth> signedInAuth(MockUser user) async {
    final auth = MockFirebaseAuth(mockUser: user);
    // MockFirebaseAuth only exposes currentUser after a sign-in call.
    await auth.signInWithEmailAndPassword(
      email: user.email ?? 'u@test.com',
      password: 'password123',
    );
    return auth;
  }

  Future<void> seedUser({
    required String uid,
    required String email,
    String role = 'student',
    String status = 'ok',
    String realName = 'أمين بن علي',
    String subject = '',
  }) async {
    await firestore.collection('users').doc(uid).set(
          _profile(
            uid: uid,
            email: email,
            status: status,
            realName: realName,
            role: role,
            subject: subject,
          ),
        );
  }

  GradesService gradesFor(MockFirebaseAuth auth) => GradesService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );
  AnnouncementsService announcementsFor(MockFirebaseAuth auth) =>
      AnnouncementsService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );
  TeachersService teachersFor(MockFirebaseAuth auth) => TeachersService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );
  AdminStatsService statsFor(MockFirebaseAuth auth) => AdminStatsService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );
  ChannelsConfigService channelsFor(MockFirebaseAuth auth) =>
      ChannelsConfigService(
        firestore: firestore,
        auth: auth,
        backend: backend.api(),
      );

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    backend = BackendStub();
    await seedUser(
      uid: 'uid-admin',
      email: 'admin@test.com',
      role: 'admin',
      realName: 'الأدمن',
    );
    await seedUser(
      uid: 'uid-teacher',
      email: 't@test.com',
      role: 'teacher',
      realName: 'الأستاذ محمد',
      subject: 'الرياضيات',
    );
    await seedUser(
      uid: 'uid-teacher2',
      email: 't2@test.com',
      role: 'teacher',
      realName: 'الأستاذة سارة',
      subject: 'الفيزياء',
    );
    await seedUser(
      uid: 'uid-student',
      email: 's@test.com',
      role: 'student',
      realName: 'التلميذ أمين',
    );
    await seedUser(
      uid: 'uid-student2',
      email: 's2@test.com',
      role: 'student',
      realName: 'التلميذة ليلى',
    );
  });

  group('grades', () {
    test('teacher adds a grade via the backend; no Firestore write',
        () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final teacherGrades = gradesFor(teacherAuth);
      final gradeId = await teacherGrades.addGrade(
        studentUid: 'uid-student',
        studentName: 'التلميذ أمين',
        subject: 'الرياضيات',
        stream: '3AM3',
        examTitle: 'فرض 1',
        score: 15.5,
        correctionBotFileId: 42,
        correctionFileName: 'correction.pdf',
      );
      expect(gradeId, 'backend-id');
      expect(backend.calls, ['POST /api/v1/grades']);
      final body = backend.bodies.single;
      // Gap-1 fix: the canonical GradeCreate body.
      expect(body['studentUid'], 'uid-student');
      expect(body['subject'], 'الرياضيات');
      expect(body['exam_title'], 'فرض 1');
      expect(body['score'], 15.5);
      expect(body['max_score'], 20);
      expect(body['correction_file_id'], '42');
      expect(body['correction_title'], 'correction.pdf');
      expect(body.containsKey('studentName'), isFalse);
      expect(body.containsKey('stream'), isFalse);
      expect(body.containsKey('examTitle'), isFalse);
      expect(body.containsKey('correctionBotFileId'), isFalse);
      expect(body.containsKey('correctionFileName'), isFalse);
      expect(
        backend.requests.single.headers['Authorization'],
        'Bearer firebase-id-token-test',
      );
      // No direct Firestore write was attempted.
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });

    test('read scoping is per role (projection, seeded directly)',
        () async {
      await firestore.collection('grades').add({
        'studentUid': 'uid-student',
        'studentName': 'التلميذ أمين',
        'subject': 'الرياضيات',
        'stream': '3AM3',
        'examTitle': 'فرض 1',
        'score': 15.5,
        'teacherUid': 'uid-teacher',
        'teacherName': 'الأستاذ محمد',
        'createdAt': FieldValue.serverTimestamp(),
      });

      // The owning student sees it.
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        gradesFor(studentAuth).watchGradesForCurrentUser(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) => list.length == 1,
          ),
        ),
      );

      // Another student does not see it.
      final student2Auth = await signedInAuth(
        MockUser(uid: 'uid-student2', email: 's2@test.com'),
      );
      await expectLater(
        gradesFor(student2Auth).watchGradesForCurrentUser(),
        emits(isEmpty),
      );

      // The posting teacher sees it.
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        gradesFor(teacherAuth).watchGradesForCurrentUser(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) => list.length == 1,
          ),
        ),
      );

      // Another teacher does not see it.
      final teacher2Auth = await signedInAuth(
        MockUser(uid: 'uid-teacher2', email: 't2@test.com'),
      );
      await expectLater(
        gradesFor(teacher2Auth).watchGradesForCurrentUser(),
        emits(isEmpty),
      );

      // The admin sees everything.
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      await expectLater(
        gradesFor(adminAuth).watchGradesForCurrentUser(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) => list.length == 1,
          ),
        ),
      );
    });

    test('a student cannot add a grade; score must be 0..20', () async {
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      final studentGrades = gradesFor(studentAuth);
      await expectLater(
        studentGrades.addGrade(
          studentUid: 'uid-student2',
          studentName: 'التلميذة ليلى',
          subject: 'الرياضيات',
          stream: '3AM3',
          examTitle: 'فرض 1',
          score: 12,
        ),
        throwsA(isA<Exception>()),
      );
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        gradesFor(teacherAuth).addGrade(
          studentUid: 'uid-student',
          studentName: 'التلميذ أمين',
          subject: 'الرياضيات',
          stream: '3AM3',
          examTitle: 'فرض 1',
          score: 21,
        ),
        throwsA(isA<Exception>()),
      );
      // Local validation fails before any HTTP call or Firestore write.
      expect(backend.requests, isEmpty);
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });

    test('a backend failure surfaces an error and writes nothing',
        () async {
      backend.handler =
          (request) => BackendStub.error(request, status: 500);
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await expectLater(
        gradesFor(teacherAuth).addGrade(
          studentUid: 'uid-student',
          studentName: 'التلميذ أمين',
          subject: 'الرياضيات',
          stream: '3AM3',
          examTitle: 'فرض 1',
          score: 14,
        ),
        throwsA(isA<Exception>()),
      );
      expect((await firestore.collection('grades').get()).docs, isEmpty);
    });

    test('deleteGrade: owning teacher and admin can, others cannot',
        () async {
      // Seeded projection doc (the ownership pre-check reads it).
      final seeded = await firestore.collection('grades').add({
        'studentUid': 'uid-student',
        'subject': 'الرياضيات',
        'examTitle': 'فرض 1',
        'score': 14,
        'teacherUid': 'uid-teacher',
        'createdAt': FieldValue.serverTimestamp(),
      });
      final gradeId = seeded.id;

      // Another teacher cannot delete it (local pre-check, no HTTP).
      final teacher2Auth = await signedInAuth(
        MockUser(uid: 'uid-teacher2', email: 't2@test.com'),
      );
      await expectLater(
        gradesFor(teacher2Auth).deleteGrade(gradeId),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
      expect(
        (await firestore.collection('grades').doc(gradeId).get()).exists,
        isTrue,
      );

      // The admin can delete it: DELETE hits the backend, and the
      // projection doc is left untouched (the backend owns it).
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      await gradesFor(adminAuth).deleteGrade(gradeId);
      expect(backend.calls, ['DELETE /api/v1/grades/$gradeId']);
      expect(
        (await firestore.collection('grades').doc(gradeId).get()).exists,
        isTrue,
      );

      // The owning teacher can delete their own grade.
      backend.requests.clear();
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await gradesFor(teacherAuth).deleteGrade(gradeId);
      expect(backend.calls, ['DELETE /api/v1/grades/$gradeId']);
    });
  });

  group('announcements', () {
    test('teacher posts via the backend; everyone reads the projection',
        () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final teacherAnn = announcementsFor(teacherAuth);
      final annId = await teacherAnn.postAnnouncement(
        title: 'امتحان يوم الأحد',
        body: 'راجعوا الدروس من 1 إلى 5.',
        target: 'all',
      );
      expect(annId, 'backend-id');
      expect(backend.calls, ['POST /api/v1/announcements']);
      expect(backend.bodies.single['title'], 'امتحان يوم الأحد');
      expect(backend.bodies.single['target'], 'all');
      expect(backend.bodies.single['stream'], isNull);
      expect(
        (await firestore.collection('announcements').get()).docs,
        isEmpty,
      );

      // A student reads the projection (seeded directly).
      await firestore.collection('announcements').add({
        'title': 'امتحان يوم الأحد',
        'body': 'راجعوا الدروس من 1 إلى 5.',
        'authorUid': 'uid-teacher',
        'authorName': 'الأستاذ محمد',
        'target': 'all',
        'stream': null,
        'createdAt': FieldValue.serverTimestamp(),
      });
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        announcementsFor(studentAuth).watchAnnouncements(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 1 &&
                list.first['title'] == 'امتحان يوم الأحد',
          ),
        ),
      );

      // A student cannot post or delete (local checks, no HTTP).
      backend.requests.clear();
      final studentAnn = announcementsFor(studentAuth);
      await expectLater(
        studentAnn.postAnnouncement(
          title: 'x',
          body: 'y',
          target: 'all',
        ),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        studentAnn.deleteAnnouncement('any-id'),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);

      // The author deletes it via the backend.
      final seeded = await firestore
          .collection('announcements')
          .where('title', isEqualTo: 'امتحان يوم الأحد')
          .limit(1)
          .get();
      final seededId = seeded.docs.first.id;
      await teacherAnn.deleteAnnouncement(seededId);
      expect(
        backend.calls,
        ['DELETE /api/v1/announcements/$seededId'],
      );

      // An admin can delete someone else's announcement.
      backend.requests.clear();
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      await announcementsFor(adminAuth).deleteAnnouncement(seededId);
      expect(
        backend.calls,
        ['DELETE /api/v1/announcements/$seededId'],
      );
    });
  });

  group('teachers', () {
    test('admin adds / lists / removes via the backend; '
        'non-admin cannot write', () async {
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final adminTeachers = teachersFor(adminAuth);
      final teacherId = await adminTeachers.addTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
        stream: '3AM3',
        telegramId: 777,
      );
      expect(teacherId, 'backend-id');
      // Gap-1 fix: addTeacher goes through /teachers/sync — plain
      // POST /teachers needs a backend user_id the admin never has.
      expect(backend.calls, ['POST /api/v1/teachers/sync']);
      expect(backend.bodies.single['name'], 'الأستاذ محمد');
      expect(backend.bodies.single['subject'], 'الرياضيات');
      expect(backend.bodies.single['telegramId'], 777);
      expect(backend.bodies.single.containsKey('firebaseUid'), isFalse);
      expect(
        (await firestore.collection('teachers').get()).docs,
        isEmpty,
      );

      // A student sees the directory (projection, seeded directly).
      await firestore.collection('teachers').add({
        'name': 'الأستاذ محمد',
        'subject': 'الرياضيات',
        'stream': '3AM3',
        'firebaseUid': null,
        'telegramId': 777,
        'createdAt': FieldValue.serverTimestamp(),
      });
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        teachersFor(studentAuth).watchTeachers(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 1 &&
                list.first['name'] == 'الأستاذ محمد',
          ),
        ),
      );

      // A student cannot add or remove (local checks, no HTTP).
      backend.requests.clear();
      final studentTeachers = teachersFor(studentAuth);
      await expectLater(
        studentTeachers.addTeacher(name: 'x', subject: 'y'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        studentTeachers.removeTeacher(teacherId),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);

      // The admin removes it via the backend.
      await adminTeachers.removeTeacher(teacherId);
      expect(backend.calls, ['DELETE /api/v1/teachers/$teacherId']);
    });
  });

  group('admin stats', () {
    test('getOverview counts users / files / grades / announcements',
        () async {
      await seedUser(
        uid: 'uid-pending',
        email: 'p@test.com',
        role: 'student',
        status: 'pending',
        realName: 'تلميذ بانتظار القبول',
      );
      await firestore.collection('classFiles').add({
        'title': 'ملخص',
        'subject': 'الرياضيات',
        'createdAt': FieldValue.serverTimestamp(),
      });
      await firestore.collection('classFiles').add({
        'title': 'درس',
        'subject': 'الفيزياء',
        'createdAt': FieldValue.serverTimestamp(),
      });
      // Seed the projection directly (writes go through the backend).
      await firestore.collection('grades').add({
        'studentUid': 'uid-student',
        'teacherUid': 'uid-teacher',
        'score': 15,
        'createdAt': FieldValue.serverTimestamp(),
      });
      await firestore.collection('announcements').add({
        'title': 'إعلان',
        'authorUid': 'uid-teacher',
        'createdAt': FieldValue.serverTimestamp(),
      });

      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final overview = await statsFor(adminAuth).getOverview();
      // Seeded: admin + 2 teachers + 2 students + 1 pending student.
      expect(overview['users'], 6);
      expect(overview['students'], 3);
      expect(overview['teachers'], 2);
      expect(overview['pending'], 1);
      expect(overview['files'], 2);
      expect(overview['grades'], 1);
      expect(overview['announcements'], 1);
    });

    test('a non-admin cannot read the overview', () async {
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        statsFor(studentAuth).getOverview(),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('channels config', () {
    test('admin saves via the backend; everyone reads the projection',
        () async {
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      final adminChannels = channelsFor(adminAuth);
      await adminChannels.saveChannels(
        publicTitle: 'القناة العامة للقسم',
        publicInvite: 'https://t.me/public_class',
        teachersTitle: 'قناة الأساتذة',
        teachersInvite: 'https://t.me/teachers_only',
      );
      expect(backend.calls, ['POST /api/v1/config/channels']);
      expect(
        backend.bodies.single['publicTitle'],
        'القناة العامة للقسم',
      );
      expect(
        backend.bodies.single['publicInvite'],
        'https://t.me/public_class',
      );
      expect(
        (await firestore.collection('config').doc('channels').get())
            .exists,
        isFalse,
      );

      await firestore.collection('config').doc('channels').set({
        'publicTitle': 'القناة العامة للقسم',
        'publicInvite': 'https://t.me/public_class',
        'teachersTitle': 'قناة الأساتذة',
        'teachersInvite': 'https://t.me/teachers_only',
      });
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        channelsFor(studentAuth).watchChannels(),
        emits(
          predicate<Map<String, dynamic>>(
            (map) => map['publicInvite'] == 'https://t.me/public_class',
          ),
        ),
      );
      backend.requests.clear();
      await expectLater(
        channelsFor(studentAuth).saveChannels(
          publicTitle: 'x',
          publicInvite: 'y',
          teachersTitle: 'z',
          teachersInvite: 'w',
        ),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
    });

    test('watchChannels emits an empty map before any save', () async {
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        channelsFor(studentAuth).watchChannels(),
        emits(isEmpty),
      );
    });
  });

  group('teachers syncSelfTeacher (v3.1, v4 backend)', () {
    test('sync posts to the backend with the teacher data', () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await teachersFor(teacherAuth).syncSelfTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
        stream: '3AM3',
      );
      expect(backend.calls, ['POST /api/v1/teachers/sync']);
      expect(backend.bodies.single['name'], 'الأستاذ محمد');
      expect(backend.bodies.single['subject'], 'الرياضيات');
      expect(backend.bodies.single['stream'], '3AM3');
      // The server does the upsert — no Firestore write here.
      expect((await firestore.collection('teachers').get()).docs, isEmpty);
    });

    test('second sync posts again (server dedupes by uid)', () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final svc = teachersFor(teacherAuth);
      await svc.syncSelfTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
      );
      await svc.syncSelfTeacher(
        name: 'الأستاذ محمد',
        subject: 'الفيزياء',
      );
      expect(backend.calls, [
        'POST /api/v1/teachers/sync',
        'POST /api/v1/teachers/sync',
      ]);
      expect(backend.bodies[1]['subject'], 'الفيزياء');
    });

    test('sync carries the telegram id for server-side linking',
        () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await teachersFor(teacherAuth).syncSelfTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
        telegramId: 777,
      );
      expect(backend.bodies.single['telegramId'], 777);
    });

    test('a student cannot sync a teacher entry', () async {
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        teachersFor(studentAuth).syncSelfTeacher(
          name: 'التلميذ أمين',
          subject: 'الرياضيات',
        ),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
    });
  });
}
