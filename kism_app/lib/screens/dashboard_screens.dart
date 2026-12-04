// 3AM3 — home shell + all role dashboards (redesigned).
// Logic and API calls unchanged from the original: same _loadAll flow,
// same role-based tabs, same dialogs/sheets and Arabic messages.
// Only the visuals changed (Claymorphism design system).
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/clay_widgets.dart';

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

  @override
  void initState() {
    super.initState();
    _loadAll();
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
        WidgetsBinding.instance.addPostFrameCallback((_) => _showMandatoryRealNameDialog());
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
        backgroundColor:
            error ? scheme.error : AppTokens.success,
        behavior: SnackBarBehavior.floating,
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
          ClayButton(
            label: 'حفظ ومتابعة',
            onPressed: () async {
              try {
                final res = await widget.api.submitRealName(ctrl.text);
                setState(() => _user = Map<String, dynamic>.from(res['user'] as Map));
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
        : (_subjects.isNotEmpty ? _subjects.first : 'الرياضيات');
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
                subtitle: 'يُحفظ الملف في قناة التخزين الخاصة',
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: subj,
                items: _subjects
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
              ClayButton(
                label: 'رفع وحفظ الملف',
                icon: Icons.upload_file_rounded,
                onPressed: () async {
                  if (picked == null || titleCtrl.text.trim().isEmpty) {
                    _snack('أدخل عنوان الملف واختر ملفاً أولاً.', error: true);
                    return;
                  }
                  try {
                    await widget.api.uploadFile(
                      title: titleCtrl.text.trim(),
                      subject: subj,
                      category: _user['role'] == 'teacher' ? 'lesson' : 'shared',
                      file: picked!,
                    );
                    if (ctx.mounted) Navigator.pop(ctx);
                    _snack('تم حفظ الملف في قناة التخزين الخاصة!');
                    _loadAll();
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final scheme = Theme.of(context).colorScheme;
    final userName = _user['real_name']?.toString().isNotEmpty == true
        ? _user['real_name'].toString()
        : '3AM3';

    final navItems = role == 'student'
        ? const [
            NavigationDestination(
              icon: Icon(Icons.dashboard_rounded),
              label: 'الرئيسية',
            ),
            NavigationDestination(
              icon: Icon(Icons.grade_rounded),
              label: 'النقاط',
            ),
            NavigationDestination(
              icon: Icon(Icons.folder_rounded),
              label: 'الملفات',
            ),
            NavigationDestination(
              icon: Icon(Icons.chat_rounded),
              label: 'الأساتذة',
            ),
          ]
        : role == 'teacher'
            ? const [
                NavigationDestination(
                  icon: Icon(Icons.book_rounded),
                  label: 'مادتي',
                ),
                NavigationDestination(
                  icon: Icon(Icons.folder_rounded),
                  label: 'الملفات',
                ),
                NavigationDestination(
                  icon: Icon(Icons.campaign_rounded),
                  label: 'الإعلانات',
                ),
              ]
            : const [
                NavigationDestination(
                  icon: Icon(Icons.analytics_rounded),
                  label: 'الإحصائيات',
                ),
                NavigationDestination(
                  icon: Icon(Icons.people_rounded),
                  label: 'المستخدمون',
                ),
                NavigationDestination(
                  icon: Icon(Icons.cell_tower_rounded),
                  label: 'القنوات',
                ),
              ];

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outline, width: 1.5),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.asset(
                'assets/icon/app_icon.png',
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '3AM3',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: scheme.primary,
                        letterSpacing: 2,
                      ),
                ),
                Text(
                  userName,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          IconButton(onPressed: _loadAll, icon: const Icon(Icons.refresh_rounded)),
          IconButton(
            onPressed: widget.onToggleTheme,
            icon: Icon(
              isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
            ),
          ),
          IconButton(
            onPressed: widget.onLogout,
            icon: Icon(Icons.logout_rounded, color: scheme.error),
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
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex.clamp(0, navItems.length - 1),
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: navItems,
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : AnimatedSwitcher(
              duration: const Duration(milliseconds: 280),
              child: RefreshIndicator(
                onRefresh: _loadAll,
                child: _buildRoleBody(role),
              ),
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
      return _buildAdminOverview();
    }
  }

  /// Hero welcome card with the clay gradient.
  Widget _heroCard({required String title, required List<Widget> actions}) {
    return Entrance(
      index: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: AppTokens.heroGradient,
          borderRadius: BorderRadius.circular(AppTokens.radiusCard),
          boxShadow: [
            BoxShadow(
              color: AppTokens.primary.withValues(alpha: 0.35),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ],
        ),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                    color: Colors.white,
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

  Widget _heroAction({
    required IconData icon,
    required String label,
    required VoidCallback onPressed,
  }) {
    return FilledButton.tonalIcon(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: Colors.white.withValues(alpha: 0.22),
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

  // --- Student Views ---
  Widget _buildStudentOverview() {
    return ListView(
      key: const ValueKey('stu_overview'),
      padding: const EdgeInsets.all(16),
      children: [
        _heroCard(
          title: 'مرحباً ${_user['real_name'] ?? ''}',
          actions: [
            _heroAction(
              icon: Icons.campaign_rounded,
              label: 'القناة العامة للقسم',
              onPressed: () => _openChannel('public_class'),
            ),
            _heroAction(
              icon: Icons.groups_rounded,
              label: 'قناة الأساتذة والتلاميذ',
              onPressed: () => _openChannel('combined'),
            ),
          ],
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
              child: ClayCard(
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
                      borderRadius: BorderRadius.circular(14),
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
                  subtitle: Text('${a['body'] ?? ''}\n— ${a['author_name'] ?? ''}'),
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
    return ListView.builder(
      key: const ValueKey('stu_grades'),
      padding: const EdgeInsets.all(16),
      itemCount: _grades.length,
      itemBuilder: (ctx, i) {
        final g = _grades[i] as Map<String, dynamic>;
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
            child: ClayCard(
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
                            StatusChip(
                              label: '$score / $maxScore',
                              color: color,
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
                          ClayMiniButton(
                            label: 'إرسال التصحيح النموذجي (PDF) في الخاص',
                            icon: Icons.download_rounded,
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

  Widget _buildFilesHub() {
    final filters = ['الكل', ..._subjects];
    final items = _selectedSubject == 'الكل'
        ? _files
        : _files.where((f) => f['subject'] == _selectedSubject).toList();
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
                    child: ChoiceChip(
                      label: Text(s),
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
              child: ClayCard(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: AvatarBubble(
                    name: f['title'].toString(),
                    size: 46,
                  ),
                  title: Text(
                    f['title'].toString(),
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(
                    '${f['subject']} • ${f['uploader_name'] ?? ''}',
                  ),
                  trailing: IconButton(
                    icon: Icon(
                      Icons.send_to_mobile_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    tooltip: 'إرسال إلى تلغرام',
                    onPressed: () async {
                      try {
                        await widget.api.sendFileToTelegram(f['id'] as int);
                        _snack('تم إرسال الملف إلى محادثتك في البوت!');
                      } catch (e) {
                        _snack(
                          e.toString().replaceFirst('Exception: ', ''),
                          error: true,
                        );
                      }
                    },
                  ),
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
            child: ClayCard(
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
                trailing: ClayMiniButton(
                  label: 'محادثة',
                  icon: Icons.chat_bubble_outline_rounded,
                  onPressed: () => _openTeacherMessageDialog(t),
                ),
              ),
            ),
          ),
        );
      },
    );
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
          ClayButton(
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
          _heroCard(
            title: 'مادة: ${_user['subject'] ?? 'غير محددة'}',
            actions: [
              _heroAction(
                icon: Icons.groups_rounded,
                label: 'قناة الأساتذة الخاصة',
                onPressed: () => _openChannel('teachers_only'),
              ),
              _heroAction(
                icon: Icons.campaign_rounded,
                label: 'القناة المشتركة',
                onPressed: () => _openChannel('combined'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Entrance(
            index: 1,
            child: ClayCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SectionHeader(
                    title: 'رفع نقطة وتصحيح نموذجي لتلميذ',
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
                    ClayButton.success(
                      label: 'حفظ وإرسال للتلميذ',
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
            child: ClayCard(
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
                  ClayButton(
                    label: 'إرسال الإعلان الآن',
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
    final scheme = Theme.of(context).colorScheme;
    final isDark = scheme.brightness == Brightness.dark;
    return GridView.count(
      key: const ValueKey('admin_overview'),
      padding: const EdgeInsets.all(16),
      crossAxisCount: 2,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      children: [
        _kpiCard(
          'التلاميذ',
          '${_adminStats['students'] ?? 0}',
          Icons.school_rounded,
          AppTokens.primary,
        ),
        _kpiCard(
          'الأساتذة',
          '${_adminStats['teachers'] ?? 0}',
          Icons.person_pin_rounded,
          isDark ? AppTokens.darkSuccess : AppTokens.success,
        ),
        _kpiCard(
          'الملفات',
          '${_adminStats['files'] ?? 0}',
          Icons.folder_rounded,
          AppTokens.warning,
        ),
        _kpiCard(
          'النقاط المرفوعة',
          '${_adminStats['grades'] ?? 0}',
          Icons.grade_rounded,
          scheme.error,
        ),
      ],
    );
  }

  Widget _kpiCard(String label, String value, IconData icon, Color color) {
    return Entrance(
      index: 0,
      child: ClayCard(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(icon, size: 28, color: color),
            ),
            const SizedBox(height: 10),
            Text(
              value,
              style: Theme.of(context).textTheme.displaySmall?.copyWith(
                    color: color,
                  ),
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
            child: ClayCard(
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
            child: ClayCard(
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
                  ClayButton.success(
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
