// 3AM3 — file notifications service (v3.1).
//
// `fileNotifications` — a student notifies the admin about a file
// (a request for the file, or a report about it). The admin reads
// them in [AdminNotificationsScreen] with an unread badge
// ([AdminNotificationsBadge]).
//
// Document shape (exact):
//   {fileId, fileTitle, fromUid, fromName, type, message,
//    createdAt, read}
//   * fileId — the `classFiles` doc id, or the bot file id as a
//     string when there is no document.
//   * type — 'request' | 'report'.
//
// Follows the [FirestoreDataService] patterns: constructor-injected
// [FirebaseFirestore] / [FirebaseAuth] (FakeFirebaseFirestore +
// MockFirebaseAuth in tests), in-memory newest-first sorting (no
// composite index).
//
// Ecosystem v4: Firestore is a READ-ONLY projection — reads stay
// here, writes go through the central backend ([KismApiService]
// `/api/v1/notifications...`, Firebase ID-token auth) and count as
// done ONLY on HTTP 2xx.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'api_service.dart';

/// Notification types a student can send about a file.
class FileNotificationType {
  static const String request = 'request';
  static const String report = 'report';

  static const Set<String> all = {request, report};

  /// Arabic label shown in the admin list.
  static String label(String type) => switch (type) {
        request => 'طلب ملف',
        report => 'بلاغ',
        _ => 'إشعار',
      };
}

class FileNotificationsService {
  FileNotificationsService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    KismApiService? api,
  })  : _firestoreOverride = firestore,
        _authOverride = auth,
        _api = api;

  final FirebaseFirestore? _firestoreOverride;
  final FirebaseAuth? _authOverride;
  final KismApiService? _api;

  /// The backend client, or throws a clear Arabic error when the
  /// service was constructed without one. Ecosystem v4: Firestore
  /// is a READ-ONLY projection — writes go through the backend
  /// (`/api/v1/notifications...`) and count as done ONLY on HTTP
  /// 2xx. Never falls back to a direct Firestore write.
  KismApiService _requireBackend() {
    final api = _api;
    if (api == null) {
      throw Exception('الخادم المركزي غير مربوط — لا يمكن حفظ التعديلات.');
    }
    return api;
  }

  FirebaseFirestore? get _firestore {
    try {
      return _firestoreOverride ?? FirebaseFirestore.instance;
    } catch (_) {
      return null;
    }
  }

  FirebaseAuth? get _auth {
    try {
      return _authOverride ?? FirebaseAuth.instance;
    } catch (_) {
      return null;
    }
  }

  /// The signed-in Firebase uid (anonymous included), or `null`.
  String? get currentUid {
    try {
      return _auth?.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  String _requireUid() {
    final uid = currentUid;
    if (uid == null) {
      throw Exception('يجب تسجيل الدخول أولاً.');
    }
    return uid;
  }

  static List<Map<String, dynamic>> _docsWithId(
    QuerySnapshot<Map<String, dynamic>> snap,
  ) {
    return snap.docs.map((d) {
      final data = Map<String, dynamic>.from(d.data());
      data['id'] = d.id;
      return data;
    }).toList();
  }

  static int _compareTimestamps(dynamic a, dynamic b) {
    DateTime? toDate(dynamic v) {
      if (v is Timestamp) return v.toDate();
      if (v is DateTime) return v;
      return null;
    }

    final da = toDate(a);
    final db = toDate(b);
    if (da == null && db == null) return 0;
    if (da == null) return 1;
    if (db == null) return -1;
    return da.compareTo(db);
  }

  /// Notifies the admin about a file. [type] must be 'request' or
  /// 'report'; [message] must not be empty. Ecosystem v4: POST
  /// /api/v1/notifications — the server stamps the sender (from the
  /// Firebase ID token) and `read: false`. Only a 2xx counts as
  /// sent.
  ///
  /// Gap-1 fix: the pre-fix body ({fileId, fileTitle, type,
  /// message}) was a 422 — NotificationCreate requires the
  /// recipient's backend user id (`user_id`) and a `title`, and has
  /// no fileId/fileTitle/type/message fields. The admin id(s) are
  /// resolved from the `users` projection (doc ids are backend user
  //  ids in v4); one canonical notification is posted per admin.
  Future<void> notifyAdmin({
    required String fileId,
    required String fileTitle,
    required String type,
    required String message,
  }) async {
    final cleanMessage = message.trim();
    if (cleanMessage.isEmpty) {
      throw Exception('اكتب رسالتك أولاً.');
    }
    if (!FileNotificationType.all.contains(type)) {
      throw Exception('نوع الإشعار غير صحيح.');
    }
    final uid = _requireUid();
    final db = _firestore;
    if (db == null) {
      throw Exception('لم يتم إعداد Firebase بعد.');
    }
    final admins = await db
        .collection('users')
        .where('role', isEqualTo: 'admin')
        .get();
    final adminIds = <int>{
      for (final doc in admins.docs)
        if (int.tryParse(doc.id) != null) int.parse(doc.id),
    };
    if (adminIds.isEmpty) {
      throw Exception('تعذّر إرسال الإشعار — لم يتم العثور على حساب الأدمن.');
    }
    final api = _requireBackend();
    for (final adminId in adminIds) {
      await api.backendNotifyAdmin({
        'user_id': adminId,
        'title': fileTitle,
        'body': cleanMessage,
        'kind': type,
        'payload': {'fileId': fileId, 'fromUid': uid},
      });
    }
  }

  /// Live list of all file notifications, newest first
  /// (sorted in memory — no composite index needed).
  Stream<List<Map<String, dynamic>>> watchAdminNotifications() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db.collection('fileNotifications').snapshots().map((snap) {
      final docs = _docsWithId(snap);
      docs.sort(
        (a, b) => _compareTimestamps(b['createdAt'], a['createdAt']),
      );
      return docs;
    });
  }

  /// Live count of unread notifications.
  Stream<int> unreadNotificationsCount() {
    return watchAdminNotifications().map(
      (docs) => docs.where((d) => d['read'] != true).length,
    );
  }

  /// Marks one notification as read. Ecosystem v4:
  /// POST /api/v1/notifications/{id}/read.
  Future<void> markNotificationRead(String id) async {
    await _requireBackend().backendMarkNotificationRead(id);
  }

  /// Marks every unread notification as read. Ecosystem v4:
  /// POST /api/v1/notifications/read-all.
  Future<void> markAllRead() async {
    await _requireBackend().backendMarkAllNotificationsRead();
  }
}
