// 3AM3 — home shell + all role dashboards (v3.1, «3AM3 Aqua»).
//
// v3.1: the app is fully independent of the Telegram bot. All data
// (grades, announcements, teachers, admin stats, users, channels)
// comes from Firestore live streams; the bot is only a login tool
// and a file pipe (bytes in its private channel, authenticated
// with the Firebase ID token). One-time Telegram self-migration
// (_migrateTelegramProfile) copies the bot profile into Firestore
// on first login, then the bot data endpoints are never called.
// White + aqua light mode, black + aqua dark mode; success overlay
// on every save/complete/approve flow.
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_service.dart';
import '../services/file_notifications_service.dart';
import '../services/firebase_auth_service.dart';
import '../services/firestore_content_service.dart';
import '../services/firestore_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/admin_notifications_badge.dart';
import '../widgets/classroom_widgets.dart';
import '../widgets/success_overlay.dart';
import 'admin_notifications_screen.dart';
import 'admin_subjects_screen.dart';
import 'chat_screen.dart';
import 'file_viewer_screen.dart';
import 'profile_screen.dart';

class HomeShell extends StatefulWidget {
  final KismApiService api;
  final VoidCallback onLogout;
  final VoidCallback onToggleTheme;

  const HomeShell({
    super.key,
    required this.api,
    required this.onLogout,
    required this.onToggleTheme,
  });

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  final FirebaseAuthService _firebase = FirebaseAuthService();
  late final FirestoreDataService _data =
      FirestoreDataService(authService: _firebase, api: widget.api);
  late final GradesService _gradesSvc =
      GradesService(authService: _firebase, backend: widget.api);
  late final AnnouncementsService _announcementsSvc =
      AnnouncementsService(authService: _firebase, backend: widget.api);
  late final TeachersService _teachersSvc =
      TeachersService(authService: _firebase, backend: widget.api);
  late final AdminStatsService _statsSvc =
      AdminStatsService(authService: _firebase, backend: widget.api);
  late final ChannelsConfigService _channelsSvc =
      ChannelsConfigService(authService: _firebase, backend: widget.api);
  late final FileNotificationsService _notifications =
      FileNotificationsService(api: widget.api);
  bool _loading = true;

  /// True after a write failed with a transport error (backend
  /// unreachable): the banner below the tabs tells the user that
  /// edits will not save until the connection is back. Cleared by
  /// the next successful write ([_success]) or a successful manual
  /// retry. Driven by real failures only — never by a probe.
  bool _backendDegraded = false;
  int _tabIndex = 0;
  Map<String, dynamic> _user = {};
  Map<String, dynamic> _channels = {};
  List<dynamic> _grades = [];
  List<dynamic> _teachers = [];
  List<dynamic> _students = [];
  List<dynamic> _announcements = [];
  Map<String, int> _adminStats = {};
  List<dynamic> _adminUsers = [];
  String _selectedSubject = 'الكل';
  // Live data: classFiles (bot uploads) + streams (subject lists).
  List<Map<String, dynamic>> _classFiles = [];
  List<Map<String, dynamic>> _streams = [];
  List<String> _streamSubjects = [];
  StreamSubscription<List<Map<String, dynamic>>>? _classFilesSub;
  StreamSubscription<List<Map<String, dynamic>>>? _streamsSub;
  StreamSubscription<List<Map<String, dynamic>>>? _gradesSub;
  StreamSubscription<List<Map<String, dynamic>>>? _announcementsSub;
  StreamSubscription<List<Map<String, dynamic>>>? _teachersSub;
  StreamSubscription<List<Map<String, dynamic>>>? _adminUsersSub;
  StreamSubscription<Map<String, dynamic>>? _channelsSub;

  @override
  void initState() {
    super.initState();
    _classFilesSub = _data.watchClassFiles().listen(
      (files) {
        if (mounted) setState(() => _classFiles = files);
      },
      onError: (_) {},
    );
    _streamsSub = _data.watchStreams().listen(
      (streams) {
        if (mounted) {
          setState(() => _streams = streams);
          _applyStreamSubjects();
        }
      },
      onError: (_) {},
    );
    _loadAll();
  }

  @override
  void dispose() {
    unawaited(_classFilesSub?.cancel());
    unawaited(_streamsSub?.cancel());
    unawaited(_gradesSub?.cancel());
    unawaited(_announcementsSub?.cancel());
    unawaited(_teachersSub?.cancel());
    unawaited(_adminUsersSub?.cancel());
    unawaited(_channelsSub?.cancel());
    super.dispose();
  }

  /// Subjects for the current user's stream, from Firestore.
  List<String> get _effectiveSubjects => _streamSubjects;

  void _applyStreamSubjects() {
    final stream = (_user['stream'] as String?) ?? '';
    if (stream.isEmpty) return;
    for (final s in _streams) {
      if ((s['name'] as String?) == stream) {
        final subjects = ((s['subjects'] as List?) ?? [])
            .map((e) => e.toString())
            .toList();
        if (mounted) setState(() => _streamSubjects = subjects);
        return;
      }
    }
  }

  /// The anonymous Firebase uid (Telegram sessions) or the email
  /// user's uid; resolves anonymous auth first when needed.
  String? _firebaseUid() {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _resolveChatUid() async {
    var uid = _firebase.currentEmailUser?['uid'] as String?;
    uid ??= _firebaseUid();
    if (uid != null) return uid;
    await _firebase.ensureAnonymousAuth();
    return _firebaseUid();
  }

  /// v3.1 one-time Telegram self-migration: copies the bot profile
  /// (real name, role, stream, subject, Telegram id) into the
  /// Firestore `users` document + `identities/tg_<id>` link, so the
  /// app never needs the bot data endpoints again. Fire-and-forget:
  /// never delays or breaks the UI, and never throws. The bot's
  /// `/api/me` is called only here, once per login.
  Future<void> _migrateTelegramProfile() async {
    try {
      // ignore: deprecated_member_use
      final me = await widget.api.getMe();
      final u = Map<String, dynamic>.from(me['user'] as Map);
      final rawId = u['telegram_id'];
      final telegramId =
          rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '');
      await _data.ensureTelegramUserProfile(
        realName: (u['real_name'] as String?) ?? '',
        role: (u['role'] as String?) ?? 'student',
        stream: (u['stream'] as String?) ?? '',
        subject: (u['subject'] as String?) ?? '',
        telegramId: telegramId,
      );
    } catch (_) {}
  }

  /// Subscribes the live Firestore streams for [role]. Called after
  /// the profile loads (and again on refresh); previous
  /// subscriptions are cancelled first.
  void _subscribeRoleStreams(String role) {
    unawaited(_gradesSub?.cancel());
    unawaited(_announcementsSub?.cancel());
    unawaited(_teachersSub?.cancel());
    unawaited(_adminUsersSub?.cancel());
    unawaited(_channelsSub?.cancel());
    _announcementsSub = _announcementsSvc.watchAnnouncements().listen(
      (v) {
        if (mounted) setState(() => _announcements = v);
      },
      onError: (_) {},
    );
    _channelsSub = _channelsSvc.watchChannels().listen(
      (v) {
        if (mounted) setState(() => _channels = v);
      },
      onError: (_) {},
    );
    _gradesSub = _gradesSvc.watchGradesForCurrentUser().listen(
      (v) {
        if (mounted) setState(() => _grades = v);
      },
      onError: (_) {},
    );
    if (role == 'student') {
      _teachersSub = _teachersSvc.watchTeachers().listen(
        (v) {
          if (mounted) setState(() => _teachers = v);
        },
        onError: (_) {},
      );
    } else if (role == 'teacher' || role == 'admin') {
      // Teachers read student profiles only (see firestore.rules);
      // the admin reads every user. One stream feeds both lists.
      _adminUsersSub = _data.watchAdminUsers().listen(
        (users) {
          if (!mounted) return;
          setState(() {
            _adminUsers = users;
            _students =
                users.where((u) => u['role'] == 'student').toList();
          });
        },
        onError: (_) {},
      );
    }
  }

  /// v3.1 load: profile from Firestore (migrating Telegram sessions
  /// once), live streams per role, admin stats from Firestore.
  Future<void> _loadAll() async {
    setState(() => _loading = true);
    try {
      await _firebase.ensureAnonymousAuth();
      if (!_firebase.hasNonAnonymousUser) {
        await _migrateTelegramProfile();
      }
      final profile = await _data.currentUserProfile();
      if (profile != null) {
        final role = (profile['role'] as String?) ?? 'student';
        if (mounted) setState(() => _user = profile);
        _subscribeRoleStreams(role);
        _applyStreamSubjects();
        if (role == 'teacher') {
          // Keep the teachers directory linked to this teacher.
          unawaited(() async {
            try {
              await _teachersSvc.syncSelfTeacher(
                name: (profile['realName'] as String?) ?? '',
                subject: (profile['subject'] as String?) ?? '',
                stream: (profile['stream'] as String?) ?? '',
                telegramId: profile['telegramId'] is int
                    ? profile['telegramId'] as int
                    : int.tryParse(
                        profile['telegramId']?.toString() ?? '',
                      ),
              );
            } catch (_) {}
          }());
        }
        if (role == 'admin') {
          _adminStats = await _statsSvc.getOverview();
          if (mounted) setState(() {});
        }
        if (((_user['realName'] as String?) ?? '').trim().isEmpty) {
          WidgetsBinding.instance.addPostFrameCallback(
            (_) => _showMandatoryRealNameDialog(),
          );
        }
      }
    } catch (e) {
      if (mounted) _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _snack(String msg, {bool error = false}) {
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? scheme.error : AppTokens.success,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// Error path for every write in this shell: shows the error
  /// (the input stays untouched — callers only clear/pop after
  /// success) and, when the backend itself is unreachable
  /// ([ApiException.isOffline]), raises the degraded banner so the
  /// user knows edits will not save until the connection is back.
  void _handleWriteError(Object e) {
    if (e is ApiException && e.isOffline) {
      if (mounted) setState(() => _backendDegraded = true);
    }
    _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
  }

  /// Animated success confirmation (v3.1 success overlay). Shown
  /// ONLY after the backend answered 2xx (every caller awaits the
  /// write first). Also clears the degraded banner: a write just
  /// succeeded, so the backend is reachable again.
  void _success(String msg) {
    if (!mounted) return;
    setState(() => _backendDegraded = false);
    unawaited(showSuccessOverlay(context, message: msg));
  }

  /// Manual retry from the degraded banner: probes the backend
  /// health endpoint. A healthy answer clears the banner; anything
  /// else leaves it up with an error note.
  Future<void> _retryBackend() async {
    final ok = await widget.api.checkBackendHealth();
    if (!mounted) return;
    if (ok) {
      setState(() => _backendDegraded = false);
      _snack('عاد الاتصال بالخادم المركزي.');
    } else {
      _snack('الخادم المركزي ما زال غير متاح.', error: true);
    }
  }

  /// Slim offline/degraded banner, shown under the tabs while the
  /// backend is unreachable. Reads keep working from the Firestore
  /// projection; writes fail loudly instead of pretending success.
  Widget _backendDegradedBanner() {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.error.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
        ),
        child: Row(
          children: [
            Icon(Icons.cloud_off_rounded, color: scheme.error, size: 20),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                'الخادم المركزي غير متاح حالياً — لن تُحفظ التعديلات حتى عودة الاتصال.',
              ),
            ),
            TextButton(
              onPressed: _retryBackend,
              child: const Text('إعادة المحاولة'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _handleLogout() async {
    await _firebase.signOut();
    widget.onLogout();
  }

  void _openProfile() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ProfileScreen(
          user: _user,
          emailUser: _firebase.currentEmailUser,
          api: widget.api,
          data: _data,
          onLogout: _handleLogout,
          onToggleTheme: widget.onToggleTheme,
          onNameSaved: (name) =>
              setState(() => _user = {..._user, 'realName': name}),
        ),
      ),
    );
  }

  Future<void> _showMandatoryRealNameDialog() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('إدخال الاسم الحقيقي'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('يرجى إدخال اسمك ولقبك الحقيقي لتفعيل حسابك في القسم.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctrl,
              decoration: const InputDecoration(
                labelText: 'الاسم واللقب الحقيقي',
              ),
            ),
          ],
        ),
        actions: [
          PrimaryButton(
            label: 'حفظ ومتابعة',
            onPressed: () async {
              try {
                final updated = await _data.updateOwnProfileFields(
                  {'realName': ctrl.text.trim()},
                );
                if (mounted) setState(() => _user = updated);
                if (ctx.mounted) Navigator.pop(ctx);
                _success('تم حفظ اسمك الحقيقي بنجاح!');
              } catch (e) {
                _handleWriteError(e);
              }
            },
          ),
        ],
      ),
    );
  }

  /// Opens a class channel. v3.1: links come from the Firestore
  /// `config/channels` document (admin-managed); `combined` maps to
  /// the public channel invite.
  Future<void> _openChannel(String key) async {
    final link = switch (key) {
      'public_class' => (_channels['publicInvite'] as String?) ?? '',
      'combined' => (_channels['publicInvite'] as String?) ?? '',
      'teachers_only' => (_channels['teachersInvite'] as String?) ?? '',
      _ => '',
    }
        .trim();
    if (link.isEmpty) {
      _snack('لم يتم ربط رابط هذه القناة بعد من طرف الأدمن.', error: true);
      return;
    }
    final uri = Uri.tryParse(link);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _openUploadSheet() async {
    final titleCtrl = TextEditingController();
    String subj = (_user['subject'] as String? ?? '').isNotEmpty
        ? _user['subject'] as String
        : (_effectiveSubjects.isNotEmpty
            ? _effectiveSubjects.first
            : 'الرياضيات');
    PlatformFile? picked;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: EdgeInsets.fromLTRB(
            20,
            20,
            20,
            MediaQuery.of(ctx).viewInsets.bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SectionHeader(
                title: 'رفع ومشاركة ملف',
                subtitle: 'يُحفظ الملف في قناة التخزين ويظهر للجميع',
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: subj,
                items: _effectiveSubjects
                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                    .toList(),
                onChanged: (v) => setModalState(() => subj = v ?? subj),
                decoration: const InputDecoration(labelText: 'المادة'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'عنوان الملف'),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final file = await FilePicker.pickFile();
                  if (file != null) {
                    setModalState(() => picked = file);
                  }
                },
                icon: const Icon(Icons.attach_file_rounded),
                label: Text(picked?.name ?? 'اختر ملفاً من جهازك'),
              ),
              const SizedBox(height: 16),
              PrimaryButton(
                label: 'رفع وحفظ الملف',
                icon: Icons.upload_file_rounded,
                onPressed: () async {
                  if (picked == null || titleCtrl.text.trim().isEmpty) {
                    _snack('أدخل عنوان الملف واختر ملفاً أولاً.', error: true);
                    return;
                  }
                  try {
                    // v3.1: bytes go to the bot's private channel, the
                    // metadata lands in Firestore `classFiles` — the
                    // live stream refreshes the library by itself.
                    await _data.uploadViaBot(
                      title: titleCtrl.text.trim(),
                      subject: subj,
                      file: picked!,
                    );
                    if (ctx.mounted) Navigator.pop(ctx);
                    _success('تم رفع الملف بنجاح!');
                  } catch (e) {
                    _handleWriteError(e);
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final role = _user['role'] as String? ?? 'student';
    final scheme = Theme.of(context).colorScheme;
    final userName = _user['realName']?.toString().isNotEmpty == true
        ? _user['realName'].toString()
        : '3AM3';

    final tabs = role == 'student'
        ? const [
            (Icons.dashboard_rounded, 'الرئيسية'),
            (Icons.grade_rounded, 'النقاط'),
            (Icons.folder_rounded, 'الملفات'),
            (Icons.chat_rounded, 'الأساتذة'),
          ]
        : role == 'teacher'
            ? const [
                (Icons.menu_book_rounded, 'مادتي'),
                (Icons.folder_rounded, 'الملفات'),
                (Icons.campaign_rounded, 'الإعلانات'),
              ]
            : const [
                (Icons.bar_chart_rounded, 'الإحصائيات'),
                (Icons.group_rounded, 'المستخدمون'),
                (Icons.hub_rounded, 'القنوات'),
                (Icons.pending_actions_rounded, 'طلبات التسجيل'),
                (Icons.menu_book_rounded, 'المواد'),
                (Icons.notifications_rounded, 'الإشعارات'),
              ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: scheme.primary,
                borderRadius:
                    BorderRadius.circular(AppTokens.radiusField),
              ),
              child: Text(
                '3M',
                style: AppTheme.monoMetric(scheme.onPrimary).copyWith(
                  fontSize: 15,
                ),
                textDirection: TextDirection.ltr,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Text(
                        '3AM3',
                        style: AppTheme.monoMetric(scheme.primary).copyWith(
                          fontSize: 16,
                        ),
                        textDirection: TextDirection.ltr,
                      ),
                      const SizedBox(width: 8),
                      RolePill(role: role),
                    ],
                  ),
                  Text(
                    userName,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          _chatIconButton(),
          if (role == 'admin') _notificationsIconButton(),
          IconButton(
            onPressed: _loadAll,
            icon: const Icon(Icons.refresh_rounded),
            tooltip: 'تحديث',
          ),
          IconButton(
            onPressed: _openProfile,
            icon: const Icon(Icons.person_rounded),
            tooltip: 'الملف الشخصي',
          ),
          IconButton(
            onPressed: _handleLogout,
            icon: Icon(Icons.logout_rounded, color: scheme.error),
            tooltip: 'تسجيل الخروج',
          ),
        ],
      ),
      floatingActionButton: role != 'admin'
          ? FloatingActionButton.extended(
              onPressed: _openUploadSheet,
              icon: const Icon(Icons.upload_file_rounded, color: Colors.white),
              label: const Text(
                'رفع ملف',
                style: TextStyle(color: Colors.white),
              ),
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: _SegmentedTabs(
              tabs: tabs,
              selectedIndex: _tabIndex.clamp(0, tabs.length - 1),
              onSelected: (i) => setState(() => _tabIndex = i),
            ),
          ),
          if (_backendDegraded) _backendDegradedBanner(),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : AnimatedSwitcher(
                    duration: AppTokens.surfaceEnter,
                    child: RefreshIndicator(
                      onRefresh: _loadAll,
                      child: _buildRoleBody(role),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildRoleBody(String role) {
    if (role == 'student') {
      if (_tabIndex == 1) return _buildGradesList();
      if (_tabIndex == 2) return _buildFilesHub();
      if (_tabIndex == 3) return _buildTeachersList();
      return _buildStudentOverview();
    } else if (role == 'teacher') {
      if (_tabIndex == 1) return _buildFilesHub();
      if (_tabIndex == 2) return _buildTeacherAnnouncements();
      return _buildTeacherWorkspace();
    } else {
      if (_tabIndex == 1) return _buildAdminUsers();
      if (_tabIndex == 2) return _buildAdminChannels();
      if (_tabIndex == 3) return _buildPendingRegistrations();
      if (_tabIndex == 4) return AdminSubjectsView(data: _data);
      if (_tabIndex == 5) {
        return AdminNotificationsScreen(
          notificationsService: _notifications,
        );
      }
      return _buildAdminOverview();
    }
  }

  /// AppBar file-notifications icon with the live unread badge
  /// (v3.1, admin only). Tapping opens the notifications tab.
  Widget _notificationsIconButton() {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        IconButton(
          onPressed: () => setState(() => _tabIndex = 5),
          icon: const Icon(Icons.notifications_rounded),
          tooltip: 'إشعارات الملفات',
        ),
        Positioned(
          right: 2,
          top: 4,
          child: AdminNotificationsBadge(
            notificationsService: _notifications,
          ),
        ),
      ],
    );
  }

  /// AppBar chat icon with the live unread badge (Stage 2b).
  Widget _chatIconButton() {
    return StreamBuilder<int>(
      stream: _data.unreadCount(),
      builder: (context, snapshot) {
        final unread = snapshot.data ?? 0;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            IconButton(
              onPressed: _openChatList,
              icon: const Icon(Icons.chat_rounded),
              tooltip: 'محادثاتي',
            ),
            if (unread > 0)
              Positioned(
                right: 2,
                top: 4,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primary,
                    borderRadius:
                        BorderRadius.circular(AppTokens.radiusChip),
                  ),
                  child: Text(
                    unread > 99 ? '99+' : '$unread',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onPrimary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _openChatList() async {
    final uid = await _resolveChatUid();
    if (uid == null) {
      _snack('تعذّر فتح المحادثات — تحقق من اتصالك وحاول مجدداً.',
          error: true);
      return;
    }
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatListScreen(
          data: _data,
          currentUid: uid,
          api: widget.api,
        ),
      ),
    );
  }

  /// Crimson welcome card (student overview / teacher workspace).
  Widget _welcomeCard({
    required String eyebrow,
    required String title,
    required String subtitle,
    required List<Widget> actions,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return Entrance(
      index: 0,
      child: Container(
        decoration: BoxDecoration(
          color: scheme.primary,
          borderRadius: BorderRadius.circular(AppTokens.radiusCard),
          boxShadow: AppTokens.cardShadow(scheme),
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              eyebrow,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: scheme.onPrimary.withValues(alpha: 0.8),
                  ),
            ),
            const SizedBox(height: 4),
            Text(
              title,
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    color: scheme.onPrimary,
                  ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onPrimary.withValues(alpha: 0.85),
                  ),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: actions,
            ),
          ],
        ),
      ),
    );
  }

  Widget _welcomeAction({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return FilledButton.tonalIcon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: Colors.white.withValues(alpha: 0.18),
        foregroundColor: Colors.white,
        minimumSize: const Size(44, 46),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTokens.radiusField),
        ),
      ),
      icon: Icon(icon, size: 18),
      label: Text(label),
    );
  }

  Widget _channelCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onOpen,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return ClassroomCard(
      onTap: onOpen,
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: scheme.secondary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTokens.radiusField),
            ),
            child: Icon(icon, color: scheme.secondary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.titleMedium),
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          Icon(Icons.open_in_new_rounded, color: scheme.onSurfaceVariant),
        ],
      ),
    );
  }

  // --- Student Views ---
  Widget _buildStudentOverview() {
    return ListView(
      key: const ValueKey('stu_overview'),
      padding: const EdgeInsets.all(16),
      children: [
        _welcomeCard(
          eyebrow: 'الفصل الدراسي الثاني',
          title: 'أهلاً بك، ${_user['realName'] ?? ''}',
          subtitle: 'لديك ${_announcements.length} إعلانات جديدة.',
          actions: [
            _welcomeAction(
              icon: Icons.campaign_rounded,
              label: 'القناة العامة للقسم',
              onPressed: () => _openChannel('public_class'),
            ),
            _welcomeAction(
              icon: Icons.forum_rounded,
              label: 'قناة الأساتذة والتلاميذ',
              onPressed: () => _openChannel('combined'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        const SectionHeader(
          title: 'قنوات القسم على تلغرام',
          subtitle: 'تابع القنوات من داخل التطبيق',
        ),
        const SizedBox(height: 10),
        _channelCard(
          icon: Icons.campaign_rounded,
          title: 'القناة العامة للقسم',
          subtitle: 'إعلانات الإدارة والتنبيهات اليومية',
          onOpen: () => _openChannel('public_class'),
        ),
        const SizedBox(height: 10),
        _channelCard(
          icon: Icons.forum_rounded,
          title: 'قناة الأساتذة والتلاميذ',
          subtitle: 'نقاشات الدروس والأسئلة السريعة',
          onOpen: () => _openChannel('combined'),
        ),
        const SizedBox(height: 20),
        const SectionHeader(
          title: 'آخر الإعلانات',
          subtitle: 'كل جديد القسم يصلك هنا',
        ),
        const SizedBox(height: 10),
        if (_announcements.isEmpty)
          const EmptyState(
            icon: Icons.campaign_outlined,
            title: 'لا توجد إعلانات حالياً.',
          ),
        ..._announcements.asMap().entries.map((entry) {
          final a = entry.value;
          return Entrance(
            index: entry.key + 1,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ClassroomCard(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .primary
                          .withValues(alpha: 0.12),
                      borderRadius:
                          BorderRadius.circular(AppTokens.radiusField),
                    ),
                    child: Icon(
                      Icons.campaign_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                  title: Text(
                    a['title']?.toString() ?? '',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle:
                      Text('${a['body'] ?? ''}\n— ${a['authorName'] ?? ''}'),
                  isThreeLine: true,
                ),
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildGradesList() {
    if (_grades.isEmpty) {
      return ListView(
        key: const ValueKey('stu_grades_empty'),
        padding: const EdgeInsets.all(24),
        children: const [
          EmptyState(
            icon: Icons.grade_outlined,
            title: 'لم يتم رفع أي نقاط لك بعد.',
          ),
        ],
      );
    }
    // Scores are always /20 in v3.1 (no max_score in Firestore).
    double sum = 0;
    for (final g in _grades) {
      sum += (g['score'] as num).toDouble();
    }
    final average = sum / _grades.length;
    final avgText = average % 1 == 0
        ? average.toInt().toString()
        : average.toStringAsFixed(1);
    return ListView.builder(
      key: const ValueKey('stu_grades'),
      padding: const EdgeInsets.all(16),
      itemCount: _grades.length + 1,
      itemBuilder: (ctx, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'نقاطي في المواد',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                RichText(
                  text: TextSpan(
                    style: Theme.of(context).textTheme.bodyMedium,
                    children: [
                      const TextSpan(text: 'المعدل: '),
                      TextSpan(
                        text: '$avgText/20',
                        style: AppTheme.monoMetric(
                          Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ],
                  ),
                  textDirection: TextDirection.rtl,
                ),
              ],
            ),
          );
        }
        final g = _grades[i - 1] as Map<String, dynamic>;
        final score = (g['score'] as num).toDouble();
        const maxScore = 20.0;
        final ratio = (score / maxScore).clamp(0.0, 1.0);
        final color = AppTokens.scoreColor(
          ratio,
          Theme.of(context).brightness,
        );
        return Entrance(
          index: i,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: ClassroomCard(
              child: Row(
                children: [
                  ScoreRing(score: score, maxScore: maxScore),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              g['subject'].toString(),
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(
                                  AppTokens.radiusChip,
                                ),
                              ),
                              child: Text(
                                '$score / $maxScore',
                                style: AppTheme.monoSmall(color),
                                textDirection: TextDirection.ltr,
                              ),
                            ),
                          ],
                        ),
                        Text(
                          g['examTitle'].toString(),
                          style: TextStyle(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: LinearProgressIndicator(
                            value: ratio.clamp(0.0, 1.0),
                            color: color,
                            minHeight: 7,
                          ),
                        ),
                        if (g['correctionBotFileId'] != null) ...[
                          const SizedBox(height: 12),
                          MiniButton(
                            label: 'فتح التصحيح',
                            icon: Icons.picture_as_pdf_rounded,
                            onPressed: () => _openFileViewer({
                              'id': 'corr_${g['id']}',
                              'title':
                                  'تصحيح: ${g['examTitle'] ?? ''}',
                              'subject': g['subject'] ?? '',
                              'uploaderName': g['teacherName'] ?? '',
                              'source': 'bot',
                              'botFileId': g['correctionBotFileId'],
                              'fileName':
                                  (g['correctionFileName'] as String?)
                                      ?? 'correction.pdf',
                            }),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  IconData _fileIcon(String fileName) {
    final ext = fileName.split('.').last.toLowerCase();
    return switch (ext) {
      'pdf' => Icons.picture_as_pdf_rounded,
      'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' =>
        Icons.image_rounded,
      _ => Icons.insert_drive_file_rounded,
    };
  }

  void _openFileViewer(Map<String, dynamic> file) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FileViewerScreen(
          file: file,
          api: widget.api,
          notificationsService: _notifications,
        ),
      ),
    );
  }

  Widget _buildFilesHub() {
    final filters = ['الكل', ..._effectiveSubjects];
    final all = _classFiles;
    final items = _selectedSubject == 'الكل'
        ? all
        : all.where((f) => f['subject'] == _selectedSubject).toList();
    return ListView(
      key: const ValueKey('files_hub'),
      padding: const EdgeInsets.all(16),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters
                .map(
                  (s) => Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: PillChip(
                      label: s,
                      selected: _selectedSubject == s,
                      onSelected: (_) => setState(() => _selectedSubject = s),
                    ),
                  ),
                )
                .toList(),
          ),
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          const EmptyState(
            icon: Icons.folder_outlined,
            title: 'لا توجد ملفات لهذه المادة حالياً.',
          ),
        ...items.asMap().entries.map((entry) {
          final f = entry.value;
          return Entrance(
            index: entry.key,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: ClassroomCard(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onTap: () => _openFileViewer(f),
                child: Row(
                  children: [
                    Container(
                      width: 46,
                      height: 46,
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .secondary
                            .withValues(alpha: 0.12),
                        borderRadius:
                            BorderRadius.circular(AppTokens.radiusField),
                      ),
                      child: Icon(
                        _fileIcon((f['fileName'] as String?) ?? ''),
                        color: Theme.of(context).colorScheme.secondary,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            f['title'].toString(),
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '${f['subject']} • ${f['uploaderName'] ?? ''}',
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              MiniButton(
                                label: 'فتح',
                                icon: Icons.visibility_rounded,
                                onPressed: () => _openFileViewer(f),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildTeachersList() {
    if (_teachers.isEmpty) {
      return ListView(
        padding: const EdgeInsets.all(24),
        children: const [
          EmptyState(
            icon: Icons.school_outlined,
            title: 'لا يوجد أساتذة مسجلون حالياً.',
          ),
        ],
      );
    }
    return ListView.builder(
      key: const ValueKey('teachers_list'),
      padding: const EdgeInsets.all(16),
      itemCount: _teachers.length,
      itemBuilder: (ctx, i) {
        final t = _teachers[i] as Map<String, dynamic>;
        return Entrance(
          index: i,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: ClassroomCard(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: AvatarBubble(
                  name: t['name']?.toString() ?? '',
                ),
                title: Text(
                  t['name']?.toString() ?? '',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text('مادة: ${t['subject'] ?? '-'}'),
                trailing: MiniButton(
                  label: 'محادثة',
                  icon: Icons.chat_bubble_outline_rounded,
                  onPressed: () => _openTeacherChat(t),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// v3.1: opens the in-app chat with a teacher. Prefers the
  /// teacher's Firebase uid (from the `teachers` directory); falls
  /// back to the Telegram-id identities lookup. When the teacher
  /// never activated in-app chat, shows the not-activated message.
  Future<void> _openTeacherChat(Map<String, dynamic> teacher) async {
    final name = (teacher['name'] as String?) ?? '';
    final firebaseUid = teacher['firebaseUid'] as String?;
    try {
      final String chatId;
      if (firebaseUid != null && firebaseUid.isNotEmpty) {
        chatId = await _data.getOrCreateChatWithUid(
          teacherUid: firebaseUid,
          teacherName: name,
        );
      } else {
        final telegramId = teacher['telegramId'];
        final id = telegramId is int
            ? telegramId
            : int.tryParse(telegramId?.toString() ?? '');
        if (id == null) {
          _snack('الأستاذ لم يفعّل المحادثة داخل التطبيق بعد.',
              error: true);
          return;
        }
        chatId = await _data.getOrCreateChatWithTeacher(
          teacherTelegramId: id,
          teacherName: name,
        );
      }
      final uid = await _resolveChatUid();
      if (uid == null || !mounted) return;
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => ChatScreen(
            data: _data,
            chatId: chatId,
            otherName: name,
            currentUid: uid,
            api: widget.api,
          ),
        ),
      );
    } on TeacherChatNotActivated catch (e) {
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('مراسلة $name'),
          content: Text(e.message),
          actions: [
            PrimaryButton(
              label: 'حسناً',
              onPressed: () => Navigator.pop(ctx),
            ),
          ],
        ),
      );
    } catch (e) {
      _handleWriteError(e);
    }
  }

  // --- Teacher Views ---
  Widget _buildTeacherWorkspace() {
    final examCtrl = TextEditingController();
    final scoreCtrl = TextEditingController();
    String? selectedStudentUid =
        _students.isNotEmpty ? _students.first['id'] as String? : null;
    PlatformFile? corrFile;
    // Sync-pending: true while the correction upload + backend grade
    // write are in flight; the button shows its spinner and the
    // form stays untouched until the backend answers 2xx.
    bool saving = false;

    return StatefulBuilder(
      builder: (ctx, setLocal) => ListView(
        key: const ValueKey('teacher_ws'),
        padding: const EdgeInsets.all(16),
        children: [
          _welcomeCard(
            eyebrow: 'مادة: ${_user['subject'] ?? 'غير محددة'}',
            title: 'مرحباً ${_user['realName'] ?? ''}',
            subtitle: 'ارفع النقاط والملفات وتابع تلاميذك من هنا.',
            actions: [
              _welcomeAction(
                icon: Icons.lock_rounded,
                label: 'قناة الأساتذة الخاصة',
                onPressed: () => _openChannel('teachers_only'),
              ),
              _welcomeAction(
                icon: Icons.forum_rounded,
                label: 'القناة المشتركة',
                onPressed: () => _openChannel('combined'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const SectionHeader(title: 'قنوات القسم على تلغرام'),
          const SizedBox(height: 10),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.6,
            children: [
              _channelTile(
                icon: Icons.lock_rounded,
                title: 'قناة الأساتذة',
                subtitle: 'الخاصة بالتنسيق',
                onOpen: () => _openChannel('teachers_only'),
              ),
              _channelTile(
                icon: Icons.forum_rounded,
                title: 'القناة المشتركة',
                subtitle: 'مع تلاميذ 3AM3',
                onOpen: () => _openChannel('combined'),
              ),
            ],
          ),
          const SizedBox(height: 20),
          Entrance(
            index: 1,
            child: ClassroomCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionHeader(
                    title: 'رفع نقطة لتلميذ',
                    subtitle: 'مادة: ${_user['subject'] ?? 'غير محددة'}',
                  ),
                  const SizedBox(height: 12),
                  if (_students.isEmpty)
                    const Text('لا يوجد تلاميذ مسجلون في قاعدة البيانات بعد.')
                  else ...[
                    DropdownButtonFormField<String>(
                      initialValue: selectedStudentUid,
                      items: _students
                          .map(
                            (s) => DropdownMenuItem<String>(
                              value: s['id'] as String,
                              child: Text(
                                s['realName']?.toString().isNotEmpty == true
                                    ? s['realName'].toString()
                                    : '${s['id']}',
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setLocal(() => selectedStudentUid = v),
                      decoration: const InputDecoration(labelText: 'التلميذ'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: examCtrl,
                      decoration: const InputDecoration(
                        labelText: 'عنوان الفرض / الاختبار',
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: scoreCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'النقطة /20',
                      ),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final file = await FilePicker.pickFile();
                        if (file != null) setLocal(() => corrFile = file);
                      },
                      icon: const Icon(Icons.picture_as_pdf_rounded),
                      label: Text(
                        corrFile?.name ?? 'إرفاق التصحيح النموذجي (اختياري)',
                      ),
                    ),
                    const SizedBox(height: 12),
                    SecondaryButton(
                      label: 'حفظ النقطة',
                      icon: Icons.save_rounded,
                      isLoading: saving,
                      onPressed: saving
                          ? null
                          : () async {
                        final score = double.tryParse(
                          scoreCtrl.text.replaceAll(',', '.'),
                        );
                        if (selectedStudentUid == null ||
                            examCtrl.text.trim().isEmpty ||
                            score == null) {
                          _snack('أكمل بيانات النقطة بشكل صحيح.', error: true);
                          return;
                        }
                        setLocal(() => saving = true);
                        try {
                          // v3.1: the correction file (if any) is
                          // uploaded to the file pipe first; only its
                          // bot file id is stored on the grade.
                          int? corrBotId;
                          String? corrName;
                          if (corrFile != null) {
                            final docId = await _data.uploadViaBot(
                              title:
                                  'تصحيح: ${examCtrl.text.trim()}',
                              subject: (_user['subject'] as String?) ?? '',
                              file: corrFile!,
                            );
                            if (docId != null) {
                              corrBotId =
                                  await _data.classFileBotFileId(docId);
                            }
                            corrName = corrFile!.name;
                          }
                          final student = _students.firstWhere(
                            (s) => s['id'] == selectedStudentUid,
                            orElse: () => <String, dynamic>{},
                          );
                          await _gradesSvc.addGrade(
                            studentUid: selectedStudentUid!,
                            studentName:
                                (student['realName'] as String?) ?? '',
                            subject: (_user['subject'] as String?) ?? '',
                            stream: (student['stream'] as String?) ?? '',
                            examTitle: examCtrl.text.trim(),
                            score: score,
                            correctionBotFileId: corrBotId,
                            correctionFileName: corrName,
                          );
                          _success('تم حفظ النقطة بنجاح!');
                        } catch (e) {
                          _handleWriteError(e);
                        } finally {
                          setLocal(() => saving = false);
                        }
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _channelTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onOpen,
  }) {
    final scheme = Theme.of(context).colorScheme;
    return ClassroomCard(
      onTap: onOpen,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: scheme.secondary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppTokens.radiusField),
            ),
            child: Icon(icon, color: scheme.secondary),
          ),
          const SizedBox(height: 8),
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium,
            textAlign: TextAlign.center,
          ),
          Text(
            subtitle,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildTeacherAnnouncements() {
    final titleCtrl = TextEditingController();
    final bodyCtrl = TextEditingController();
    String mode = 'all';
    // Sync-pending: true while the backend publish is in flight.
    bool publishing = false;

    return StatefulBuilder(
      builder: (ctx, setLocal) => ListView(
        key: const ValueKey('teacher_ann'),
        padding: const EdgeInsets.all(16),
        children: [
          Entrance(
            index: 0,
            child: ClassroomCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionHeader(title: 'نشر إعلان'),
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'all',
                        label: Text('جميع التلاميذ'),
                      ),
                      ButtonSegment(
                        value: 'stream',
                        label: Text('شعبتي فقط'),
                      ),
                    ],
                    selected: {mode},
                    onSelectionChanged: (s) => setLocal(() => mode = s.first),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: titleCtrl,
                    decoration: const InputDecoration(
                      labelText: 'عنوان الإعلان',
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: bodyCtrl,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'نص الإعلان',
                    ),
                  ),
                  const SizedBox(height: 14),
                  PrimaryButton(
                    label: 'نشر الإعلان الآن',
                    icon: Icons.campaign_rounded,
                    isLoading: publishing,
                    onPressed: publishing
                        ? null
                        : () async {
                      if (titleCtrl.text.trim().isEmpty ||
                          bodyCtrl.text.trim().isEmpty) {
                        return;
                      }
                      setLocal(() => publishing = true);
                      try {
                        // v3.1: announcements live in Firestore;
                        // per-student targeting is gone — 'all' or
                        // the teacher's own stream.
                        await _announcementsSvc.postAnnouncement(
                          title: titleCtrl.text.trim(),
                          body: bodyCtrl.text.trim(),
                          target: mode == 'all'
                              ? 'all'
                              : ((_user['stream'] as String?) ?? 'all'),
                          stream: mode == 'all'
                              ? null
                              : (_user['stream'] as String?),
                        );
                        _success('تم نشر الإعلان بنجاح!');
                      } catch (e) {
                        _handleWriteError(e);
                      } finally {
                        setLocal(() => publishing = false);
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // --- Admin Views ---
  Widget _buildAdminOverview() {
    return ListView(
      key: const ValueKey('admin_overview'),
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'ملخص نشاط القسم',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 12),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.15,
          children: [
            _kpiCard(
              'التلاميذ',
              '${_adminStats['students'] ?? 0}',
              Icons.school_rounded,
              Theme.of(context).colorScheme.primary,
            ),
            _kpiCard(
              'الأساتذة',
              '${_adminStats['teachers'] ?? 0}',
              Icons.menu_book_rounded,
              Theme.of(context).colorScheme.secondary,
            ),
            _kpiCard(
              'الملفات',
              '${_adminStats['files'] ?? 0}',
              Icons.folder_open_rounded,
              Theme.of(context).colorScheme.tertiary,
            ),
            _kpiCard(
              'النقاط المرفوعة',
              '${_adminStats['grades'] ?? 0}',
              Icons.grade_rounded,
              Theme.of(context).colorScheme.error,
            ),
          ],
        ),
        const SizedBox(height: 12),
        ClassroomCard(
          onTap: () => setState(() => _tabIndex = 3),
          child: Row(
            children: [
              Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .secondary
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppTokens.radiusField),
                ),
                child: Icon(
                  Icons.pending_actions_rounded,
                  color: Theme.of(context).colorScheme.secondary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'طلبات بانتظار القبول',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'اضغط لعرض طلبات التسجيل',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(context)
                      .colorScheme
                      .secondary
                      .withValues(alpha: 0.12),
                  borderRadius:
                      BorderRadius.circular(AppTokens.radiusChip),
                ),
                child: Text(
                  '${_adminStats['pending'] ?? 0}',
                  style: AppTheme.monoMetric(
                    Theme.of(context).colorScheme.secondary,
                  ),
                  textDirection: TextDirection.ltr,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _kpiCard(String label, String value, IconData icon, Color color) {
    return Entrance(
      index: 0,
      child: ClassroomCard(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppTokens.radiusField),
              ),
              child: Icon(icon, size: 26, color: color),
            ),
            const SizedBox(height: 10),
            Text(
              value,
              style: AppTheme.monoMetric(color).copyWith(fontSize: 20),
              textDirection: TextDirection.ltr,
            ),
            Text(
              label,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAdminUsers() {
    if (_adminUsers.isEmpty) {
      return ListView(
        key: const ValueKey('admin_users_empty'),
        padding: const EdgeInsets.all(24),
        children: const [
          EmptyState(
            icon: Icons.group_outlined,
            title: 'لا يوجد مستخدمون بعد.',
          ),
        ],
      );
    }
    return ListView.builder(
      key: const ValueKey('admin_users'),
      padding: const EdgeInsets.all(16),
      itemCount: _adminUsers.length,
      itemBuilder: (ctx, i) {
        final u = _adminUsers[i] as Map<String, dynamic>;
        final uid = (u['id'] as String?) ?? (u['uid'] as String?) ?? '';
        final isBanned = u['status'] == 'banned';
        final isTeacher = u['role'] == 'teacher';
        final scheme = Theme.of(context).colorScheme;
        final displayName =
            (u['realName'] as String?)?.isNotEmpty == true
                ? u['realName'] as String
                : ((u['email'] as String?) ?? uid);
        return Entrance(
          index: i,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: ClassroomCard(
              padding:
                  const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              child: ListTile(
                contentPadding: EdgeInsets.zero,
                leading: AvatarBubble(name: displayName),
                title: Text(
                  displayName,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '${u['role']} • ${u['subject'] ?? ''} • ${u['email'] ?? ''}',
                ),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    if (u['role'] != 'admin')
                      IconButton(
                        icon: Icon(
                          isTeacher
                              ? Icons.school_outlined
                              : Icons.workspace_premium_rounded,
                          color: scheme.primary,
                        ),
                        tooltip: isTeacher
                            ? 'تحويل إلى تلميذ'
                            : 'تحويل إلى أستاذ',
                        onPressed: () async {
                          try {
                            await _data.setUserRole(
                              uid,
                              isTeacher ? 'student' : 'teacher',
                              isTeacher
                                  ? ''
                                  : (_effectiveSubjects.isNotEmpty
                                      ? _effectiveSubjects.first
                                      : ''),
                            );
                            _success('تم تحديث دور المستخدم.');
                          } catch (e) {
                            _handleWriteError(e);
                          }
                        },
                      ),
                    if (u['role'] != 'admin')
                      IconButton(
                        icon: Icon(
                          isBanned
                              ? Icons.check_circle_rounded
                              : Icons.block_rounded,
                          color: isBanned
                              ? AppTokens.success
                              : scheme.error,
                        ),
                        tooltip: isBanned ? 'رفع الحظر' : 'حظر',
                        onPressed: () async {
                          try {
                            await _data.setUserStatus(
                              uid,
                              isBanned ? 'ok' : 'banned',
                            );
                            _success(
                              isBanned
                                  ? 'تم رفع الحظر.'
                                  : 'تم حظر المستخدم.',
                            );
                          } catch (e) {
                            _handleWriteError(e);
                          }
                        },
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Stage 2b admin tab: users waiting for approval (Firestore
  /// `users` where status == 'pending'), with approve (role / stream
  /// / subject) and reject.
  Widget _buildPendingRegistrations() {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _data.pendingRegistrations(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ListView(
            padding: const EdgeInsets.all(24),
            children: [
              EmptyState(
                icon: Icons.error_outline_rounded,
                title: 'تعذّر تحميل طلبات التسجيل.',
                subtitle: snapshot.error.toString(),
              ),
            ],
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final pending = snapshot.data ?? [];
        if (pending.isEmpty) {
          return ListView(
            key: const ValueKey('admin_pending_empty'),
            padding: const EdgeInsets.all(24),
            children: const [
              EmptyState(
                icon: Icons.pending_actions_outlined,
                title: 'لا توجد طلبات تسجيل بانتظار القبول.',
              ),
            ],
          );
        }
        return ListView.builder(
          key: const ValueKey('admin_pending'),
          padding: const EdgeInsets.all(16),
          itemCount: pending.length,
          itemBuilder: (ctx, i) {
            final u = pending[i];
            final uid = (u['uid'] as String?) ?? (u['id'] as String?) ?? '';
            final name = (u['realName'] as String?)?.isNotEmpty == true
                ? u['realName'] as String
                : (u['email'] as String?) ?? uid;
            final scheme = Theme.of(context).colorScheme;
            return Entrance(
              index: i,
              child: Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: ClassroomCard(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: AvatarBubble(name: name),
                    title: Text(
                      name,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '${u['email'] ?? ''} • شعبة: ${u['stream'] ?? '-'}'
                      ' • دور: ${u['role'] ?? 'student'}',
                    ),
                    trailing: Wrap(
                      spacing: 4,
                      children: [
                        IconButton(
                          icon: const Icon(
                            Icons.check_circle_rounded,
                            color: AppTokens.success,
                          ),
                          tooltip: 'قبول',
                          onPressed: () => _showApproveDialog(u, uid),
                        ),
                        IconButton(
                          icon: Icon(
                            Icons.cancel_rounded,
                            color: scheme.error,
                          ),
                          tooltip: 'رفض',
                          onPressed: () async {
                            try {
                              await _data.rejectUser(uid);
                              _success('تم رفض طلب التسجيل.');
                            } catch (e) {
                              _handleWriteError(e);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _showApproveDialog(
    Map<String, dynamic> user,
    String uid,
  ) async {
    String role = (user['role'] as String?) ?? 'student';
    final streamCtrl = TextEditingController(
      text: (user['stream'] as String?) ?? '',
    );
    final subjectCtrl = TextEditingController(
      text: (user['subject'] as String?) ?? '',
    );
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: Text('قبول ${user['realName'] ?? user['email'] ?? ''}'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: role,
                items: const [
                  DropdownMenuItem(
                    value: 'student',
                    child: Text('تلميذ'),
                  ),
                  DropdownMenuItem(
                    value: 'teacher',
                    child: Text('أستاذ'),
                  ),
                ],
                onChanged: (v) =>
                    setDialogState(() => role = v ?? role),
                decoration: const InputDecoration(labelText: 'الدور'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: streamCtrl,
                decoration: const InputDecoration(labelText: 'الشعبة'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: subjectCtrl,
                decoration: const InputDecoration(
                  labelText: 'المادة (للأستاذ)',
                ),
              ),
            ],
          ),
          actions: [
            PrimaryButton(
              label: 'تأكيد القبول',
              onPressed: () async {
                try {
                  await _data.approveUser(
                    uid,
                    role: role,
                    stream: streamCtrl.text.trim(),
                    subject: subjectCtrl.text.trim(),
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  _success('تم قبول المستخدم.');
                } catch (e) {
                  _handleWriteError(e);
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  /// v3.1 admin tab: channel links from Firestore `config/channels`
  /// (admin-managed). One form, one save — no bot-side chat ids.
  Widget _buildAdminChannels() {
    final publicTitleCtrl = TextEditingController(
      text: (_channels['publicTitle'] as String?) ?? 'القناة العامة للقسم',
    );
    final publicInviteCtrl = TextEditingController(
      text: (_channels['publicInvite'] as String?) ?? '',
    );
    final teachersTitleCtrl = TextEditingController(
      text: (_channels['teachersTitle'] as String?) ?? 'قناة الأساتذة',
    );
    final teachersInviteCtrl = TextEditingController(
      text: (_channels['teachersInvite'] as String?) ?? '',
    );
    return ListView(
      key: const ValueKey('admin_channels'),
      padding: const EdgeInsets.all(16),
      children: [
        Entrance(
          index: 0,
          child: ClassroomCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SectionHeader(
                  title: 'قنوات القسم',
                  subtitle: 'روابط القنوات تظهر لكل المستخدمين',
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: publicTitleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'عنوان القناة العامة',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: publicInviteCtrl,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'رابط دعوة القناة العامة',
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: teachersTitleCtrl,
                  decoration: const InputDecoration(
                    labelText: 'عنوان قناة الأساتذة',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: teachersInviteCtrl,
                  textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(
                    labelText: 'رابط دعوة قناة الأساتذة',
                  ),
                ),
                const SizedBox(height: 12),
                SecondaryButton(
                  label: 'حفظ القنوات',
                  icon: Icons.save_rounded,
                  onPressed: () async {
                    try {
                      await _channelsSvc.saveChannels(
                        publicTitle: publicTitleCtrl.text,
                        publicInvite: publicInviteCtrl.text,
                        teachersTitle: teachersTitleCtrl.text,
                        teachersInvite: teachersInviteCtrl.text,
                      );
                      _success('تم حفظ إعدادات القنوات!');
                    } catch (e) {
                      _handleWriteError(e);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// Segmented tab switcher below the header: role tabs in one container,
/// selected tab filled crimson, 120ms state change.
class _SegmentedTabs extends StatelessWidget {
  final List<(IconData, String)> tabs;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  const _SegmentedTabs({
    required this.tabs,
    required this.selectedIndex,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainer,
        borderRadius: BorderRadius.circular(AppTokens.radiusCard),
        border: Border.all(color: scheme.outlineVariant, width: 1),
      ),
      child: Row(
        children: tabs.asMap().entries.map((entry) {
          final i = entry.key;
          final (icon, label) = entry.value;
          final selected = i == selectedIndex;
          return Expanded(
            child: GestureDetector(
              onTap: () => onSelected(i),
              child: AnimatedContainer(
                duration: AppTokens.stateChange,
                padding:
                    const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                decoration: BoxDecoration(
                  color: selected ? scheme.primary : Colors.transparent,
                  borderRadius:
                      BorderRadius.circular(AppTokens.radiusField),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      icon,
                      size: 18,
                      color: selected
                          ? scheme.onPrimary
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        label,
                        style: Theme.of(context)
                            .textTheme
                            .labelMedium
                            ?.copyWith(
                              color: selected
                                  ? scheme.onPrimary
                                  : scheme.onSurfaceVariant,
                            ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}
