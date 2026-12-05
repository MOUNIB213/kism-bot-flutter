// 3AM3 — Firestore content services tests (v3.1, bot-independence).
//
// FakeFirebaseFirestore + MockFirebaseAuth (same doubles as the
// Stage 2b data-service tests). Roles are established by seeding
// the `users` documents — the services read the role from the
// caller's users doc (cached email profile first, doc fallback).
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/firestore_content_service.dart';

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

  GradesService gradesFor(MockFirebaseAuth auth) =>
      GradesService(firestore: firestore, auth: auth);
  AnnouncementsService announcementsFor(MockFirebaseAuth auth) =>
      AnnouncementsService(firestore: firestore, auth: auth);
  TeachersService teachersFor(MockFirebaseAuth auth) =>
      TeachersService(firestore: firestore, auth: auth);
  AdminStatsService statsFor(MockFirebaseAuth auth) =>
      AdminStatsService(firestore: firestore, auth: auth);
  ChannelsConfigService channelsFor(MockFirebaseAuth auth) =>
      ChannelsConfigService(firestore: firestore, auth: auth);

  setUp(() async {
    firestore = FakeFirebaseFirestore();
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
    test('teacher adds a grade; scoping is per role', () async {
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
      expect(gradeId, isNotEmpty);
      final doc =
          await firestore.collection('grades').doc(gradeId).get();
      final data = doc.data()!;
      expect(data['studentUid'], 'uid-student');
      expect(data['studentName'], 'التلميذ أمين');
      expect(data['subject'], 'الرياضيات');
      expect(data['examTitle'], 'فرض 1');
      expect(data['score'], 15.5);
      expect(data['teacherUid'], 'uid-teacher');
      expect(data['teacherName'], 'الأستاذ محمد');
      expect(data['correctionBotFileId'], 42);
      expect(data['correctionFileName'], 'correction.pdf');

      // The owning student sees it.
      final studentAuth = await signedInAuth(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        gradesFor(studentAuth).watchGradesForCurrentUser(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) => list.length == 1 && list.first['id'] == gradeId,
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
      await expectLater(
        teacherGrades.watchGradesForCurrentUser(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) => list.length == 1 && list.first['id'] == gradeId,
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
            (list) => list.length == 1 && list.first['id'] == gradeId,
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
      final snap = await firestore.collection('grades').get();
      expect(snap.docs, isEmpty);
    });

    test('deleteGrade: owning teacher and admin can, others cannot',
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
        score: 14,
      );

      // Another teacher cannot delete it.
      final teacher2Auth = await signedInAuth(
        MockUser(uid: 'uid-teacher2', email: 't2@test.com'),
      );
      await expectLater(
        gradesFor(teacher2Auth).deleteGrade(gradeId),
        throwsA(isA<Exception>()),
      );
      expect(
        (await firestore.collection('grades').doc(gradeId).get()).exists,
        isTrue,
      );

      // The admin can delete it.
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      await gradesFor(adminAuth).deleteGrade(gradeId);
      expect(
        (await firestore.collection('grades').doc(gradeId).get()).exists,
        isFalse,
      );

      // The owning teacher can delete their own grade.
      final gradeId2 = await teacherGrades.addGrade(
        studentUid: 'uid-student',
        studentName: 'التلميذ أمين',
        subject: 'الرياضيات',
        stream: '3AM3',
        examTitle: 'فرض 2',
        score: 16,
      );
      await teacherGrades.deleteGrade(gradeId2);
      expect(
        (await firestore.collection('grades').doc(gradeId2).get()).exists,
        isFalse,
      );
    });
  });

  group('announcements', () {
    test('teacher posts; everyone reads; author/admin delete', () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      final teacherAnn = announcementsFor(teacherAuth);
      final annId = await teacherAnn.postAnnouncement(
        title: 'امتحان يوم الأحد',
        body: 'راجعوا الدروس من 1 إلى 5.',
        target: 'all',
      );
      expect(annId, isNotEmpty);
      final doc = await firestore
          .collection('announcements')
          .doc(annId)
          .get();
      expect(doc.data()?['authorUid'], 'uid-teacher');
      expect(doc.data()?['authorName'], 'الأستاذ محمد');
      expect(doc.data()?['target'], 'all');
      expect(doc.data()?['stream'], isNull);

      // A student reads it.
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

      // A student cannot post or delete.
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
        studentAnn.deleteAnnouncement(annId),
        throwsA(isA<Exception>()),
      );
      expect(
        (await firestore.collection('announcements').doc(annId).get())
            .exists,
        isTrue,
      );

      // The author deletes it.
      await teacherAnn.deleteAnnouncement(annId);
      expect(
        (await firestore.collection('announcements').doc(annId).get())
            .exists,
        isFalse,
      );

      // An admin can delete someone else's announcement.
      final annId2 = await teacherAnn.postAnnouncement(
        title: 'إعلان ثانٍ',
        body: 'نص الإعلان.',
        target: '3AM3',
        stream: '3AM3',
      );
      final adminAuth = await signedInAuth(
        MockUser(uid: 'uid-admin', email: 'admin@test.com'),
      );
      await announcementsFor(adminAuth).deleteAnnouncement(annId2);
      expect(
        (await firestore.collection('announcements').doc(annId2).get())
            .exists,
        isFalse,
      );
    });
  });

  group('teachers', () {
    test('admin adds / lists / removes; non-admin cannot write',
        () async {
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
      expect(teacherId, isNotEmpty);
      final doc = await firestore
          .collection('teachers')
          .doc(teacherId)
          .get();
      expect(doc.data()?['name'], 'الأستاذ محمد');
      expect(doc.data()?['subject'], 'الرياضيات');
      expect(doc.data()?['telegramId'], 777);
      expect(doc.data()?['firebaseUid'], isNull);

      // A student sees the directory.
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

      // A student cannot add or remove.
      final studentTeachers = teachersFor(studentAuth);
      await expectLater(
        studentTeachers.addTeacher(name: 'x', subject: 'y'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        studentTeachers.removeTeacher(teacherId),
        throwsA(isA<Exception>()),
      );
      expect(
        (await firestore.collection('teachers').doc(teacherId).get())
            .exists,
        isTrue,
      );

      // The admin removes it.
      await adminTeachers.removeTeacher(teacherId);
      expect(
        (await firestore.collection('teachers').doc(teacherId).get())
            .exists,
        isFalse,
      );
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
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await gradesFor(teacherAuth).addGrade(
        studentUid: 'uid-student',
        studentName: 'التلميذ أمين',
        subject: 'الرياضيات',
        stream: '3AM3',
        examTitle: 'فرض 1',
        score: 15,
      );
      await announcementsFor(teacherAuth).postAnnouncement(
        title: 'إعلان',
        body: 'نص.',
        target: 'all',
      );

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
    test('admin saves; everyone reads; non-admin cannot save',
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
      final doc = await firestore
          .collection('config')
          .doc('channels')
          .get();
      expect(doc.data()?['publicTitle'], 'القناة العامة للقسم');
      expect(doc.data()?['publicInvite'], 'https://t.me/public_class');
      expect(doc.data()?['teachersTitle'], 'قناة الأساتذة');
      expect(doc.data()?['teachersInvite'], 'https://t.me/teachers_only');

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
      await expectLater(
        channelsFor(studentAuth).saveChannels(
          publicTitle: 'x',
          publicInvite: 'y',
          teachersTitle: 'z',
          teachersInvite: 'w',
        ),
        throwsA(isA<Exception>()),
      );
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

  group('teachers syncSelfTeacher (v3.1)', () {
    test('creates a directory entry linked to the teacher uid', () async {
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await teachersFor(teacherAuth).syncSelfTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
        stream: '3AM3',
      );
      final snap =
          await firestore.collection('teachers').get();
      expect(snap.docs, hasLength(1));
      expect(snap.docs.first.data()['firebaseUid'], 'uid-teacher');
      expect(snap.docs.first.data()['name'], 'الأستاذ محمد');
    });

    test('second sync updates the same entry instead of duplicating',
        () async {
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
      final snap =
          await firestore.collection('teachers').get();
      expect(snap.docs, hasLength(1));
      expect(snap.docs.first.data()['subject'], 'الفيزياء');
    });

    test('links an admin-added entry by telegram id', () async {
      await firestore.collection('teachers').add({
        'name': 'الأستاذ محمد',
        'subject': 'الرياضيات',
        'stream': '3AM3',
        'firebaseUid': null,
        'telegramId': 777,
        'createdAt': FieldValue.serverTimestamp(),
      });
      final teacherAuth = await signedInAuth(
        MockUser(uid: 'uid-teacher', email: 't@test.com'),
      );
      await teachersFor(teacherAuth).syncSelfTeacher(
        name: 'الأستاذ محمد',
        subject: 'الرياضيات',
        telegramId: 777,
      );
      final snap =
          await firestore.collection('teachers').get();
      expect(snap.docs, hasLength(1));
      expect(snap.docs.first.data()['firebaseUid'], 'uid-teacher');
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
    });
  });
}
