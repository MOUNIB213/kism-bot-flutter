// 3AM3 — profile screen (v3.1, «3AM3 Aqua»).
// Opened from the person button in the header. Shows the real name
// (editable — saved to the Firestore `users` document for every
// user, email/Google or Telegram), role pill, stream + subject
// (editable for every user with a Firestore profile), email or
// Telegram ID in mono, theme toggle (light/dark), logout (also
// calls Firebase signOut), and the app version 4.0.0.
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../services/api_service.dart';
import '../services/firebase_auth_service.dart';
import '../services/firestore_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/success_overlay.dart';

class ProfileScreen extends StatefulWidget {
  final Map<String, dynamic> user;
  final Map<String, dynamic>? emailUser;
  final KismApiService api;

  /// Firestore data service (v3.1): profile saves for Telegram
  /// users go through it. Optional so existing call sites and
  /// tests keep working; when null, the legacy bot endpoint is
  /// used as a fallback.
  final FirestoreDataService? data;
  final VoidCallback onLogout;
  final VoidCallback onToggleTheme;
  final ValueChanged<String>? onNameSaved;

  /// Test seam: an injected [FirebaseAuthService]. Defaults to a
  /// fresh service (the production path).
  final FirebaseAuthService? firebase;

  const ProfileScreen({
    super.key,
    required this.user,
    required this.emailUser,
    required this.api,
    this.data,
    required this.onLogout,
    required this.onToggleTheme,
    this.onNameSaved,
    this.firebase,
  });

  @override
  State<ProfileScreen> createState() => _ProfileScreenState();
}

class _ProfileScreenState extends State<ProfileScreen> {
  late final FirebaseAuthService _firebase =
      widget.firebase ?? FirebaseAuthService(api: widget.api);
  late final TextEditingController _nameCtrl;
  late final TextEditingController _streamCtrl;
  late final TextEditingController _subjectCtrl;

  /// Local copies of the displayed profile fields, so a save is
  /// reflected immediately (the widget maps are snapshots taken
  /// when the screen was opened).
  late String _savedName;
  late String _stream;
  late String _subject;

  bool _editingName = false;
  bool _savingName = false;
  bool _editingStreamSubject = false;
  bool _savingStreamSubject = false;
  bool _linkingGoogle = false;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(
      text: widget.user['realName']?.toString() ?? '',
    );
    final tg = (widget.user['realName'] as String? ?? '').trim();
    final em = (widget.emailUser?['realName'] as String? ?? '').trim();
    _savedName = tg.isNotEmpty ? tg : em;
    _stream = (widget.emailUser?['stream'] as String? ??
            widget.user['stream'] as String? ??
            '')
        .trim();
    _subject = (widget.emailUser?['subject'] as String? ??
            widget.user['subject'] as String? ??
            '')
        .trim();
    _streamCtrl = TextEditingController(text: _stream);
    _subjectCtrl = TextEditingController(text: _subject);
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _streamCtrl.dispose();
    _subjectCtrl.dispose();
    super.dispose();
  }

  String get _role => widget.user['role'] as String? ?? 'student';

  /// Display name: the last saved name, else «—».
  String get _displayName => _savedName.isEmpty ? '—' : _savedName;

  String _valueOrDash(String? value) =>
      (value ?? '').trim().isEmpty ? '—' : value!.trim();

  /// Saves the real name. Email/Google users save to the Firestore
  /// `users/{uid}` document via [FirebaseAuthService]; Telegram
  /// users save to the same document via [FirestoreDataService]
  /// (their anonymous Firebase identity owns the document).
  Future<void> _saveName() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      ClassroomToast.show(
        context,
        'أدخل اسمك الحقيقي أولاً.',
        icon: Icons.error_outline_rounded,
        isError: true,
      );
      return;
    }
    setState(() => _savingName = true);
    try {
      String saved;
      if (widget.emailUser != null) {
        final updated =
            await _firebase.updateProfileFields({'realName': name});
        saved = (updated['realName'] as String? ?? '').trim();
        if (saved.isEmpty) saved = name;
      } else if (widget.data != null) {
        await widget.data!.updateOwnProfileFields({'realName': name});
        saved = name;
      } else {
        final res = await widget.api.submitRealName(name);
        saved =
            (res['user'] as Map?)?['real_name']?.toString() ?? name;
      }
      widget.onNameSaved?.call(saved);
      if (mounted) {
        setState(() {
          _savedName = saved;
          _editingName = false;
        });
        showSuccessOverlay(context, message: 'تم حفظ اسمك الحقيقي بنجاح!');
      }
    } catch (e) {
      if (mounted) {
        ClassroomToast.show(
          context,
          e.toString().replaceFirst('Exception: ', ''),
          icon: Icons.error_outline_rounded,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _savingName = false);
    }
  }

  /// Saves stream + subject. Email/Google users go through
  /// [FirebaseAuthService]; Telegram users through
  /// [FirestoreDataService] (same `users` document).
  Future<void> _saveStreamSubject() async {
    final stream = _streamCtrl.text.trim();
    if (stream.isEmpty) {
      ClassroomToast.show(
        context,
        'أدخل الشعبة أولاً.',
        icon: Icons.error_outline_rounded,
        isError: true,
      );
      return;
    }
    setState(() => _savingStreamSubject = true);
    try {
      final Map<String, dynamic> updated;
      if (widget.emailUser != null) {
        updated = await _firebase.updateProfileFields({
          'stream': stream,
          'subject': _subjectCtrl.text.trim(),
        });
      } else if (widget.data != null) {
        updated = await widget.data!.updateOwnProfileFields({
          'stream': stream,
          'subject': _subjectCtrl.text.trim(),
        });
      } else {
        throw Exception('خدمة الحفظ غير متاحة حالياً.');
      }
      if (mounted) {
        setState(() {
          _stream = (updated['stream'] as String? ?? '').trim();
          _subject = (updated['subject'] as String? ?? '').trim();
          _editingStreamSubject = false;
        });
        showSuccessOverlay(context, message: 'تم حفظ الشعبة والمادة بنجاح!');
      }
    } catch (e) {
      if (mounted) {
        ClassroomToast.show(
          context,
          e.toString().replaceFirst('Exception: ', ''),
          icon: Icons.error_outline_rounded,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _savingStreamSubject = false);
    }
  }

  Future<void> _logout() async {
    await _firebase.signOut();
    widget.onLogout();
    if (mounted) Navigator.of(context).pop();
  }

  /// Links a Google account to the current email login so the user can
  /// sign in with Google next time. Shown only for email logins
  /// without Google linked yet. If Google is already linked, does
  /// nothing at all (no chooser, no message).
  Future<void> _linkGoogle() async {
    if (_linkingGoogle) return;
    if (_firebase.isGoogleLinked) return;
    setState(() => _linkingGoogle = true);
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) {
        if (mounted) {
          ClassroomToast.show(
            context,
            'لا يوجد مستخدم مسجّل حالياً — سجّل دخولك مجدداً.',
            icon: Icons.error_outline_rounded,
            isError: true,
          );
        }
        return;
      }
      if (user.providerData
          .any((info) => info.providerId == 'google.com')) {
        return;
      }
      final account = await GoogleSignIn().signIn();
      if (account == null) return; // User cancelled the chooser.
      final authentication = await account.authentication;
      await user.linkWithCredential(
        GoogleAuthProvider.credential(
          idToken: authentication.idToken,
          accessToken: authentication.accessToken,
        ),
      );
      if (mounted) {
        setState(() {});
        showSuccessOverlay(context, message: 'تم ربط حساب Google بنجاح!');
      }
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      final message = switch (e.code) {
        'provider-already-linked' => null, // Already linked: do nothing.
        'credential-already-in-use' =>
          'هذا الحساب مرتبط بمستخدم آخر.',
        'invalid-credential' => 'تعذّر ربط حساب Google — حاول مجدداً.',
        'network-request-failed' =>
          'تعذّر الاتصال. تحقق من اتصالك بالإنترنت وحاول مجدداً.',
        _ => 'تعذّر ربط حساب Google — حاول مجدداً.',
      };
      if (message != null) {
        ClassroomToast.show(
          context,
          message,
          icon: Icons.error_outline_rounded,
          isError: true,
        );
      }
    } catch (_) {
      if (mounted) {
        ClassroomToast.show(
          context,
          'تعذّر ربط حساب Google — حاول مجدداً.',
          icon: Icons.error_outline_rounded,
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _linkingGoogle = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    final email = widget.emailUser?['email'] as String?;
    final telegramId = widget.user['telegramId']?.toString();

    return Scaffold(
      appBar: AppBar(
        title: const Text('الملف الشخصي'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppTokens.pageMargin),
        children: [
          EntranceFade(
            delay: const Duration(milliseconds: 0),
            child: ClassroomCard(
              child: Column(
                children: [
                  AvatarBubble(name: _displayName, size: 72),
                  const SizedBox(height: 12),
                  if (_editingName) ...[
                    TextField(
                      controller: _nameCtrl,
                      textAlign: TextAlign.center,
                      decoration: const InputDecoration(
                        labelText: 'الاسم الحقيقي',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: PrimaryButton(
                            label: 'حفظ الاسم',
                            isLoading: _savingName,
                            onPressed: _savingName ? null : _saveName,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              _nameCtrl.text = _savedName;
                              setState(() => _editingName = false);
                            },
                            child: const Text('إلغاء'),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    Text(
                      _displayName,
                      style: Theme.of(context).textTheme.headlineMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    RolePill(role: _role),
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () => setState(() => _editingName = true),
                      icon: const Icon(Icons.edit_rounded, size: 16),
                      label: const Text('تعديل الاسم'),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          EntranceFade(
            delay: const Duration(milliseconds: 70),
            child: ClassroomCard(
              child: Column(
                children: [
                  if (_editingStreamSubject) ...[
                    TextField(
                      controller: _streamCtrl,
                      decoration: const InputDecoration(
                        labelText: 'الشعبة',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _subjectCtrl,
                      decoration: const InputDecoration(
                        labelText: 'المادة',
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: PrimaryButton(
                            label: 'حفظ الشعبة والمادة',
                            isLoading: _savingStreamSubject,
                            onPressed: _savingStreamSubject
                                ? null
                                : _saveStreamSubject,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () {
                              _streamCtrl.text = _stream;
                              _subjectCtrl.text = _subject;
                              setState(
                                () => _editingStreamSubject = false,
                              );
                            },
                            child: const Text('إلغاء'),
                          ),
                        ),
                      ],
                    ),
                  ] else ...[
                    _infoRow('الشعبة', _valueOrDash(_stream)),
                    const Divider(),
                    _infoRow('المادة', _valueOrDash(_subject)),
                    if (widget.emailUser != null ||
                        widget.data != null) ...[
                      const SizedBox(height: 4),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton.icon(
                          onPressed: () => setState(
                            () => _editingStreamSubject = true,
                          ),
                          icon: const Icon(Icons.edit_rounded, size: 16),
                          label: const Text('تعديل الشعبة والمادة'),
                        ),
                      ),
                    ],
                  ],
                  const Divider(),
                  if (email != null && email.isNotEmpty)
                    _infoRow('البريد الإلكتروني', email, mono: true)
                  else
                    _infoRow(
                      'معرّف تلغرام',
                      telegramId != null && telegramId.isNotEmpty
                          ? telegramId
                          : '—',
                      mono: true,
                    ),
                ],
              ),
            ),
          ),
          if (widget.emailUser != null && !_firebase.isGoogleLinked) ...[
            const SizedBox(height: 12),
            EntranceFade(
              delay: const Duration(milliseconds: 140),
              child: SizedBox(
                height: 52,
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _linkingGoogle ? null : _linkGoogle,
                  icon: _linkingGoogle
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        )
                      : const GoogleGIcon(size: 20),
                  label: const Text('ربط حساب Google'),
                  style: OutlinedButton.styleFrom(
                    backgroundColor: Colors.white,
                    foregroundColor: const Color(0xFF1B1C1C),
                    side: BorderSide(color: scheme.outline, width: 1),
                    shape: RoundedRectangleBorder(
                      borderRadius:
                          BorderRadius.circular(AppTokens.radiusButton),
                    ),
                  ),
                ),
              ),
            ),
          ],
          const SizedBox(height: 12),
          EntranceFade(
            delay: const Duration(milliseconds: 210),
            child: ClassroomCard(
              child: Column(
                children: [
                  // ListTiles paint their ink on the nearest Material
                  // ancestor; without one here the ClassroomCard's
                  // DecoratedBox hides the effects (Flutter asserts
                  // on this in debug builds).
                  Material(
                    color: Colors.transparent,
                    child: SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('المظهر الداكن'),
                      subtitle: Text(
                        isDark ? 'الوضع الداكن مفعّل' : 'الوضع الفاتح مفعّل',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                      ),
                      secondary: Icon(
                        isDark
                            ? Icons.dark_mode_rounded
                            : Icons.light_mode_rounded,
                        color: scheme.primary,
                      ),
                      value: isDark,
                      onChanged: (_) => widget.onToggleTheme(),
                    ),
                  ),
                  const Divider(),
                  Material(
                    color: Colors.transparent,
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.info_outline_rounded,
                          color: scheme.primary),
                      title: const Text('إصدار التطبيق'),
                      trailing: Text(
                        '4.0.0',
                        style: AppTheme.monoMetric(scheme.onSurfaceVariant),
                        textDirection: TextDirection.ltr,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          EntranceFade(
            delay: const Duration(milliseconds: 280),
            child: SizedBox(
              height: 52,
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _logout,
                icon: Icon(Icons.logout_rounded, color: scheme.error),
                label: Text(
                  'تسجيل الخروج',
                  style: TextStyle(color: scheme.error),
                ),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: scheme.error, width: 1),
                  shape: RoundedRectangleBorder(
                    borderRadius:
                        BorderRadius.circular(AppTokens.radiusButton),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value, {bool mono = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
          ),
          Flexible(
            child: Text(
              value,
              style: mono
                  ? AppTheme.monoMetric(scheme.onSurface)
                  : Theme.of(context).textTheme.titleMedium,
              textDirection: mono ? TextDirection.ltr : null,
              textAlign: TextAlign.end,
            ),
          ),
        ],
      ),
    );
  }
}
