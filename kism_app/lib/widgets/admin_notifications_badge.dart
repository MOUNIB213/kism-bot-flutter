// 3AM3 — admin file-notifications unread badge (v3.1).
//
// A small count badge driven by
// [FileNotificationsService.unreadNotificationsCount]. Renders
// nothing when the count is 0. Self-contained: the coordinator
// embeds it in the admin dashboard by passing the same
// [FileNotificationsService] instance used for
// [AdminNotificationsScreen].
import 'package:flutter/material.dart';

import '../services/file_notifications_service.dart';

class AdminNotificationsBadge extends StatelessWidget {
  final FileNotificationsService notificationsService;

  const AdminNotificationsBadge({
    super.key,
    required this.notificationsService,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return StreamBuilder<int>(
      stream: notificationsService.unreadNotificationsCount(),
      builder: (context, snapshot) {
        final count = snapshot.data ?? 0;
        if (count <= 0) return const SizedBox.shrink();
        return Container(
          constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: scheme.error,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            count > 99 ? '99+' : '$count',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: scheme.onError,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        );
      },
    );
  }
}
