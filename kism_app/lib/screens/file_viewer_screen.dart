// 3AM3 — in-app file viewer (v3.0, Stage 2b).
//
// Opens a unified file map (bot files from the backend API or
// Storage files from Firestore `classFiles`):
//   * images — shown directly from bytes (bot download) or URL.
//   * PDF — inside the app with `pdfx` (vendored Pdfium, no extra
//     network dependency) when the bytes could be loaded; otherwise
//     the viewer falls back to opening the downloaded file / URL
//     with an external app.
//   * anything else — an info card + a download button.
//
// The viewer never writes to the device gallery or storage
// silently: «تنزيل» saves a copy and opens the platform share
// sheet (save to Downloads / open in another app) — the app-bar
// action downloads via the bot API into the app documents
// directory, the info-card action re-shares the already-loaded
// bytes from the temp folder.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/api_service.dart';
import '../services/file_notifications_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';
import '../widgets/success_overlay.dart';

enum _ViewerKind { image, pdf, other }

_ViewerKind _kindForFileName(String fileName) {
  final ext = fileName.split('.').last.toLowerCase();
  return switch (ext) {
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' => _ViewerKind.image,
    'pdf' => _ViewerKind.pdf,
    _ => _ViewerKind.other,
  };
}

/// Shows [file] (a unified map, see
/// [FirestoreDataService.botFileToUnified]) inside the app.
///
/// [api] is used for bot-source downloads; Storage files are fetched
/// from their `downloadUrl` with a plain HTTP GET.
/// [notificationsService] powers the «إبلاغ الأدمن» action. When
/// it is `null` (e.g. a caller that has not wired the service yet)
/// the action shows a «خدمة الإشعارات غير متاحة حالياً.» message.
class FileViewerScreen extends StatefulWidget {
  final Map<String, dynamic> file;
  final KismApiService api;
  final FileNotificationsService? notificationsService;

  /// Optional hook used by tests / callers that want the raw bytes
  /// instead of the platform open sheet.
  final void Function(Uint8List bytes, String fileName)? onBytes;

  /// Optional bytes source (tests / callers with cached bytes).
  /// When set, no network download is attempted.
  final Future<Uint8List> Function(Map<String, dynamic> file)? bytesLoader;

  const FileViewerScreen({
    super.key,
    required this.file,
    required this.api,
    this.notificationsService,
    this.onBytes,
    this.bytesLoader,
  });

  @override
  State<FileViewerScreen> createState() => _FileViewerScreenState();
}

class _FileViewerScreenState extends State<FileViewerScreen> {
  Uint8List? _bytes;
  PdfController? _pdfController;
  String? _error;
  bool _loading = true;
  int _pdfPages = 0;
  int _pdfPage = 1;

  String get _title => (widget.file['title'] as String?) ?? 'ملف';
  String get _fileName => (widget.file['fileName'] as String?) ?? '';
  String get _source => (widget.file['source'] as String?) ?? 'bot';
  _ViewerKind get _kind => _kindForFileName(_fileName);

  /// The bot file id, or `null` when the file has none (e.g. a
  /// Storage file).
  int? get _botFileId {
    final botId = widget.file['botFileId'];
    if (botId is int) return botId;
    return int.tryParse(botId?.toString() ?? '');
  }

  /// The id sent with a file notification: the `classFiles` doc id,
  /// or the bot file id as a string when there is no document.
  String get _notificationFileId {
    final id = widget.file['id']?.toString() ?? '';
    if (id.isNotEmpty) return id;
    final botId = _botFileId;
    return botId?.toString() ?? '';
  }

  @override
  void dispose() {
    _pdfController?.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<Uint8List> _fetchBytes() async {
    if (_source == 'storage') {
      final url = (widget.file['downloadUrl'] as String?) ?? '';
      if (url.isEmpty) {
        throw Exception('رابط الملف غير متوفر.');
      }
      final res = await http.get(Uri.parse(url));
      if (res.statusCode != 200) {
        throw Exception('تعذّر تنزيل الملف (${res.statusCode}).');
      }
      return res.bodyBytes;
    }
    final id = _botFileId;
    if (id == null) throw Exception('معرّف الملف غير متوفر.');
    final bytes = await widget.api.downloadFile(id);
    return Uint8List.fromList(bytes);
  }

  Future<Uint8List> _loadBytes() =>
      widget.bytesLoader?.call(widget.file) ?? _fetchBytes();

  Future<void> _load() async {
    try {
      final bytes = await _loadBytes();
      PdfController? pdfController;
      if (_kind == _ViewerKind.pdf) {
        // pdfx opens the PDF straight from memory — no temp file
        // is needed for the in-app view.
        pdfController = PdfController(
          document: PdfDocument.openData(bytes),
        );
      }
      if (!mounted) return;
      setState(() {
        _bytes = bytes;
        _pdfController = pdfController;
        _loading = false;
      });
      widget.onBytes?.call(bytes, _fileName);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_title, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(
            onPressed: _downloadViaApi,
            icon: const Icon(Icons.download_rounded),
            tooltip: 'تنزيل',
          ),
          IconButton(
            onPressed: _showNotifyAdminSheet,
            icon: const Icon(Icons.flag_rounded),
            tooltip: 'إبلاغ الأدمن',
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ListView(
                  padding: const EdgeInsets.all(24),
                  children: [
                    EmptyState(
                      icon: Icons.error_outline_rounded,
                      title: 'تعذّر فتح الملف.',
                      subtitle: _error,
                    ),
                    const SizedBox(height: 12),
                    if (_source == 'storage' &&
                        ((widget.file['downloadUrl'] as String?) ?? '')
                            .isNotEmpty)
                      SecondaryButton(
                        label: 'فتح الرابط في المتصفح',
                        icon: Icons.open_in_new_rounded,
                        onPressed: () async {
                          final uri = Uri.tryParse(
                            widget.file['downloadUrl'] as String,
                          );
                          if (uri != null) {
                            await launchUrl(
                              uri,
                              mode: LaunchMode.externalApplication,
                            );
                          }
                        },
                      ),
                  ],
                )
              : _buildBody(scheme),
    );
  }

  Widget _buildBody(ColorScheme scheme) {
    switch (_kind) {
      case _ViewerKind.image:
        return InteractiveViewer(
          child: Center(
            child: _bytes == null
                ? const EmptyState(
                    icon: Icons.image_outlined,
                    title: 'تعذّر عرض الصورة.',
                  )
                : Image.memory(_bytes!, fit: BoxFit.contain),
          ),
        );
      case _ViewerKind.pdf:
        if (_pdfController == null) {
          return _infoCard(
            icon: Icons.picture_as_pdf_rounded,
            title: 'ملف PDF',
            subtitle: 'تعذّر تجهيز الملف للعرض الداخلي — جرّب تنزيله.',
          );
        }
        return Column(
          children: [
            Expanded(
              child: PdfView(
                controller: _pdfController!,
                // Vertical paging, like the previous viewer.
                scrollDirection: Axis.vertical,
                onDocumentLoaded: (doc) {
                  if (mounted) setState(() => _pdfPages = doc.pagesCount);
                },
                // pdfx reports 1-based page numbers.
                onPageChanged: (page) {
                  if (mounted) setState(() => _pdfPage = page);
                },
                onDocumentError: (error) {
                  if (mounted) {
                    setState(
                      () => _error = 'تعذّر عرض ملف PDF: $error',
                    );
                  }
                },
              ),
            ),
            if (_pdfPages > 1)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 10),
                color: scheme.surfaceContainerLowest,
                child: Center(
                  child: Text(
                    'صفحة $_pdfPage من $_pdfPages',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
              ),
          ],
        );
      case _ViewerKind.other:
        return _infoCard(
          icon: Icons.insert_drive_file_rounded,
          title: _fileName.isNotEmpty ? _fileName : _title,
          subtitle:
              'هذا النوع من الملفات لا يُعرض داخل التطبيق — نزّله لفتحه بتطبيق آخر.',
        );
    }
  }

  Widget _infoCard({
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final file = widget.file;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ClassroomCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .secondary
                          .withValues(alpha: 0.12),
                      borderRadius:
                          BorderRadius.circular(AppTokens.radiusField),
                    ),
                    child: Icon(
                      icon,
                      color: Theme.of(context).colorScheme.secondary,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(fontWeight: FontWeight.bold),
                        ),
                        Text(
                          '${file['subject'] ?? ''} • ${file['uploaderName'] ?? ''}',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                        Text(
                          _source == 'storage'
                              ? 'مرفوع إلى التخزين السحابي'
                              : 'ملف من البوت',
                          style: Theme.of(context)
                              .textTheme
                              .bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(subtitle),
              const SizedBox(height: 16),
              PrimaryButton(
                label: 'تنزيل الملف',
                icon: Icons.download_rounded,
                onPressed: _downloadAgain,
              ),
              const SizedBox(height: 12),
              SecondaryButton(
                label: 'إبلاغ الأدمن',
                icon: Icons.flag_rounded,
                onPressed: _showNotifyAdminSheet,
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// «تنزيل» = حفظ نسخة في المجلد المؤقت ثم مشاركتها عبر ورقة
  /// المشاركة (حفظ في التنزيلات / فتح بتطبيق آخر). على الجهاز
  /// الحقيقي هذه هي الطريقة المتاحة دون صلاحيات تخزين إضافية.
  /// «تنزيل» = حفظ نسخة في المجلد المؤقت ثم مشاركتها عبر ورقة
  /// المشاركة (حفظ في التنزيلات / فتح بتطبيق آخر). على الجهاز
  /// الحقيقي هذه هي الطريقة المتاحة دون صلاحيات تخزين إضافية.
  /// يستخدم البايتات المحمّلة already (يعمل لملفات البوت والتخزين).
  Future<void> _downloadAgain() async {
    try {
      final bytes = _bytes ?? await _loadBytes();
      widget.onBytes?.call(bytes, _fileName);
      final dir = await getTemporaryDirectory();
      final name = _fileName.isNotEmpty
          ? _fileName
          : '3am3_file_${DateTime.now().millisecondsSinceEpoch}';
      final path = '${dir.path}/$name';
      await File(path).writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path, name: name)], text: _title),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.toString().replaceFirst('Exception: ', '')),
          backgroundColor: Theme.of(context).colorScheme.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _showSnackBar(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: isError
            ? Theme.of(context).colorScheme.error
            : null,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  /// «تنزيل» من البوت: ينزّل الملف عبر `api.downloadFile(botFileId)`
  /// ويحفظه في مجلد مستندات التطبيق ثم يفتح ورقة المشاركة
  /// (حفظ في التنزيلات / فتح بتطبيق آخر). ملف بلا `botFileId`
  /// غير قابل للتنزيل بهذه الطريقة.
  Future<void> _downloadViaApi() async {
    final id = _botFileId;
    if (id == null) {
      _showSnackBar('هذا الملف غير قابل للتنزيل.');
      return;
    }
    try {
      final bytes = await widget.api.downloadFile(id);
      final dir = await getApplicationDocumentsDirectory();
      final name = _fileName.isNotEmpty
          ? _fileName
          : '3am3_file_${DateTime.now().millisecondsSinceEpoch}';
      final path = '${dir.path}/$name';
      await File(path).writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(files: [XFile(path, name: name)], text: _title),
      );
      if (mounted) showSuccessOverlay(context, message: 'تم تنزيل الملف.');
    } catch (e) {
      _showSnackBar(
        e.toString().replaceFirst('Exception: ', ''),
        isError: true,
      );
    }
  }

  /// Opens the «إبلاغ الأدمن» bottom sheet: a type choice
  /// (request = 'أريد هذا الملف' / report = 'بلاغ عن الملف') plus
  /// a message field, then sends it through the notifications
  /// service.
  Future<void> _showNotifyAdminSheet() async {
    final service = widget.notificationsService;
    if (service == null) {
      _showSnackBar('خدمة الإشعارات غير متاحة حالياً.');
      return;
    }
    final sent = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (sheetContext) {
        var type = FileNotificationType.request;
        final messageController = TextEditingController();
        var sending = false;
        return StatefulBuilder(
          builder: (context, setSheetState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 16,
                bottom: MediaQuery.of(sheetContext).viewInsets.bottom + 16,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'إبلاغ الأدمن',
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _title,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context)
                              .colorScheme
                              .onSurfaceVariant,
                        ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      ChoiceChip(
                        label: const Text('أريد هذا الملف'),
                        selected: type == FileNotificationType.request,
                        onSelected: sending
                            ? null
                            : (_) => setSheetState(
                                  () =>
                                      type = FileNotificationType.request,
                                ),
                      ),
                      const SizedBox(width: 8),
                      ChoiceChip(
                        label: const Text('بلاغ عن الملف'),
                        selected: type == FileNotificationType.report,
                        onSelected: sending
                            ? null
                            : (_) => setSheetState(
                                  () => type = FileNotificationType.report,
                                ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: messageController,
                    enabled: !sending,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'رسالتك',
                      hintText: 'اكتب رسالتك للأدمن…',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 16),
                  PrimaryButton(
                    label: 'إرسال',
                    icon: Icons.send_rounded,
                    isLoading: sending,
                    onPressed: sending
                        ? null
                        : () async {
                            final message = messageController.text.trim();
                            if (message.isEmpty) {
                              ScaffoldMessenger.of(sheetContext).showSnackBar(
                                const SnackBar(
                                  content: Text('اكتب رسالتك أولاً.'),
                                ),
                              );
                              return;
                            }
                            setSheetState(() => sending = true);
                            try {
                              await service.notifyAdmin(
                                fileId: _notificationFileId,
                                fileTitle: _title,
                                type: type,
                                message: message,
                              );
                              if (sheetContext.mounted) {
                                Navigator.of(sheetContext).pop(true);
                              }
                            } catch (e) {
                              setSheetState(() => sending = false);
                              if (sheetContext.mounted) {
                                ScaffoldMessenger.of(sheetContext)
                                    .showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      e
                                          .toString()
                                          .replaceFirst('Exception: ', ''),
                                    ),
                                    backgroundColor: Theme.of(sheetContext)
                                        .colorScheme
                                        .error,
                                  ),
                                );
                              }
                            }
                          },
                  ),
                ],
              ),
            );
          },
        );
      },
    );
    if (sent == true) {
      if (mounted) {
        showSuccessOverlay(context, message: 'تم إرسال الإبلاغ إلى الأدمن.');
      }
    }
  }
}
