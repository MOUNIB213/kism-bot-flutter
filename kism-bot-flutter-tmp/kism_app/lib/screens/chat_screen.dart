// 3AM3 — in-app chat screens (v3.0, Stage 2b).
//
// ChatListScreen: the current user's chats (other party's name, last
// message, time, per-chat unread badge). ChatScreen: one conversation
// (bubbles, send, live updates, marks messages read on open).
// Same «3AM3 Classroom» visuals as the dashboard: white radius-12
// cards, crimson primary, teal secondary.
import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../services/api_service.dart';
import '../services/firestore_data_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';

String formatChatTime(dynamic value) {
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
  if (sameDay) {
    final h = date.hour.toString().padLeft(2, '0');
    final m = date.minute.toString().padLeft(2, '0');
    return '$h:$m';
  }
  return '${date.day}/${date.month}/${date.year}';
}

/// List of the current user's chats.
class ChatListScreen extends StatelessWidget {
  final FirestoreDataService data;
  final String currentUid;
  final KismApiService api;

  const ChatListScreen({
    super.key,
    required this.data,
    required this.currentUid,
    required this.api,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('محادثاتي')),
      body: StreamBuilder<List<Map<String, dynamic>>>(
        stream: data.watchChats(),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: [
                EmptyState(
                  icon: Icons.chat_outlined,
                  title: 'تعذّر تحميل المحادثات.',
                  subtitle: snapshot.error.toString(),
                ),
              ],
            );
          }
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          final chats = snapshot.data ?? [];
          if (chats.isEmpty) {
            return ListView(
              padding: const EdgeInsets.all(24),
              children: const [
                EmptyState(
                  icon: Icons.chat_outlined,
                  title: 'لا توجد محادثات بعد.',
                  subtitle: 'ابدأ محادثة مع أستاذك من قائمة الأساتذة.',
                ),
              ],
            );
          }
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: chats.length,
            itemBuilder: (context, i) {
              final chat = chats[i];
              final chatId = (chat['id'] as String?) ?? '';
              final otherName = (chat['otherName'] as String?) ?? '';
              final name = otherName.isNotEmpty ? otherName : 'محادثة';
              return Entrance(
                index: i,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: ClassroomCard(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ChatScreen(
                            data: data,
                            chatId: chatId,
                            otherName: name,
                            currentUid: currentUid,
                            api: api,
                          ),
                        ),
                      );
                    },
                    child: ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: AvatarBubble(name: name),
                      title: Text(
                        name,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Text(
                        (chat['lastMessage'] as String?)?.isNotEmpty == true
                            ? chat['lastMessage'] as String
                            : 'ابدأ المحادثة…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(
                            formatChatTime(chat['lastMessageAt']),
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          const SizedBox(height: 4),
                          _ChatUnreadBadge(
                            data: data,
                            chatId: chatId,
                            currentUid: currentUid,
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
      ),
    );
  }
}

class _ChatUnreadBadge extends StatelessWidget {
  final FirestoreDataService data;
  final String chatId;
  final String currentUid;

  const _ChatUnreadBadge({
    required this.data,
    required this.chatId,
    required this.currentUid,
  });

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: data.watchMessages(chatId),
      builder: (context, snapshot) {
        final messages = snapshot.data ?? [];
        var unread = 0;
        for (final m in messages) {
          if (m['senderUid'] == currentUid) continue;
          final readBy = (m['readBy'] as List?) ?? const [];
          if (!readBy.map((e) => e.toString()).contains(currentUid)) {
            unread++;
          }
        }
        if (unread == 0) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: scheme.primary,
            borderRadius: BorderRadius.circular(AppTokens.radiusChip),
          ),
          child: Text(
            '$unread',
            style: TextStyle(
              color: scheme.onPrimary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
        );
      },
    );
  }
}

/// One conversation: message bubbles + send field.
class ChatScreen extends StatefulWidget {
  final FirestoreDataService data;
  final String chatId;
  final String otherName;
  final String currentUid;
  final KismApiService api;

  /// Optional Telegram id of the other party: when set, the AppBar
  /// offers «إرسال عبر البوت» as a fallback channel.
  final int? otherTelegramId;

  const ChatScreen({
    super.key,
    required this.data,
    required this.chatId,
    required this.otherName,
    required this.currentUid,
    required this.api,
    this.otherTelegramId,
  });

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _ctrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    // Best-effort: never breaks the screen if Firestore is down.
    unawaited(widget.data.markRead(widget.chatId).catchError((_) {}));
  }

  @override
  void dispose() {
    _ctrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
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

  Future<void> _send() async {
    final text = _ctrl.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.data.sendMessage(widget.chatId, text);
      _ctrl.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollCtrl.hasClients) {
          _scrollCtrl.animateTo(
            _scrollCtrl.position.maxScrollExtent,
            duration: const Duration(milliseconds: 250),
            curve: Curves.easeOut,
          );
        }
      });
    } catch (e) {
      _snack(e.toString().replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            AvatarBubble(name: widget.otherName, size: 38),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.otherName,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          if (widget.otherTelegramId != null)
            IconButton(
              onPressed: () => _openBotFallback(context),
              icon: const Icon(Icons.send_rounded),
              tooltip: 'إرسال عبر البوت',
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: StreamBuilder<List<Map<String, dynamic>>>(
              stream: widget.data.watchMessages(widget.chatId),
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        'تعذّر تحميل الرسائل: ${snapshot.error}',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  );
                }
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator());
                }
                final messages = snapshot.data ?? [];
                if (messages.isEmpty) {
                  return ListView(
                    padding: const EdgeInsets.all(24),
                    children: const [
                      EmptyState(
                        icon: Icons.chat_bubble_outline_rounded,
                        title: 'ابدأ المحادثة',
                        subtitle: 'اكتب أول رسالة في الأسفل.',
                      ),
                    ],
                  );
                }
                // Any newly arrived message from the other side is
                // read once shown.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  unawaited(
                    widget.data.markRead(widget.chatId).catchError((_) {}),
                  );
                });
                return ListView.builder(
                  controller: _scrollCtrl,
                  padding: const EdgeInsets.all(16),
                  itemCount: messages.length,
                  itemBuilder: (context, i) {
                    final m = messages[i];
                    final mine = m['senderUid'] == widget.currentUid;
                    final alignment = mine
                        ? Alignment.centerLeft
                        : Alignment.centerRight;
                    return Align(
                      alignment: alignment,
                      child: Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        constraints: BoxConstraints(
                          maxWidth: MediaQuery.of(context).size.width * 0.75,
                        ),
                        decoration: BoxDecoration(
                          color: mine
                              ? scheme.primary
                              : scheme.surfaceContainer,
                          borderRadius: BorderRadius.only(
                            topLeft: const Radius.circular(14),
                            topRight: const Radius.circular(14),
                            bottomLeft: Radius.circular(mine ? 14 : 4),
                            bottomRight: Radius.circular(mine ? 4 : 14),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              (m['text'] as String?) ?? '',
                              style: TextStyle(
                                color: mine
                                    ? scheme.onPrimary
                                    : scheme.onSurface,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              formatChatTime(m['createdAt']),
                              style: TextStyle(
                                fontSize: 11,
                                color: mine
                                    ? scheme.onPrimary.withValues(alpha: 0.75)
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
          Container(
            padding: EdgeInsets.fromLTRB(
              12,
              8,
              12,
              12 + MediaQuery.of(context).viewInsets.bottom * 0,
            ),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLowest,
              border: Border(
                top: BorderSide(color: scheme.outlineVariant),
              ),
            ),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _ctrl,
                    maxLines: 3,
                    minLines: 1,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _send(),
                    decoration: const InputDecoration(
                      hintText: 'اكتب رسالتك…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _sending ? null : _send,
                  icon: _sending
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.send_rounded),
                  tooltip: 'إرسال',
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openBotFallback(BuildContext context) async {
    final msgCtrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('مراسلة ${widget.otherName} عبر البوت'),
        content: TextField(
          controller: msgCtrl,
          maxLines: 3,
          decoration: const InputDecoration(labelText: 'اكتب رسالتك'),
        ),
        actions: [
          PrimaryButton(
            label: 'إرسال عبر البوت',
            onPressed: () async {
              try {
                await widget.api.messageTeacher(
                  widget.otherTelegramId!,
                  msgCtrl.text.trim(),
                );
                if (ctx.mounted) Navigator.pop(ctx);
                _snack('تم إرسال رسالتك للأستاذ في الخاص!');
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
    );
  }
}
