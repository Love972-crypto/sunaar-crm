import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/tenant_documents_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_error_state.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'empty_state.dart';

/// Max legal-document size accepted client-side (the presign has no size enforcement).
const int _kMaxTenantDocBytes =
    15 * 1024 * 1024; // 15 MB — signed PDFs can run large

/// Allowed upload content-types — legal docs are PDFs / Word / scans ONLY. Mirrors the backend
/// allow-list (src/routes/tenantDocuments.js `EXT`): no SVG, no executables.
const Map<String, String> _tenantDocExt2ct = {
  'pdf': 'application/pdf',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'doc': 'application/msword',
  'docx':
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
};

/// The document-type choices (value ↔ label) for the add dialog. Matches the backend
/// `doc_type` CHECK: dpa_custom | contract_addendum | other.
const List<(String, String)> _tenantDocTypes = [
  ('dpa_custom', 'Data Processing Agreement (DPA)'),
  ('contract_addendum', 'Contract addendum'),
  ('other', 'Other legal document'),
];

/// A picked legal document ready to upload.
class _PickedDoc {
  const _PickedDoc({
    required this.bytes,
    required this.contentType,
    required this.name,
  });
  final Uint8List bytes;
  final String contentType;
  final String name;
}

/// "Legal & contracts" — an admin-only settings card that lists this tenant's custom legal
/// documents (a signed DPA, contract addenda) and lets an admin upload / download / delete them.
///
/// This is the TENANT-level analogue of the per-employee Documents tab (user_detail_page.dart): the
/// same presign → PUT-to-R2 → confirm upload flow via [TenantDocumentsApi], but scoped to the whole
/// workspace rather than one employee. The bytes live in the PRIVATE R2 bucket — there is no public
/// URL; downloads use a short-lived presigned GET the server mints per request.
///
/// Renders its OWN card chrome (matching settings_page's `_card`) so it can be dropped straight into
/// the settings masonry as one entry. It self-loads on mount and shows its own loading / error /
/// empty states.
class TenantDocumentsCard extends StatefulWidget {
  const TenantDocumentsCard({super.key});

  @override
  State<TenantDocumentsCard> createState() => _TenantDocumentsCardState();
}

class _TenantDocumentsCardState extends State<TenantDocumentsCard> {
  bool _loading = true;
  String? _error;
  List<TenantDocument> _docs = const [];

  bool _adding = false; // add-dialog in-flight upload
  String? _busyDeleteId;
  String? _busyDownloadId;

  @override
  void initState() {
    super.initState();
    // Defer the first load to after the first frame — reading a provider (and kicking off the
    // network call) during mount can race the element tree; a post-frame callback is the safe idiom
    // and keeps render tests that don't supply the provider from hitting a mid-mount read.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final docs = await context.read<TenantDocumentsApi>().list();
      if (!mounted) return;
      setState(() {
        _docs = docs;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = _dioMsg(e);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load documents. Please try again.';
        _loading = false;
      });
    }
  }

  Future<void> _openAddDialog() async {
    if (_adding) return;
    final result = await showAppFormDialog<_AddDocResult>(
      context,
      child: const _AddDocumentDialog(),
    );
    if (result == null || !mounted) return;

    setState(() => _adding = true);
    final api = context.read<TenantDocumentsApi>();
    try {
      final presign = await api.presign(
        docType: result.docType,
        title: result.title,
        fileName: result.file.name,
        contentType: result.file.contentType,
      );
      await api.uploadBytes(
        presign.uploadUrl,
        presign.contentType,
        result.file.bytes,
      );
      await api.createDocument(
        docType: result.docType,
        title: result.title,
        r2Key: presign.key,
        fileName: result.file.name,
        mimeType: result.file.contentType,
        sizeBytes: result.file.bytes.length,
      );
      if (!mounted) return;
      AppSnack.success(context, 'Document uploaded.', title: 'Saved');
      await _load();
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _dioMsg(e));
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not upload the document. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _download(TenantDocument d) async {
    if (_busyDownloadId != null) return;
    setState(() => _busyDownloadId = d.id);
    try {
      // Prefer a fresh short-lived URL (the list's baked one may have expired).
      final url =
          await context.read<TenantDocumentsApi>().downloadUrl(d.id) ??
          d.downloadUrl;
      if (url == null) {
        if (mounted) {
          AppSnack.warning(context, 'Document storage isn\'t set up yet.');
        }
        return;
      }
      final uri = Uri.parse(url);
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (mounted) AppSnack.error(context, 'Could not open the document.');
      }
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _dioMsg(e));
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not open the document.');
    } finally {
      if (mounted) setState(() => _busyDownloadId = null);
    }
  }

  Future<void> _delete(TenantDocument d) async {
    if (_busyDeleteId != null) return;
    final result = await showAppConfirm(
      context,
      title: 'Delete document?',
      message: 'This removes "${d.title}". This can\'t be undone.',
      confirmLabel: 'Delete',
      danger: true,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyDeleteId = d.id);
    try {
      await context.read<TenantDocumentsApi>().delete(d.id);
      if (!mounted) return;
      AppSnack.success(context, 'Document deleted.');
      await _load();
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _dioMsg(e));
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not delete the document. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busyDeleteId = null);
    }
  }

  String _dioMsg(DioException e) {
    final code = e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    switch (code) {
      case 'storage_unconfigured':
        return 'Document storage isn\'t set up yet. Add the R2 private bucket in the backend.';
      case 'not_migrated':
        return 'Legal documents aren\'t available yet — the tenant tables haven\'t been set up.';
      case 'forbidden':
        return 'You don\'t have permission to manage legal documents.';
      case 'unsupported_media_type':
        return 'That file type can\'t be stored. Use a PDF, Word or image file.';
      case 'invalid_key':
      case 'invalid_body':
        return 'That document could not be saved.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Could not reach the server. Is the backend running?';
    }
    return 'Could not load documents. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header (matches settings_page `_card`).
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.xl,
              AppSpacing.xl,
              AppSpacing.lg,
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.12),
                    ),
                  ),
                  child: const Icon(
                    Icons.gavel_outlined,
                    size: 20,
                    color: AppColors.primary,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Legal & contracts',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Your signed DPA and contract addenda (private).',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                AppButton(
                  label: 'Add',
                  icon: Icons.upload_file_outlined,
                  variant: AppButtonVariant.secondary,
                  loading: _adding,
                  onPressed: _adding ? null : _openAddDialog,
                ),
              ],
            ),
          ),
          Divider(height: 1, color: colors.softBorder),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: _content(),
          ),
        ],
      ),
    );
  }

  Widget _content() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
      );
    }
    if (_error != null) {
      return AppErrorState(
        message: _error!,
        scrollable: false,
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
        onRetry: _load,
      );
    }
    if (_docs.isEmpty) {
      return const EmptyState(
        icon: Icons.folder_open_outlined,
        title: 'No documents yet',
        message:
            'Upload your signed DPA or a contract addendum to keep it with your workspace.',
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _docs.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          _docRow(_docs[i]),
        ],
      ],
    );
  }

  Widget _docRow(TenantDocument d) {
    final colors = context.colors;
    final variant = switch (d.docType) {
      'dpa_custom' => AppChipVariant.info,
      'contract_addendum' => AppChipVariant.success,
      _ => AppChipVariant.neutral,
    };
    final downloading = _busyDownloadId == d.id;
    final deleting = _busyDeleteId == d.id;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm + 2,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Row(
        children: [
          Icon(
            Icons.description_outlined,
            size: 20,
            color: colors.fieldIconIdle,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  d.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    AppChip(
                      label: d.docTypeLabel,
                      variant: variant,
                      dense: true,
                    ),
                    if (d.createdAt != null)
                      Text(
                        'Uploaded ${formatDate(d.createdAt)}',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          IconButton(
            tooltip: 'Download',
            onPressed: downloading || deleting ? null : () => _download(d),
            icon: downloading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : Icon(
                    Icons.download_outlined,
                    size: 20,
                    color: colors.textSecondary,
                  ),
          ),
          IconButton(
            tooltip: 'Delete',
            onPressed: downloading || deleting ? null : () => _delete(d),
            icon: deleting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2.2),
                  )
                : Icon(Icons.delete_outline, size: 20, color: AppColors.error),
          ),
        ],
      ),
    );
  }
}

/// The result of the add-document dialog: the chosen type + title + the picked file bytes.
class _AddDocResult {
  const _AddDocResult({
    required this.docType,
    required this.title,
    required this.file,
  });
  final String docType;
  final String title;
  final _PickedDoc file;
}

/// A compact centered dialog to add ONE legal document: pick a type, name it, choose a file.
/// The heavy lifting (presign → PUT → confirm) happens in the parent once this pops a result, so a
/// slow upload doesn't block the dialog's own state.
class _AddDocumentDialog extends StatefulWidget {
  const _AddDocumentDialog();

  @override
  State<_AddDocumentDialog> createState() => _AddDocumentDialogState();
}

class _AddDocumentDialogState extends State<_AddDocumentDialog> {
  final _titleCtrl = TextEditingController();
  String _docType = _tenantDocTypes.first.$1;
  _PickedDoc? _file;
  String? _fileError;

  @override
  void dispose() {
    _titleCtrl.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    setState(() => _fileError = null);
    try {
      final picked = await _pickPickedDoc();
      if (picked == null) return; // cancelled
      setState(() => _file = picked);
    } on FormatException catch (e) {
      setState(() => _fileError = e.message);
    } catch (_) {
      setState(() => _fileError = 'Could not read that file. Try another.');
    }
  }

  // Reuse the parent's picker logic without depending on the parent State: a tiny copy that shares
  // the same allow-list + limits. (Kept local so the dialog is self-contained.)
  Future<_PickedDoc?> _pickPickedDoc() async {
    const group = XTypeGroup(
      label: 'PDF, Word or image',
      extensions: ['pdf', 'doc', 'docx', 'png', 'jpg', 'jpeg'],
      mimeTypes: [
        'application/pdf',
        'application/msword',
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        'image/png',
        'image/jpeg',
      ],
      uniformTypeIdentifiers: [
        'com.adobe.pdf',
        'com.microsoft.word.doc',
        'org.openxmlformats.wordprocessingml.document',
        'public.png',
        'public.jpeg',
      ],
    );
    final file = await openFile(acceptedTypeGroups: [group]);
    if (file == null) return null;
    final ext = file.name.contains('.')
        ? file.name.split('.').last.toLowerCase()
        : '';
    final ct = _tenantDocExt2ct[ext];
    if (ct == null) {
      throw const FormatException('Use a PDF, Word or image file.');
    }
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) throw const FormatException('That file looks empty.');
    if (bytes.length > _kMaxTenantDocBytes) {
      throw const FormatException(
        'Document is too large — keep it under 15 MB.',
      );
    }
    return _PickedDoc(bytes: bytes, contentType: ct, name: file.name);
  }

  void _submit() {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      setState(() {}); // trigger the field validator paint
      return;
    }
    if (_file == null) {
      setState(() => _fileError = 'Choose a file to upload.');
      return;
    }
    Navigator.of(
      context,
    ).pop(_AddDocResult(docType: _docType, title: title, file: _file!));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Add legal document',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                AppSearchableSelect<String>(
                  value: _docType,
                  label: 'Type',
                  icon: Icons.category_outlined,
                  items: [
                    for (final (v, l) in _tenantDocTypes)
                      AppSearchableItem(v, l),
                  ],
                  onChanged: (v) =>
                      setState(() => _docType = v ?? _tenantDocTypes.first.$1),
                ),
                const SizedBox(height: AppSpacing.md),
                AppTextField(
                  controller: _titleCtrl,
                  label: 'Title',
                  icon: Icons.title_outlined,
                  hint: 'e.g. Signed DPA — Acme Corp (2026)',
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _submit(),
                ),
                const SizedBox(height: AppSpacing.md),
                // File picker row.
                InkWell(
                  onTap: _pick,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.md,
                      vertical: 14,
                    ),
                    decoration: BoxDecoration(
                      color: colors.surfaceMuted,
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: _fileError != null
                            ? AppColors.error
                            : colors.border,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          _file == null
                              ? Icons.attach_file_outlined
                              : Icons.check_circle_outline,
                          size: 18,
                          color: _file == null
                              ? colors.fieldIconIdle
                              : AppColors.success,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Text(
                            _file?.name ?? 'Choose a file (PDF, Word or image)',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: _file == null
                                  ? colors.textSecondary
                                  : colors.textPrimary,
                              fontSize: 13.5,
                              fontWeight: _file == null
                                  ? FontWeight.w500
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (_fileError != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    _fileError!,
                    style: const TextStyle(
                      color: AppColors.errorInk,
                      fontSize: 12,
                    ),
                  ),
                ] else ...[
                  const SizedBox(height: 6),
                  Text(
                    'PDF, Word or image · up to 15 MB · stored privately.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 11.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        HrmsClayControlBar(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.sm,
            AppSpacing.xl,
            AppSpacing.xl,
          ),
          child: Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Upload',
                  keepLabelOnMobile: true,
                  onPressed: _submit,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
