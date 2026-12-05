// 3AM3 — Firestore data service (v3.0, Stage 2b).
//
// Covers the Stage 2 collections behind the frozen Stage 1 auth
// contract:
//   * `users` — admin approval queue (status pending / ok / rejected /
//     banned) on top of the profiles created by [FirebaseAuthService].
//   * `streams` — `{name, subjects: [string]}` documents, admin-managed.
//   * `chats` + `messages` — teacher chat. A chat id is deterministic:
//     `chat_<uidA>_<uidB>` with the two uids sorted alphabetically, so
//     opening the same conversation twice reuses the same document.
//   * `classFiles` — metadata for files uploaded through the
//     Telegram bot (the bot stores the bytes in the private
//     channel; the app never touches Firebase Storage — no bucket
//     exists and Firebase now requires the Blaze plan for one).
//     New uploads are written with `source: 'bot'` and the bot
//     file id, unified in the UI with the bot files served by the
//     backend API.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'api_service.dart';
import 'firebase_auth_service.dart';

/// Uploads a file to the bot ([KismApiService.uploadFile]) and
/// returns the decoded JSON. The default implementation uses the
/// injected [KismApiService]; tests inject a fake.
typedef BotUploadFn = Future<Map<String, dynamic>> Function({
  required String title,
  required String subject,
  required String category,
  required PlatformFile file,
});

/// Lists the bot's files ([KismApiService.getFiles]). Used after an
/// upload to find the new row's id (the upload endpoint returns
/// only `{"ok": true}`). Tests inject a fake.
typedef BotListFilesFn = Future<List<dynamic>> Function();

/// A teacher who has not activated in-app chat yet.
class TeacherChatNotActivated implements Exception {
  const TeacherChatNotActivated(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Test seams (constructor parameters, all optional): a
/// [FirebaseFirestore], a [FirebaseAuth], the [FirebaseAuthService]
/// that owns the cached email profile (its `currentEmailUser` is the
/// source of truth for the caller's role / display name), a
/// [KismApiService] for bot uploads, and a [BotUploadFn] /
/// [BotListFilesFn] pair that replaces the real bot calls (tests
/// inject fakes).
class FirestoreDataService {
  FirestoreDataService({
    FirebaseFirestore? firestore,
    FirebaseAuth? auth,
    FirebaseAuthService? authService,
    KismApiService? api,
    BotUploadFn? botUploadFn,
    BotListFilesFn? botListFilesFn,
  })  : _firestoreOverride = firestore,
        _authOverride = auth,
        _authService = authService,
        _api = api,
        _botUploadFnOverride = botUploadFn,
        _botListFilesFnOverride = botListFilesFn;

  final FirebaseFirestore? _firestoreOverride;
  final FirebaseAuth? _authOverride;
  final FirebaseAuthService? _authService;
  final KismApiService? _api;
  final BotUploadFn? _botUploadFnOverride;
  final BotListFilesFn? _botListFilesFnOverride;

  /// The bot upload implementation, resolved lazily so constructing
  /// the service never touches the network (tests build it with no
  /// api and inject [botUploadFn] instead).
  BotUploadFn get _botUploadFn =>
      _botUploadFnOverride ??
      _api?.uploadFile ??
      (throw Exception('لم يتم ربط خدمة البوت بعد.'));

  /// The bot file-list implementation, resolved like [_botUploadFn].
  BotListFilesFn get _botListFilesFn =>
      _botListFilesFnOverride ??
      _api?.getFiles ??
      (throw Exception('لم يتم ربط خدمة البوت بعد.'));

  static const String teacherNotActivatedMessage =
      'الأستاذ لم يفعّل المحادثة داخل التطبيق بعد — يمكنك مراسلته عبر البوت';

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
      final doc =
          await _firestore?.collection('users').doc(uid).get();
      final docName = (doc?.data()?['realName'] as String?)?.trim();
      if (docName != null && docName.isNotEmpty) return docName;
    } catch (_) {}
    return 'مستخدم';
  }

  /// True when the caller is an admin: the cached email profile's
  /// role first (populated by sign-in / register / checkStatus), the
  /// `users` document as a fallback.
  Future<bool> _isAdmin(String uid) async {
    final cachedRole = _authService?.currentEmailUser?['role'] as String?;
    if (cachedRole != null) return cachedRole == 'admin';
    try {
      final doc =
          await _firestore?.collection('users').doc(uid).get();
      return (doc?.data()?['role'] as String?) == 'admin';
    } catch (_) {
      return false;
    }
  }

  Future<void> _requireAdmin() async {
    final uid = _requireUid();
    if (!await _isAdmin(uid)) {
      throw Exception('هذه العملية للأدمن فقط.');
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

  // --- Own profile (v3.1) ---

  /// Updates the caller's own profile fields (`realName` / `stream`
  /// / `subject`) in their `users` document. Works for every
  /// Firebase user — email/Google AND anonymous Telegram sessions —
  /// because it writes the document directly (merge-set, so it also
  /// creates the document when it does not exist yet). Never touches
  /// `status` or `role` (the rules forbid owners from changing them).
  /// Returns the updated document (with `id`/`uid`).
  Future<Map<String, dynamic>> updateOwnProfileFields(
    Map<String, dynamic> fields,
  ) async {
    final uid = _requireUid();
    final allowed = <String, dynamic>{};
    for (final key in const ['realName', 'stream', 'subject']) {
      if (fields.containsKey(key)) allowed[key] = fields[key];
    }
    if (allowed.isEmpty) {
      throw Exception('لا توجد حقول لتحديثها.');
    }
    final db = _requireFirestore();
    await db
        .collection('users')
        .doc(uid)
        .set(allowed, SetOptions(merge: true));
    final doc = await db.collection('users').doc(uid).get();
    final data = Map<String, dynamic>.from(doc.data() ?? {});
    data.putIfAbsent('uid', () => doc.id);
    data['id'] = doc.id;
    return data;
  }

  /// The bot file id of a `classFiles` document, or `null`.
  /// Used after [uploadViaBot] to recover the bot file id for a
  /// grade correction (the upload returns the document id only).
  Future<int?> classFileBotFileId(String docId) async {
    final doc =
        await _requireFirestore().collection('classFiles').doc(docId).get();
    final value = doc.data()?['botFileId'];
    if (value is int) return value;
    return int.tryParse(value?.toString() ?? '');
  }

  // --- Registration requests (admin) ---

  /// Live list of users waiting for admin approval.
  Stream<List<Map<String, dynamic>>> pendingRegistrations() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db
        .collection('users')
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .map(_docsWithId);
  }

  /// Approves a pending user and sets their role / stream / subject.
  Future<void> approveUser(
    String uid, {
    String? role,
    String? stream,
    String? subject,
  }) async {
    await _requireAdmin();
    final update = <String, dynamic>{'status': 'ok'};
    if (role != null && role.trim().isNotEmpty) {
      update['role'] = role.trim();
    }
    if (stream != null && stream.trim().isNotEmpty) {
      update['stream'] = stream.trim();
    }
    if (subject != null) update['subject'] = subject.trim();
    await _requireFirestore().collection('users').doc(uid).update(update);
  }

  Future<void> rejectUser(String uid) async {
    await _requireAdmin();
    await _requireFirestore()
        .collection('users')
        .doc(uid)
        .update({'status': 'rejected'});
  }

  Future<void> banUser(String uid) async {
    await _requireAdmin();
    await _requireFirestore()
        .collection('users')
        .doc(uid)
        .update({'status': 'banned'});
  }

  Future<void> unbanUser(String uid) async {
    await _requireAdmin();
    await _requireFirestore()
        .collection('users')
        .doc(uid)
        .update({'status': 'ok'});
  }

  // --- Current user profile & admin user management (v3.1) ---

  /// The caller's own `users` document (with `id` / `uid`), or
  /// `null` when it does not exist yet (e.g. a Telegram session
  /// that never completed onboarding).
  Future<Map<String, dynamic>?> currentUserProfile() async {
    final uid = _requireUid();
    final db = _firestore;
    if (db == null) return null;
    final doc = await db.collection('users').doc(uid).get();
    final data = doc.data();
    if (data == null) return null;
    final profile = Map<String, dynamic>.from(data);
    profile.putIfAbsent('uid', () => doc.id);
    profile['id'] = doc.id;
    return profile;
  }

  /// Creates the caller's `users` document when it is missing, for
  /// a Telegram session the bot already authenticated: status is
  /// 'ok' straight away (no admin approval queue — the bot is the
  /// authenticator). When [telegramId] is given, also links the
  /// Telegram identity in `identities/tg_<id>` (merge, so the
  /// realName / role written by [FirebaseAuthService.registerIdentity]
  /// survive). Never overwrites an existing profile.
  Future<void> ensureTelegramUserProfile({
    required String realName,
    String role = 'student',
    String stream = '',
    String subject = '',
    int? telegramId,
  }) async {
    final uid = _requireUid();
    final db = _requireFirestore();
    final ref = db.collection('users').doc(uid);
    final existing = await ref.get();
    if (!existing.exists) {
      await ref.set({
        'uid': uid,
        'email': '',
        'realName': realName.trim(),
        'role': role.trim(),
        'stream': stream.trim(),
        'subject': subject.trim(),
        'status': 'ok',
        'provider': 'telegram',
        'telegramId': telegramId,
        'createdAt': FieldValue.serverTimestamp(),
      });
    }
    if (telegramId != null) {
      await db.collection('identities').doc('tg_$telegramId').set({
        'firebaseUid': uid,
        'telegramId': telegramId,
      }, SetOptions(merge: true));
    }
  }

  /// Live list of all users, newest first (sorted in memory — no
  /// composite index needed). Admin only in the UI; the rules still
  /// enforce read access per document.
  Stream<List<Map<String, dynamic>>> watchAdminUsers() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db.collection('users').snapshots().map((snap) {
      final users = _docsWithId(snap);
      users.sort(
        (a, b) => _compareTimestamps(b['createdAt'], a['createdAt']),
      );
      return users;
    });
  }

  /// Changes a user's role (and subject, for teachers). Admin only.
  Future<void> setUserRole(String uid, String role, String subject) async {
    await _requireAdmin();
    final cleanRole = role.trim();
    if (cleanRole.isEmpty) {
      throw Exception('اختر دور المستخدم.');
    }
    await _requireFirestore().collection('users').doc(uid).update({
      'role': cleanRole,
      'subject': subject.trim(),
    });
  }

  /// Changes a user's status ('ok' / 'banned' / 'rejected').
  /// Admin only.
  Future<void> setUserStatus(String uid, String status) async {
    await _requireAdmin();
    const allowed = {'ok', 'banned', 'rejected'};
    if (!allowed.contains(status)) {
      throw Exception('حالة غير صالحة.');
    }
    await _requireFirestore()
        .collection('users')
        .doc(uid)
        .update({'status': status});
  }

  // --- Streams & subjects (admin writes, everyone reads) ---

  Stream<List<Map<String, dynamic>>> watchStreams() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db.collection('streams').snapshots().map(_docsWithId);
  }

  Future<void> addSubject(String streamId, String subject) async {
    await _requireAdmin();
    final clean = subject.trim();
    if (clean.isEmpty) throw Exception('أدخل اسم المادة.');
    await _requireFirestore().collection('streams').doc(streamId).update({
      'subjects': FieldValue.arrayUnion([clean]),
    });
  }

  Future<void> removeSubject(String streamId, String subject) async {
    await _requireAdmin();
    await _requireFirestore().collection('streams').doc(streamId).update({
      'subjects': FieldValue.arrayRemove([subject]),
    });
  }

  /// Creates a stream document and returns its id.
  Future<String> createStream(String name) async {
    await _requireAdmin();
    final clean = name.trim();
    if (clean.isEmpty) throw Exception('أدخل اسم الشعبة.');
    final ref = await _requireFirestore().collection('streams').add({
      'name': clean,
      'subjects': <String>[],
      'createdAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  Future<void> deleteStream(String streamId) async {
    await _requireAdmin();
    await _requireFirestore().collection('streams').doc(streamId).delete();
  }

  /// Subjects of the stream named [stream] (for filter lists).
  /// Returns an empty list when Firestore has no such stream — the
  /// caller then falls back to the `/api/me` subject list.
  Future<List<String>> subjectsForStream(String stream) async {
    final db = _firestore;
    if (db == null) return [];
    final snap = await db
        .collection('streams')
        .where('name', isEqualTo: stream)
        .limit(1)
        .get();
    if (snap.docs.isEmpty) return [];
    final subjects = snap.docs.first.data()['subjects'];
    if (subjects is! List) return [];
    return subjects.map((s) => s.toString()).toList();
  }

  // --- Chat ---

  /// Returns the deterministic chat id with the teacher, creating
  /// the chat document on first use. Throws
  /// [TeacherChatNotActivated] when the teacher has no
  /// `identities/tg_<id>` document yet (i.e. never opened the app
  /// with a Telegram session, so no Firebase uid exists to chat with).
  Future<String> getOrCreateChatWithTeacher({
    required int teacherTelegramId,
    required String teacherName,
  }) async {
    final uid = _requireUid();
    final db = _requireFirestore();
    final identity = await db
        .collection('identities')
        .doc('tg_$teacherTelegramId')
        .get();
    final teacherUid = identity.data()?['firebaseUid'] as String?;
    if (teacherUid == null || teacherUid.isEmpty) {
      throw const TeacherChatNotActivated(teacherNotActivatedMessage);
    }
    if (teacherUid == uid) {
      throw Exception('لا يمكنك مراسلة نفسك.');
    }
    final parts = [uid, teacherUid]..sort();
    final chatId = 'chat_${parts[0]}_${parts[1]}';
    final myName = await _currentDisplayName(uid);
    final ref = db.collection('chats').doc(chatId);
    final existing = await ref.get();
    if (!existing.exists) {
      await ref.set({
        'participantUids': parts,
        'participantKeys': parts,
        'participantNames': {uid: myName, teacherUid: teacherName},
        'lastMessage': '',
        'lastMessageAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      // Keep the teacher's display name fresh without touching the
      // last message.
      await ref.set({
        'participantNames': {teacherUid: teacherName},
      }, SetOptions(merge: true));
    }
    return chatId;
  }

  /// Same as [getOrCreateChatWithTeacher] but taking the teacher's
  /// Firebase uid directly (v3.1: the teachers directory now lives
  /// in Firestore, so no Telegram id lookup is needed). Throws
  /// when the teacher uid is the caller's own.
  Future<String> getOrCreateChatWithUid({
    required String teacherUid,
    required String teacherName,
  }) async {
    final uid = _requireUid();
    final db = _requireFirestore();
    if (teacherUid.isEmpty) {
      throw Exception('معرّف الأستاذ غير متوفر.');
    }
    if (teacherUid == uid) {
      throw Exception('لا يمكنك مراسلة نفسك.');
    }
    final parts = [uid, teacherUid]..sort();
    final chatId = 'chat_${parts[0]}_${parts[1]}';
    final myName = await _currentDisplayName(uid);
    final ref = db.collection('chats').doc(chatId);
    final existing = await ref.get();
    if (!existing.exists) {
      await ref.set({
        'participantUids': parts,
        'participantKeys': parts,
        'participantNames': {uid: myName, teacherUid: teacherName},
        'lastMessage': '',
        'lastMessageAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } else {
      // Keep the teacher's display name fresh without touching the
      // last message.
      await ref.set({
        'participantNames': {teacherUid: teacherName},
      }, SetOptions(merge: true));
    }
    return chatId;
  }

  /// Live list of the current user's chats, newest first
  /// (sorted in memory — no composite index needed). Each map
  /// carries `id`, `otherUid` and `otherName` for the list UI.
  Stream<List<Map<String, dynamic>>> watchChats() {
    final db = _firestore;
    final uid = currentUid;
    if (db == null || uid == null) return Stream.value(const []);
    return db
        .collection('chats')
        .where('participantUids', arrayContains: uid)
        .snapshots()
        .map((snap) {
      final chats = _docsWithId(snap);
      chats.sort(
        (a, b) => _compareTimestamps(b['updatedAt'], a['updatedAt']),
      );
      for (final chat in chats) {
        final uids = (chat['participantUids'] as List?) ?? const [];
        final other = uids
            .map((e) => e.toString())
            .firstWhere((e) => e != uid, orElse: () => '');
        chat['otherUid'] = other;
        final names = chat['participantNames'];
        chat['otherName'] = names is Map ? (names[other]?.toString() ?? '') : '';
      }
      return chats;
    });
  }

  /// Live messages of a chat, oldest first.
  Stream<List<Map<String, dynamic>>> watchMessages(String chatId) {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db
        .collection('chats')
        .doc(chatId)
        .collection('messages')
        .snapshots()
        .map((snap) {
      final messages = _docsWithId(snap);
      messages.sort(
        (a, b) => _compareTimestamps(a['createdAt'], b['createdAt']),
      );
      return messages;
    });
  }

  Future<void> sendMessage(String chatId, String text) async {
    final uid = _requireUid();
    final clean = text.trim();
    if (clean.isEmpty) throw Exception('اكتب رسالتك أولاً.');
    final db = _requireFirestore();
    final myName = await _currentDisplayName(uid);
    final now = FieldValue.serverTimestamp();
    await db.collection('chats').doc(chatId).collection('messages').add({
      'senderUid': uid,
      'senderName': myName,
      'text': clean,
      'createdAt': now,
      'readBy': [uid],
    });
    await db.collection('chats').doc(chatId).set({
      'lastMessage': clean,
      'lastMessageAt': now,
      'updatedAt': now,
    }, SetOptions(merge: true));
  }

  /// Marks every message not sent by the current user as read.
  Future<void> markRead(String chatId) async {
    final uid = _requireUid();
    final db = _requireFirestore();
    final snap = await db
        .collection('chats')
        .doc(chatId)
        .collection('messages')
        .get();
    final batch = db.batch();
    var pending = 0;
    for (final doc in snap.docs) {
      final data = doc.data();
      if (data['senderUid'] == uid) continue;
      final readBy = (data['readBy'] as List?) ?? const [];
      if (readBy.map((e) => e.toString()).contains(uid)) continue;
      batch.update(doc.reference, {
        'readBy': FieldValue.arrayUnion([uid]),
      });
      pending++;
    }
    if (pending > 0) await batch.commit();
  }

  /// Live total of unread messages across all of the current user's
  /// chats. Implemented with simple per-chat queries (no composite
  /// index): re-counts whenever the chat list changes or any chat's
  /// messages change — so opening a chat (which marks its messages
  /// read) clears the badge.
  Stream<int> unreadCount() {
    final uid = currentUid;
    if (uid == null) return Stream.value(0);
    final controller = StreamController<int>();
    StreamSubscription<List<Map<String, dynamic>>>? chatsSub;
    final msgSubs = <String, StreamSubscription<List<Map<String, dynamic>>>>{};
    var latestChats = <Map<String, dynamic>>[];

    Future<void> recount() async {
      final db = _firestore;
      if (db == null || controller.isClosed) return;
      var total = 0;
      for (final chat in latestChats) {
        final snap = await db
            .collection('chats')
            .doc(chat['id'] as String)
            .collection('messages')
            .get();
        for (final doc in snap.docs) {
          final data = doc.data();
          if (data['senderUid'] == uid) continue;
          final readBy = (data['readBy'] as List?) ?? const [];
          if (!readBy.map((e) => e.toString()).contains(uid)) total++;
        }
      }
      if (!controller.isClosed) controller.add(total);
    }

    void resubscribe() {
      for (final sub in msgSubs.values) {
        unawaited(sub.cancel());
      }
      msgSubs.clear();
      for (final chat in latestChats) {
        final id = chat['id'] as String;
        msgSubs[id] = watchMessages(id).listen(
          (_) => unawaited(recount()),
          onError: (_) {},
        );
      }
      unawaited(recount());
    }

    chatsSub = watchChats().listen(
      (chats) {
        latestChats = chats;
        resubscribe();
      },
      onError: (_) {
        if (!controller.isClosed) controller.add(0);
      },
    );
    controller.onCancel = () async {
      await chatsSub?.cancel();
      for (final sub in msgSubs.values) {
        await sub.cancel();
      }
    };
    return controller.stream;
  }

  // --- Class files (Telegram bot) ---

  /// Uploads [file] to the bot and creates the `classFiles`
  /// document with `source: 'bot'`. Returns the document id, or
  /// `null` when the uploaded file could not be found in the bot's
  /// list afterwards (the upload endpoint returns only
  /// `{"ok": true}`, so the new row is matched as the newest entry
  /// with the same title + subject) — the file is still on the bot
  /// and visible through the bot list, so the caller refreshes it.
  /// Requires the admin to have linked the bot's private storage
  /// channel, otherwise the bot answers 400.
  Future<String?> uploadViaBot({
    required String title,
    required String subject,
    required PlatformFile file,
  }) async {
    final uid = _requireUid();
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty) throw Exception('أدخل عنوان الملف.');
    if (subject.trim().isEmpty) throw Exception('اختر المادة.');
    await _botUploadFn(
      title: cleanTitle,
      subject: subject.trim(),
      category: '',
      file: file,
    );
    final botId = await _findNewestBotFileId(
      title: cleanTitle,
      subject: subject.trim(),
    );
    if (botId == null) return null;
    final myName = await _currentDisplayName(uid);
    final ref = await _requireFirestore().collection('classFiles').add({
      'title': cleanTitle,
      'subject': subject.trim(),
      'category': '',
      'uploaderName': myName,
      'uploaderUid': uid,
      'source': 'bot',
      'botFileId': botId,
      'storagePath': null,
      'downloadUrl': null,
      'fileName': file.name,
      'createdAt': FieldValue.serverTimestamp(),
    });
    return ref.id;
  }

  /// Newest bot file id with this title + subject, or `null`.
  /// `GET /api/files` returns newest first, so the first match is
  /// the row the upload just created.
  Future<int?> _findNewestBotFileId({
    required String title,
    required String subject,
  }) async {
    try {
      final files = await _botListFilesFn();
      for (final f in files) {
        if (f is! Map) continue;
        if ((f['title']?.toString() ?? '') != title) continue;
        if ((f['subject']?.toString() ?? '') != subject) continue;
        final id = f['id'] is int
            ? f['id'] as int
            : int.tryParse(f['id']?.toString() ?? '');
        if (id != null) return id;
      }
    } catch (_) {}
    return null;
  }

  /// Live list of class files, newest first
  /// (sorted in memory — no composite index needed).
  Stream<List<Map<String, dynamic>>> watchClassFiles() {
    final db = _firestore;
    if (db == null) return Stream.value(const []);
    return db.collection('classFiles').snapshots().map((snap) {
      final files = _docsWithId(snap);
      files.sort(
        (a, b) => _compareTimestamps(b['createdAt'], a['createdAt']),
      );
      return files;
    });
  }

  /// Normalizes a bot file (from `KismApiService.getFiles()`) to the
  /// same shape as a `classFiles` document, so the library UI can
  /// render one unified list.
  static Map<String, dynamic> botFileToUnified(Map<String, dynamic> file) {
    return {
      'id': file['id'],
      'title': (file['title'] as Object?)?.toString() ?? '',
      'subject': (file['subject'] as Object?)?.toString() ?? '',
      'category': (file['category'] as Object?)?.toString() ?? '',
      'uploaderName': (file['uploader_name'] as Object?)?.toString() ?? '',
      'uploaderUid': '',
      'source': 'bot',
      'botFileId': file['id'],
      'storagePath': null,
      'downloadUrl': null,
      'fileName': (file['file_name'] as Object?)?.toString() ?? '',
      'createdAt': null,
    };
  }
}
