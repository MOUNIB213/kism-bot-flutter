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

  Future<Map<String, dynamic>> getMe() async {
    final res = await _run(() => http.get(_uri('/api/me'), headers: _headers));
    return _decode(res);
  }

  Future<List<dynamic>> getGrades() async {
    final res = await _run(() => http.get(_uri('/api/grades'), headers: _headers));
    final data = await _decode(res);
    return (data['grades'] as List<dynamic>?) ?? [];
  }

  Future<void> addGrade({
    required int studentId,
    required String examTitle,
    required double score,
    PlatformFile? correctionFile,
  }) async {
    if (correctionFile != null) {
      final fileBytes = await correctionFile.readAsBytes();
      final req = http.MultipartRequest('POST', _uri('/api/grades'))
        ..headers['Authorization'] = 'Bearer $token'
        ..fields['student_id'] = '$studentId'
        ..fields['exam_title'] = examTitle
        ..fields['score'] = '$score'
        ..files.add(http.MultipartFile.fromBytes(
          'correction_file',
          fileBytes,
          filename: correctionFile.name,
        ));
      final res = await _run(() async => http.Response.fromStream(await req.send()));
      await _decode(res);
    } else {
      final res = await _run(
        () => http.post(
          _uri('/api/grades'),
          headers: _headers,
          body: jsonEncode({'student_id': studentId, 'exam_title': examTitle, 'score': score}),
        ),
      );
      await _decode(res);
    }
  }

  Future<void> sendCorrectionToTelegram(int gradeId) async {
    final res = await _run(
      () => http.post(_uri('/api/grades/$gradeId/send-correction'), headers: _headers),
    );
    await _decode(res);
  }

  /// تنزيل ملف التصحيح النموذجي لدرجة معينة كبايتات خام.
  Future<List<int>> downloadCorrection(int gradeId) async {
    final res = await _run(
      () => http.get(_uri('/api/grades/$gradeId/correction/download'), headers: _headers),
    );
    return _decodeBytes(res);
  }

  Future<List<dynamic>> getFiles() async {
    final res = await _run(() => http.get(_uri('/api/files'), headers: _headers));
    final data = await _decode(res);
    return (data['files'] as List<dynamic>?) ?? [];
  }

  /// Uploads a file to the bot (POST /api/files, multipart). The bot
  /// stores it in the private Telegram channel and returns
  /// `{"ok": true}` — no file id, so callers that need the id
  /// re-list with [getFiles] and match the newest row.
  Future<Map<String, dynamic>> uploadFile({
    required String title,
    required String subject,
    required String category,
    required PlatformFile file,
  }) async {
    final fileBytes = await file.readAsBytes();
    final req = http.MultipartRequest('POST', _uri('/api/files'))
      ..headers['Authorization'] = 'Bearer $token'
      ..fields['title'] = title
      ..fields['subject'] = subject
      ..fields['category'] = category
      ..files.add(http.MultipartFile.fromBytes('file', fileBytes, filename: file.name));
    final res = await _run(() async => http.Response.fromStream(await req.send()));
    return _decode(res);
  }

  Future<void> sendFileToTelegram(int fileId) async {
    final res = await _run(
      () => http.post(_uri('/api/files/$fileId/send-to-me'), headers: _headers),
    );
    await _decode(res);
  }

  /// تنزيل ملف مشترك كبايتات خام.
  Future<List<int>> downloadFile(int fileId) async {
    final res = await _run(
      () => http.get(_uri('/api/files/$fileId/download'), headers: _headers),
    );
    return _decodeBytes(res);
  }

  Future<List<dynamic>> getTeachers() async {
    final res = await _run(() => http.get(_uri('/api/teachers'), headers: _headers));
    final data = await _decode(res);
    return (data['teachers'] as List<dynamic>?) ?? [];
  }

  Future<void> messageTeacher(int teacherId, String message) async {
    final res = await _run(
      () => http.post(
        _uri('/api/teachers/$teacherId/message'),
        headers: _headers,
        body: jsonEncode({'message': message}),
      ),
    );
    await _decode(res);
  }

  Future<List<dynamic>> getStudents() async {
    final res = await _run(() => http.get(_uri('/api/students'), headers: _headers));
    final data = await _decode(res);
    return (data['students'] as List<dynamic>?) ?? [];
  }

  Future<List<dynamic>> getAnnouncements() async {
    final res = await _run(() => http.get(_uri('/api/announcements'), headers: _headers));
    final data = await _decode(res);
    return (data['announcements'] as List<dynamic>?) ?? [];
  }

  Future<int> sendAnnouncement({
    required String title,
    required String body,
    required String targetType,
    required List<int> targetIds,
  }) async {
    final res = await _run(
      () => http.post(
        _uri('/api/announcements'),
        headers: _headers,
        body: jsonEncode({'title': title, 'body': body, 'target_type': targetType, 'target_ids': targetIds}),
      ),
    );
    final data = await _decode(res);
    return (data['sent'] as num? ?? 0).toInt();
  }

  Future<Map<String, dynamic>> getAdminOverview() async {
    final res = await _run(() => http.get(_uri('/api/admin/overview'), headers: _headers));
    return _decode(res);
  }

  Future<List<dynamic>> getAdminUsers() async {
    final res = await _run(() => http.get(_uri('/api/admin/users'), headers: _headers));
    final data = await _decode(res);
    return (data['users'] as List<dynamic>?) ?? [];
  }

  Future<void> updateUserRole(int telegramId, String role, String subject) async {
    final res = await _run(
      () => http.post(
        _uri('/api/admin/users/$telegramId/role'),
        headers: _headers,
        body: jsonEncode({'role': role, 'subject': subject}),
      ),
    );
    await _decode(res);
  }

  Future<void> toggleUserBan(int telegramId) async {
    final res = await _run(
      () => http.post(_uri('/api/admin/users/$telegramId/ban'), headers: _headers),
    );
    await _decode(res);
  }

  Future<void> updateChannel(String key, String chatId, String inviteLink) async {
    final res = await _run(
      () => http.post(
        _uri('/api/admin/channels/$key'),
        headers: _headers,
        body: jsonEncode({'chat_id': chatId, 'invite_link': inviteLink}),
      ),
    );
    await _decode(res);
  }
}
