// 3AM3 — Firestore content services (v3.1, bot-independence).
//
// Moves the content the app used to fetch from the Telegram bot's
// Render API (SQLite) into Firestore, so the app works with no
// Telegram at all:
//   * `grades` — {studentUid, studentName, subject, stream,
//     examTitle, score (/20), teacherUid, teacherName,
//     correctionBotFileId (int?), correctionFileName (String?),
//     createdAt}. The correction *bytes* still live in the bot's
//     private channel; only the bot file id is stored here.
//   * `announcements` — {title, body, authorUid, authorName,
//     target ('all' or a stream name), stream (String?), createdAt}.
//   * `teachers` — {name, subject, stream (String?),
//     firebaseUid (String?), telegramId (int?), createdAt}.
//     The directory the student "الأساتذة" tab lists.
//   * `config/channels` — {publicTitle, publicInvite, teachersTitle,
//     teachersInvite} — the channel cards / admin channel settings.
//   * `AdminStatsService` counts the overview numbers straight from
//     Firestore with `.get()` + length (NOT `.count()` aggregation,
//     for fake_cloud_firestore compatibility).
//
// Patterns follow FirestoreDataService exactly: constructor-injected
// FirebaseFirestore / FirebaseAuth (+ optional FirebaseAuthService
// whose cached email profile is the first source for the caller's
// role / display name, the `users` document is the fallback),
// single-field queries + in-memory sorting (no composite indexes),
// Arabic error strings, FieldValue.serverTimestamp() for createdAt.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'api_service.dart';
import 'firebase_auth_service.dart';

/// Shared plumbing for the content services: injected Firestore /
/// Auth, uid / role / display-name resolution, doc helpers and the
/// in-memory timestamp sort used everywhere (no composite indexes).
///
/// Ecosystem v4: Firestore is a READ-ONLY projection for the client.
/// Every write in this file goes through the central backend
/// ([KismApiService] `/api/v1/...`, Firebase ID-token auth) and
/// counts as done ONLY on HTTP 2xx — a backend failure throws
/// [ApiException] and the caller shows the error and keeps the
/// user's input. When no backend is wired ([backend] is null) the
/// write throws a clear error instead of touching Firestore.
class FirestoreContentBase {
  FirestoreContentBase({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    FirebaseAuthService? authService,
    KismApiService? backend,
  })  : _firestoreOverride = firestore,
        _authOverride = auth,
        _authService = authService,
        _backend = backend;

  final FirebaseFirestore? _firestoreOverride;
  final FirebaseAuth? _authOverride;
  final FirebaseAuthService? _authService;
  final KismApiService? _backend;

  /// The backend client, or throws a clear Arabic error when the
  /// service was constructed without one. Never falls back to a
  /// direct Firestore write.
  KismApiService _requireBackend() {
    final backend = _backend;
    if (backend == null) {
      throw Exception('الخادم المركزي غير مربوط — لا يمكن حفظ التعديلات.');
    }
    return backend;
  }

  /// The id the backend returned for a created document (`id` or
  /// `chatId`). Throws when it is missing: a write with no id is
  /// NOT a success and must never be shown as one.
  static String _createdId(Map<String, dynamic> data) {
    final id = (data['id'] ?? data['chatId'])?.toString() ?? '';
    if (id.isEmpty) {
      throw Exception('لم يُرجع الخادم معرّف العنصر الجديد.');
    }
    return id;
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

  FirebaseFirestore _requireFirestore() {
    final db = _firestore;
    if (db == null) {
      throw Exception('لم يتم إعداد Firebase بعد.');
    }
    return db;
  }

  /// The caller's role: the cached email profile first (populated
  /// by sign-in / register / checkStatus), the `users` document as
  /// a fallback. Defaults to 'student' when unknown.
  Future<String> _roleOf(String uid) async {
    final cachedRole = _authService?.currentEmailUser?['role'] as String?;
    if (cachedRole != null && cachedRole.isNotEmpty) return cachedRole;
    try {
      final doc =
          await _firestore?.collection('users').doc(uid).get();
      final role = (doc?.data()?['role'] as String?)?.trim();
      if (role != null && role.isNotEmpty) return role;
    } catch (_) {}
    return 'student';
  }

  /// True when the caller is an admin (same resolution as [_roleOf]).
  Future<bool> _isAdmin(String uid) async =>
      await _roleOf(uid) == 'admin';

  Future<void> _requireAdmin() async {
    final uid = _requireUid();
    if (!await _isAdmin(uid)) {
      throw Exception('هذه العملية للأدمن فقط.');
    }
  }

  /// True when the caller is a teacher or an admin.
  Future<bool> _isTeacherOrAdmin(String uid) async {
    final role = await _roleOf(uid);
    return role == 'teacher' || role == 'admin';
  }

  Future<void> _requireTeacherOrAdmin() async {
    final uid = _requireUid();
    if (!await _isTeacherOrAdmin(uid)) {
      throw Exception('هذه العملية للأساتذة والأدمن فقط.');
    }
  }

  static List<Map<String, dynamic>> _docsWithId(
    QuerySnapshot<Map<String, dynamic>> snap,
  ) {
    return snap.docs.map((d) {
      final data = Map<String, dynamic>.from(d.data());
      data.putIfAbsent('uid', () => d.id);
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

  /// Newest first (in memory — no composite index needed).
  static List<Map<String, dynamic>> _newestFirst(
    List<Map<String, dynamic>> docs,
  ) {
    docs.sort(
      (a, b) => _compareTimestamps(b['createdAt'], a['createdAt']),
    );
    return docs;
  }
}

/// Grades (`grades` collection).
///
/// Schema: {studentUid, studentName, subject, stream, examTitle,
/// score (num, /20), teacherUid, teacherName,
/// correctionBotFileId (int?, nullable),
/// correctionFileName (String?, nullable), createdAt}.
class GradesService extends FirestoreContentBase {
  GradesService({
    super.firestore,
    super.auth,
    super.authService,
    super.backend,
  });

  /// Live grades visible to the caller, newest first:
  /// a student sees only their own (`studentUid == uid`), a
  /// teacher sees the grades they posted (`teacherUid == uid`),
  /// an admin sees everything. The role comes from the caller's
  /// `users` document (cached email profile first).
  Stream<List<Map<String, dynamic>>> watchGradesForCurrentUser() async* {
    final db = _firestore;
    final uid = currentUid;
    if (db == null || uid == null) {
      yield const [];
      return;
    }
    final role = await _roleOf(uid);
    Query<Map<String, dynamic>> query = db.collection('grades');
    if (role == 'teacher') {
      query = query.where('teacherUid', isEqualTo: uid);
    } else if (role != 'admin') {
      query = query.where('studentUid', isEqualTo: uid);
    }
    yield* query.snapshots().map(
          (snap) => FirestoreContentBase._newestFirst(
              FirestoreContentBase._docsWithId(snap)),
        );
  }

  /// Posts a grade for a student. Teacher/admin only.
  /// Ecosystem v4: the write goes through the backend
  /// (POST /api/v1/grades) — the server derives `teacherUid` /
  /// `teacherName` from the Firebase ID token. The correction file
  /// itself stays in the bot's private channel — only its bot file
  /// id / name are sent. Returns the new document id, only after
  /// the backend answers 2xx.
  Future<String> addGrade({
    required String studentUid,
    required String studentName,
    required String subject,
    required String stream,
    required String examTitle,
    required num score,
    int? correctionBotFileId,
    String? correctionFileName,
  }) async {
    await _requireTeacherOrAdmin();
    _requireUid();
    if (studentUid.trim().isEmpty) {
      throw Exception('اختر التلميذ أولاً.');
    }
    if (examTitle.trim().isEmpty) {
      throw Exception('أدخل عنوان الفرض / الاختبار.');
    }
    if (subject.trim().isEmpty) {
      throw Exception('اختر المادة.');
    }
    if (score < 0 || score > 20) {
      throw Exception('النقطة يجب أن تكون بين 0 و 20.');
    }
    final studentUserId = int.tryParse(studentUid.trim());
    final data = await _requireBackend().backendCreateGrade({
      // Gap-1 fix: the pre-fix body (studentUid/studentName/stream/
      // examTitle/correctionBotFileId/correctionFileName) was a 422
      // — the backend's GradeCreate has no such fields (it requires
      // a student id, `exam_title`, and string correction fields).
      // The app identifies the student by the `users` projection doc
      // id (a backend user id, int-as-string) or a Firebase uid;
      // the server resolves either to a Student row. `studentName`
      // / `stream` are not backend fields and are dropped here.
      if (studentUserId != null) 'studentUserId': studentUserId,
      if (studentUserId == null) 'studentUid': studentUid.trim(),
      'subject': subject.trim(),
      'exam_title': examTitle.trim(),
      'score': score,
      'max_score': 20,
      if (correctionBotFileId != null)
        'correction_file_id': correctionBotFileId.toString(),
      if (correctionFileName?.trim().isNotEmpty == true)
        'correction_title': correctionFileName!.trim(),
    });
    return FirestoreContentBase._createdId(data);
  }

  /// Deletes a grade. Only the teacher who posted it or an admin
  /// (checked against the read-only projection first, then enforced
  /// by the backend — DELETE /api/v1/grades/{id}).
  Future<void> deleteGrade(String id) async {
    final uid = _requireUid();
    final db = _requireFirestore();
    final doc = await db.collection('grades').doc(id).get();
    final data = doc.data();
    if (data == null) {
      throw Exception('النقطة غير موجودة.');
    }
    final isOwner = data['teacherUid'] == uid;
    if (!isOwner && !await _isAdmin(uid)) {
      throw Exception('لا يمكنك حذف نقطة لم ترفعها.');
    }
    await _requireBackend().backendDeleteGrade(id);
  }
}

/// Announcements (`announcements` collection).
///
/// Schema: {title, body, authorUid, authorName,
/// target ('all' or a stream name), stream (String?, nullable),
/// createdAt}.
class AnnouncementsService extends FirestoreContentBase {
  AnnouncementsService({
    super.firestore,
    super.auth,
    super.authService,
    super.backend,
  });

  /// Live announcements for any authenticated user, newest first.
  Stream<List<Map<String, dynamic>>> watchAnnouncements() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db.collection('announcements').snapshots().map(
          (snap) => FirestoreContentBase._newestFirst(
              FirestoreContentBase._docsWithId(snap)),
        );
  }

  /// Posts an announcement. Teacher/admin only. [target] is 'all'
  /// or a stream name; [stream] carries the stream name when the
  /// target is a specific stream. Ecosystem v4: the write goes
  /// through the backend (POST /api/v1/announcements) — the server
  /// derives `authorUid` / `authorName` from the Firebase ID token.
  /// Returns the new document id, only after the backend answers 2xx.
  Future<String> postAnnouncement({
    required String title,
    required String body,
    required String target,
    String? stream,
  }) async {
    await _requireTeacherOrAdmin();
    _requireUid();
    if (title.trim().isEmpty) {
      throw Exception('أدخل عنوان الإعلان.');
    }
    if (body.trim().isEmpty) {
      throw Exception('أدخل نص الإعلان.');
    }
    final cleanTarget = target.trim();
    if (cleanTarget.isEmpty) {
      throw Exception('اختر مستلمي الإعلان.');
    }
    final data = await _requireBackend().backendCreateAnnouncement({
      'title': title.trim(),
      'body': body.trim(),
      'target': cleanTarget,
      'stream': stream?.trim().isEmpty == true ? null : stream?.trim(),
    });
    return FirestoreContentBase._createdId(data);
  }

  /// Deletes an announcement. Only its author or an admin (checked
  /// against the read-only projection first, then enforced by the
  /// backend — DELETE /api/v1/announcements/{id}).
  Future<void> deleteAnnouncement(String id) async {
    final uid = _requireUid();
    final db = _requireFirestore();
    final doc = await db.collection('announcements').doc(id).get();
    final data = doc.data();
    if (data == null) {
      throw Exception('الإعلان غير موجود.');
    }
    final isAuthor = data['authorUid'] == uid;
    if (!isAuthor && !await _isAdmin(uid)) {
      throw Exception('لا يمكنك حذف إعلان لم تنشره.');
    }
    await _requireBackend().backendDeleteAnnouncement(id);
  }
}

/// Teachers directory (`teachers` collection).
///
/// Schema: {name, subject, stream (String?),
/// firebaseUid (String?), telegramId (int?), createdAt}.
/// `firebaseUid` is filled when the teacher activates in-app chat
/// (see `identities/tg_<id>`); `telegramId` is kept so the old
/// bot-based chat fallback can still find them.
class TeachersService extends FirestoreContentBase {
  TeachersService({
    super.firestore,
    super.auth,
    super.authService,
    super.backend,
  });

  /// Live teachers list, alphabetical by name (in memory).
  Stream<List<Map<String, dynamic>>> watchTeachers() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db.collection('teachers').snapshots().map((snap) {
      final teachers = FirestoreContentBase._docsWithId(snap);
      teachers.sort(
        (a, b) => (a['name'] as String? ?? '')
            .compareTo(b['name'] as String? ?? ''),
      );
      return teachers;
    });
  }

  /// Adds a teacher to the directory. Admin only. Ecosystem v4:
  /// POST /api/v1/teachers/sync — the plain POST /teachers requires
  /// a backend `user_id` the admin never has (gap-1 fix: the old
  /// body was a 422); sync upserts by name + subject (+ stream),
  /// which is exactly what the admin enters. Returns the new
  /// document id, only after the backend answers 2xx.
  Future<String> addTeacher({
    required String name,
    required String subject,
    String? stream,
    int? telegramId,
  }) async {
    await _requireAdmin();
    if (name.trim().isEmpty) {
      throw Exception('أدخل اسم الأستاذ.');
    }
    if (subject.trim().isEmpty) {
      throw Exception('أدخل مادة الأستاذ.');
    }
    final data = await _requireBackend().backendSyncTeacher({
      'name': name.trim(),
      'subject': subject.trim(),
      'stream': stream?.trim().isEmpty == true ? null : stream?.trim(),
      'telegramId': telegramId,
    });
    return FirestoreContentBase._createdId(data);
  }

  /// Removes a teacher from the directory. Admin only. Ecosystem
  /// v4: DELETE /api/v1/teachers/{id}.
  Future<void> removeTeacher(String id) async {
    await _requireAdmin();
    await _requireBackend().backendDeleteTeacher(id);
  }

  /// Keeps the teachers directory self-maintaining: when a teacher
  /// signs in, their directory entry is created (or linked to their
  /// Firebase uid when the admin already added them by Telegram id),
  /// so students can always open an in-app chat with them.
  /// Teacher/admin only; the caller's own uid is always stored.
  /// Ecosystem v4: POST /api/v1/teachers/sync — the server does the
  /// upsert (by uid, then by Telegram id); the client no longer
  /// queries and writes the `teachers` collection directly.
  Future<void> syncSelfTeacher({
    required String name,
    required String subject,
    String? stream,
    int? telegramId,
  }) async {
    await _requireTeacherOrAdmin();
    _requireUid();
    final cleanName = name.trim();
    final cleanSubject = subject.trim();
    if (cleanName.isEmpty) throw Exception('أدخل اسم الأستاذ.');
    if (cleanSubject.isEmpty) throw Exception('أدخل مادة الأستاذ.');
    await _requireBackend().backendSyncTeacher({
      'name': cleanName,
      'subject': cleanSubject,
      'stream': stream?.trim(),
      'telegramId': telegramId,
    });
  }
}

/// Admin overview numbers, counted straight from Firestore with
/// `.get()` + length (NOT `.count()` aggregation — fake_cloud_
/// firestore compatibility).
///
/// Returned map: {users, students, teachers, pending, files, grades,
/// announcements}.
class AdminStatsService extends FirestoreContentBase {
  AdminStatsService({
    super.firestore,
    super.auth,
    super.authService,
    super.backend,
  });

  Future<Map<String, int>> getOverview() async {
    await _requireAdmin();
    final db = _requireFirestore();

    final usersSnap = await db.collection('users').get();
    var students = 0;
    var teachers = 0;
    var pending = 0;
    for (final doc in usersSnap.docs) {
      final data = doc.data();
      if (data['role'] == 'student') students++;
      if (data['role'] == 'teacher') teachers++;
      if (data['status'] == 'pending') pending++;
    }

    final filesSnap = await db.collection('classFiles').get();
    final gradesSnap = await db.collection('grades').get();
    final announcementsSnap = await db.collection('announcements').get();

    return {
      'users': usersSnap.docs.length,
      'students': students,
      'teachers': teachers,
      'pending': pending,
      'files': filesSnap.docs.length,
      'grades': gradesSnap.docs.length,
      'announcements': announcementsSnap.docs.length,
    };
  }
}

/// Channel configuration (`config/channels` document).
///
/// Schema: {publicTitle, publicInvite, teachersTitle,
/// teachersInvite}. The invites are the links the channel cards
/// open; the titles are shown on the cards and in the admin
/// channel settings.
class ChannelsConfigService extends FirestoreContentBase {
  ChannelsConfigService({
    super.firestore,
    super.auth,
    super.authService,
    super.backend,
  });

  static const String _docId = 'channels';

  /// Live channel config; `{}` while the document does not exist.
  Stream<Map<String, dynamic>> watchChannels() {
    final db = _firestore;
    if (db == null) return Stream.value(const {});
    return db
        .collection('config')
        .doc(_docId)
        .snapshots()
        .map((doc) => doc.data() ?? const {});
  }

  /// Saves the channel config (merge, so unknown fields survive).
  /// Admin only. Ecosystem v4: POST /api/v1/config/channels.
  Future<void> saveChannels({
    required String publicTitle,
    required String publicInvite,
    required String teachersTitle,
    required String teachersInvite,
  }) async {
    await _requireAdmin();
    await _requireBackend().backendSaveChannels({
      'publicTitle': publicTitle.trim(),
      'publicInvite': publicInvite.trim(),
      'teachersTitle': teachersTitle.trim(),
      'teachersInvite': teachersInvite.trim(),
    });
  }
}
