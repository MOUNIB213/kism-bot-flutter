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
// silently: «تنزيل» saves a copy to the temp folder and opens the
// platform share sheet (save to Downloads / open in another app).
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:pdfx/pdfx.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/api_service.dart';
import '../theme/app_theme.dart';
import '../widgets/classroom_widgets.dart';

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
class FileViewerScreen extends StatefulWidget {
  final Map<String, dynamic> file;
  final KismApiService api;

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
    final botId = widget.file['botFileId'];
    final id = botId is int
        ? botId
        : int.tryParse(botId?.toString() ?? '');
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
          if (_bytes != null)
            IconButton(
              onPressed: _downloadAgain,
              icon: const Icon(Icons.download_rounded),
              tooltip: 'تنزيل',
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
            ],
          ),
        ),
      ],
    );
  }

  /// «تنزيل» = حفظ نسخة في المجلد المؤقت ثم مشاركتها عبر ورقة
  /// المشاركة (حفظ في التنزيلات / فتح بتطبيق آخر). على الجهاز
  /// الحقيقي هذه هي الطريقة المتاحة دون صلاحيات تخزين إضافية.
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
}
