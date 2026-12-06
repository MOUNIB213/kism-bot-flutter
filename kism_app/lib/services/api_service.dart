import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../config/api_config.dart';

class ApiException implements Exception {
  final String message;
  final int? statusCode;

  /// True when the failure is a transport failure (no route to the
  /// server / timeout): the UI shows the offline/degraded state
  /// instead of a generic server error, and never claims success.
  final bool isOffline;

  ApiException(this.message, {this.statusCode, this.isOffline = false});

  @override
  String toString() => message;
}

// 3AM3 — central backend client (ecosystem v4).
//
// Firestore is a READ-ONLY projection for the app. Every sensitive
// write goes through the central FastAPI backend (`ApiConfig.
// backendUrl`, REST `/api/v1/...`, Firebase ID token in the
// `Authorization` header — the same token the file pipe already
// uses). A write counts as done ONLY on HTTP 2xx; any other status
// or transport failure throws [ApiException] (with [ApiException.
// isOffline] for transport failures) and the caller keeps the
// user's input and shows the error.
//
// Endpoint contract (the backend track implements these; the client
// sends exactly these shapes — gap-1 fix, 2026-12-06: every body
// below is the exact JSON the backend's Pydantic schemas accept;
// the pre-fix shapes were 422s or silently dropped fields):
//   POST   /api/v1/grades            {studentUserId (int, the
//                                     `users` projection doc id) |
//                                     studentUid (string Firebase
//                                     uid), subject, exam_title,
//                                     score, max_score (20),
//                                     correction_file_id? (string),
//                                     correction_title?}
//                                     -> 201 {id, ...}
//   DELETE /api/v1/grades/{id}       -> 200/204
//   POST   /api/v1/announcements     {title, body, target ('all' or
//                                     a stream name), stream?}
//                                     -> 201 {id, target_type,
//                                     target_ids, ...}
//   DELETE /api/v1/announcements/{id}
//   POST   /api/v1/teachers/sync     {name, subject, stream?,
//                                     telegramId?} -> 200 {id, ...}
//                                     (plain POST /teachers needs a
//                                     backend `user_id` the admin
//                                     never has — the app never calls
//                                     it to add a teacher)
//   DELETE /api/v1/teachers/{id}
//   POST   /api/v1/config/channels   {publicTitle, publicInvite,
//                                     teachersTitle, teachersInvite}
//   POST   /api/v1/admin/users/{uid}/approve {role?, stream?, subject?}
//   POST   /api/v1/admin/users/{uid}/reject | /ban | /unban
//   PATCH  /api/v1/admin/users/{uid} {role?, subject?, status?}
//   POST   /api/v1/streams           {name} -> 201 {id, ...}
//   DELETE /api/v1/streams/{id}
//   POST   /api/v1/streams/{id}/subjects {subject}
//   DELETE /api/v1/streams/{id}/subjects?subject=...
//   POST   /api/v1/chats             {teacherUid, teacherName}
//                                     -> 200/201 {chatId|id, ...}
//   POST   /api/v1/chats/{id}/messages {text} -> 201 {id, ...}
//   POST   /api/v1/chats/{id}/read
//   POST   /api/v1/files             {title, subject, category
//                                     ('shared'|'lesson'|'correction'
//                                     |'other'), file_id (string, the
//                                     bot file row id),
//                                     storage_msg_id?, file_name?}
//                                     -> 201 {id, ...}
//   POST   /api/v1/notifications     {user_id (int, an admin's
//                                     backend id), title, body?,
//                                     kind? ('request'|'report'),
//                                     payload? {fileId, fromUid}}
//                                     -> 201 {id, ...}
//   POST   /api/v1/notifications/{id}/read
//   POST   /api/v1/notifications/read-all
//   PATCH  /api/v1/users/me          {realName?, stream?, subject?}
//                                     -> 200 {profile...} (snake_case
//                                     UserOut: real_name, roles, ...)
//   POST   /api/v1/users/me/telegram-profile
//                                    {realName, role, stream, subject,
//                                     telegramId?}
// The Telegram-bot file pipe (GET/POST /api/files on [baseUrl],
// multipart upload, download) is unchanged and keeps working.
class KismApiService {
  KismApiService({http.Client? httpClient})
      : _httpClient = httpClient ?? http.Client();

  static const _tokenKey = 'kism_auth_token';
  static const _serverKey = 'kism_server_url';
  static const _backendUrlKey = 'kism_backend_url';

  /// The injected HTTP client for the backend calls (a [MockClient]
  /// in tests). The legacy bot calls still use the top-level `http`
  /// functions, unchanged.
  final http.Client _httpClient;

  String baseUrl = ApiConfig.baseUrl;

  /// Central backend base URL (no `/api/v1` suffix — it is added
  /// per call). Defaults to [ApiConfig.backendUrl].
  String backendUrl = ApiConfig.backendUrl;
  String? token;

  /// v3.1 — Firebase ID-token provider for the FILE PIPE
  /// ([uploadFile], [downloadFile], [getFiles]) and — since
  /// ecosystem v4 — for every central-backend (`/api/v1`) call via
  /// [buildBackendHeaders]. The owning screen/service sets it, e.g.:
  /// `api.setFirebaseTokenProvider(() async =>
  ///     FirebaseAuth.instance.currentUser?.getIdToken())`.
  /// When it returns a non-empty token that token is used; otherwise
  /// the Telegram session [token] is used.
  Future<String?> Function()? firebaseTokenProvider;

  void setFirebaseTokenProvider(Future<String?> Function()? provider) {
    firebaseTokenProvider = provider;
  }

  /// Builds the `Authorization` header for a file-pipe call.
  /// Firebase ID token wins when the provider returns one; otherwise
  /// the Telegram session token; an empty map when neither exists.
  /// A provider error also falls back to the Telegram token.
  /// Public so tests can verify the selection without network.
  Future<Map<String, String>> buildFileHeaders() async {
    String? firebaseToken;
    try {
      firebaseToken = await firebaseTokenProvider?.call();
    } catch (_) {
      firebaseToken = null;
    }
    final effective = (firebaseToken != null && firebaseToken.isNotEmpty)
        ? firebaseToken
        : token;
    if (effective == null || effective.isEmpty) return {};
    return {'Authorization': 'Bearer $effective'};
  }

  Uri _uri(String path) {
    final normalizedPath = path.startsWith('/') ? path : '/$path';
    final raw = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(raw);
    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      return parsed.replace(path: normalizedPath);
    }
    if (raw.contains(':')) {
      return Uri.http(raw, normalizedPath);
    }
    return Uri.https(
        raw.isEmpty ? Uri.parse(ApiConfig.baseUrl).host : raw, normalizedPath);
  }

  Future<void> loadSavedSession() async {
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString(_serverKey)?.trim() ?? '';
    if (savedUrl.isEmpty ||
        savedUrl.contains('127.0.0.1') ||
        savedUrl.contains('localhost')) {
      baseUrl = ApiConfig.baseUrl;
      await prefs.setString(_serverKey, baseUrl);
    } else {
      baseUrl = savedUrl;
    }
    final savedBackendUrl = prefs.getString(_backendUrlKey)?.trim() ?? '';
    if (savedBackendUrl.isEmpty ||
        savedBackendUrl.contains('127.0.0.1') ||
        savedBackendUrl.contains('localhost')) {
      backendUrl = ApiConfig.backendUrl;
      await prefs.setString(_backendUrlKey, backendUrl);
    } else {
      backendUrl = savedBackendUrl;
    }
    token = prefs.getString(_tokenKey);
  }

  /// Persists the central backend URL (ecosystem v4). An empty
  /// value resets to [ApiConfig.backendUrl].
  Future<void> saveBackendUrl(String url) async {
    final cleaned = url.trim().replaceAll(RegExp(r'/+$'), '');
    backendUrl = cleaned.isEmpty ? ApiConfig.backendUrl : cleaned;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_backendUrlKey, backendUrl);
  }

  Future<void> saveServerUrl(String url) async {
    final cleaned = url.trim().replaceAll(RegExp(r'/+$'), '');
    baseUrl = cleaned.isEmpty ? ApiConfig.baseUrl : cleaned;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_serverKey, baseUrl);
  }

  Future<void> saveToken(String newToken) async {
    token = newToken;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, newToken);
  }

  Future<void> clearSession() async {
    token = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        if (token != null && token!.isNotEmpty)
          'Authorization': 'Bearer $token',
      };

  Future<http.Response> _run(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(ApiConfig.requestTimeout);
    } on TimeoutException {
      throw ApiException(
        'انتهت مهلة الاتصال بالخادم. قد يكون خادم Render قيد الاستيقاظ، أعد المحاولة بعد ثوانٍ.',
      );
    } on SocketException {
      throw ApiException('تعذر الاتصال بالخادم. تحقق من اتصال الإنترنت.');
    } on http.ClientException {
      throw ApiException(
          'فشل الاتصال بالخادم. تأكد من عنوان الخادم واتصال الإنترنت.');
    }
  }

  Future<Map<String, dynamic>> _decode(http.Response res) async {
    Map<String, dynamic> data = {};
    final bodyStr = utf8.decode(res.bodyBytes);
    if (bodyStr.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(bodyStr);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        }
      } catch (_) {
        if (res.statusCode >= 500) {
          throw ApiException(
            'الخادم غير متاح مؤقتاً (${res.statusCode})، يرجى المحاولة بعد لحظات.',
            statusCode: res.statusCode,
          );
        }
        throw ApiException('استجابة غير صالحة من الخادم (${res.statusCode}).',
            statusCode: res.statusCode);
      }
    }

    if (res.statusCode == 401) {
      await clearSession();
      throw ApiException(
        data['error']?.toString() ??
            'انتهت صلاحية الجلسة، يرجى تسجيل الدخول مجدداً.',
        statusCode: 401,
      );
    }
    if (res.statusCode == 403) {
      throw ApiException(
        data['error']?.toString() ??
            'غير مصرح لك بالوصول (الحساب محظور أو الصلاحية غير كافية).',
        statusCode: 403,
      );
    }
    if (res.statusCode == 404) {
      throw ApiException(
        data['error']?.toString() ??
            'الحساب أو العنصر غير موجود. تأكد من بدء البوت عبر /start أولاً.',
        statusCode: 404,
      );
    }
    if (res.statusCode >= 400) {
      throw ApiException(
        data['error']?.toString() ?? 'حدث خطأ في الخادم (${res.statusCode}).',
        statusCode: res.statusCode,
      );
    }
    return data;
  }

  /// مثل [_decode] لكن للاستجابات الثنائية (تنزيل ملفات): يعيد البايتات الخام
  /// عند 200، ويرمي [ApiException] برسالة عربية عند 401/403/404/500.
  Future<List<int>> _decodeBytes(http.Response res) async {
    if (res.statusCode == 200) {
      return res.bodyBytes;
    }
    String? serverMessage;
    final bodyStr = utf8.decode(res.bodyBytes);
    if (bodyStr.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(bodyStr);
        if (decoded is Map<String, dynamic>) {
          serverMessage = decoded['error']?.toString();
        }
      } catch (_) {
        // جسم الخطأ ليس JSON — نستخدم الرسائل الافتراضية أدناه.
      }
    }
    if (res.statusCode == 401) {
      await clearSession();
      throw ApiException(
        serverMessage ?? 'انتهت صلاحية الجلسة، يرجى تسجيل الدخول مجدداً.',
        statusCode: 401,
      );
    }
    if (res.statusCode == 403) {
      throw ApiException(
        serverMessage ?? 'غير مصرح لك بتنزيل هذا الملف.',
        statusCode: 403,
      );
    }
    if (res.statusCode == 404) {
      throw ApiException(serverMessage ?? 'الملف غير موجود.', statusCode: 404);
    }
    throw ApiException(
      serverMessage ?? 'تعذر تنزيل الملف (${res.statusCode}).',
      statusCode: res.statusCode,
    );
  }

  Future<bool> checkHealth() async {
    final res = await _run(() => http.get(_uri('/api/health')));
    final data = await _decode(res);
    return data['status'] == 'ok';
  }

  Future<String> requestTelegramLogin(String identifier) async {
    final res = await _run(
      () => http.post(
        _uri('/api/auth/request'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json'
        },
        body: jsonEncode({'identifier': identifier.trim()}),
      ),
    );
    final data = await _decode(res);
    final sid = data['session_id']?.toString() ?? '';
    if (sid.isEmpty) {
      throw ApiException('لم يُرجع الخادم معرّف الجلسة (session_id).');
    }
    return sid;
  }

  Future<Map<String, dynamic>> checkAuthStatus(String sessionId) async {
    final res = await _run(
      () => http.get(_uri('/api/auth/status/$sessionId'),
          headers: {'Accept': 'application/json'}),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> verifyCode(String sessionId, String code) async {
    final res = await _run(
      () => http.post(
        _uri('/api/auth/verify-code'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json'
        },
        body: jsonEncode({'session_id': sessionId, 'code': code.trim()}),
      ),
    );
    return _decode(res);
  }

  /// v3.1: unused — data now lives in Firestore; do not call from UI.
  @Deprecated(
      'v3.1: unused — data now lives in Firestore; do not call from UI.')
  Future<Map<String, dynamic>> submitRealName(String realName) async {
    final res = await _run(
      () => http.post(
        _uri('/api/onboarding/name'),
        headers: _headers,
        body: jsonEncode({'real_name': realName.trim()}),
      ),
    );
    return _decode(res);
  }

  /// v3.1: unused — data now lives in Firestore; do not call from UI.
  @Deprecated(
      'v3.1: unused — data now lives in Firestore; do not call from UI.')
  Future<Map<String, dynamic>> getMe() async {
    final res = await _run(() => http.get(_uri('/api/me'), headers: _headers));
    return _decode(res);
  }

  Future<List<dynamic>> getFiles() async {
    final res = await _run(
      () async => http.get(
        _uri('/api/files'),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
          ...await buildFileHeaders(),
        },
      ),
    );
    final data = await _decode(res);
    return (data['files'] as List<dynamic>?) ?? [];
  }

  /// Uploads a file to the bot (POST /api/files, multipart). The bot
  /// stores it in the private Telegram channel and returns
  /// `{"ok": true}` — no file id, so callers that need the id
  /// re-list with [getFiles] and match the newest row.
  /// v3.1: file pipe — authenticates with the Firebase ID token when
  /// [firebaseTokenProvider] returns one, else the Telegram token.
  Future<Map<String, dynamic>> uploadFile({
    required String title,
    required String subject,
    required String category,
    required PlatformFile file,
  }) async {
    final fileBytes = await file.readAsBytes();
    final req = http.MultipartRequest('POST', _uri('/api/files'))
      ..headers.addAll(await buildFileHeaders())
      ..fields['title'] = title
      ..fields['subject'] = subject
      ..fields['category'] = category
      ..files.add(
          http.MultipartFile.fromBytes('file', fileBytes, filename: file.name));
    final res =
        await _run(() async => http.Response.fromStream(await req.send()));
    return _decode(res);
  }

  /// تنزيل ملف مشترك كبايتات خام.
  /// v3.1: file pipe — authenticates with the Firebase ID token when
  /// [firebaseTokenProvider] returns one, else the Telegram token.
  Future<List<int>> downloadFile(int fileId) async {
    final res = await _run(
      () async => http.get(
        _uri('/api/files/$fileId/download'),
        headers: {
          'Accept': 'application/json',
          ...await buildFileHeaders(),
        },
      ),
    );
    return _decodeBytes(res);
  }

  // --- Central backend (`/api/v1`) — ecosystem v4 ---

  Uri _backendUri(
    String path, {
    Map<String, String>? queryParameters,
  }) {
    final normalizedPath = '/api/v1${path.startsWith('/') ? path : '/$path'}';
    final raw = backendUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(raw);
    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      return parsed.replace(
        path: normalizedPath,
        queryParameters: queryParameters,
      );
    }
    if (raw.contains(':')) {
      return Uri.http(raw, normalizedPath, queryParameters);
    }
    return Uri.https(
      raw.isEmpty ? Uri.parse(ApiConfig.backendUrl).host : raw,
      normalizedPath,
      queryParameters,
    );
  }

  /// `Authorization` header for a backend call: the Firebase ID
  /// token when the provider returns one, else the Telegram session
  /// token, else no header (the backend then answers 401 and the
  /// caller surfaces it — never a silent success).
  Future<Map<String, String>> buildBackendHeaders() async {
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      ...await buildFileHeaders(),
    };
  }

  Future<http.Response> _runBackend(
    Future<http.Response> Function() fn,
  ) async {
    try {
      return await fn().timeout(ApiConfig.requestTimeout);
    } on TimeoutException {
      throw ApiException(
        'انتهت مهلة الاتصال بالخادم المركزي. تحقق من اتصال الإنترنت وحاول مجدداً.',
        isOffline: true,
      );
    } on SocketException {
      throw ApiException(
        'تعذر الاتصال بالخادم المركزي. تحقق من اتصال الإنترنت.',
        isOffline: true,
      );
    } on http.ClientException {
      throw ApiException(
        'فشل الاتصال بالخادم المركزي. تأكد من عنوان الخادم واتصال الإنترنت.',
        isOffline: true,
      );
    }
  }

  /// Decodes a backend response. 2xx returns the JSON body (or
  /// `{}` for an empty body); anything else throws [ApiException]
  /// with the server's `error`/`detail` message when present. A
  /// 401 does NOT clear the Telegram session (unlike the bot API):
  /// the Firebase token is what the backend validates.
  Future<Map<String, dynamic>> _decodeBackend(http.Response res) async {
    Map<String, dynamic> data = {};
    final bodyStr = utf8.decode(res.bodyBytes);
    if (bodyStr.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(bodyStr);
        if (decoded is Map<String, dynamic>) {
          data = decoded;
        }
      } catch (_) {
        if (res.statusCode >= 500) {
          throw ApiException(
            'الخادم المركزي غير متاح مؤقتاً (${res.statusCode})، يرجى المحاولة بعد لحظات.',
            statusCode: res.statusCode,
          );
        }
        throw ApiException(
          'استجابة غير صالحة من الخادم المركزي (${res.statusCode}).',
          statusCode: res.statusCode,
        );
      }
    }
    if (res.statusCode >= 200 && res.statusCode < 300) return data;
    final serverMessage =
        data['error']?.toString() ?? data['detail']?.toString();
    if (res.statusCode == 401) {
      throw ApiException(
        serverMessage ?? 'انتهت صلاحية الجلسة، يرجى تسجيل الدخول مجدداً.',
        statusCode: 401,
      );
    }
    if (res.statusCode == 403) {
      throw ApiException(
        serverMessage ?? 'غير مصرح لك بهذه العملية.',
        statusCode: 403,
      );
    }
    if (res.statusCode == 404) {
      throw ApiException(
        serverMessage ?? 'العنصر غير موجود.',
        statusCode: 404,
      );
    }
    throw ApiException(
      serverMessage ?? 'حدث خطأ في الخادم المركزي (${res.statusCode}).',
      statusCode: res.statusCode,
    );
  }

  Future<Map<String, dynamic>> backendGet(String path) async {
    final res = await _runBackend(
      () async => _httpClient.get(
        _backendUri(path),
        headers: await buildBackendHeaders(),
      ),
    );
    return _decodeBackend(res);
  }

  Future<Map<String, dynamic>> backendPost(
    String path,
    Map<String, dynamic> body,
  ) async {
    final res = await _runBackend(
      () async => _httpClient.post(
        _backendUri(path),
        headers: await buildBackendHeaders(),
        body: jsonEncode(body),
      ),
    );
    return _decodeBackend(res);
  }

  Future<Map<String, dynamic>> backendPatch(
    String path,
    Map<String, dynamic> body,
  ) async {
    final res = await _runBackend(
      () async => _httpClient.patch(
        _backendUri(path),
        headers: await buildBackendHeaders(),
        body: jsonEncode(body),
      ),
    );
    return _decodeBackend(res);
  }

  Future<Map<String, dynamic>> backendDelete(
    String path, {
    Map<String, String>? queryParameters,
  }) async {
    final res = await _runBackend(
      () async => _httpClient.delete(
        _backendUri(path, queryParameters: queryParameters),
        headers: await buildBackendHeaders(),
      ),
    );
    return _decodeBackend(res);
  }

  /// Best-effort backend reachability probe for the degraded-state
  /// UI. Never throws. `false` means "unknown / unreachable" — the
  /// app keeps reading the Firestore projection and every write
  /// still reports its own failure; nothing is ever claimed
  /// successful on the strength of this probe.
  Future<bool> checkBackendHealth() async {
    try {
      final res = await _runBackend(
        () async => _httpClient.get(
          _backendUri('/health'),
          headers: {'Accept': 'application/json'},
        ),
      );
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      return false;
    }
  }

  // Typed wrappers — one per endpoint in the contract above, so the
  // call sites read as intent and the paths live in exactly one
  // place. Each returns the decoded JSON; deletes return nothing.
  // Every one throws [ApiException] unless the backend answers 2xx.

  Future<Map<String, dynamic>> backendCreateGrade(
    Map<String, dynamic> body,
  ) =>
      backendPost('/grades', body);

  Future<void> backendDeleteGrade(String id) async {
    await backendDelete('/grades/$id');
  }

  Future<Map<String, dynamic>> backendCreateAnnouncement(
    Map<String, dynamic> body,
  ) =>
      backendPost('/announcements', body);

  Future<void> backendDeleteAnnouncement(String id) async {
    await backendDelete('/announcements/$id');
  }

  Future<Map<String, dynamic>> backendCreateTeacher(
    Map<String, dynamic> body,
  ) =>
      backendPost('/teachers', body);

  Future<void> backendDeleteTeacher(String id) async {
    await backendDelete('/teachers/$id');
  }

  Future<Map<String, dynamic>> backendSyncTeacher(
    Map<String, dynamic> body,
  ) =>
      backendPost('/teachers/sync', body);

  Future<void> backendSaveChannels(Map<String, dynamic> body) async {
    await backendPost('/config/channels', body);
  }

  Future<void> backendApproveUser(
    String uid,
    Map<String, dynamic> body,
  ) async {
    await backendPost('/admin/users/$uid/approve', body);
  }

  Future<void> backendRejectUser(String uid) async {
    await backendPost('/admin/users/$uid/reject', const {});
  }

  Future<void> backendBanUser(String uid) async {
    await backendPost('/admin/users/$uid/ban', const {});
  }

  Future<void> backendUnbanUser(String uid) async {
    await backendPost('/admin/users/$uid/unban', const {});
  }

  Future<void> backendUpdateUser(
    String uid,
    Map<String, dynamic> body,
  ) async {
    await backendPatch('/admin/users/$uid', body);
  }

  Future<Map<String, dynamic>> backendCreateStream(
    Map<String, dynamic> body,
  ) =>
      backendPost('/streams', body);

  Future<void> backendDeleteStream(String id) async {
    await backendDelete('/streams/$id');
  }

  Future<void> backendAddSubject(String streamId, String subject) async {
    await backendPost('/streams/$streamId/subjects', {'subject': subject});
  }

  Future<void> backendRemoveSubject(String streamId, String subject) async {
    await backendDelete(
      '/streams/$streamId/subjects',
      queryParameters: {'subject': subject},
    );
  }

  Future<Map<String, dynamic>> backendCreateChat(
    Map<String, dynamic> body,
  ) =>
      backendPost('/chats', body);

  Future<Map<String, dynamic>> backendSendChatMessage(
    String chatId,
    String text,
  ) =>
      backendPost('/chats/$chatId/messages', {'text': text});

  Future<void> backendMarkChatRead(String chatId) async {
    await backendPost('/chats/$chatId/read', const {});
  }

  Future<Map<String, dynamic>> backendRegisterFile(
    Map<String, dynamic> body,
  ) =>
      backendPost('/files', body);

  Future<Map<String, dynamic>> backendNotifyAdmin(
    Map<String, dynamic> body,
  ) =>
      backendPost('/notifications', body);

  Future<void> backendMarkNotificationRead(String id) async {
    await backendPost('/notifications/$id/read', const {});
  }

  Future<void> backendMarkAllNotificationsRead() async {
    await backendPost('/notifications/read-all', const {});
  }

  Future<Map<String, dynamic>> backendUpdateOwnProfile(
    Map<String, dynamic> fields,
  ) =>
      backendPatch('/users/me', fields);

  Future<Map<String, dynamic>> backendEnsureTelegramProfile(
    Map<String, dynamic> body,
  ) =>
      backendPost('/users/me/telegram-profile', body);
}
