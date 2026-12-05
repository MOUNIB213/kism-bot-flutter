// 3AM3 — home shell + all role dashboards (v3.0, «3AM3 Classroom»).
// Logic and API calls unchanged from v2.0: same _loadAll flow,
// same role-based tabs, same dialogs/sheets and Arabic messages.
// Only the visuals changed: crimson «3M» header + role pill, segmented
// tabs below the header (no bottom NavigationBar), white radius-12
// cards, ScoreRing grades, pill filters, teal «إرسال للخاص» actions.
//
// Stage 2b additions: Telegram identity registration after _loadAll
// (so teachers can be found in `identities/tg_<id>`), in-app chat
// (AppBar icon + unread badge, «محادثة» on the teachers list),
// unified file library (bot files + Firestore `classFiles`) with the
// in-app file viewer, bot uploads (no Firebase Storage), and two extra admin tabs
// (registration requests, subjects).
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_service.dart';
import '../services/firebase_auth_service.dart';
import '../services/firestore_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';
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
  bool _loading = true;
  int _tabIndex = 0;
  Map<String, dynamic> _user = {};
  Map<String, dynamic> _channels = {};
  List<String> _subjects = [];
  List<dynamic> _grades = [];
  List<dynamic> _files = [];
  List<dynamic> _teachers = [];
  List<dynamic> _students = [];
  List<dynamic> _announcements = [];
  Map<String, dynamic> _adminStats = {};
  List<dynamic> _adminUsers = [];
  String _selectedSubject = 'الكل';
  // Stage 2b live data: classFiles (bot uploads) + streams (subject lists).
  List<Map<String, dynamic>> _classFiles = [];
  List<Map<String, dynamic>> _streams = [];
  List<String> _streamSubjects = [];
  StreamSubscription<List<Map<String, dynamic>>>? _classFilesSub;
  StreamSubscription<List<Map<String, dynamic>>>? _streamsSub;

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
    super.dispose();
  }

  /// Subjects for the current user's stream, from Firestore when
  /// available; falls back to the `/api/me` subject list.
  List<String> get _effectiveSubjects =>
      _streamSubjects.isNotEmpty ? _streamSubjects : _subjects;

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

  /// Stage 2b gap fix (Wave 1 left this out because the Telegram
  /// token is opaque): after a successful _loadAll, a Telegram
  /// session registers its identity in `identities/tg_<id>` so
  /// teachers can be found for in-app chat. Fire-and-forget: never
  /// delays or breaks the UI, and never throws.
  void _registerTelegramIdentity() {
    if (_firebase.hasNonAnonymousUser) return;
    final telegramId = _user['telegram_id'];
    final id = telegramId is int
        ? telegramId
        : int.tryParse(telegramId?.toString() ?? '');
    if (id == null) return;
    final realName = (_user['real_name'] as String?)?.trim() ?? '';
    final role = (_user['role'] as String?) ?? 'student';
    unawaited(() async {
      try {
        await _firebase.ensureAnonymousAuth();
        await _firebase.registerIdentity(
          telegramId: id,
          realName: realName,
          role: role,
        );
      } catch (_) {}
    }());
  }

  Future<void> _loadAll() async {
    setState(() => _loading = true);
    try {
      final me = await widget.api.getMe();
      _user = Map<String, dynamic>.from(me['user'] as Map);
      _channels = Map<String, dynamic>.from(me['channels'] as Map);
      _subjects = List<String>.from(me['subjects'] as List);

      final role = _user['role'] as String? ?? 'student';
      if ((_user['real_name'] as String? ?? '').trim().isEmpty) {
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _showMandatoryRealNameDialog(),
        );
      }

      _files = await widget.api.getFiles();
      _announcements = await widget.api.getAnnouncements();

      if (role == 'student') {
        _grades = await widget.api.getGrades();
        _teachers = await widget.api.getTeachers();
      } else if (role == 'teacher') {
        _grades = await widget.api.getGrades();
        _students = await widget.api.getStudents();
      } else if (role == 'admin') {
        _adminStats = await widget.api.getAdminOverview();
        _adminUsers = await widget.api.getAdminUsers();
        _students = await widget.api.getStudents();
      }

      _applyStreamSubjects();
      // Telegram identity registration (Stage 2b gap fix).
      _registerTelegramIdentity();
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
          onLogout: _handleLogout,
          onToggleTheme: widget.onToggleTheme,
          onNameSaved: (name) =>
              setState(() => _user = {..._user, 'real_name': name}),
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
                final res = await widget.api.submitRealName(ctrl.text);
                setState(
                  () => _user = Map<String, dynamic>.from(res['user'] as Map),
                );
                if (ctx.mounted) Navigator.pop(ctx);
                _snack('تم حفظ اسمك الحقيقي بنجاح!');
              } catch (e) {
                _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
              }
            },
          ),
        ],
      ),
    );
  }

  Future<void> _openChannel(String key) async {
    final ch = _channels[key] as Map<String, dynamic>?;
    final link = (ch?['invite_link'] as String? ?? '').trim();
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
                subtitle: 'يُرفع الملف عبر بوت تلغرام ويظهر للجميع',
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
                    // v3.0.1: uploads go to the Telegram bot, not
                    // Firebase Storage; the file is then visible in
                    // the bot list, so refresh it as well.
                    await _data.uploadViaBot(
                      title: titleCtrl.text.trim(),
                      subject: subj,
                      file: picked!,
                    );
                    await _reloadBotFiles();
                    if (ctx.mounted) Navigator.pop(ctx);
                    _snack('تم رفع الملف عبر البوت!');
                  } catch (e) {
                    _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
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
    final userName = _user['real_name']?.toString().isNotEmpty == true
        ? _user['real_name'].toString()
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
      return _buildAdminOverview();
    }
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
          title: 'أهلاً بك، ${_user['real_name'] ?? ''}',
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
                      Text('${a['body'] ?? ''}\n— ${a['author_name'] ?? ''}'),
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
    double sum = 0;
    for (final g in _grades) {
      final score = (g['score'] as num).toDouble();
      final maxScore = (g['max_score'] as num? ?? 20).toDouble();
      sum += score / (maxScore == 0 ? 20 : maxScore) * 20;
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
        final maxScore = (g['max_score'] as num? ?? 20).toDouble();
        final ratio = score / (maxScore == 0 ? 20 : maxScore);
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
                          g['exam_title'].toString(),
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
                        if ((g['correction_file_id'] as String? ?? '')
                            .isNotEmpty) ...[
                          const SizedBox(height: 12),
                          MiniButton(
                            label: 'إرسال التصحيح للخاص',
                            icon: Icons.send_rounded,
                            onPressed: () async {
                              try {
                                await widget.api.sendCorrectionToTelegram(
                                  g['id'] as int,
                                );
                                _snack(
                                  'تم إرسال التصحيح النموذجي إلى حسابك في البوت!',
                                );
                              } catch (e) {
                                _snack(
                                  e.toString().replaceFirst('Exception: ', ''),
                                  error: true,
                                );
                              }
                            },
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

  /// Refreshes the bot file list (used after a bot upload, since
  /// the new file only appears in `GET /api/files`).
  Future<void> _reloadBotFiles() async {
    try {
      final files = await widget.api.getFiles();
      if (mounted) setState(() => _files = files);
    } catch (_) {}
  }

  /// Unified library (Stage 2b): bot files from the backend API +
  /// bot-uploaded files from Firestore `classFiles`, one shape, one
  /// list. A bot file that also has a `classFiles` document (same
  /// `botFileId`) is shown once, from the document.
  List<Map<String, dynamic>> get _unifiedFiles {
    final unified = <Map<String, dynamic>>[];
    final documentedBotIds = _classFiles
        .where((f) => f['source'] == 'bot' && f['botFileId'] != null)
        .map((f) => f['botFileId'])
        .toSet();
    for (final f in _files) {
      if (f is Map<String, dynamic>) {
        if (documentedBotIds.contains(f['id'])) continue;
        unified.add(FirestoreDataService.botFileToUnified(f));
      } else if (f is Map) {
        final asMap = Map<String, dynamic>.from(f);
        if (documentedBotIds.contains(asMap['id'])) continue;
        unified.add(
          FirestoreDataService.botFileToUnified(asMap),
        );
      }
    }
    unified.addAll(_classFiles);
    return unified;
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
        builder: (_) => FileViewerScreen(file: file, api: widget.api),
      ),
    );
  }

  Widget _buildFilesHub() {
    final filters = ['الكل', ..._effectiveSubjects];
    final all = _unifiedFiles;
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
          final isBot = f['source'] == 'bot';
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
                            '${f['subject']} • ${f['uploaderName'] ?? ''}'
                            '${isBot ? '' : ' • تخزين سحابي'}',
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
                              if (isBot) ...[
                                const SizedBox(width: 8),
                                MiniButton(
                                  label: 'إرسال للخاص',
                                  icon: Icons.send_rounded,
                                  onPressed: () async {
                                    try {
                                      await widget.api.sendFileToTelegram(
                                        f['botFileId'] as int,
                                      );
                                      _snack(
                                        'تم إرسال الملف إلى محادثتك في البوت!',
                                      );
                                    } catch (e) {
                                      _snack(
                                        e
                                            .toString()
                                            .replaceFirst('Exception: ', ''),
                                        error: true,
                                      );
                                    }
                                  },
                                ),
                              ],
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
                  name: t['real_name']?.toString() ?? '',
                ),
                title: Text(
                  t['real_name']?.toString() ?? '',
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

  /// Stage 2b: open the in-app chat with a teacher. When the teacher
  /// has no `identities/tg_<id>` yet, show the Arabic
  /// not-activated message with the bot fallback (the old dialog).
  Future<void> _openTeacherChat(Map<String, dynamic> teacher) async {
    final telegramId = teacher['telegram_id'];
    final id = telegramId is int
        ? telegramId
        : int.tryParse(telegramId?.toString() ?? '');
    final name = teacher['real_name']?.toString() ?? '';
    if (id == null) {
      _snack('معرّف الأستاذ غير متوفر.', error: true);
      return;
    }
    try {
      final chatId = await _data.getOrCreateChatWithTeacher(
        teacherTelegramId: id,
        teacherName: name,
      );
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
            otherTelegramId: id,
          ),
        ),
      );
    } on TeacherChatNotActivated catch (e) {
      if (!mounted) return;
      final username = (teacher['username'] as String? ?? '').trim();
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('مراسلة $name'),
          content: Text(e.message),
          actions: [
            if (username.isNotEmpty)
              TextButton(
                onPressed: () => launchUrl(
                  Uri.parse('https://t.me/$username'),
                  mode: LaunchMode.externalApplication,
                ),
                child: const Text('فتح في تلغرام'),
              ),
            PrimaryButton(
              label: 'إرسال عبر البوت',
              onPressed: () {
                Navigator.pop(ctx);
                _openTeacherMessageDialog(teacher);
              },
            ),
          ],
        ),
      );
    } catch (e) {
      _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
    }
  }

  Future<void> _openTeacherMessageDialog(Map<String, dynamic> teacher) async {
    final msgCtrl = TextEditingController();
    final username = (teacher['username'] as String? ?? '').trim();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('مراسلة ${teacher['real_name']}'),
        content: TextField(
          controller: msgCtrl,
          maxLines: 3,
          decoration: const InputDecoration(
            labelText: 'اكتب رسالتك في الخاص',
          ),
        ),
        actions: [
          if (username.isNotEmpty)
            TextButton(
              onPressed: () => launchUrl(
                Uri.parse('https://t.me/$username'),
                mode: LaunchMode.externalApplication,
              ),
              child: const Text('فتح في تلغرام'),
            ),
          PrimaryButton(
            label: 'إرسال عبر البوت',
            onPressed: () async {
              try {
                await widget.api.messageTeacher(
                  teacher['telegram_id'] as int,
                  msgCtrl.text.trim(),
                );
                if (ctx.mounted) Navigator.pop(ctx);
                _snack('تم إرسال رسالتك للأستاذ في الخاص!');
              } catch (e) {
                _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
              }
            },
          ),
        ],
      ),
    );
  }

  // --- Teacher Views ---
  Widget _buildTeacherWorkspace() {
    final examCtrl = TextEditingController();
    final scoreCtrl = TextEditingController();
    int? selectedStudentId =
        _students.isNotEmpty ? _students.first['telegram_id'] as int : null;
    PlatformFile? corrFile;

    return StatefulBuilder(
      builder: (ctx, setLocal) => ListView(
        key: const ValueKey('teacher_ws'),
        padding: const EdgeInsets.all(16),
        children: [
          _welcomeCard(
            eyebrow: 'مادة: ${_user['subject'] ?? 'غير محددة'}',
            title: 'مرحباً ${_user['real_name'] ?? ''}',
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
                    DropdownButtonFormField<int>(
                      initialValue: selectedStudentId,
                      items: _students
                          .map(
                            (s) => DropdownMenuItem<int>(
                              value: s['telegram_id'] as int,
                              child: Text(
                                s['real_name']?.toString().isNotEmpty == true
                                    ? s['real_name'].toString()
                                    : '${s['telegram_id']}',
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) => setLocal(() => selectedStudentId = v),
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
                      label: 'حفظ وإشعار التلميذ عبر البوت',
                      icon: Icons.send_rounded,
                      onPressed: () async {
                        final score = double.tryParse(
                          scoreCtrl.text.replaceAll(',', '.'),
                        );
                        if (selectedStudentId == null ||
                            examCtrl.text.trim().isEmpty ||
                            score == null) {
                          _snack('أكمل بيانات النقطة بشكل صحيح.', error: true);
                          return;
                        }
                        try {
                          await widget.api.addGrade(
                            studentId: selectedStudentId!,
                            examTitle: examCtrl.text.trim(),
                            score: score,
                            correctionFile: corrFile,
                          );
                          _snack('تم رفع النقطة وإشعار التلميذ عبر البوت!');
                          _loadAll();
                        } catch (e) {
                          _snack(
                            e.toString().replaceFirst('Exception: ', ''),
                            error: true,
                          );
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
    final selectedIds = <int>{};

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
                  const SectionHeader(title: 'نشر إعلان عبر البوت'),
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(
                        value: 'all',
                        label: Text('جميع التلاميذ'),
                      ),
                      ButtonSegment(
                        value: 'specific',
                        label: Text('تلاميذ محددين'),
                      ),
                    ],
                    selected: {mode},
                    onSelectionChanged: (s) => setLocal(() => mode = s.first),
                  ),
                  if (mode == 'specific') ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _students.map((s) {
                        final id = s['telegram_id'] as int;
                        final sel = selectedIds.contains(id);
                        return FilterChip(
                          label: Text(
                            s['real_name']?.toString().isNotEmpty == true
                                ? s['real_name'].toString()
                                : '$id',
                          ),
                          selected: sel,
                          onSelected: (v) => setLocal(
                            () => v
                                ? selectedIds.add(id)
                                : selectedIds.remove(id),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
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
                    onPressed: () async {
                      if (titleCtrl.text.trim().isEmpty ||
                          bodyCtrl.text.trim().isEmpty) {
                        return;
                      }
                      if (mode == 'specific' && selectedIds.isEmpty) {
                        _snack('اختر تلميذاً واحداً على الأقل.', error: true);
                        return;
                      }
                      try {
                        final sent = await widget.api.sendAnnouncement(
                          title: titleCtrl.text.trim(),
                          body: bodyCtrl.text.trim(),
                          targetType: mode,
                          targetIds: selectedIds.toList(),
                        );
                        _snack('تم إرسال الإعلان إلى $sent تلميذ!');
                        _loadAll();
                      } catch (e) {
                        _snack(
                          e.toString().replaceFirst('Exception: ', ''),
                          error: true,
                        );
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
                  Icons.smart_toy_rounded,
                  color: Theme.of(context).colorScheme.secondary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'حالة بوت تلغرام',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    Text(
                      'متصل ويعمل بشكل مستقر',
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
                  'نشط',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.secondary,
                        fontWeight: FontWeight.w700,
                      ),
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
    return ListView.builder(
      key: const ValueKey('admin_users'),
      padding: const EdgeInsets.all(16),
      itemCount: _adminUsers.length,
      itemBuilder: (ctx, i) {
        final u = _adminUsers[i] as Map<String, dynamic>;
        final isBanned = (u['is_banned'] as num? ?? 0) == 1;
        final isTeacher = u['role'] == 'teacher';
        final scheme = Theme.of(context).colorScheme;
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
                  name: u['real_name']?.toString().isNotEmpty == true
                      ? u['real_name'].toString()
                      : '${u['telegram_id']}',
                ),
                title: Text(
                  u['real_name']?.toString().isNotEmpty == true
                      ? u['real_name'].toString()
                      : '${u['telegram_id']}',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  '${u['role']} ${u['subject'] ?? ''} • @${u['username'] ?? ''}',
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
                          await widget.api.updateUserRole(
                            u['telegram_id'] as int,
                            isTeacher ? 'student' : 'teacher',
                            isTeacher
                                ? ''
                                : (_subjects.isNotEmpty
                                    ? _subjects.first
                                    : 'الرياضيات'),
                          );
                          _loadAll();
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
                          await widget.api.toggleUserBan(
                            u['telegram_id'] as int,
                          );
                          _loadAll();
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
                              _snack('تم رفض طلب التسجيل.');
                            } catch (e) {
                              _snack(
                                e.toString().replaceFirst('Exception: ', ''),
                                error: true,
                              );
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
                  _snack('تم قبول المستخدم.');
                } catch (e) {
                  _snack(
                    e.toString().replaceFirst('Exception: ', ''),
                    error: true,
                  );
                }
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAdminChannels() {
    return ListView(
      key: const ValueKey('admin_channels'),
      padding: const EdgeInsets.all(16),
      children: _channels.entries.map((entry) {
        final ch = Map<String, dynamic>.from(entry.value as Map);
        final idCtrl =
            TextEditingController(text: ch['chat_id']?.toString() ?? '');
        final linkCtrl = TextEditingController(
          text: ch['invite_link']?.toString() ?? '',
        );
        return Entrance(
          index: 0,
          child: Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: ClassroomCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionHeader(
                    title: ch['title']?.toString() ?? entry.key,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: idCtrl,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(labelText: 'Chat ID'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: linkCtrl,
                    textDirection: TextDirection.ltr,
                    decoration: const InputDecoration(
                      labelText: 'رابط الدعوة',
                    ),
                  ),
                  const SizedBox(height: 12),
                  SecondaryButton(
                    label: 'حفظ القناة',
                    icon: Icons.save_rounded,
                    onPressed: () async {
                      try {
                        await widget.api.updateChannel(
                          entry.key,
                          idCtrl.text,
                          linkCtrl.text,
                        );
                        _snack('تم حفظ إعدادات القناة!');
                        _loadAll();
                      } catch (e) {
                        _snack(
                          e.toString().replaceFirst('Exception: ', ''),
                          error: true,
                        );
                      }
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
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
