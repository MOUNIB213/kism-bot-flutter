// 3AM3 — login screen (redesigned).
// Logic unchanged from the original: Telegram identifier -> request ->
// poll every 2s (ApiConfig.pollInterval) -> approved/rejected, or a
// 6-digit code verification. All Arabic messages kept verbatim.
import 'dart:async';
import 'package:flutter/material.dart';
import '../config/api_config.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/clay_widgets.dart';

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
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: isDark
                ? const [Color(0xFF12102B), Color(0xFF1E1B4B)]
                : const [Color(0xFFEEF2FF), Color(0xFFE0E7FF)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Align(
                alignment: AlignmentDirectional.centerEnd,
                child: IconButton(
                  onPressed: widget.onToggleTheme,
                  tooltip: 'تبديل المظهر',
                  icon: Icon(
                    isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
                  ),
                ),
              ),
              Expanded(
                child: Center(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 440),
                      child: Column(
                        children: [
                          const Entrance(
                            index: 0,
                            child: AppLogo(size: 104),
                          ),
                          const SizedBox(height: 24),
                          Entrance(
                            index: 1,
                            child: AnimatedSwitcher(
                              duration: const Duration(milliseconds: 350),
                              child: _sessionId == null
                                  ? _buildIdentifierCard()
                                  : _buildWaitingCard(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  '3AM3 • تسيير القسم',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _errorBanner() {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: scheme.error.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppTokens.radiusField),
        border: Border.all(color: scheme.error.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: scheme.error, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _error!,
              style: TextStyle(color: scheme.error, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIdentifierCard() {
    final theme = Theme.of(context);
    return ClayCard(
      key: const ValueKey('login_form'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 52,
                height: 52,
                decoration: const BoxDecoration(
                  gradient: AppTokens.primaryGradient,
                  borderRadius: BorderRadius.all(
                    Radius.circular(16),
                  ),
                ),
                child: const Icon(
                  Icons.send_rounded,
                  color: Colors.white,
                  size: 26,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'تسجيل الدخول عبر تلغرام',
                      style: theme.textTheme.headlineSmall,
                    ),
                    Text(
                      'بوت القسم يتحقق من هويتك',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'أدخل معرّفك في تلغرام (@username أو User ID) وسيرسل لك البوت طلب التأكيد ورمز الدخول في الخاص.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 20),
          TextField(
            controller: _identifierCtrl,
            textDirection: TextDirection.ltr,
            decoration: const InputDecoration(
              labelText: 'معرّف تلغرام (@username أو ID)',
              prefixIcon: Icon(Icons.alternate_email_rounded),
            ),
          ),
          const SizedBox(height: 8),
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
              decoration: const InputDecoration(
                labelText: 'عنوان الخادم (${ApiConfig.baseUrl})',
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (_error != null) _errorBanner(),
          const SizedBox(height: 4),
          ClayButton(
            label: 'متابعة عبر تلغرام',
            icon: Icons.verified_user_rounded,
            isLoading: _loading,
            onPressed: _loading ? null : _sendLoginRequest,
          ),
        ],
      ),
    );
  }

  Widget _buildWaitingCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_rejected) {
      return ClayCard(
        key: const ValueKey('rejected'),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: scheme.error.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.gpp_bad_rounded,
                color: scheme.error,
                size: 38,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'تم رفض تسجيل الدخول',
              style: theme.textTheme.headlineSmall?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 8),
            const Text(
              'تم رفض الطلب من خلال بوت تلغرام. يمكنك المحاولة مجدداً.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              child: ClayButton(
                label: 'العودة لتسجيل الدخول',
                onPressed: () => setState(() {
                  _sessionId = null;
                  _rejected = false;
                }),
              ),
            ),
          ],
        ),
      );
    }

    return ClayCard(
      key: const ValueKey('waiting'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 76,
                  height: 76,
                  child: CircularProgressIndicator(
                    strokeWidth: 5,
                    color: scheme.primary,
                    backgroundColor: scheme.outline.withValues(alpha: 0.4),
                  ),
                ),
                Icon(
                  Icons.telegram,
                  size: 34,
                  color: scheme.primary,
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'بانتظار التأكيد من البوت...',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            'افتح رسالتك الخاصة في بوت القسم واضغط على الزر الأخضر «قبول تسجيل الدخول» للدخول فوراً.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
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
                    decoration: const InputDecoration(
                      counterText: '',
                      hintText: '------',
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                ClayButton(
                  label: 'تحقق',
                  kind: ClayButtonKind.accent,
                  isLoading: _loading,
                  onPressed: _loading ? null : _verifyCode,
                ),
              ],
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            _errorBanner(),
          ],
          const SizedBox(height: 6),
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
