import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/api_service.dart';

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
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? const Color(0xFFEF4444) : const Color(0xFF10B981),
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
              decoration: const InputDecoration(labelText: 'الاسم واللقب الحقيقي', border: OutlineInputBorder()),
            ),
          ],
        ),
        actions: [
          FilledButton(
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
            child: const Text('حفظ ومتابعة'),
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
          padding: EdgeInsets.fromLTRB(20, 20, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('رفع ومشاركة ملف في قناة التخزين', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                value: subj,
                items: _subjects.map((s) => DropdownMenuItem(value: s, child: Text(s))).toList(),
                onChanged: (v) => setModalState(() => subj = v ?? subj),
                decoration: const InputDecoration(labelText: 'المادة', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtrl,
                decoration: const InputDecoration(labelText: 'عنوان الملف', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () async {
                  final res = await FilePicker.platform.pickFiles(withData: true);
                  if (res != null && res.files.isNotEmpty) {
                    setModalState(() => picked = res.files.first);
                  }
                },
                icon: const Icon(Icons.attach_file_rounded),
                label: Text(picked?.name ?? 'اختر ملفاً من جهازك'),
              ),
              const SizedBox(height: 16),
              FilledButton(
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
                child: const Text('رفع وحفظ الملف'),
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

    final navItems = role == 'student'
        ? const [
            NavigationDestination(icon: Icon(Icons.dashboard_rounded), label: 'الرئيسية'),
            NavigationDestination(icon: Icon(Icons.grade_rounded), label: 'النقاط'),
            NavigationDestination(icon: Icon(Icons.folder_rounded), label: 'الملفات'),
            NavigationDestination(icon: Icon(Icons.chat_rounded), label: 'الأساتذة'),
          ]
        : role == 'teacher'
            ? const [
                NavigationDestination(icon: Icon(Icons.book_rounded), label: 'مادتي'),
                NavigationDestination(icon: Icon(Icons.folder_rounded), label: 'الملفات'),
                NavigationDestination(icon: Icon(Icons.campaign_rounded), label: 'الإعلانات'),
              ]
            : const [
                NavigationDestination(icon: Icon(Icons.analytics_rounded), label: 'الإحصائيات'),
                NavigationDestination(icon: Icon(Icons.people_rounded), label: 'المستخدمون'),
                NavigationDestination(icon: Icon(Icons.cell_tower_rounded), label: 'القنوات'),
              ];

    return Scaffold(
      appBar: AppBar(
        title: Text(_user['real_name']?.toString().isNotEmpty == true ? _user['real_name'].toString() : 'تطبيق القسم'),
        actions: [
          IconButton(onPressed: _loadAll, icon: const Icon(Icons.refresh_rounded)),
          IconButton(
            onPressed: widget.onToggleTheme,
            icon: Icon(isDark ? Icons.light_mode_rounded : Icons.dark_mode_rounded),
          ),
          IconButton(onPressed: widget.onLogout, icon: const Icon(Icons.logout_rounded, color: Color(0xFFEF4444))),
        ],
      ),
      floatingActionButton: role != 'admin'
          ? FloatingActionButton.extended(
              onPressed: _openUploadSheet,
              backgroundColor: const Color(0xFF2563EB),
              icon: const Icon(Icons.upload_file_rounded, color: Colors.white),
              label: const Text('رفع ملف', style: TextStyle(color: Colors.white)),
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

  Widget _buildStudentOverview() {
    return ListView(
      key: const ValueKey('stu_overview'),
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('مرحباً ${_user['real_name'] ?? ''}', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => _openChannel('public_class'),
                      icon: const Icon(Icons.campaign_rounded, size: 18),
                      label: const Text('القناة العامة للقسم'),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: () => _openChannel('combined'),
                      icon: const Icon(Icons.groups_rounded, size: 18),
                      label: const Text('قناة الأساتذة والتلاميذ'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        const Text('آخر الإعلانات', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        if (_announcements.isEmpty)
          const Card(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد إعلانات حالياً.'))),
        ..._announcements.map((a) => Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              child: ListTile(
                title: Text(a['title']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${a['body'] ?? ''}\n— ${a['author_name'] ?? ''}'),
                isThreeLine: true,
              ),
            )),
      ],
    );
  }

  Widget _buildGradesList() {
    if (_grades.isEmpty) {
      return ListView(
        key: const ValueKey('stu_grades_empty'),
        padding: const EdgeInsets.all(24),
        children: const [Center(child: Text('لم يتم رفع أي نقاط لك بعد.'))],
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
        final color = ratio >= 0.7 ? const Color(0xFF10B981) : (ratio >= 0.5 ? const Color(0xFF2563EB) : const Color(0xFFEF4444));
        return Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(g['subject'].toString(), style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    Chip(label: Text('$score / $maxScore', style: TextStyle(color: color, fontWeight: FontWeight.bold))),
                  ],
                ),
                Text(g['exam_title'].toString(), style: const TextStyle(color: Colors.grey)),
                const SizedBox(height: 10),
                LinearProgressIndicator(value: ratio.clamp(0.0, 1.0), color: color, minHeight: 6, borderRadius: BorderRadius.circular(8)),
                if ((g['correction_file_id'] as String? ?? '').isNotEmpty) ...[
                  const SizedBox(height: 10),
                  FilledButton.tonalIcon(
                    onPressed: () async {
                      try {
                        await widget.api.sendCorrectionToTelegram(g['id'] as int);
                        _snack('تم إرسال التصحيح النموذجي إلى حسابك في البوت!');
                      } catch (e) {
                        _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
                      }
                    },
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('إرسال التصحيح النموذجي (PDF) في الخاص'),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildFilesHub() {
    final filters = ['الكل', ..._subjects];
    final items = _selectedSubject == 'الكل' ? _files : _files.where((f) => f['subject'] == _selectedSubject).toList();
    return ListView(
      key: const ValueKey('files_hub'),
      padding: const EdgeInsets.all(16),
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: filters
                .map((s) => Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: ChoiceChip(
                        label: Text(s),
                        selected: _selectedSubject == s,
                        onSelected: (_) => setState(() => _selectedSubject = s),
                      ),
                    ))
                .toList(),
          ),
        ),
        const SizedBox(height: 12),
        if (items.isEmpty)
          const Card(child: Padding(padding: EdgeInsets.all(20), child: Text('لا توجد ملفات لهذه المادة حالياً.'))),
        ...items.map((f) => Card(
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
              child: ListTile(
                leading: const CircleAvatar(child: Icon(Icons.description_rounded)),
                title: Text(f['title'].toString(), style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${f['subject']} • ${f['uploader_name'] ?? ''}'),
                trailing: IconButton(
                  icon: const Icon(Icons.send_to_mobile_rounded, color: Color(0xFF2563EB)),
                  onPressed: () async {
                    try {
                      await widget.api.sendFileToTelegram(f['id'] as int);
                      _snack('تم إرسال الملف إلى محادثتك في البوت!');
                    } catch (e) {
                      _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
                    }
                  },
                ),
              ),
            )),
      ],
    );
  }

  Widget _buildTeachersList() {
    if (_teachers.isEmpty) {
      return ListView(padding: const EdgeInsets.all(24), children: const [Center(child: Text('لا يوجد أساتذة مسجلون حالياً.'))]);
    }
    return ListView.builder(
      key: const ValueKey('teachers_list'),
      padding: const EdgeInsets.all(16),
      itemCount: _teachers.length,
      itemBuilder: (ctx, i) {
        final t = _teachers[i] as Map<String, dynamic>;
        return Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ListTile(
            leading: const CircleAvatar(child: Icon(Icons.school_rounded)),
            title: Text(t['real_name']?.toString() ?? '', style: const TextStyle(fontWeight: FontWeight.bold)),
            subtitle: Text('مادة: ${t['subject'] ?? '-'}'),
            trailing: FilledButton(
              onPressed: () => _openTeacherMessageDialog(t),
              child: const Text('محادثة'),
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
          decoration: const InputDecoration(labelText: 'اكتب رسالتك في الخاص', border: OutlineInputBorder()),
        ),
        actions: [
          if (username.isNotEmpty)
            TextButton(
              onPressed: () => launchUrl(Uri(scheme: 'https', host: 't.me', path: '/$username'), mode: LaunchMode.externalApplication),
              child: const Text('فتح في تلغرام'),
            ),
          FilledButton(
            onPressed: () async {
              try {
                await widget.api.messageTeacher(teacher['telegram_id'] as int, msgCtrl.text.trim());
                if (ctx.mounted) Navigator.pop(ctx);
                _snack('تم إرسال رسالتك للأستاذ في الخاص!');
              } catch (e) {
                _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
              }
            },
            child: const Text('إرسال عبر البوت'),
          ),
        ],
      ),
    );
  }

  Widget _buildTeacherWorkspace() {
    final examCtrl = TextEditingController();
    final scoreCtrl = TextEditingController();
    int? selectedStudentId = _students.isNotEmpty ? _students.first['telegram_id'] as int : null;
    PlatformFile? corrFile;

    return StatefulBuilder(
      builder: (ctx, setLocal) => ListView(
        key: const ValueKey('teacher_ws'),
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('مادة: ${_user['subject'] ?? 'غير محددة'}', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    children: [
                      FilledButton.tonal(onPressed: () => _openChannel('teachers_only'), child: const Text('قناة الأساتذة الخاصة')),
                      FilledButton.tonal(onPressed: () => _openChannel('combined'), child: const Text('القناة المشتركة')),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('رفع نقطة وتصحيح نموذجي لتلميذ', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  if (_students.isEmpty)
                    const Text('لا يوجد تلاميذ مسجلون في قاعدة البيانات بعد.')
                  else ...[
                    DropdownButtonFormField<int>(
                      value: selectedStudentId,
                      items: _students
                          .map((s) => DropdownMenuItem<int>(
                                value: s['telegram_id'] as int,
                                child: Text(s['real_name']?.toString().isNotEmpty == true ? s['real_name'].toString() : '${s['telegram_id']}'),
                              ))
                          .toList(),
                      onChanged: (v) => setLocal(() => selectedStudentId = v),
                      decoration: const InputDecoration(labelText: 'التلميذ', border: OutlineInputBorder()),
                    ),
                    const SizedBox(height: 10),
                    TextField(controller: examCtrl, decoration: const InputDecoration(labelText: 'عنوان الفرض / الاختبار', border: OutlineInputBorder())),
                    const SizedBox(height: 10),
                    TextField(controller: scoreCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'النقطة /20', border: OutlineInputBorder())),
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: () async {
                        final res = await FilePicker.platform.pickFiles(withData: true);
                        if (res != null && res.files.isNotEmpty) setLocal(() => corrFile = res.files.first);
                      },
                      icon: const Icon(Icons.picture_as_pdf_rounded),
                      label: Text(corrFile?.name ?? 'إرفاق التصحيح النموذجي (اختياري)'),
                    ),
                    const SizedBox(height: 12),
                    FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFF10B981)),
                      onPressed: () async {
                        final score = double.tryParse(scoreCtrl.text.replaceAll(',', '.'));
                        if (selectedStudentId == null || examCtrl.text.trim().isEmpty || score == null) {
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
                          _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
                        }
                      },
                      child: const Text('حفظ وإرسال للتلميذ'),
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
          Card(
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
            child: Padding(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text('نشر إعلان عبر البوت', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'all', label: Text('جميع التلاميذ')),
                      ButtonSegment(value: 'specific', label: Text('تلاميذ محددين')),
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
                          label: Text(s['real_name']?.toString().isNotEmpty == true ? s['real_name'].toString() : '$id'),
                          selected: sel,
                          onSelected: (v) => setLocal(() => v ? selectedIds.add(id) : selectedIds.remove(id)),
                        );
                      }).toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'عنوان الإعلان', border: OutlineInputBorder())),
                  const SizedBox(height: 10),
                  TextField(controller: bodyCtrl, maxLines: 4, decoration: const InputDecoration(labelText: 'نص الإعلان', border: OutlineInputBorder())),
                  const SizedBox(height: 14),
                  FilledButton(
                    onPressed: () async {
                      if (titleCtrl.text.trim().isEmpty || bodyCtrl.text.trim().isEmpty) return;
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
                        _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
                      }
                    },
                    child: const Text('إرسال الإعلان الآن'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminOverview() {
    return GridView.count(
      key: const ValueKey('admin_overview'),
      padding: const EdgeInsets.all(16),
      crossAxisCount: 2,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      children: [
        _kpiCard('التلاميذ', '${_adminStats['students'] ?? 0}', Icons.school_rounded, const Color(0xFF2563EB)),
        _kpiCard('الأساتذة', '${_adminStats['teachers'] ?? 0}', Icons.person_pin_rounded, const Color(0xFF10B981)),
        _kpiCard('الملفات', '${_adminStats['files'] ?? 0}', Icons.folder_rounded, const Color(0xFFF59E0B)),
        _kpiCard('النقاط المرفوعة', '${_adminStats['grades'] ?? 0}', Icons.grade_rounded, const Color(0xFFEF4444)),
      ],
    );
  }

  Widget _kpiCard(String label, String value, IconData icon, Color color) {
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 32, color: color),
            const SizedBox(height: 10),
            Text(value, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
            Text(label, style: const TextStyle(color: Colors.grey)),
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
        return Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          child: ListTile(
            title: Text(u['real_name']?.toString().isNotEmpty == true ? u['real_name'].toString() : '${u['telegram_id']}'),
            subtitle: Text('${u['role']} ${u['subject'] ?? ''} • @${u['username'] ?? ''}'),
            trailing: Wrap(
              spacing: 4,
              children: [
                if (u['role'] != 'admin')
                  IconButton(
                    icon: Icon(isTeacher ? Icons.school_outlined : Icons.workspace_premium_rounded, color: const Color(0xFF2563EB)),
                    onPressed: () async {
                      await widget.api.updateUserRole(
                        u['telegram_id'] as int,
                        isTeacher ? 'student' : 'teacher',
                        isTeacher ? '' : (_subjects.isNotEmpty ? _subjects.first : 'الرياضيات'),
                      );
                      _loadAll();
                    },
                  ),
                if (u['role'] != 'admin')
                  IconButton(
                    icon: Icon(isBanned ? Icons.check_circle_rounded : Icons.block_rounded, color: isBanned ? const Color(0xFF10B981) : const Color(0xFFEF4444)),
                    onPressed: () async {
                      await widget.api.toggleUserBan(u['telegram_id'] as int);
                      _loadAll();
                    },
                  ),
              ],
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
        final idCtrl = TextEditingController(text: ch['chat_id']?.toString() ?? '');
        final linkCtrl = TextEditingController(text: ch['invite_link']?.toString() ?? '');
        return Card(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          margin: const EdgeInsets.only(bottom: 12),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(ch['title']?.toString() ?? entry.key, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                const SizedBox(height: 10),
                TextField(controller: idCtrl, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'Chat ID', border: OutlineInputBorder())),
                const SizedBox(height: 8),
                TextField(controller: linkCtrl, textDirection: TextDirection.ltr, decoration: const InputDecoration(labelText: 'رابط الدعوة', border: OutlineInputBorder())),
                const SizedBox(height: 10),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFF10B981)),
                  onPressed: () async {
                    try {
                      await widget.api.updateChannel(entry.key, idCtrl.text, linkCtrl.text);
                      _snack('تم حفظ إعدادات القناة!');
                      _loadAll();
                    } catch (e) {
                      _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
                    }
                  },
                  child: const Text('حفظ القناة'),
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }
}
