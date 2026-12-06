// 3AM3 — FirestoreDataService tests (v3.0, Stage 2b; v4 backend writes).
//
// FakeFirebaseFirestore + MockFirebaseAuth (same doubles as the
// Stage 2a auth tests). The admin role is established by signing in
// through FirebaseAuthService (which populates the cached profile
// the service reads for its admin check).
//
// Ecosystem v4: reads still come from the Firestore projection
// (seeded directly here), but every WRITE goes through the central
// backend — tests assert the exact `/api/v1` request and that the
// fake Firestore projection is left untouched by the write.
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/services/firebase_auth_service.dart';
import 'package:kism_app/services/firestore_data_service.dart';
import 'package:cross_file/cross_file.dart';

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
  late BackendStub backend;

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
      api: backend.api(),
    );
  }

  setUp(() async {
    firestore = FakeFirebaseFirestore();
    backend = BackendStub();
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
      api: backend.api(),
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

    test('approveUser posts to the backend; projection untouched',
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
      expect(backend.calls, ['POST /api/v1/admin/users/uid-p/approve']);
      expect(backend.bodies.single, {
        'role': 'teacher',
        'stream': '3AM3',
        'subject': 'الرياضيات',
      });
      // The backend owns the write — the projection is unchanged.
      final doc =
          await firestore.collection('users').doc('uid-p').get();
      expect(doc.data()?['status'], 'pending');
    });

    test('rejectUser / banUser / unbanUser post to the backend',
        () async {
      await firestore.collection('users').doc('uid-r').set(
            _profile(uid: 'uid-r', email: 'r@test.com', status: 'pending'),
          );
      await data.rejectUser('uid-r');
      expect(backend.calls, ['POST /api/v1/admin/users/uid-r/reject']);
      await data.banUser('uid-r');
      expect(
        backend.calls,
        [
          'POST /api/v1/admin/users/uid-r/reject',
          'POST /api/v1/admin/users/uid-r/ban',
        ],
      );
      await data.unbanUser('uid-r');
      expect(
        backend.calls.last,
        'POST /api/v1/admin/users/uid-r/unban',
      );
      expect(
        (await firestore.collection('users').doc('uid-r').get())
            .data()?['status'],
        'pending',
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
        api: backend.api(),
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
      // Local admin check fails before any HTTP call.
      expect(backend.requests, isEmpty);
      await studentAuthService.signOut();
    });
  });

  group('streams & subjects', () {
    test('create / add / remove subject via the backend; '
        'reads stay Firestore', () async {
      final streamId = await data.createStream('3AM3');
      expect(streamId, 'backend-id');
      expect(backend.calls, ['POST /api/v1/streams']);
      expect(backend.bodies.single, {'name': '3AM3'});
      await data.addSubject(streamId, 'الرياضيات');
      await data.addSubject(streamId, 'الفيزياء');
      expect(backend.calls, [
        'POST /api/v1/streams',
        'POST /api/v1/streams/$streamId/subjects',
        'POST /api/v1/streams/$streamId/subjects',
      ]);
      expect(backend.bodies[1], {'subject': 'الرياضيات'});

      // Reads come from the projection: seed it as the backend would.
      await firestore.collection('streams').doc(streamId).set({
        'name': '3AM3',
        'subjects': ['الرياضيات', 'الفيزياء'],
      });
      expect(await data.subjectsForStream('3AM3'), [
        'الرياضيات',
        'الفيزياء',
      ]);

      await data.removeSubject(streamId, 'الفيزياء');
      expect(
        backend.calls.last,
        'DELETE /api/v1/streams/$streamId/subjects',
      );
      expect(
        backend.requests.last.url.queryParameters['subject'],
        'الفيزياء',
      );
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
      expect(backend.calls.last, 'DELETE /api/v1/streams/$streamId');
    });

    test('a non-admin cannot manage streams', () async {
      final studentData = await serviceForUser(
        MockUser(uid: 'uid-stu2', email: 's2@test.com'),
      );
      await expectLater(
        studentData.createStream('3AM3'),
        throwsA(isA<Exception>()),
      );
      expect(backend.requests, isEmpty);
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
      // The backend computes the deterministic chat id.
      backend.handler = (request) {
        if (request.url.path == '/api/v1/chats') {
          return BackendStub.jsonResponse(
            {'chatId': 'chat_uid-admin_uid-teacher'},
            201,
          );
        }
        return BackendStub.jsonResponse({'id': 'backend-id'}, 200);
      };
    });

    test('getOrCreateChatWithTeacher asks the backend for the '
        'deterministic id', () async {
      final chatId = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      // uid-admin < uid-teacher alphabetically.
      expect(chatId, 'chat_uid-admin_uid-teacher');
      expect(backend.calls, ['POST /api/v1/chats']);
      expect(backend.bodies.single['teacherUid'], 'uid-teacher');
      expect(backend.bodies.single['teacherName'], 'الأستاذ محمد');
      // No chat document is written directly to Firestore.
      expect(
        (await firestore.collection('chats').get()).docs,
        isEmpty,
      );
      final again = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      expect(again, chatId);
      expect(backend.calls, [
        'POST /api/v1/chats',
        'POST /api/v1/chats',
      ]);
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
      // The identity lookup fails locally — no backend call.
      expect(backend.requests, isEmpty);
    });

    test('sendMessage posts to the backend; watch/unread read the '
        'projection', () async {
      final chatId = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      backend.requests.clear();
      await data.sendMessage(chatId, 'مرحباً أستاذ');
      expect(
        backend.calls,
        ['POST /api/v1/chats/$chatId/messages'],
      );
      expect(backend.bodies.single, {'text': 'مرحباً أستاذ'});
      expect(
        (await firestore
                .collection('chats')
                .doc(chatId)
                .collection('messages')
                .get())
            .docs,
        isEmpty,
      );

      // Seed the projection as the backend would, then the reads work.
      await firestore.collection('chats').doc(chatId).set({
        'participantUids': ['uid-admin', 'uid-teacher'],
        'participantKeys': ['uid-admin', 'uid-teacher'],
        'participantNames': {
          'uid-admin': 'الأدمن',
          'uid-teacher': 'الأستاذ محمد',
        },
        'lastMessage': 'وعليكم السلام',
        'lastMessageAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      final messagesRef = firestore
          .collection('chats')
          .doc(chatId)
          .collection('messages');
      await messagesRef.add({
        'senderUid': 'uid-admin',
        'senderName': 'الأدمن',
        'text': 'مرحباً أستاذ',
        'createdAt': FieldValue.serverTimestamp(),
        'readBy': ['uid-admin'],
      });
      await messagesRef.add({
        'senderUid': 'uid-teacher',
        'senderName': 'الأستاذ محمد',
        'text': 'وعليكم السلام',
        'createdAt': FieldValue.serverTimestamp(),
        'readBy': ['uid-teacher'],
      });

      await expectLater(
        data.watchMessages(chatId),
        emits(
          predicate<List<Map<String, dynamic>>>(
            (list) =>
                list.length == 2 &&
                list.first['text'] == 'مرحباً أستاذ' &&
                list.first['senderUid'] == 'uid-admin',
          ),
        ),
      );

      // Admin has 1 unread message (the teacher's reply).
      await expectLater(data.unreadCount(), emits(1));

      // markRead posts to the backend.
      backend.requests.clear();
      await data.markRead(chatId);
      expect(backend.calls, ['POST /api/v1/chats/$chatId/read']);

      // Simulate the projection catching up: unread drops to 0.
      final snap = await messagesRef.get();
      final reply = snap.docs
          .firstWhere((d) => d.data()['text'] == 'وعليكم السلام');
      await reply.reference.update({
        'readBy': ['uid-teacher', 'uid-admin'],
      });
      await expectLater(data.unreadCount(), emits(0));
    });

    test('watchChats lists the chat with the other party name',
        () async {
      final chatId = await data.getOrCreateChatWithTeacher(
        teacherTelegramId: teacherTelegramId,
        teacherName: 'الأستاذ محمد',
      );
      await firestore.collection('chats').doc(chatId).set({
        'participantUids': ['uid-admin', 'uid-teacher'],
        'participantKeys': ['uid-admin', 'uid-teacher'],
        'participantNames': {
          'uid-admin': 'الأدمن',
          'uid-teacher': 'الأستاذ محمد',
        },
        'lastMessage': 'مرحباً',
        'lastMessageAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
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
    test('uploadViaBot registers the metadata with the backend',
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
        api: backend.api(),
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
      expect(docId, 'backend-id');
      expect(backend.calls, ['POST /api/v1/files']);
      final body = backend.bodies.single;
      expect(body['title'], 'ملخص الدرس');
      expect(body['subject'], 'الرياضيات');
      // Gap-1 fix: the canonical FileCreate body — the old body
      // (category '', uploaderName/uploaderUid/source/botFileId/
      // storagePath/downloadUrl/fileName) was a 422 (no file_id,
      // invalid category).
      expect(body['category'], 'shared');
      expect(body['file_id'], '7');
      expect(body['storage_msg_id'], 7);
      expect(body['file_name'], 'notes.pdf');
      expect(body.containsKey('uploaderName'), isFalse);
      expect(body.containsKey('uploaderUid'), isFalse);
      expect(body.containsKey('source'), isFalse);
      expect(body.containsKey('botFileId'), isFalse);
      expect(body.containsKey('storagePath'), isFalse);
      expect(body.containsKey('downloadUrl'), isFalse);
      // No direct Firestore write was attempted.
      expect(
        (await firestore.collection('classFiles').get()).docs,
        isEmpty,
      );

      // The bot file id is remembered in memory (no projection
      // re-read race for the grade-correction link).
      expect(await uploading.classFileBotFileId(docId!), 7);

      // The projection, once the backend writes it, still reads.
      await firestore.collection('classFiles').doc(docId).set({
        'title': 'ملخص الدرس',
        'subject': 'الرياضيات',
        'source': 'bot',
        'botFileId': 7,
      });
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
      expect(backend.requests, isEmpty);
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

  group('profile & admin user management (v3.1, v4 backend)', () {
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

    test('ensureTelegramUserProfile posts to the backend (idempotent)',
        () async {
      final telegramData = await serviceForUser(
        MockUser(uid: 'uid-tg', email: 'tg@test.com'),
      );
      await telegramData.ensureTelegramUserProfile(
        realName: 'تلميذ تلغرام',
        role: 'student',
        stream: '3AM3',
        telegramId: 123456,
      );
      expect(
        backend.calls,
        ['POST /api/v1/users/me/telegram-profile'],
      );
      expect(backend.bodies.single, {
        'realName': 'تلميذ تلغرام',
        'role': 'student',
        'stream': '3AM3',
        'subject': '',
        'telegramId': 123456,
      });
      // The server creates the profile + identity link — no
      // Firestore document is written directly by the client.
      expect(
        (await firestore.collection('users').doc('uid-tg').get()).exists,
        isFalse,
      );
      expect(
        (await firestore
                .collection('identities')
                .doc('tg_123456')
                .get())
            .exists,
        isFalse,
      );

      // A second call asks the server again (it is idempotent).
      await telegramData.ensureTelegramUserProfile(
        realName: 'تلميذ تلغرام',
        telegramId: 123456,
      );
      expect(backend.calls, [
        'POST /api/v1/users/me/telegram-profile',
        'POST /api/v1/users/me/telegram-profile',
      ]);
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

    test('setUserRole / setUserStatus patch via the backend and are '
        'admin-only', () async {
      await firestore.collection('users').doc('uid-u').set(
            _profile(uid: 'uid-u', email: 'u@test.com', status: 'ok'),
          );
      await data.setUserRole('uid-u', 'teacher', 'الرياضيات');
      expect(backend.calls, ['PATCH /api/v1/admin/users/uid-u']);
      expect(backend.bodies.single, {
        'role': 'teacher',
        'subject': 'الرياضيات',
      });
      await data.setUserStatus('uid-u', 'banned');
      expect(
        backend.calls,
        [
          'PATCH /api/v1/admin/users/uid-u',
          'PATCH /api/v1/admin/users/uid-u',
        ],
      );
      expect(backend.bodies.last, {'status': 'banned'});
      await data.setUserStatus('uid-u', 'ok');
      expect(backend.bodies.last, {'status': 'ok'});
      // The projection is untouched by the client.
      final doc = await firestore.collection('users').doc('uid-u').get();
      expect(doc.data()?['role'], 'student');
      expect(doc.data()?['status'], 'ok');

      final studentData = await serviceForUser(
        MockUser(uid: 'uid-stu3', email: 's3@test.com'),
      );
      backend.requests.clear();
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
      expect(backend.requests, isEmpty);
    });

    test('getOrCreateChatWithUid asks the backend for the '
        'deterministic chat id', () async {
      backend.handler = (request) {
        if (request.url.path == '/api/v1/chats') {
          return BackendStub.jsonResponse(
            {'chatId': 'chat_uid-admin_uid-teacher-x'},
            201,
          );
        }
        return BackendStub.jsonResponse({'id': 'backend-id'}, 200);
      };
      final chatId = await data.getOrCreateChatWithUid(
        teacherUid: 'uid-teacher-x',
        teacherName: 'الأستاذ محمد',
      );
      expect(chatId, 'chat_uid-admin_uid-teacher-x');
      expect(backend.calls, ['POST /api/v1/chats']);
      expect(backend.bodies.single['teacherUid'], 'uid-teacher-x');
      expect(
        (await firestore.collection('chats').get()).docs,
        isEmpty,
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

  group('own profile (v3.1, v4 backend)', () {
    test('updateOwnProfileFields patches the backend with allowed '
        'fields only', () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'realName': 'الجديد',
            'stream': '3AM2',
            'role': 'student',
            'status': 'ok',
          }, 200);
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
      expect(backend.calls, ['PATCH /api/v1/users/me']);
      // role / status are never sent by an owner update.
      expect(backend.bodies.single, {
        'realName': 'الجديد',
        'stream': '3AM2',
      });
      // The projection doc is untouched by the client.
      final doc =
          await firestore.collection('users').doc('uid-student').get();
      expect(doc.data()?['realName'], 'القديم');
    });

    test('updateOwnProfileFields works with no projection doc yet',
        () async {
      backend.handler = (request) => BackendStub.jsonResponse({
            'realName': 'مستخدم جديد',
            'stream': '',
            'subject': '',
            'role': 'student',
            'status': 'ok',
          }, 200);
      final fresh = await serviceForUser(
        MockUser(uid: 'uid-fresh', email: 'fresh@test.com'),
      );
      final updated = await fresh.updateOwnProfileFields({
        'realName': 'مستخدم جديد',
      });
      expect(updated['realName'], 'مستخدم جديد');
      expect(backend.calls, ['PATCH /api/v1/users/me']);
      expect(
        (await firestore.collection('users').doc('uid-fresh').get())
            .exists,
        isFalse,
      );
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
      expect(backend.requests, isEmpty);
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
