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
// [FirebaseFirestore] / [FirebaseAuth] / [FirebaseAuthService]
// (FakeFirebaseFirestore + MockFirebaseAuth in tests), display name
// resolved from the cached email profile, else the `users` doc,
// else 'مستخدم'; in-memory newest-first sorting (no composite
// index).
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'firebase_auth_service.dart';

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
    FirebaseAuthService? authService,
  })  : _firestoreOverride = firestore,
        _authOverride = auth,
        _authService = authService;

  final FirebaseFirestore? _firestoreOverride;
  final FirebaseAuth? _authOverride;
  final FirebaseAuthService? _authService;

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

  FirebaseFirestore _requireFirestore() {
    final db = _firestore;
    if (db == null) {
      throw Exception('لم يتم إعداد Firebase بعد.');
    }
    return db;
  }

  /// Display name of the current user: cached email profile first,
  /// then the `users` document, then a generic fallback.
  Future<String> _currentDisplayName(String uid) async {
    final cached = _authService?.currentEmailUser;
    final name = (cached?['realName'] as String?)?.trim();
    if (name != null && name.isNotEmpty) return name;
    try {
      final doc = await _firestore?.collection('users').doc(uid).get();
      final docName = (doc?.data()?['realName'] as String?)?.trim();
      if (docName != null && docName.isNotEmpty) return docName;
    } catch (_) {}
    return 'مستخدم';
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
  /// 'report'; [message] must not be empty. Writes the document
  /// with `read: false` and the caller's uid / display name.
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
    final fromName = await _currentDisplayName(uid);
    await _requireFirestore().collection('fileNotifications').add({
      'fileId': fileId,
      'fileTitle': fileTitle,
      'fromUid': uid,
      'fromName': fromName,
      'type': type,
      'message': cleanMessage,
      'createdAt': FieldValue.serverTimestamp(),
      'read': false,
    });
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

  /// Marks one notification as read.
  Future<void> markNotificationRead(String id) async {
    await _requireFirestore()
        .collection('fileNotifications')
        .doc(id)
        .update({'read': true});
  }

  /// Marks every unread notification as read.
  Future<void> markAllRead() async {
    final db = _requireFirestore();
    final snap = await db
        .collection('fileNotifications')
        .where('read', isEqualTo: false)
        .get();
    if (snap.docs.isEmpty) return;
    final batch = db.batch();
    for (final doc in snap.docs) {
      batch.update(doc.reference, {'read': true});
    }
    await batch.commit();
  }
}
