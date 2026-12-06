// 3AM3 — login screen (v3.1, «3AM3 Aqua»).
// Layout follows mockup 3am3_3_rr71.html: «منصة تسيير القسم» badge,
// «مرحباً بك في 3AM3», login card with two tabs, role cards, footer.
// Telegram flow unchanged from v2.0: identifier -> request -> poll
// every 2s (ApiConfig.pollInterval) -> approved/rejected, or a 6-digit
// code verification. All Arabic messages kept verbatim.
// Email + Google go through FirebaseAuthService (stub in Stage 1):
// validation (email format, password >= 8), statuses ok / pending /
// rejected / banned / not_configured / error, pending waiting screen
// with «إعادة فحص الحالة», and a 5-failed-attempts / 60s lockout.
import 'dart:async';
import 'package:flutter/material.dart';
import '../config/api_config.dart';
import '../services/api_service.dart';
import '../services/firebase_auth_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';
import '../widgets/motion_widgets.dart';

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

enum _LoginView { form, telegramWaiting, emailPending }

class _LoginScreenState extends State<LoginScreen> {
  final FirebaseAuthService _firebase = FirebaseAuthService();

  // Telegram flow (unchanged).
  final _identifierCtrl = TextEditingController();
  final _serverCtrl = TextEditingController();
  final _codeCtrl = TextEditingController();

  // Email flow.
  final _emailCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _nameCtrl = TextEditingController();
  final _streamCtrl = TextEditingController();
  String _requestedRole = 'student';

  bool _loading = false;
  bool _emailLoading = false;
  bool _googleLoading = false;
  bool _checkingStatus = false;
  bool _showServerField = false;
  bool _showCodeInput = false;
  bool _rejected = false;
  bool _isEmailTab = false;
  bool _isRegisterMode = false;
  String? _sessionId;
  String? _error;
  Timer? _pollTimer;

  // Brute-force guard: 5 consecutive failed email attempts -> 60s lock.
  int _failedEmailAttempts = 0;
  DateTime? _emailLockedUntil;

  _LoginView _view = _LoginView.form;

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
    _emailCtrl.dispose();
    _passwordCtrl.dispose();
    _nameCtrl.dispose();
    _streamCtrl.dispose();
    super.dispose();
  }

  // --- Telegram flow (unchanged) ---

  Future<void> _sendLoginRequest() async {
    if (_identifierCtrl.text.trim().isEmpty) {
      setState(
          () => _error = 'يرجى إدخال معرّف تلغرام (@username) أو الـ User ID.');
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
      setState(() {
        _sessionId = sid;
        _view = _LoginView.telegramWaiting;
      });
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
              _view = _LoginView.form;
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

  // --- Email / Google flow (Firebase stub, Stage 1) ---

  bool _validEmail(String value) =>
      RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(value.trim());

  String? _validateEmailForm() {
    if (!_validEmail(_emailCtrl.text)) {
      return 'أدخل بريداً إلكترونياً صحيحاً.';
    }
    if (_passwordCtrl.text.length < 8) {
      return 'كلمة السر قصيرة — 8 أحرف على الأقل.';
    }
    if (_isRegisterMode) {
      if (_nameCtrl.text.trim().isEmpty) {
        return 'أدخل اسمك الحقيقي.';
      }
      if (_streamCtrl.text.trim().isEmpty) {
        return 'اختر الشعبة.';
      }
    }
    return null;
  }

  bool get _emailLocked {
    final until = _emailLockedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  void _recordFailedEmailAttempt() {
    _failedEmailAttempts++;
    if (_failedEmailAttempts >= 5) {
      _emailLockedUntil = DateTime.now().add(const Duration(seconds: 60));
      _failedEmailAttempts = 0;
    }
  }

  void _handleAuthResult(EmailAuthResult res) {
    switch (res.status) {
      case 'ok':
        _failedEmailAttempts = 0;
        _emailLockedUntil = null;
        widget.onAuthenticated();
      case 'pending':
        setState(() => _view = _LoginView.emailPending);
      case 'rejected':
        setState(() => _error = 'تم رفض حسابك من طرف الأدمن.');
      case 'banned':
        setState(
            () => _error = 'تم حظر حسابك. تواصل مع الأدمن لمراجعة الحالة.');
      case 'not_configured':
        setState(
          () => _error = res.message ??
              'لم يتم إعداد Firebase بعد — أكمل خطوات الدليل ثم ألصق القيم',
        );
      default:
        _recordFailedEmailAttempt();
        setState(
          () => _error = res.message ??
              'حدث خطأ أثناء تسجيل الدخول. تحقق من اتصالك وحاول مجدداً.',
        );
    }
  }

  Future<void> _submitEmail() async {
    if (_emailLocked) {
      setState(
        () => _error = 'محاولات خاطئة كثيرة — انتظر دقيقة قبل المحاولة مجدداً.',
      );
      return;
    }
    final validationError = _validateEmailForm();
    if (validationError != null) {
      setState(() => _error = validationError);
      return;
    }
    setState(() {
      _emailLoading = true;
      _error = null;
    });
    try {
      final res = _isRegisterMode
          ? await _firebase.register(
              email: _emailCtrl.text.trim(),
              password: _passwordCtrl.text,
              realName: _nameCtrl.text.trim(),
              stream: _streamCtrl.text.trim(),
              role: _requestedRole,
            )
          : await _firebase.signIn(
              _emailCtrl.text.trim(),
              _passwordCtrl.text,
            );
      if (mounted) _handleAuthResult(res);
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = 'تعذّر الاتصال. تحقق من اتصالك بالإنترنت وحاول مجدداً.',
        );
      }
    } finally {
      if (mounted) setState(() => _emailLoading = false);
    }
  }

  Future<void> _signInWithGoogle() async {
    setState(() {
      _googleLoading = true;
      _error = null;
    });
    try {
      final res = await _firebase.signInWithGoogle();
      if (mounted) _handleAuthResult(res);
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = 'تعذّر الاتصال. تحقق من اتصالك بالإنترنت وحاول مجدداً.',
        );
      }
    } finally {
      if (mounted) setState(() => _googleLoading = false);
    }
  }

  Future<void> _recheckStatus() async {
    setState(() {
      _checkingStatus = true;
      _error = null;
    });
    try {
      final res = await _firebase.checkStatus();
      if (!mounted) return;
      if (res.status == 'ok') {
        widget.onAuthenticated();
        return;
      }
      if (res.status == 'pending') {
        ClassroomToast.show(
          context,
          'ما زال حسابك بانتظار قبول الأدمن.',
        );
        return;
      }
      _handleAuthResult(res);
      if (res.status == 'rejected' || res.status == 'banned') {
        setState(() => _view = _LoginView.form);
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              _error = 'تعذّر الاتصال. تحقق من اتصالك بالإنترنت وحاول مجدداً.',
        );
      }
    } finally {
      if (mounted) setState(() => _checkingStatus = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return Scaffold(
      body: SafeArea(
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
              child: SingleChildScrollView(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppTokens.pageMargin,
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      EntranceFade(
                        child: _buildHeader(),
                      ),
                      const SizedBox(height: 24),
                      EntranceFade(
                        delay: const Duration(milliseconds: 70),
                        child: AnimatedSwitcher(
                          duration: AppTokens.surfaceEnter,
                          child: _view == _LoginView.telegramWaiting
                              ? _buildTelegramWaitingCard()
                              : _view == _LoginView.emailPending
                                  ? _buildEmailPendingCard()
                                  : _buildLoginCard(),
                        ),
                      ),
                      const SizedBox(height: 24),
                      EntranceFade(
                        delay: const Duration(milliseconds: 140),
                        child: _buildRolesSection(),
                      ),
                      const SizedBox(height: 24),
                      EntranceFade(
                        delay: const Duration(milliseconds: 210),
                        child: Text(
                          'مرتبط ببوت تلغرام لقسم 3AM3',
                          textAlign: TextAlign.center,
                          style:
                              Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                        ),
                      ),
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          decoration: BoxDecoration(
            color: scheme.surfaceVariant,
            borderRadius: BorderRadius.circular(AppTokens.radiusChip),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.school_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Text(
                'منصة تسيير القسم',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        RichText(
          text: TextSpan(
            style: Theme.of(context).textTheme.displayMedium,
            children: [
              const TextSpan(text: 'مرحباً بك في '),
              TextSpan(
                text: '3AM3',
                style: AppTheme.monoMetric(scheme.primary).copyWith(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'سجّل دخولك عبر معرّف تلغرام أو بريدك الإلكتروني لتظهر لك الأقسام المخصّصة لصلاحيتك تلقائياً.',
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
        ),
      ],
    );
  }

  Widget _buildLoginCard() {
    return ClassroomCard(
      key: const ValueKey('login_card'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(
                value: false,
                icon: Icon(Icons.send_rounded, size: 18),
                label: Text('تلغرام'),
              ),
              ButtonSegment(
                value: true,
                icon: Icon(Icons.email_rounded, size: 18),
                label: Text('إيميل'),
              ),
            ],
            selected: {_isEmailTab},
            onSelectionChanged: (s) => setState(() {
              _isEmailTab = s.first;
              _error = null;
            }),
          ),
          const SizedBox(height: 16),
          if (_isEmailTab) _buildEmailForm() else _buildTelegramForm(),
          const SizedBox(height: 16),
          Row(
            children: [
              const Expanded(child: Divider()),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Text(
                  'أو',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                ),
              ),
              const Expanded(child: Divider()),
            ],
          ),
          const SizedBox(height: 16),
          _buildGoogleButton(),
        ],
      ),
    );
  }

  Widget _buildGoogleButton() {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox(
      height: 52,
      width: double.infinity,
      child: OutlinedButton(
        onPressed: _googleLoading ? null : _signInWithGoogle,
        style: OutlinedButton.styleFrom(
          backgroundColor: Colors.white,
          foregroundColor: const Color(0xFF1B1C1C),
          side: BorderSide(color: scheme.outline, width: 1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppTokens.radiusButton),
          ),
        ),
        child: _googleLoading
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              )
            : const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  GoogleGIcon(size: 20),
                  SizedBox(width: 10),
                  Text('المتابعة عبر Google'),
                ],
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

  Widget _buildTelegramForm() {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: theme.colorScheme.primary,
                borderRadius: BorderRadius.circular(AppTokens.radiusCard),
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
                    style: theme.textTheme.titleMedium,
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
            onPressed: () =>
                setState(() => _showServerField = !_showServerField),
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
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (_error != null) _errorBanner(),
        const SizedBox(height: 4),
        PrimaryButton(
          label: 'متابعة عبر تلغرام',
          icon: Icons.verified_user_rounded,
          isLoading: _loading,
          onPressed: _loading ? null : _sendLoginRequest,
        ),
      ],
    );
  }

  Widget _buildEmailForm() {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _isRegisterMode ? 'إنشاء حساب جديد' : 'تسجيل الدخول بالإيميل',
          style: theme.textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        Text(
          _isRegisterMode
              ? 'أنشئ حسابك وسيقبله الأدمن قبل أن تتمكن من الدخول.'
              : 'أدخل بريدك الإلكتروني وكلمة السر.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        if (_isRegisterMode) ...[
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: 'الاسم الحقيقي',
              prefixIcon: Icon(Icons.person_rounded),
            ),
          ),
          const SizedBox(height: 12),
        ],
        TextField(
          controller: _emailCtrl,
          textDirection: TextDirection.ltr,
          keyboardType: TextInputType.emailAddress,
          decoration: const InputDecoration(
            labelText: 'البريد الإلكتروني',
            prefixIcon: Icon(Icons.email_rounded),
          ),
        ),
        const SizedBox(height: 12),
        TextField(
          controller: _passwordCtrl,
          obscureText: true,
          textDirection: TextDirection.ltr,
          decoration: const InputDecoration(
            labelText: 'كلمة السر',
            prefixIcon: Icon(Icons.lock_rounded),
          ),
        ),
        if (_isRegisterMode) ...[
          const SizedBox(height: 12),
          TextField(
            controller: _streamCtrl,
            decoration: const InputDecoration(
              labelText: 'الشعبة',
              prefixIcon: Icon(Icons.group_rounded),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _requestedRole,
            items: const [
              DropdownMenuItem(value: 'student', child: Text('تلميذ')),
              DropdownMenuItem(value: 'teacher', child: Text('أستاذ')),
            ],
            onChanged: (v) => setState(() => _requestedRole = v ?? 'student'),
            decoration: const InputDecoration(
              labelText: 'الدور المطلوب',
            ),
          ),
        ],
        if (_error != null) ...[
          const SizedBox(height: 12),
          _errorBanner(),
        ],
        const SizedBox(height: 16),
        PrimaryButton(
          label: _isRegisterMode ? 'إنشاء الحساب' : 'تسجيل الدخول',
          icon:
              _isRegisterMode ? Icons.person_add_rounded : Icons.login_rounded,
          isLoading: _emailLoading,
          onPressed: _emailLoading ? null : _submitEmail,
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: () => setState(() {
            _isRegisterMode = !_isRegisterMode;
            _error = null;
          }),
          child: Text(
            _isRegisterMode
                ? 'لديك حساب؟ سجّل دخولك'
                : 'ليس لديك حساب؟ أنشئ حساباً جديداً',
          ),
        ),
      ],
    );
  }

  Widget _buildTelegramWaitingCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_rejected) {
      return ClassroomCard(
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
              style:
                  theme.textTheme.headlineSmall?.copyWith(color: scheme.error),
            ),
            const SizedBox(height: 8),
            const Text(
              'تم رفض الطلب من خلال بوت تلغرام. يمكنك المحاولة مجدداً.',
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            PrimaryButton(
              label: 'العودة لتسجيل الدخول',
              onPressed: () => setState(() {
                _sessionId = null;
                _rejected = false;
                _view = _LoginView.form;
              }),
            ),
          ],
        ),
      );
    }

    return ClassroomCard(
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
                    backgroundColor: scheme.outlineVariant,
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
            child:
                const Text('أو أدخل رمز التأكيد المرسل في الرسالة (6 أرقام)'),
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
                SizedBox(
                  width: 110,
                  child: PrimaryButton(
                    label: 'تحقق',
                    isLoading: _loading,
                    onPressed: _loading ? null : _verifyCode,
                  ),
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
              setState(() {
                _sessionId = null;
                _view = _LoginView.form;
              });
            },
            child: const Text('إلغاء وتغيير الحساب'),
          ),
        ],
      ),
    );
  }

  Widget _buildEmailPendingCard() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return ClassroomCard(
      key: const ValueKey('email_pending'),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: scheme.secondary.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: Icon(
                Icons.hourglass_top_rounded,
                size: 38,
                color: scheme.secondary,
              ),
            ),
          ),
          const SizedBox(height: 18),
          Text(
            'بانتظار قبول الأدمن',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Text(
            'تم إنشاء حسابك وهو الآن بانتظار قبول الأدمن. ستتمكن من الدخول فور قبوله.',
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            _errorBanner(),
          ],
          const SizedBox(height: 20),
          SecondaryButton(
            label: 'إعادة فحص الحالة',
            icon: Icons.refresh_rounded,
            isLoading: _checkingStatus,
            onPressed: _checkingStatus ? null : _recheckStatus,
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => setState(() => _view = _LoginView.form),
            child: const Text('العودة لتسجيل الدخول'),
          ),
        ],
      ),
    );
  }

  Widget _buildRolesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SectionHeader(title: 'الأقسام حسب الصلاحية'),
        const SizedBox(height: 4),
        Text(
          'اختر دوراً للمعاينة',
          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
        ),
        const SizedBox(height: 8),
        _roleCard(
          icon: Icons.school_rounded,
          iconColor: Theme.of(context).colorScheme.secondary,
          title: 'التلميذ (4 أقسام)',
          subtitle: 'الرئيسية، النقاط، الملفات، الأساتذة',
          toast:
              'تم تحديد صلاحية التلميذ: الرئيسية • النقاط • الملفات • الأساتذة',
        ),
        const SizedBox(height: 8),
        _roleCard(
          icon: Icons.menu_book_rounded,
          iconColor: Theme.of(context).colorScheme.primary,
          title: 'الأستاذ (3 أقسام)',
          subtitle: 'مادتي، الملفات، الإعلانات',
          toast: 'تم تحديد صلاحية الأستاذ: مادتي • الملفات • الإعلانات',
        ),
        const SizedBox(height: 8),
        _roleCard(
          icon: Icons.admin_panel_settings_rounded,
          iconColor: Theme.of(context).colorScheme.onSurface,
          title: 'الأدمن (3 أقسام)',
          subtitle: 'الإحصائيات، المستخدمون، القنوات',
          toast: 'تم تحديد صلاحية الأدمن: الإحصائيات • المستخدمون • القنوات',
        ),
      ],
    );
  }

  Widget _roleCard({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    required String toast,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return ClassroomCard(
      onTap: () => ClassroomToast.show(context, toast),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: iconColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTokens.radiusField),
            ),
            child: Icon(icon, size: 20, color: iconColor),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          Icon(
            Icons.chevron_left_rounded,
            color: scheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }
}
