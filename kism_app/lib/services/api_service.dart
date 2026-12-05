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

  ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class KismApiService {
  static const _tokenKey = 'kism_auth_token';
  static const _serverKey = 'kism_server_url';

  String baseUrl = ApiConfig.baseUrl;
  String? token;

  /// v3.1 — Firebase ID-token provider for the FILE PIPE only
  /// ([uploadFile], [downloadFile], [getFiles]).
  /// The owning screen/service sets it, e.g.:
  /// `api.setFirebaseTokenProvider(() async =>
  ///     FirebaseAuth.instance.currentUser?.getIdToken())`.
  /// When it returns a non-empty token that token is used; otherwise
  /// the Telegram session [token] is used. Never used by the data
  /// methods — they are deprecated in v3.1 (data lives in Firestore).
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
    return Uri.https(raw.isEmpty ? Uri.parse(ApiConfig.baseUrl).host : raw, normalizedPath);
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
    token = prefs.getString(_tokenKey);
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
        if (token != null && token!.isNotEmpty) 'Authorization': 'Bearer $token',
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
      throw ApiException('فشل الاتصال بالخادم. تأكد من عنوان الخادم واتصال الإنترنت.');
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
        throw ApiException('استجابة غير صالحة من الخادم (${res.statusCode}).', statusCode: res.statusCode);
      }
    }

    if (res.statusCode == 401) {
      await clearSession();
      throw ApiException(
        data['error']?.toString() ?? 'انتهت صلاحية الجلسة، يرجى تسجيل الدخول مجدداً.',
        statusCode: 401,
      );
    }
    if (res.statusCode == 403) {
      throw ApiException(
        data['error']?.toString() ?? 'غير مصرح لك بالوصول (الحساب محظور أو الصلاحية غير كافية).',
        statusCode: 403,
      );
    }
    if (res.statusCode == 404) {
      throw ApiException(
        data['error']?.toString() ?? 'الحساب أو العنصر غير موجود. تأكد من بدء البوت عبر /start أولاً.',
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
        headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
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
      () => http.get(_uri('/api/auth/status/$sessionId'), headers: {'Accept': 'application/json'}),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> verifyCode(String sessionId, String code) async {
    final res = await _run(
      () => http.post(
        _uri('/api/auth/verify-code'),
        headers: {'Content-Type': 'application/json', 'Accept': 'application/json'},
        body: jsonEncode({'session_id': sessionId, 'code': code.trim()}),
      ),
    );
    return _decode(res);
  }

  /// v3.1: unused — data now lives in Firestore; do not call from UI.
  @Deprecated('v3.1: unused — data now lives in Firestore; do not call from UI.')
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
  @Deprecated('v3.1: unused — data now lives in Firestore; do not call from UI.')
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
      ..files.add(http.MultipartFile.fromBytes('file', fileBytes, filename: file.name));
    final res = await _run(() async => http.Response.fromStream(await req.send()));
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

}
