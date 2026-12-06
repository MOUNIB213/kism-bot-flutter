// 3AM3 — Firebase email / Google auth service (v3.0, Stage 2a).
//
// Real implementation behind the frozen Stage 1 contract: the public
// signatures below are unchanged, so every call site in the login /
// profile screens works without modification.
//
// Modes:
//   * Stub mode — [FirebaseOptionsConfig.isConfigured] is false (the
//     `PASTE_YOUR_*` placeholders are still there): every entry point
//     returns `not_configured` (or `error` for [checkStatus], as the
//     stub did) without touching Firebase or opening the Google
//     account chooser.
//   * Configured mode — Firebase is initialized once in [init] from
//     [FirebaseOptionsConfig]; user profiles live in Firestore at
//     `users/{uid}` with a `status` field (`ok` / `pending` /
//     `rejected` / `banned`) decided by the admin.
//
// Test seams (constructor parameters, all optional): a [FirebaseAuth]
// and a [FirebaseFirestore] instance (used with firebase_auth_mocks /
// fake_cloud_firestore in tests) and a [GoogleTokenSupplier] that
// replaces the Google account chooser (opening the chooser needs a
// real device, so tests inject fake tokens instead).
import 'dart:developer' as developer;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../config/firebase_options.dart';
import 'api_service.dart';

class EmailAuthResult {
  final String
      status; // 'ok' | 'pending' | 'rejected' | 'banned' | 'not_configured' | 'error'
  final String? message; // رسالة عربية
  final Map<String, dynamic>?
      user; // {uid, email, realName, role, stream, subject, status}

  const EmailAuthResult({required this.status, this.message, this.user});
}

/// Google ID / access tokens returned by the account chooser.
/// `null` from the supplier means the user cancelled the chooser.
class GoogleTokens {
  const GoogleTokens({this.idToken, this.accessToken});

  final String? idToken;
  final String? accessToken;
}

/// Opens the Google account chooser and returns its tokens, or `null`
/// when the user cancels. Injected in tests with fake tokens.
typedef GoogleTokenSupplier = Future<GoogleTokens?> Function();

class FirebaseAuthService {
  FirebaseAuthService({
    FirebaseAuth? auth,
    FirebaseFirestore? firestore,
    GoogleTokenSupplier? googleTokenSupplier,
    KismApiService? api,
  })  : _authOverride = auth,
        _firestoreOverride = firestore,
        _googleTokenSupplier = googleTokenSupplier,
        _api = api;

  static bool get isConfigured => FirebaseOptionsConfig.isConfigured;

  static const String _notConfiguredMessage =
      'لم يتم إعداد Firebase بعد — أكمل خطوات الدليل ثم ألصق القيم';
  static const String _networkMessage =
      'تعذّر الاتصال. تحقق من اتصالك بالإنترنت وحاول مجدداً.';

  final FirebaseAuth? _authOverride;
  final FirebaseFirestore? _firestoreOverride;
  final GoogleTokenSupplier? _googleTokenSupplier;

  /// Central backend client (ecosystem v4). When set,
  /// [updateProfileFields] writes through the backend
  /// (PATCH /api/v1/users/me); when null it keeps the legacy direct
  /// Firestore update (used by the existing auth tests and by any
  /// caller that never wires an api — production always wires one
  /// via ProfileScreen).
  final KismApiService? _api;

  /// True when Firebase values are pasted, or when test doubles were
  /// injected (injected doubles imply a configured backend in tests).
  bool get _configured =>
      isConfigured || _authOverride != null || _firestoreOverride != null;

  FirebaseAuth get _auth => _authOverride ?? FirebaseAuth.instance;

  FirebaseFirestore get _firestore =>
      _firestoreOverride ?? FirebaseFirestore.instance;

  /// The signed-in user's profile, cached across instances (the app
  /// constructs a new service per screen). Populated by [init] and by
  /// every successful sign-in / register / status check, cleared by
  /// [signOut] and whenever there is no non-anonymous user.
  static Map<String, dynamic>? _cachedEmailUser;
  static String? _cachedUid;

  static void _cacheUser(String uid, Map<String, dynamic> user) {
    _cachedUid = uid;
    _cachedEmailUser = Map<String, dynamic>.from(user);
  }

  static void _clearCache() {
    _cachedUid = null;
    _cachedEmailUser = null;
  }

  // --- Validation (local, before any Firebase call) ---

  static bool isValidEmail(String value) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value.trim());

  static EmailAuthResult? _validateEmailPassword(
    String email,
    String password,
  ) {
    if (!isValidEmail(email)) {
      return const EmailAuthResult(
        status: 'error',
        message: 'أدخل بريداً إلكترونياً صحيحاً.',
      );
    }
    if (password.length < 8) {
      return const EmailAuthResult(
        status: 'error',
        message: 'كلمة السر قصيرة — 8 أحرف على الأقل.',
      );
    }
    return null;
  }

  // --- Firebase error translation ---

  static String _authErrorMessage(FirebaseAuthException e) {
    switch (e.code) {
      case 'invalid-email':
        return 'أدخل بريداً إلكترونياً صحيحاً.';
      case 'user-not-found':
        return 'لا يوجد حساب بهذا البريد الإلكتروني.';
      case 'wrong-password':
      case 'invalid-credential':
        return 'البريد الإلكتروني أو كلمة السر غير صحيحة.';
      case 'email-already-in-use':
        return 'هذا البريد الإلكتروني مسجل مسبقاً.';
      case 'user-disabled':
        return 'تم تعطيل هذا الحساب. تواصل مع الأدمن.';
      case 'too-many-requests':
        return 'محاولات كثيرة — انتظر قليلاً ثم حاول مجدداً.';
      case 'operation-not-allowed':
        return 'تسجيل الدخول بهذه الطريقة غير مفعّل — تواصل مع الأدمن.';
      case 'weak-password':
        return 'كلمة السر ضعيفة — اختر كلمة سر أقوى.';
      case 'network-request-failed':
        return _networkMessage;
      default:
        return 'حدث خطأ أثناء تسجيل الدخول. تحقق من اتصالك وحاول مجدداً.';
    }
  }

  static const EmailAuthResult _notConfiguredResult = EmailAuthResult(
    status: 'not_configured',
    message: _notConfiguredMessage,
  );

  /// Returns `null` when Firebase cannot be reached because it was
  /// never initialized (init failed or was never called); the caller
  /// then answers `not_configured` (or `error` for [checkStatus]).
  FirebaseAuth? _authOrNull() {
    try {
      return _auth;
    } catch (_) {
      return null;
    }
  }

  // --- Lifecycle ---

  /// Initializes Firebase from [FirebaseOptionsConfig]. No-op while
  /// not configured; on failure logs the error and stays in stub mode
  /// (auth methods answer `not_configured`). With injected test
  /// doubles there is no real app to initialize.
  Future<void> init() async {
    if (!_configured) return;
    if (_authOverride != null || _firestoreOverride != null) {
      await _refreshCachedUser();
      return;
    }
    try {
      if (Firebase.apps.isEmpty) {
        await Firebase.initializeApp(
          options: const FirebaseOptions(
            apiKey: FirebaseOptionsConfig.apiKey,
            authDomain: FirebaseOptionsConfig.authDomain,
            projectId: FirebaseOptionsConfig.projectId,
            storageBucket: FirebaseOptionsConfig.storageBucket,
            messagingSenderId: FirebaseOptionsConfig.messagingSenderId,
            appId: FirebaseOptionsConfig.appId,
          ),
        );
      }
      await _refreshCachedUser();
    } catch (e) {
      developer.log(
        'Firebase initialization failed: $e',
        name: '3AM3.FirebaseAuthService',
      );
    }
  }

  // --- Email auth ---

  Future<EmailAuthResult> signIn(String email, String password) async {
    final validationError = _validateEmailPassword(email, password);
    if (validationError != null) return validationError;
    if (!_configured) return _notConfiguredResult;
    final auth = _authOrNull();
    if (auth == null) return _notConfiguredResult;
    try {
      final credential = await auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'حدث خطأ أثناء تسجيل الدخول. تحقق من اتصالك وحاول مجدداً.',
        );
      }
      return await _resultForUser(user);
    } on FirebaseAuthException catch (e) {
      return EmailAuthResult(status: 'error', message: _authErrorMessage(e));
    } catch (_) {
      return const EmailAuthResult(status: 'error', message: _networkMessage);
    }
  }

  Future<EmailAuthResult> register({
    required String email,
    required String password,
    required String realName,
    required String stream,
    String role = 'student',
  }) async {
    final validationError = _validateEmailPassword(email, password);
    if (validationError != null) return validationError;
    if (realName.trim().isEmpty) {
      return const EmailAuthResult(
        status: 'error',
        message: 'أدخل اسمك الحقيقي.',
      );
    }
    if (stream.trim().isEmpty) {
      return const EmailAuthResult(
        status: 'error',
        message: 'اختر الشعبة.',
      );
    }
    if (!_configured) return _notConfiguredResult;
    final auth = _authOrNull();
    if (auth == null) return _notConfiguredResult;
    try {
      final credential = await auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );
      final user = credential.user;
      if (user == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'حدث خطأ أثناء إنشاء الحساب. تحقق من اتصالك وحاول مجدداً.',
        );
      }
      final profile = <String, dynamic>{
        'uid': user.uid,
        'email': email.trim(),
        'realName': realName.trim(),
        'role': role,
        'stream': stream.trim(),
        'subject': '',
        'status': 'pending',
        'provider': 'email',
        'telegramId': null,
        'createdAt': FieldValue.serverTimestamp(),
      };
      try {
        await _firestore.collection('users').doc(user.uid).set(profile);
      } catch (_) {
        // Profile creation failed: remove the orphan Auth user so the
        // email can be registered again cleanly.
        try {
          await user.delete();
        } catch (_) {}
        return const EmailAuthResult(
          status: 'error',
          message:
              'تعذّر إنشاء ملف الحساب. تحقق من اتصالك بالإنترنت وحاول مجدداً.',
        );
      }
      final userMap = _userMap(user, profile);
      _cacheUser(user.uid, userMap);
      return EmailAuthResult(
        status: 'pending',
        message: 'تم إنشاء حسابك وهو بانتظار قبول الأدمن.',
        user: userMap,
      );
    } on FirebaseAuthException catch (e) {
      return EmailAuthResult(status: 'error', message: _authErrorMessage(e));
    } catch (_) {
      return const EmailAuthResult(status: 'error', message: _networkMessage);
    }
  }

  // --- Google auth ---

  Future<GoogleTokens?> _defaultGoogleTokenSupplier() async {
    final account = await GoogleSignIn().signIn();
    if (account == null) return null;
    final authentication = await account.authentication;
    return GoogleTokens(
      idToken: authentication.idToken,
      accessToken: authentication.accessToken,
    );
  }

  /// Opens the Google account chooser in Stage 2. In stub mode it
  /// returns `not_configured` without calling google_sign_in at all.
  /// An already-approved Google user signs in directly; a new Google
  /// user gets a profile with status `pending` and lands on the
  /// «بانتظار قبول الأدمن» screen; if an email account exists with
  /// the same email, no second profile is created — the user is told
  /// to sign in with email first and link Google from the profile.
  Future<EmailAuthResult> signInWithGoogle() async {
    if (!_configured) {
      return const EmailAuthResult(
        status: 'not_configured',
        message: 'لم يتم إعداد Firebase بعد',
      );
    }
    final auth = _authOrNull();
    if (auth == null) {
      return const EmailAuthResult(
        status: 'not_configured',
        message: 'لم يتم إعداد Firebase بعد',
      );
    }
    try {
      final tokens =
          await (_googleTokenSupplier ?? _defaultGoogleTokenSupplier)();
      if (tokens == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'تم إلغاء تسجيل الدخول عبر Google.',
        );
      }
      if (tokens.idToken == null && tokens.accessToken == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'تعذّر تسجيل الدخول عبر Google — حاول مجدداً.',
        );
      }
      final credential = GoogleAuthProvider.credential(
        idToken: tokens.idToken,
        accessToken: tokens.accessToken,
      );
      final userCredential = await auth.signInWithCredential(credential);
      final user = userCredential.user;
      if (user == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'حدث خطأ أثناء تسجيل الدخول. تحقق من اتصالك وحاول مجدداً.',
        );
      }
      final usersRef = _firestore.collection('users');
      final ownDoc = await usersRef.doc(user.uid).get();
      if (ownDoc.exists && ownDoc.data() != null) {
        return await _resultForUser(user);
      }
      final email = user.email ?? '';
      if (email.isNotEmpty) {
        final byEmail =
            await usersRef.where('email', isEqualTo: email).limit(1).get();
        if (byEmail.docs.isNotEmpty) {
          // An email account already owns this email: do not create a
          // second profile. Sign the fresh Google session back out.
          try {
            await auth.signOut();
          } catch (_) {}
          return const EmailAuthResult(
            status: 'error',
            message:
                'هذا الإيميل مسجل بحساب إيميل — سجّل دخولك بالإيميل أولاً ثم اربط حساب Google من الملف الشخصي.',
          );
        }
      }
      final profile = <String, dynamic>{
        'uid': user.uid,
        'email': email,
        'realName': (user.displayName ?? '').trim(),
        'role': 'student',
        'stream': '',
        'subject': '',
        'status': 'pending',
        'provider': 'google',
        'telegramId': null,
        'createdAt': FieldValue.serverTimestamp(),
      };
      try {
        await usersRef.doc(user.uid).set(profile);
      } catch (_) {
        return const EmailAuthResult(
          status: 'error',
          message:
              'تعذّر إنشاء ملف الحساب. تحقق من اتصالك بالإنترنت وحاول مجدداً.',
        );
      }
      final userMap = _userMap(user, profile);
      _cacheUser(user.uid, userMap);
      return EmailAuthResult(
        status: 'pending',
        message: 'تم إنشاء حسابك وهو بانتظار قبول الأدمن.',
        user: userMap,
      );
    } on FirebaseAuthException catch (e) {
      return EmailAuthResult(status: 'error', message: _authErrorMessage(e));
    } catch (_) {
      return const EmailAuthResult(status: 'error', message: _networkMessage);
    }
  }

  /// Re-checks the approval status of a pending user.
  Future<EmailAuthResult> checkStatus() async {
    if (!_configured) {
      return const EmailAuthResult(
        status: 'error',
        message: _notConfiguredMessage,
      );
    }
    final auth = _authOrNull();
    if (auth == null) {
      return const EmailAuthResult(
        status: 'error',
        message: _notConfiguredMessage,
      );
    }
    try {
      var user = auth.currentUser;
      if (user == null || user.isAnonymous) {
        return const EmailAuthResult(
          status: 'error',
          message: 'لا يوجد مستخدم مسجّل حالياً — سجّل دخولك مجدداً.',
        );
      }
      try {
        await user.reload();
      } catch (_) {}
      user = auth.currentUser;
      if (user == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'لا يوجد مستخدم مسجّل حالياً — سجّل دخولك مجدداً.',
        );
      }
      return await _resultForUser(user);
    } on FirebaseAuthException catch (e) {
      return EmailAuthResult(status: 'error', message: _authErrorMessage(e));
    } catch (_) {
      return const EmailAuthResult(status: 'error', message: _networkMessage);
    }
  }

  Future<void> signOut() async {
    try {
      await _auth.signOut();
    } catch (_) {}
    try {
      await GoogleSignIn().signOut();
    } catch (_) {}
    _clearCache();
  }

  /// The signed-in email/Google user's profile
  /// `{uid, email, realName, role, stream, subject, status}`, or `null`
  /// when there is no non-anonymous Firebase user or the profile has
  /// not been loaded yet (populated by [init] and by every successful
  /// sign-in / register / status check).
  Map<String, dynamic>? get currentEmailUser {
    if (!_configured) return null;
    try {
      final user = _auth.currentUser;
      if (user == null || user.isAnonymous) return null;
      if (_cachedUid != user.uid || _cachedEmailUser == null) return null;
      return Map<String, dynamic>.from(_cachedEmailUser!);
    } catch (_) {
      return null;
    }
  }

  /// True when a non-anonymous Firebase user is currently signed in
  /// (profile document not required).
  bool get hasNonAnonymousUser {
    if (!_configured) return false;
    try {
      final user = _auth.currentUser;
      return user != null && !user.isAnonymous;
    } catch (_) {
      return false;
    }
  }

  /// True when the current Firebase user already has Google linked.
  bool get isGoogleLinked {
    if (!_configured) return false;
    try {
      final user = _auth.currentUser;
      if (user == null || user.isAnonymous) return false;
      return user.providerData.any((info) => info.providerId == 'google.com');
    } catch (_) {
      return false;
    }
  }

  /// Reloads the signed-in user's profile into the [currentEmailUser]
  /// cache. Best-effort: never throws.
  Future<void> refreshCurrentEmailUser() async {
    await _refreshCachedUser();
  }

  /// Updates the signed-in email/Google user's own profile fields
  /// and refreshes the cached profile. Only `realName`, `stream`
  /// and `subject` may change — the Firestore rules reject touching
  /// `status` / `role`, so any other key is silently dropped.
  /// Ecosystem v4: when an api is wired the write goes through the
  /// backend (PATCH /api/v1/users/me) and counts as done ONLY on
  /// HTTP 2xx; without an api it keeps the legacy direct Firestore
  /// update. Returns the updated profile. Throws when Firebase is
  /// not configured or nobody is signed in. This is the path the
  /// profile screen uses for email users: the bot's
  /// `/api/onboarding/name` needs a Telegram session token, which
  /// email/Google users do not have.
  Future<Map<String, dynamic>> updateProfileFields(
    Map<String, dynamic> fields,
  ) async {
    if (!_configured) throw Exception(_notConfiguredMessage);
    final auth = _authOrNull();
    final user = auth?.currentUser;
    if (user == null || user.isAnonymous) {
      throw Exception('لا يوجد مستخدم مسجّل حالياً — سجّل دخولك مجدداً.');
    }
    final allowed = <String, dynamic>{};
    for (final key in const ['realName', 'stream', 'subject']) {
      if (fields.containsKey(key)) allowed[key] = fields[key];
    }
    if (allowed.isEmpty) {
      throw Exception('لا توجد حقول لتحديثها.');
    }
    final api = _api;
    if (api != null) {
      final updated = await api.backendUpdateOwnProfile(allowed);
      final cached = _cachedEmailUser;
      // Gap-1 fix: the backend answers snake_case UserOut
      // (real_name, roles) — normalize it through _userMap before
      // merging, or the stale cached camelCase `realName` would
      // shadow the just-saved name.
      final merged = <String, dynamic>{
        if (cached != null) ...cached,
        ..._userMap(user, updated),
        'uid': user.uid,
      };
      _cacheUser(user.uid, _userMap(user, merged));
      final current = currentEmailUser;
      if (current == null) {
        throw Exception('تعذّر قراءة ملف الحساب بعد الحفظ.');
      }
      return current;
    }
    await _firestore.collection('users').doc(user.uid).update(allowed);
    await _refreshCachedUser();
    final updated = currentEmailUser;
    if (updated == null) {
      throw Exception('تعذّر قراءة ملف الحساب بعد الحفظ.');
    }
    return updated;
  }

  // --- Stage 2b helpers (used by the Firestore services) ---

  /// Signs in anonymously when Firebase is configured and nobody is
  /// signed in yet, so Firestore rules (`request.auth != null`) pass
  /// for Telegram-only sessions. Never throws: `false` on any failure.
  Future<bool> ensureAnonymousAuth() async {
    if (!_configured) return false;
    try {
      final auth = _auth;
      if (auth.currentUser != null) return true;
      await auth.signInAnonymously();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Links the current Firebase user to a Telegram identity by
  /// writing `identities/tg_<telegramId>` (merge). Never throws.
  Future<void> registerIdentity({
    required int telegramId,
    required String realName,
    required String role,
  }) async {
    if (!_configured) return;
    try {
      final user = _auth.currentUser;
      if (user == null) return;
      await _firestore.collection('identities').doc('tg_$telegramId').set(
        {
          'firebaseUid': user.uid,
          'telegramId': telegramId,
          'realName': realName,
          'role': role,
          'updatedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );
    } catch (_) {}
  }

  // --- Internals ---

  Map<String, dynamic> _userMap(User user, Map<String, dynamic> data) {
    return {
      'uid': user.uid,
      'email': (data['email'] as String?) ?? user.email ?? '',
      // Gap-1 fix: the backend's UserOut answers snake_case
      // (`real_name`, `roles: [...]`) while the Firestore projection
      // uses camelCase (`realName`, `role`). Accept both, or a
      // profile saved through the backend would read back with a
      // stale/empty name and the default 'student' role.
      'realName': (data['realName'] as String?) ??
          (data['real_name'] as String?) ??
          user.displayName ??
          '',
      'role':
          (data['role'] as String?) ?? _firstRole(data['roles']) ?? 'student',
      'stream': (data['stream'] as String?) ?? '',
      'subject': (data['subject'] as String?) ?? '',
      'status': (data['status'] as String?) ?? 'pending',
    };
  }

  /// First non-empty entry of a backend `roles` list, or `null`.
  static String? _firstRole(dynamic roles) {
    if (roles is List) {
      for (final entry in roles) {
        final value = entry.toString().trim();
        if (value.isNotEmpty) return value;
      }
    }
    return null;
  }

  /// Reads `users/{uid}` and maps its `status` to an [EmailAuthResult].
  Future<EmailAuthResult> _resultForUser(User user) async {
    try {
      final doc = await _firestore.collection('users').doc(user.uid).get();
      final data = doc.data();
      if (data == null) {
        return const EmailAuthResult(
          status: 'error',
          message: 'لم يتم العثور على ملف حسابك — تواصل مع الأدمن.',
        );
      }
      final userMap = _userMap(user, data);
      _cacheUser(user.uid, userMap);
      switch (data['status']?.toString()) {
        case 'ok':
          return EmailAuthResult(status: 'ok', user: userMap);
        case 'pending':
          return EmailAuthResult(
            status: 'pending',
            message: 'حسابك بانتظار قبول الأدمن.',
            user: userMap,
          );
        case 'rejected':
          return EmailAuthResult(
            status: 'rejected',
            message: 'تم رفض حسابك من طرف الأدمن.',
            user: userMap,
          );
        case 'banned':
          return EmailAuthResult(
            status: 'banned',
            message: 'تم حظر حسابك. تواصل مع الأدمن لمراجعة الحالة.',
            user: userMap,
          );
        default:
          return const EmailAuthResult(
            status: 'error',
            message: 'حالة الحساب غير معروفة — تواصل مع الأدمن.',
          );
      }
    } on FirebaseException catch (e) {
      if (e.code == 'unavailable' || e.code == 'deadline-exceeded') {
        return const EmailAuthResult(status: 'error', message: _networkMessage);
      }
      return const EmailAuthResult(
        status: 'error',
        message: 'حدث خطأ أثناء قراءة ملف الحساب. تحقق من اتصالك وحاول مجدداً.',
      );
    } catch (_) {
      return const EmailAuthResult(status: 'error', message: _networkMessage);
    }
  }

  Future<void> _refreshCachedUser() async {
    try {
      final user = _auth.currentUser;
      if (user == null || user.isAnonymous) {
        _clearCache();
        return;
      }
      final doc = await _firestore.collection('users').doc(user.uid).get();
      final data = doc.data();
      if (data == null) {
        _clearCache();
        return;
      }
      _cacheUser(user.uid, _userMap(user, data));
    } catch (_) {
      _clearCache();
    }
  }
}
