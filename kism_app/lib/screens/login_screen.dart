import 'dart:async';
import 'package:flutter/material.dart';
import '../config/api_config.dart';
import '../services/api_service.dart';

class LoginScreen extends StatefulWidget {
  final KismApiService api;
  final VoidCallback onAuthenticated;
  final VoidCallback onToggleTheme;

  const LoginScreen({
    super.key,
    required this.api,
    required this.onAuthenticated,
    required this.onToggleTheme,
  });

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _identifierCtrl = TextEditingController();
  final _serverCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();

  bool _loading = false;
  bool _showServerField = false;
  bool _showCodeInput = false;
  bool _rejected = false;
  String? _sessionId;
  String? _error;
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _serverCtrl.text = widget.api.baseUrl;
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _identifierCtrl.dispose();
    _serverCtrl.dispose();
    _codeCtrl.dispose();
    super.dispose();
  }

  Future<void> _sendLoginRequest() async {
    if (_identifierCtrl.text.trim().isEmpty) {
      setState(() => _error = 'يرجى إدخال معرّف تلغرام (@username) أو الـ User ID.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
      _rejected = false;
    });
    try {
      await widget.api.saveServerUrl(_serverCtrl.text);
      final sid = await widget.api.requestTelegramLogin(_identifierCtrl.text);
      setState(() => _sessionId = sid);
      _startPolling(sid);
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _startPolling(String sid) {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(ApiConfig.pollInterval, (timer) async {
      try {
        final res = await widget.api.checkAuthStatus(sid);
        final status = res['status']?.toString();
        final tok = res['token']?.toString();
        if (status == 'approved' && tok != null && tok.isNotEmpty) {
          timer.cancel();
          await widget.api.saveToken(tok);
          if (mounted) widget.onAuthenticated();
        } else if (status == 'rejected') {
          timer.cancel();
          if (mounted) setState(() => _rejected = true);
        }
      } on ApiException catch (e) {
        if (e.statusCode == 404) {
          timer.cancel();
          if (mounted) {
            setState(() {
              _sessionId = null;
              _error = e.message;
            });
          }
        }
      } catch (_) {}
    });
  }

  Future<void> _verifyCode() async {
    if (_sessionId == null || _codeCtrl.text.trim().length != 6) {
      setState(() => _error = 'أدخل رمز التأكيد المكوّن من 6 أرقام.');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.api.verifyCode(_sessionId!, _codeCtrl.text);
      final tok = res['token']?.toString() ?? '';
      if (tok.isEmpty) {
        throw ApiException('فشل استلام رمز الجلسة من الخادم.');
      }
      _pollTimer?.cancel();
      await widget.api.saveToken(tok);
      if (mounted) widget.onAuthenticated();
    } catch (e) {
      setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        title: const Text('تطبيق القسم — Kism'),
        actions: [
          IconButton(
            onPressed: widget.onToggleTheme,
            icon: Icon(isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded),
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 440),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 350),
              child: _sessionId == null
                  ? _buildIdentifierCard(theme)
                  : _buildWaitingCard(theme),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildIdentifierCard(ThemeData theme) {
    return Container(
      key: const ValueKey('login_form'),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF2563EB).withValues(alpha: 0.12),
            blurRadius: 32,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              gradient: const LinearGradient(colors: [Color(0xFF2563EB), Color(0xFF3B82F6)]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: const Icon(Icons.send_rounded, color: Colors.white, size: 30),
          ),
          const SizedBox(height: 18),
          Text('تسجيل الدخول عبر تلغرام', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text(
            'أدخل معرّفك في تلغرام (@username أو User ID) وسيرسل لك البوت طلب التأكيد ورمز الدخول في الخاص.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: Colors.grey),
          ),
          const SizedBox(height: 22),
          TextField(
            controller: _identifierCtrl,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(
              labelText: 'معرّف تلغرام (@username أو ID)',
              prefixIcon: const Icon(Icons.alternate_email_rounded),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () => setState(() => _showServerField = !_showServerField),
              icon: const Icon(Icons.dns_rounded, size: 16),
              label: const Text('إعداد عنوان خادم البوت'),
            ),
          ),
          if (_showServerField) ...[
            TextField(
              controller: _serverCtrl,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(
                labelText: 'عنوان الخادم (${ApiConfig.baseUrl})',
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_error != null) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 12),
              decoration: BoxDecoration(
                color: const Color(0xFFEF4444).withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Text(_error!, style: const TextStyle(color: Color(0xFFEF4444), fontSize: 13)),
            ),
          ],
          SizedBox(
            width: double.infinity,
            height: 52,
            child: FilledButton.icon(
              onPressed: _loading ? null : _sendLoginRequest,
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF2563EB),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
              icon: _loading
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.verified_user_rounded),
              label: const Text('متابعة عبر تلغرام', style: TextStyle(fontWeight: FontWeight.bold)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWaitingCard(ThemeData theme) {
    if (_rejected) {
      return Container(
        key: const ValueKey('rejected'),
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: theme.cardColor,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.4)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.gpp_bad_rounded, color: Color(0xFFEF4444), size: 54),
            const SizedBox(height: 14),
            Text('تم رفض تسجيل الدخول', style: theme.textTheme.titleLarge?.copyWith(color: const Color(0xFFEF4444), fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            const Text('تم رفض الطلب من خلال بوت تلغرام. يمكنك المحاولة مجدداً.', textAlign: TextAlign.center),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => setState(() {
                _sessionId = null;
                _rejected = false;
              }),
              child: const Text('العودة لتسجيل الدخول'),
            ),
          ],
        ),
      );
    }

    return Container(
      key: const ValueKey('waiting'),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: theme.cardColor,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: const Color(0xFF2563EB).withValues(alpha: 0.35)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(color: Color(0xFF2563EB)),
          const SizedBox(height: 18),
          Text('بانتظار التأكيد من البوت...', style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text(
            'افتح رسالتك الخاصة في بوت القسم واضغط على الزر الأخضر «قبول تسجيل الدخول» للدخول فوراً.',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey),
          ),
          const SizedBox(height: 16),
          TextButton(
            onPressed: () => setState(() => _showCodeInput = !_showCodeInput),
            child: const Text('أو أدخل رمز التأكيد المرسل في الرسالة (6 أرقام)'),
          ),
          if (_showCodeInput) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _codeCtrl,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    textDirection: TextDirection.ltr,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      counterText: '',
                      hintText: '------',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _loading ? null : _verifyCode,
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF10B981),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  child: const Text('تحقق'),
                ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            Text(_error!, style: const TextStyle(color: Color(0xFFEF4444), fontSize: 13)),
          ],
          const SizedBox(height: 14),
          TextButton(
            onPressed: () {
              _pollTimer?.cancel();
              setState(() => _sessionId = null);
            },
            child: const Text('إلغاء وتغيير الحساب'),
          ),
        ],
      ),
    );
  }
}
