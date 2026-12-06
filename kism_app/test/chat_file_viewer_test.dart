// 3AM3 — chat list + file viewer widget tests (v3.0, Stage 2b).
//
// ChatListScreen renders against FakeFirebaseFirestore; the file
// viewer renders against injected bytes (no network, no device).
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:firebase_auth_mocks/firebase_auth_mocks.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kism_app/screens/chat_screen.dart';
import 'package:kism_app/screens/file_viewer_screen.dart';
import 'package:kism_app/services/api_service.dart';
import 'package:kism_app/services/file_notifications_service.dart';
import 'package:kism_app/services/firestore_data_service.dart';
import 'package:kism_app/theme/app_theme.dart';

import 'backend_test_helpers.dart';

// A 1x1 transparent PNG.
const _pngBytes = [
  0x89,
  0x50,
  0x4E,
  0x47,
  0x0D,
  0x0A,
  0x1A,
  0x0A,
  0x00,
  0x00,
  0x00,
  0x0D,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x06,
  0x00,
  0x00,
  0x00,
  0x1F,
  0x15,
  0xC4,
  0x89,
  0x00,
  0x00,
  0x00,
  0x0A,
  0x49,
  0x44,
  0x41,
  0x54,
  0x78,
  0x9C,
  0x63,
  0x00,
  0x01,
  0x00,
  0x00,
  0x05,
  0x00,
  0x01,
  0x0D,
  0x0A,
  0x2D,
  0xB4,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4E,
  0x44,
  0xAE,
  0x42,
  0x60,
  0x82,
];

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: AppTheme.light(),
    locale: const Locale('ar'),
    home: child,
  );
}

void main() {
  group('ChatListScreen', () {
    late FakeFirebaseFirestore firestore;
    late FirestoreDataService data;

    setUp(() async {
      firestore = FakeFirebaseFirestore();
      final auth = MockFirebaseAuth(
        mockUser: MockUser(uid: 'uid-me', email: 'me@test.com'),
      );
      // MockFirebaseAuth only exposes currentUser after a sign-in call.
      await auth.signInWithEmailAndPassword(
        email: 'me@test.com',
        password: 'password123',
      );
      data = FirestoreDataService(
        firestore: firestore,
        auth: auth,
      );
    });

    testWidgets('shows the empty state when there are no chats',
        (tester) async {
      await tester.pumpWidget(
        _wrap(
          ChatListScreen(
            data: data,
            currentUid: 'uid-me',
            api: KismApiService(),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('لا توجد محادثات بعد.'), findsOneWidget);
    });

    testWidgets('lists a chat with the other name and last message',
        (tester) async {
      await firestore.collection('chats').doc('chat_a_b').set({
        'participantUids': ['uid-me', 'uid-teacher'],
        'participantKeys': ['uid-me', 'uid-teacher'],
        'participantNames': {
          'uid-me': 'أنا',
          'uid-teacher': 'الأستاذ محمد',
        },
        'lastMessage': 'راجع الدرس الثالث',
        'lastMessageAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      await firestore
          .collection('chats')
          .doc('chat_a_b')
          .collection('messages')
          .add({
        'senderUid': 'uid-teacher',
        'senderName': 'الأستاذ محمد',
        'text': 'راجع الدرس الثالث',
        'createdAt': FieldValue.serverTimestamp(),
        'readBy': ['uid-teacher'],
      });

      await tester.pumpWidget(
        _wrap(
          ChatListScreen(
            data: data,
            currentUid: 'uid-me',
            api: KismApiService(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('الأستاذ محمد'), findsOneWidget);
      expect(find.text('راجع الدرس الثالث'), findsOneWidget);
      // One unread message → the badge shows «1».
      expect(find.text('1'), findsOneWidget);
    });

    testWidgets('tapping a chat opens the conversation screen', (tester) async {
      await firestore.collection('chats').doc('chat_a_b').set({
        'participantUids': ['uid-me', 'uid-teacher'],
        'participantKeys': ['uid-me', 'uid-teacher'],
        'participantNames': {
          'uid-me': 'أنا',
          'uid-teacher': 'الأستاذ محمد',
        },
        'lastMessage': 'مرحباً',
        'lastMessageAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      await tester.pumpWidget(
        _wrap(
          ChatListScreen(
            data: data,
            currentUid: 'uid-me',
            api: KismApiService(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(find.text('الأستاذ محمد'));
      await tester.pumpAndSettle();
      expect(find.byType(ChatScreen), findsOneWidget);
      expect(find.text('اكتب رسالتك…'), findsOneWidget);
    });
  });

  group('FileViewerScreen', () {
    testWidgets('shows an image directly from bytes', (tester) async {
      await tester.pumpWidget(
        _wrap(
          FileViewerScreen(
            file: const {
              'title': 'صورة الدرس',
              'subject': 'الرياضيات',
              'uploaderName': 'الأستاذ محمد',
              'source': 'storage',
              'botFileId': null,
              'downloadUrl': 'https://example.com/img.png',
              'fileName': 'lesson.png',
            },
            api: KismApiService(),
            bytesLoader: (_) async => Uint8List.fromList(_pngBytes),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('صورة الدرس'), findsOneWidget);
    });

    testWidgets(
        'other file types show an info card with a download '
        'button', (tester) async {
      await tester.pumpWidget(
        _wrap(
          FileViewerScreen(
            file: {
              'title': 'ملف مضغوط',
              'subject': 'الفيزياء',
              'uploaderName': 'الأستاذ محمد',
              'source': 'bot',
              'botFileId': 7,
              'downloadUrl': null,
              'fileName': 'archive.zip',
            },
            api: KismApiService(),
            bytesLoader: (_) async => Uint8List.fromList([1, 2, 3]),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('تنزيل الملف'), findsOneWidget);
      expect(find.textContaining('لا يُعرض داخل التطبيق'), findsOneWidget);
    });

    testWidgets('a failed download shows the Arabic error state',
        (tester) async {
      await tester.pumpWidget(
        _wrap(
          FileViewerScreen(
            file: {
              'title': 'ملف تالف',
              'subject': 'الرياضيات',
              'uploaderName': 'الأستاذ محمد',
              'source': 'storage',
              'botFileId': null,
              'downloadUrl': 'http://127.0.0.1:1/broken.pdf',
              'fileName': 'broken.pdf',
            },
            api: KismApiService(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('تعذّر فتح الملف.'), findsOneWidget);
    });
  });

  group('FileViewerScreen notify admin (v3.1, v4 backend)', () {
    late FakeFirebaseFirestore firestore;
    late FileNotificationsService notifications;
    late BackendStub backend;

    Future<FileViewerScreen> viewerWithService({
      Map<String, dynamic>? file,
    }) async {
      firestore = FakeFirebaseFirestore();
      backend = BackendStub();
      final auth = MockFirebaseAuth(
        mockUser: MockUser(uid: 'uid-me', email: 'me@test.com'),
      );
      await auth.signInWithEmailAndPassword(
        email: 'me@test.com',
        password: 'password123',
      );
      await firestore.collection('users').doc('uid-me').set({
        'realName': 'أمين بن علي',
      });
      // The admin the notification is addressed to (doc id = the
      // admin's backend user id in v4).
      await firestore.collection('users').doc('42').set({
        'realName': 'الأدمن',
        'role': 'admin',
      });
      notifications = FileNotificationsService(
        firestore: firestore,
        auth: auth,
        api: backend.api(),
      );
      return FileViewerScreen(
        file: file ??
            {
              'title': 'ملف مضغوط',
              'subject': 'الفيزياء',
              'uploaderName': 'الأستاذ محمد',
              'source': 'bot',
              'botFileId': 7,
              'downloadUrl': null,
              'fileName': 'archive.zip',
            },
        api: KismApiService(),
        notificationsService: notifications,
        bytesLoader: (_) async => Uint8List.fromList([1, 2, 3]),
      );
    }

    testWidgets(
        'shows download and notify-admin actions when a '
        'botFileId is present', (tester) async {
      await tester.pumpWidget(_wrap(await viewerWithService()));
      await tester.pump();
      await tester.pump();
      expect(find.byTooltip('تنزيل'), findsOneWidget);
      expect(find.byTooltip('إبلاغ الأدمن'), findsOneWidget);
      expect(find.text('إبلاغ الأدمن'), findsOneWidget);
    });

    testWidgets(
        'notify sheet sends a request and shows a success '
        'message', (tester) async {
      await tester.pumpWidget(_wrap(await viewerWithService()));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('إبلاغ الأدمن'));
      await tester.pumpAndSettle();
      expect(find.text('أريد هذا الملف'), findsOneWidget);
      expect(find.text('بلاغ عن الملف'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField),
        'أريد هذا الملف من فضلك.',
      );
      await tester.tap(find.text('إرسال'));
      await tester.pumpAndSettle();
      expect(find.text('تم إرسال الإبلاغ إلى الأدمن.'), findsOneWidget);
      // v4: the notification goes to the backend, not Firestore.
      expect(backend.calls, ['POST /api/v1/notifications']);
      final body = backend.bodies.single;
      // Gap-1 fix: the canonical NotificationCreate body.
      expect(body['user_id'], 42);
      expect(body['title'], 'ملف مضغوط');
      expect(body['kind'], 'request');
      expect(body['body'], 'أريد هذا الملف من فضلك.');
      expect(body['payload'], {'fileId': '7', 'fromUid': 'uid-me'});
      expect(
        (await firestore.collection('fileNotifications').get()).docs,
        isEmpty,
      );
    });

    testWidgets('notify sheet refuses an empty message', (tester) async {
      await tester.pumpWidget(_wrap(await viewerWithService()));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('إبلاغ الأدمن'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('إرسال'));
      await tester.pump();
      expect(find.text('اكتب رسالتك أولاً.'), findsOneWidget);
      expect(backend.requests, isEmpty);
    });

    testWidgets(
        'download without a botFileId shows the '
        'not-downloadable message', (tester) async {
      await tester.pumpWidget(
        _wrap(
          FileViewerScreen(
            file: const {
              'title': 'صورة الدرس',
              'subject': 'الرياضيات',
              'uploaderName': 'الأستاذ محمد',
              'source': 'storage',
              'botFileId': null,
              'downloadUrl': 'https://example.com/img.png',
              'fileName': 'lesson.png',
            },
            api: KismApiService(),
            bytesLoader: (_) async => Uint8List.fromList(_pngBytes),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byTooltip('تنزيل'));
      await tester.pump();
      expect(find.text('هذا الملف غير قابل للتنزيل.'), findsOneWidget);
    });
  });

  group('formatChatTime', () {
    test('formats a same-day time as HH:MM', () {
      final now = DateTime.now();
      final stamp = Timestamp.fromDate(
        DateTime(now.year, now.month, now.day, 9, 5),
      );
      expect(formatChatTime(stamp), '09:05');
      expect(formatChatTime(null), '');
    });
  });
}
