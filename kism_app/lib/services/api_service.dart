import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class KismApiService {
  static const _tokenKey = 'kism_auth_token';
  static const _serverKey = 'kism_server_host';

  String serverHost = '127.0.0.1:8080';
  String? token;

  Uri _uri(String path) {
    final raw = serverHost.trim().replaceAll(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(raw);
    if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
      return parsed.replace(path: path);
    }
    if (raw.contains(':')) {
      return Uri.http(raw, path);
    }
    return Uri.https(raw, path);
  }

  Future<void> loadSavedSession() async {
    final prefs = await SharedPreferences.getInstance();
    serverHost = prefs.getString(_serverKey) ?? serverHost;
    token = prefs.getString(_tokenKey);
  }

  Future<void> saveServerHost(String host) async {
    serverHost = host.trim().replaceFirst(RegExp(r'^https?://'), '').replaceAll(RegExp(r'/+$'), '');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_serverKey, serverHost);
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
        if (token != null) 'Authorization': 'Bearer $token',
      };

  Map<String, dynamic> _decode(http.Response res) {
    final data = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    if (res.statusCode >= 400) {
      throw Exception(data['error'] ?? 'حدث خطأ في الاتصال بالخادم (${res.statusCode})');
    }
    return data;
  }

  Future<String> requestTelegramLogin(String identifier) async {
    final res = await http.post(
      _uri('/api/auth/request'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'identifier': identifier.trim()}),
    );
    return _decode(res)['session_id'] as String;
  }

  Future<Map<String, dynamic>> checkAuthStatus(String sessionId) async {
    final res = await http.get(_uri('/api/auth/status/$sessionId'));
    return _decode(res);
  }

  Future<Map<String, dynamic>> verifyCode(String sessionId, String code) async {
    final res = await http.post(
      _uri('/api/auth/verify-code'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'session_id': sessionId, 'code': code.trim()}),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> submitRealName(String realName) async {
    final res = await http.post(
      _uri('/api/onboarding/name'),
      headers: _headers,
      body: jsonEncode({'real_name': realName.trim()}),
    );
    return _decode(res);
  }

  Future<Map<String, dynamic>> getMe() async {
    final res = await http.get(_uri('/api/me'), headers: _headers);
    return _decode(res);
  }

  Future<List<dynamic>> getGrades() async {
    final res = await http.get(_uri('/api/grades'), headers: _headers);
    return _decode(res)['grades'] as List<dynamic>;
  }

  Future<void> addGrade({
    required int studentId,
    required String examTitle,
    required double score,
    PlatformFile? correctionFile,
  }) async {
    if (correctionFile != null && correctionFile.bytes != null) {
      final req = http.MultipartRequest('POST', _uri('/api/grades'))
        ..headers['Authorization'] = 'Bearer $token'
        ..fields['student_id'] = '$studentId'
        ..fields['exam_title'] = examTitle
        ..fields['score'] = '$score'
        ..files.add(http.MultipartFile.fromBytes(
          'correction_file',
          correctionFile.bytes!,
          filename: correctionFile.name,
        ));
      final streamed = await req.send();
      final res = await http.Response.fromStream(streamed);
      _decode(res);
    } else {
      final res = await http.post(
        _uri('/api/grades'),
        headers: _headers,
        body: jsonEncode({'student_id': studentId, 'exam_title': examTitle, 'score': score}),
      );
      _decode(res);
    }
  }

  Future<void> sendCorrectionToTelegram(int gradeId) async {
    final res = await http.post(_uri('/api/grades/$gradeId/send-correction'), headers: _headers);
    _decode(res);
  }

  Future<List<dynamic>> getFiles() async {
    final res = await http.get(_uri('/api/files'), headers: _headers);
    return _decode(res)['files'] as List<dynamic>;
  }

  Future<void> uploadFile({
    required String title,
    required String subject,
    required String category,
    required PlatformFile file,
  }) async {
    if (file.bytes == null) throw Exception('تعذر قراءة بيانات الملف المحدد.');
    final req = http.MultipartRequest('POST', _uri('/api/files'))
      ..headers['Authorization'] = 'Bearer $token'
      ..fields['title'] = title
      ..fields['subject'] = subject
      ..fields['category'] = category
      ..files.add(http.MultipartFile.fromBytes('file', file.bytes!, filename: file.name));
    final streamed = await req.send();
    final res = await http.Response.fromStream(streamed);
    _decode(res);
  }

  Future<void> sendFileToTelegram(int fileId) async {
    final res = await http.post(_uri('/api/files/$fileId/send-to-me'), headers: _headers);
    _decode(res);
  }

  Future<List<dynamic>> getTeachers() async {
    final res = await http.get(_uri('/api/teachers'), headers: _headers);
    return _decode(res)['teachers'] as List<dynamic>;
  }

  Future<void> messageTeacher(int teacherId, String message) async {
    final res = await http.post(
      _uri('/api/teachers/$teacherId/message'),
      headers: _headers,
      body: jsonEncode({'message': message}),
    );
    _decode(res);
  }

  Future<List<dynamic>> getStudents() async {
    final res = await http.get(_uri('/api/students'), headers: _headers);
    return _decode(res)['students'] as List<dynamic>;
  }

  Future<List<dynamic>> getAnnouncements() async {
    final res = await http.get(_uri('/api/announcements'), headers: _headers);
    return _decode(res)['announcements'] as List<dynamic>;
  }

  Future<int> sendAnnouncement({
    required String title,
    required String body,
    required String targetType,
    required List<int> targetIds,
  }) async {
    final res = await http.post(
      _uri('/api/announcements'),
      headers: _headers,
      body: jsonEncode({'title': title, 'body': body, 'target_type': targetType, 'target_ids': targetIds}),
    );
    return (_decode(res)['sent'] as num).toInt();
  }

  Future<Map<String, dynamic>> getAdminOverview() async {
    final res = await http.get(_uri('/api/admin/overview'), headers: _headers);
    return _decode(res);
  }

  Future<List<dynamic>> getAdminUsers() async {
    final res = await http.get(_uri('/api/admin/users'), headers: _headers);
    return _decode(res)['users'] as List<dynamic>;
  }

  Future<void> updateUserRole(int telegramId, String role, String subject) async {
    final res = await http.post(
      _uri('/api/admin/users/$telegramId/role'),
      headers: _headers,
      body: jsonEncode({'role': role, 'subject': subject}),
    );
    _decode(res);
  }

  Future<void> toggleUserBan(int telegramId) async {
    final res = await http.post(_uri('/api/admin/users/$telegramId/ban'), headers: _headers);
    _decode(res);
  }

  Future<void> updateChannel(String key, String chatId, String inviteLink) async {
    final res = await http.post(
      _uri('/api/admin/channels/$key'),
      headers: _headers,
      body: jsonEncode({'chat_id': chatId, 'invite_link': inviteLink}),
    );
    _decode(res);
  }
}
