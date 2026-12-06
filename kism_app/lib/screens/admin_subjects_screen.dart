// 3AM3 — admin subjects management (v3.1, Stage 2b).
//
// Admin-only tab content: the `streams` collection, each stream
// with its subject list. Add / remove a subject per stream, create
// or delete a stream. Same «3AM3 Aqua» visuals as the
// dashboard. [AdminSubjectsView] is the embeddable tab content;
// [AdminSubjectsScreen] wraps it in a Scaffold for direct
// navigation.
import 'package:flutter/material.dart';

import '../services/firestore_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';
import '../widgets/motion_widgets.dart';
import '../widgets/success_overlay.dart';

class AdminSubjectsScreen extends StatelessWidget {
  final FirestoreDataService data;

  const AdminSubjectsScreen({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('المواد والشعب')),
      body: AdminSubjectsView(data: data),
    );
  }
}

class AdminSubjectsView extends StatefulWidget {
  final FirestoreDataService data;

  const AdminSubjectsView({super.key, required this.data});

  @override
  State<AdminSubjectsView> createState() => _AdminSubjectsViewState();
}

class _AdminSubjectsViewState extends State<AdminSubjectsView> {
  /// Sync-pending: true while a stream/subject write is in flight
  /// against the backend; the list shows a progress bar and the
  /// success overlay appears only after a 2xx.
  bool _busy = false;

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

  Future<void> _run(Future<void> Function() fn, String okMsg) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await fn();
      if (mounted) showSuccessOverlay(context, message: okMsg);
    } catch (e) {
      _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _askAddSubject(
    String streamId,
    String streamName,
  ) async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('إضافة مادة إلى $streamName'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'اسم المادة'),
        ),
        actions: [
          PrimaryButton(
            label: 'إضافة',
            onPressed: () async {
              final name = ctrl.text.trim();
              if (name.isEmpty) return;
              if (ctx.mounted) Navigator.pop(ctx);
              await _run(
                () => widget.data.addSubject(streamId, name),
                'تمت إضافة المادة.',
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _askCreateStream() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إنشاء شعبة جديدة'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(labelText: 'اسم الشعبة'),
        ),
        actions: [
          PrimaryButton(
            label: 'إنشاء',
            onPressed: () async {
              final name = ctrl.text.trim();
              if (name.isEmpty) return;
              if (ctx.mounted) Navigator.pop(ctx);
              await _run(
                () => widget.data.createStream(name),
                'تم إنشاء الشعبة.',
              );
            },
          ),
        ],
      ),
    );
  }

  Future<void> _askDeleteStream(String streamId, String name) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('حذف شعبة $name؟'),
        content: const Text('سيتم حذف الشعبة وموادها نهائياً.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await _run(
        () => widget.data.deleteStream(streamId),
        'تم حذف الشعبة.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: widget.data.watchStreams(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return ListView(
            padding: const EdgeInsets.all(24),
            children: [
              EmptyState(
                icon: Icons.error_outline_rounded,
                title: 'تعذّر تحميل الشعب.',
                subtitle: snapshot.error.toString(),
              ),
            ],
          );
        }
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        final streams = snapshot.data ?? [];
        return ListView(
          key: const ValueKey('admin_subjects'),
          padding: const EdgeInsets.all(16),
          children: [
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: LinearProgressIndicator(),
              ),
            PrimaryButton(
              label: 'إنشاء شعبة جديدة',
              icon: Icons.add_rounded,
              onPressed: _askCreateStream,
            ),
            const SizedBox(height: 16),
            if (streams.isEmpty)
              const EmptyState(
                icon: Icons.menu_book_outlined,
                title: 'لا توجد شعب بعد.',
                subtitle: 'أنشئ أول شعبة ثم أضف موادها.',
              ),
            ...streams.asMap().entries.map((entry) {
              final i = entry.key;
              final stream = entry.value;
              final streamId = (stream['id'] as String?) ?? '';
              final name = (stream['name'] as String?) ?? '';
              final subjects = ((stream['subjects'] as List?) ?? [])
                  .map((s) => s.toString())
                  .toList();
              return EntranceFade(
                delay: Duration(milliseconds: i * 70),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: ClassroomCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                name,
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.add_rounded),
                              tooltip: 'إضافة مادة',
                              onPressed: () =>
                                  _askAddSubject(streamId, name),
                            ),
                            IconButton(
                              icon: Icon(
                                Icons.delete_rounded,
                                color: Theme.of(context).colorScheme.error,
                              ),
                              tooltip: 'حذف الشعبة',
                              onPressed: () =>
                                  _askDeleteStream(streamId, name),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        if (subjects.isEmpty)
                          const Text('لا توجد مواد في هذه الشعبة بعد.')
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: subjects.map((subject) {
                              return Chip(
                                label: Text(subject),
                                deleteIcon:
                                    const Icon(Icons.close_rounded, size: 18),
                                onDeleted: () => _run(
                                  () => widget.data.removeSubject(
                                    streamId,
                                    subject,
                                  ),
                                  'تم حذف المادة.',
                                ),
                              );
                            }).toList(),
                          ),
                      ],
                    ),
                  ),
                ),
              );
            }),
          ],
        );
      },
    );
  }
}
