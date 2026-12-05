// 3AM3 — admin file-notifications screen (v3.1).
//
// Lists the `fileNotifications` documents for the admin: file
// title, sender name, type label, message and date, with unread
// items highlighted. Tapping a notification marks it read; the
// app-bar action marks them all read. Filter chips: الكل /
// غير المقروءة.
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../services/file_notifications_service.dart';
import '../widgets/classroom_widgets.dart';

String _formatNotificationDate(dynamic value) {
  DateTime? date;
  if (value is Timestamp) {
    date = value.toDate();
  } else if (value is DateTime) {
    date = value;
  }
  if (date == null) return '';
  final now = DateTime.now();
  final sameDay =
      date.year == now.year && date.month == now.month && date.day == now.day;
  final h = date.hour.toString().padLeft(2, '0');
  final m = date.minute.toString().padLeft(2, '0');
  if (sameDay) return '$h:$m';
  return '${date.day}/${date.month}/${date.year} $h:$m';
}

class AdminNotificationsScreen extends StatefulWidget {
  final FileNotificationsService notificationsService;

  const AdminNotificationsScreen({
    super.key,
    required this.notificationsService,
  });

  @override
  State<AdminNotificationsScreen> createState() =>
      _AdminNotificationsScreenState();
}

class _AdminNotificationsScreenState extends State<AdminNotificationsScreen> {
  bool _unreadOnly = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('إشعارات الملفات'),
        actions: [
          IconButton(
            onPressed: _markAllRead,
            icon: const Icon(Icons.done_all_rounded),
            tooltip: 'تعليم الكل كمقروء',
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('الكل'),
                  selected: !_unreadOnly,
                  onSelected: (_) => setState(() => _unreadOnly = false),
                ),
                const SizedBox(width: 8),
                ChoiceChip(
                  label: const Text('غير المقروءة'),
                  selected: _unreadOnly,
                  onSelected: (_) => setState(() => _unreadOnly = true),
                ),
              ],
            ),
          ),
          Expanded(
            child: StreamBuilder<List<Map<String, dynamic>>>(
              stream:
                  widget.notificationsService.watchAdminNotifications(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting &&
                    !snapshot.hasData) {
                  return const Center(child: CircularProgressIndicator());
                }
                if (snapshot.hasError) {
                  return ListView(
                    padding: const EdgeInsets.all(24),
                    children: [
                      EmptyState(
                        icon: Icons.error_outline_rounded,
                        title: 'تعذّر تحميل الإشعارات.',
                        subtitle: snapshot.error.toString(),
                      ),
                    ],
                  );
                }
                var items = snapshot.data ?? const [];
                if (_unreadOnly) {
                  items = items.where((n) => n['read'] != true).toList();
                }
                if (items.isEmpty) {
                  return const Center(
                    child: EmptyState(
                      icon: Icons.notifications_none_rounded,
                      title: 'لا توجد إشعارات.',
                    ),
                  );
                }
                return ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 12),
                  itemBuilder: (context, index) {
                    final n = items[index];
                    final unread = n['read'] != true;
                    final type = (n['type'] as String?) ?? '';
                    return ClassroomCard(
                      color: unread
                          ? scheme.primary.withValues(alpha: 0.08)
                          : null,
                      onTap: unread
                          ? () => widget.notificationsService
                              .markNotificationRead(n['id'] as String)
                          : null,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              if (unread)
                                Container(
                                  width: 10,
                                  height: 10,
                                  decoration: BoxDecoration(
                                    color: scheme.primary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              if (unread) const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  (n['fileTitle'] as String?)?.isNotEmpty ==
                                          true
                                      ? n['fileTitle'] as String
                                      : 'ملف',
                                  style: TextStyle(
                                    fontWeight: unread
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                decoration: BoxDecoration(
                                  color: scheme.secondary
                                      .withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  FileNotificationType.label(type),
                                  style: Theme.of(context)
                                      .textTheme
                                      .bodySmall
                                      ?.copyWith(color: scheme.secondary),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            (n['message'] as String?) ?? '',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Icon(
                                Icons.person_outline_rounded,
                                size: 16,
                                color: scheme.onSurfaceVariant,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                (n['fromName'] as String?) ?? 'مستخدم',
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                              ),
                              const Spacer(),
                              Text(
                                _formatNotificationDate(n['createdAt']),
                                style: Theme.of(context)
                                    .textTheme
                                    .bodySmall
                                    ?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _markAllRead() async {
    try {
      await widget.notificationsService.markAllRead();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم تعليم كل الإشعارات كمقروءة.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Theme.of(context).colorScheme.error,
        ),
      );
    }
  }
}
