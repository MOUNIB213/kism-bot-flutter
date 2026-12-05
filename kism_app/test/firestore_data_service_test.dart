// 3AM3 — FirestoreDataService tests (v3.0, Stage 2b).
//
// FakeFirebaseFirestore + MockFirebaseAuth (same doubles as the
// Stage 2a auth tests). The admin role is established by signing in
// through FirebaseAuthService (which populates the cached profile
// the service reads for its admin check).
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/firebase_auth_service.dart';
import 'package:kism_app/services/firestore_data_service.dart';
import 'package:cross_file/cross_file.dart';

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

/// file_picker 13's [PlatformFile] is an abstract base class with
/// no public constructor, so tests use this minimal fake.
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

void main() {
  late FakeFirebaseFirestore firestore;
  late MockFirebaseAuth adminAuth;
  late FirebaseAuthService adminAuthService;
  late FirestoreDataService data;

  Future<FirestoreDataService> serviceForUser(
    MockUser user, {
    FirebaseAuthService? authService,
  }) async {
    final auth = MockFirebaseAuth(mockUser: user);
    // MockFirebaseAuth only exposes currentUser after a sign-in call.
    await auth.signInWithEmailAndPassword(
      email: user.email ?? 'u@test.com',
      password: 'password123',
    );
    return FirestoreDataService(
      firestore: firestore,
      auth: auth,
      authService: authService,
    );
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    adminAuth = MockFirebaseAuth(
      mockUser: MockUser(uid: 'uid-admin', email: 'admin@test.com'),
    );
    adminAuthService = FirebaseAuthService(
      auth: adminAuth,
      firestore: firestore,
    );
    await firestore
        .collection('users')
        .doc('uid-admin')
        .set(
          _profile(
            uid: 'uid-admin',
            email: 'admin@test.com',
            status: 'ok',
            realName: 'الأدمن',
            role: 'admin',
          ),
        );
    // Populate the cached profile (role == 'admin').
    final res = await adminAuthService.signIn(
      'admin@test.com',
      'password123',
    );
    expect(res.status, 'ok');
    data = FirestoreDataService(
      firestore: firestore,
      auth: adminAuth,
      authService: adminAuthService,
    );
  });

  tearDown(() async {
    await adminAuthService.signOut();
  });

  group('registration requests', () {
    test('pendingRegistrations emits only pending users', () async {
      await firestore.collection('users').doc('uid-p1').set(
            _profile(
              uid: 'uid-p1',
              email: 'p1@test.com',
              status: 'pending',
            ),
          );
      await firestore.collection('users').doc('uid-p2').set(
            _profile(
              uid: 'uid-p2',
              email: 'p2@test.com',
              status: 'pending',
              realName: 'سارة بنت أحمد',
            ),
          );
      await firestore.collection('users').doc('uid-ok').set(
            _profile(uid: 'uid-ok', email: 'ok@test.com', status: 'ok'),
          );
      await expectLater(
        data.pendingRegistrations(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 2 &&
                list.any((u) => u['email'] == 'p1@test.com') &&
                list.any((u) => u['email'] == 'p2@test.com'),
          ),
        ),
      );
    });

    test('approveUser sets status ok with role / stream / subject',
        () async {
      await firestore.collection('users').doc('uid-p').set(
            _profile(uid: 'uid-p', email: 'p@test.com', status: 'pending'),
          );
      await data.approveUser(
        'uid-p',
        role: 'teacher',
        stream: '3AM3',
        subject: 'الرياضيات',
      );
      final doc =
          await firestore.collection('users').doc('uid-p').get();
      expect(doc.data()?['status'], 'ok');
      expect(doc.data()?['role'], 'teacher');
      expect(doc.data()?['stream'], '3AM3');
      expect(doc.data()?['subject'], 'الرياضيات');
    });

    test('rejectUser / banUser / unbanUser set the status', () async {
      await firestore.collection('users').doc('uid-r').set(
            _profile(uid: 'uid-r', email: 'r@test.com', status: 'pending'),
          );
      await data.rejectUser('uid-r');
      expect(
        (await firestore.collection('users').doc('uid-r').get())
            .data()?['status'],
        'rejected',
      );
      await data.banUser('uid-r');
      expect(
        (await firestore.collection('users').doc('uid-r').get())
            .data()?['status'],
        'banned',
      );
      await data.unbanUser('uid-r');
      expect(
        (await firestore.collection('users').doc('uid-r').get())
            .data()?['status'],
        'ok',
      );
    });

    test('a non-admin cannot approve, reject or ban', () async {
      await firestore.collection('users').doc('uid-stu').set(
            _profile(uid: 'uid-stu', email: 's@test.com', status: 'ok'),
          );
      final studentAuthService = FirebaseAuthService(
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'uid-stu', email: 's@test.com'),
        ),
        firestore: firestore,
      );
      await studentAuthService.signIn('s@test.com', 'password123');
      final studentData = FirestoreDataService(
        firestore: firestore,
        auth: MockFirebaseAuth(
          mockUser: MockUser(uid: 'uid-stu', email: 's@test.com'),
        ),
        authService: studentAuthService,
      );
      await expectLater(
        studentData.approveUser('uid-p', role: 'student'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        studentData.rejectUser('uid-p'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        studentData.banUser('uid-p'),
        throwsA(isA<Exception>()),
      );
      await studentAuthService.signOut();
    });
  });

  group('streams & subjects', () {
    test('create / add / remove subject, subjectsForStream, delete',
        () async {
      final streamId = await data.createStream('3AM3');
      expect(streamId, isNotEmpty);
      await data.addSubject(streamId, 'الرياضيات');
      await data.addSubject(streamId, 'الفيزياء');
      expect(await data.subjectsForStream('3AM3'), [
        'الرياضيات',
        'الفيزياء',
      ]);
      await data.removeSubject(streamId, 'الفيزياء');
      expect(await data.subjectsForStream('3AM3'), ['الرياضيات']);
      expect(await data.subjectsForStream('شعبة غير موجودة'), isEmpty);

      await expectLater(
        data.watchStreams(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.any((s) => s['name'] == '3AM3') &&
                (list.firstWhere((s) => s['name'] == '3AM3')['subjects']
                        as List)
                    .contains('الرياضيات'),
          ),
        ),
      );

      await data.deleteStream(streamId);
      expect(await data.subjectsForStream('3AM3'), isEmpty);
    });

    test('a non-admin cannot manage streams', () async {
      final studentData = await serviceForUser(
        MockUser(uid: 'uid-stu2', email: 's2@test.com'),
      );
      await expectLater(
        studentData.createStream('3AM3'),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('chat', () {
    const teacherTelegramId = 777;
    const teacherUid = 'uid-teacher';

    setUp(() async {
      await firestore.collection('users').doc(teacherUid).set(
            _profile(
              uid: teacherUid,
              email: 't@test.com',
              status: 'ok',
              realName: 'الأستاذ محمد',
              role: 'teacher',
              subject: 'الرياضيات',
            ),
          );
      await firestore
          .collection('identities')
          .doc('tg_$teacherTelegramId')
          .set({
        'firebaseUid': teacherUid,
        'telegramId': teacherTelegramId,
        'realName': 'الأستاذ محمد',
        'role': 'teacher',
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });

    test('getOrCreateChatWithTeacher uses a deterministic id and '
        'reuses it', () async {
      final chatId = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      // uid-admin < uid-teacher alphabetically.
      expect(chatId, 'chat_uid-admin_uid-teacher');
      final again = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      expect(again, chatId);
      final doc =
          await firestore.collection('chats').doc(chatId).get();
      expect(doc.data()?['participantUids'], ['uid-admin', 'uid-teacher']);
      expect(
        (doc.data()?['participantNames'] as Map)['uid-teacher'],
        'الأستاذ محمد',
      );
    });

    test('throws the Arabic message when the teacher never activated '
        'chat', () async {
      try {
        await data.getOrCreateChatWithTeacher(
          teacherTelegramId: 999999,
          teacherName: 'أستاذ غائب',
        );
        fail('expected TeacherChatNotActivated');
      } on TeacherChatNotActivated catch (e) {
        expect(
          e.message,
          FirestoreDataService.teacherNotActivatedMessage,
        );
        expect(e.message, contains('لم يفعّل المحادثة'));
      }
    });

    test('send / watch / markRead / unreadCount round trip', () async {
      final chatId = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      await data.sendMessage(chatId, 'مرحباً أستاذ');
      await expectLater(
        data.watchMessages(chatId),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 1 &&
                list.first['text'] == 'مرحباً أستاذ' &&
                list.first['senderUid'] == 'uid-admin',
          ),
        ),
      );

      // The teacher replies from their own session.
      final teacherAuth = MockFirebaseAuth(
        mockUser: MockUser(uid: teacherUid, email: 't@test.com'),
      );
      // MockFirebaseAuth only exposes currentUser after a sign-in call.
      await teacherAuth.signInWithEmailAndPassword(
        email: 't@test.com',
        password: 'password123',
      );
      final teacherData = FirestoreDataService(
        firestore: firestore,
        auth: teacherAuth,
      );
      await teacherData.sendMessage(chatId, 'وعليكم السلام');

      // Admin now has 1 unread message.
      await expectLater(data.unreadCount(), emits(1));

      // The teacher's own unread count is 1 too (admin's message).
      await expectLater(teacherData.unreadCount(), emits(1));

      // Admin reads the chat: unread drops to 0.
      await data.markRead(chatId);
      await expectLater(data.unreadCount(), emits(0));

      final messages = await firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages')
          .get();
      final reply = messages.docs
          .firstWhere((d) => d.data()['text'] == 'وعليكم السلام');
      expect(
        (reply.data()['readBy'] as List).map((e) => e.toString()),
        contains('uid-admin'),
      );
    });

    test('watchChats lists the chat with the other party name',
        () async {
      final chatId = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      await data.sendMessage(chatId, 'مرحباً');
      await expectLater(
        data.watchChats(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 1 &&
                list.first['id'] == chatId &&
                list.first['otherUid'] == teacherUid &&
                list.first['otherName'] == 'الأستاذ محمد' &&
                list.first['lastMessage'] == 'مرحباً',
          ),
        ),
      );
    });
  });

  group('class files', () {
    test('uploadViaBot writes the classFiles document with source bot',
        () async {
      var uploaded = false;
      Future<Map<String, dynamic>> fakeUpload({
        required String title,
        required String subject,
        required String category,
        required PlatformFile file,
      }) async {
        uploaded = true;
        expect(title, 'ملخص الدرس');
        expect(subject, 'الرياضيات');
        return <String, dynamic>{'ok': true};
      }
      var listed = false;
      Future<List<dynamic>> fakeList() async {
        listed = true;
        return <dynamic>[
          {
            'id': 7,
            'title': 'ملخص الدرس',
            'subject': 'الرياضيات',
            'file_name': 'notes.pdf',
          },
          {
            'id': 3,
            'title': 'درس آخر',
            'subject': 'الفيزياء',
            'file_name': 'old.pdf',
          },
        ];
      }
      final uploading = FirestoreDataService(
        firestore: firestore,
        auth: adminAuth,
        authService: adminAuthService,
        botUploadFn: fakeUpload,
        botListFilesFn: fakeList,
      );
      final docId = await uploading.uploadViaBot(
        title: 'ملخص الدرس',
        subject: 'الرياضيات',
        file: _FakePlatformFile(
          name: 'notes.pdf',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      expect(uploaded, isTrue);
      expect(listed, isTrue);
      expect(docId, isNotNull);
      final doc =
          await firestore.collection('classFiles').doc(docId!).get();
      final fileData = doc.data()!;
      expect(fileData['title'], 'ملخص الدرس');
      expect(fileData['subject'], 'الرياضيات');
      expect(fileData['source'], 'bot');
      expect(fileData['botFileId'], 7);
      expect(fileData['uploaderUid'], 'uid-admin');
      expect(fileData['uploaderName'], 'الأدمن');
      expect(fileData['storagePath'], isNull);
      expect(fileData['downloadUrl'], isNull);
      expect(fileData['fileName'], 'notes.pdf');

      await expectLater(
        data.watchClassFiles(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) => list.any((f) => f['id'] == docId),
          ),
        ),
      );
    });

    test(
        'uploadViaBot returns null and writes nothing when the bot list has no match',
        () async {
      final uploading = FirestoreDataService(
        firestore: firestore,
        auth: adminAuth,
        authService: adminAuthService,
        botUploadFn: ({
          required String title,
          required String subject,
          required String category,
          required PlatformFile file,
        }) async =>
            <String, dynamic>{'ok': true},
        botListFilesFn: () async => <dynamic>[
          {
            'id': 3,
            'title': 'درس آخر',
            'subject': 'الفيزياء',
            'file_name': 'old.pdf',
          },
        ],
      );
      final docId = await uploading.uploadViaBot(
        title: 'ملخص الدرس',
        subject: 'الرياضيات',
        file: _FakePlatformFile(
          name: 'notes.pdf',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      expect(docId, isNull);
      final snap =
          await firestore.collection('classFiles').get();
      expect(snap.docs, isEmpty);
    });

    test('botFileToUnified normalizes a bot file', () {
      final unified = FirestoreDataService.botFileToUnified({
        'id': 42,
        'title': 'درس قديم',
        'subject': 'الفيزياء',
        'category': 'lesson',
        'uploader_name': 'الأستاذ محمد',
        'file_name': 'lesson.pdf',
      });
      expect(unified['source'], 'bot');
      expect(unified['botFileId'], 42);
      expect(unified['title'], 'درس قديم');
      expect(unified['subject'], 'الفيزياء');
      expect(unified['uploaderName'], 'الأستاذ محمد');
      expect(unified['fileName'], 'lesson.pdf');
      expect(unified['downloadUrl'], isNull);
    });
  });

  group('profile & admin user management (v3.1)', () {
    test('currentUserProfile returns the caller doc, null when missing',
        () async {
      final profile = await data.currentUserProfile();
      expect(profile, isNotNull);
      expect(profile?['uid'], 'uid-admin');
      expect(profile?['realName'], 'الأدمن');
      expect(profile?['role'], 'admin');

      final missing = await serviceForUser(
        MockUser(uid: 'uid-ghost', email: 'g@test.com'),
      );
      expect(await missing.currentUserProfile(), isNull);
    });

    test('ensureTelegramUserProfile creates the doc with status ok '
        'and links the identity', () async {
      final telegramData = await serviceForUser(
        MockUser(uid: 'uid-tg', email: 'tg@test.com'),
      );
      await telegramData.ensureTelegramUserProfile(
        realName: 'تلميذ تلغرام',
        role: 'student',
        stream: '3AM3',
        telegramId: 123456,
      );
      final doc =
          await firestore.collection('users').doc('uid-tg').get();
      expect(doc.data()?['realName'], 'تلميذ تلغرام');
      expect(doc.data()?['role'], 'student');
      expect(doc.data()?['stream'], '3AM3');
      expect(doc.data()?['status'], 'ok');
      expect(doc.data()?['provider'], 'telegram');
      expect(doc.data()?['telegramId'], 123456);
      final identity = await firestore
          .collection('identities')
          .doc('tg_123456')
          .get();
      expect(identity.data()?['firebaseUid'], 'uid-tg');
      expect(identity.data()?['telegramId'], 123456);

      // A second call does not overwrite the existing profile.
      await firestore.collection('users').doc('uid-tg').update({
        'realName': 'اسم معدّل',
      });
      await telegramData.ensureTelegramUserProfile(
        realName: 'تلميذ تلغرام',
        telegramId: 123456,
      );
      expect(
        (await firestore.collection('users').doc('uid-tg').get())
            .data()?['realName'],
        'اسم معدّل',
      );
    });

    test('watchAdminUsers streams all users, newest first', () async {
      await firestore.collection('users').doc('uid-s1').set(
            _profile(uid: 'uid-s1', email: 's1@test.com', status: 'ok'),
          );
      await firestore.collection('users').doc('uid-s2').set(
            _profile(
              uid: 'uid-s2',
              email: 's2@test.com',
              status: 'pending',
              realName: 'سارة بنت أحمد',
            ),
          );
      await expectLater(
        data.watchAdminUsers(),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 3 &&
                list.any((u) => u['email'] == 's1@test.com') &&
                list.any((u) => u['email'] == 's2@test.com') &&
                list.any((u) => u['email'] == 'admin@test.com'),
          ),
        ),
      );
    });

    test('setUserRole / setUserStatus are admin-only', () async {
      await firestore.collection('users').doc('uid-u').set(
            _profile(uid: 'uid-u', email: 'u@test.com', status: 'ok'),
          );
      await data.setUserRole('uid-u', 'teacher', 'الرياضيات');
      var doc = await firestore.collection('users').doc('uid-u').get();
      expect(doc.data()?['role'], 'teacher');
      expect(doc.data()?['subject'], 'الرياضيات');
      await data.setUserStatus('uid-u', 'banned');
      doc = await firestore.collection('users').doc('uid-u').get();
      expect(doc.data()?['status'], 'banned');
      await data.setUserStatus('uid-u', 'ok');
      doc = await firestore.collection('users').doc('uid-u').get();
      expect(doc.data()?['status'], 'ok');

      final studentData = await serviceForUser(
        MockUser(uid: 'uid-stu3', email: 's3@test.com'),
      );
      await expectLater(
        studentData.setUserRole('uid-u', 'admin', ''),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        studentData.setUserStatus('uid-u', 'banned'),
        throwsA(isA<Exception>()),
      );
      await expectLater(
        data.setUserStatus('uid-u', 'unknown'),
        throwsA(isA<Exception>()),
      );
    });

    test('getOrCreateChatWithUid reuses the deterministic chat id',
        () async {
      final chatId = await data.getOrCreateChatWithUid(
        teacherUid: 'uid-teacher-x',
        teacherName: 'الأستاذ محمد',
      );
      expect(chatId, 'chat_uid-admin_uid-teacher-x');
      final again = await data.getOrCreateChatWithUid(
        teacherUid: 'uid-teacher-x',
        teacherName: 'الأستاذ محمد',
      );
      expect(again, chatId);
      final doc =
          await firestore.collection('chats').doc(chatId).get();
      expect(
        doc.data()?['participantUids'],
        ['uid-admin', 'uid-teacher-x'],
      );
      await expectLater(
        data.getOrCreateChatWithUid(
          teacherUid: 'uid-admin',
          teacherName: 'الأدمن',
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('own profile (v3.1)', () {
    test('updateOwnProfileFields updates allowed fields and returns the doc',
        () async {
      final student = await serviceForUser(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await firestore.collection('users').doc('uid-student').set(
            _profile(
              uid: 'uid-student',
              email: 's@test.com',
              status: 'ok',
              realName: 'القديم',
              role: 'student',
              stream: '3AM3',
            ),
          );
      final updated = await student.updateOwnProfileFields({
        'realName': 'الجديد',
        'stream': '3AM2',
        'role': 'admin',
        'status': 'banned',
      });
      expect(updated['realName'], 'الجديد');
      expect(updated['stream'], '3AM2');
      expect(updated['id'], 'uid-student');
      final doc =
          await firestore.collection('users').doc('uid-student').get();
      expect(doc.data()?['realName'], 'الجديد');
      // role / status are never touched by an owner update.
      expect(doc.data()?['role'], 'student');
      expect(doc.data()?['status'], 'ok');
    });

    test('updateOwnProfileFields creates the doc when it is missing',
        () async {
      final fresh = await serviceForUser(
        MockUser(uid: 'uid-fresh', email: 'fresh@test.com'),
      );
      final updated = await fresh.updateOwnProfileFields({
        'realName': 'مستخدم جديد',
      });
      expect(updated['realName'], 'مستخدم جديد');
      final doc =
          await firestore.collection('users').doc('uid-fresh').get();
      expect(doc.exists, isTrue);
      expect(doc.data()?['realName'], 'مستخدم جديد');
    });

    test('updateOwnProfileFields rejects a fields map with nothing allowed',
        () async {
      final student = await serviceForUser(
        MockUser(uid: 'uid-student', email: 's@test.com'),
      );
      await expectLater(
        student.updateOwnProfileFields({'role': 'admin'}),
        throwsA(isA<Exception>()),
      );
    });

    test('classFileBotFileId returns the stored bot id, null when absent',
        () async {
      await firestore.collection('classFiles').doc('cf-1').set({
        'title': 'ملف',
        'botFileId': 42,
      });
      expect(await data.classFileBotFileId('cf-1'), 42);
      expect(await data.classFileBotFileId('cf-missing'), isNull);
    });
  });
}
