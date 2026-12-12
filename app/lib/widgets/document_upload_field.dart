import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/document_api.dart';
import 'app_button.dart';

/// Max KYC document size accepted client-side (the presign has no size enforcement).
const int _kMaxDocBytes = 10 * 1024 * 1024; // 10 MB

/// Allowed upload content-types — KYC docs are scans / photos / PDFs ONLY. Mirrors the
/// backend allow-list (src/routes/userDocuments.js `EXT`): no SVG, no video.
const Map<String, String> _docExt2ct = {
  'pdf': 'application/pdf',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'webp': 'image/webp',
};

/// Thrown when the user picked a document we can't accept (type / size). Mirrors
/// [ImagePickError] (upload_api.dart) — surfaces as a warning snackbar, not an error.
class DocumentPickError implements Exception {
  DocumentPickError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A picked document ready to upload.
class _PickedDocument {
  const _PickedDocument({
    required this.bytes,
    required this.contentType,
    required this.name,
  });
  final Uint8List bytes;
  final String
  contentType; // application/pdf | image/png | image/jpeg | image/webp
  final String name;
}

/// Open the native file picker filtered to PDF / image. Returns null if cancelled.
/// Throws [DocumentPickError] for an unsupported type or an over-size file. Mirrors
/// `pickImage()` (upload_api.dart) with PDF added to the group.
Future<_PickedDocument?> _pickDocument() async {
  const group = XTypeGroup(
    label: 'PDF or image',
    extensions: ['pdf', 'png', 'jpg', 'jpeg', 'webp'],
    mimeTypes: ['application/pdf', 'image/png', 'image/jpeg', 'image/webp'],
    uniformTypeIdentifiers: [
      'com.adobe.pdf',
      'public.png',
      'public.jpeg',
      'org.webmproject.webp',
    ],
  );
  final file = await openFile(acceptedTypeGroups: [group]);
  if (file == null) return null;
  final ext = file.name.contains('.')
      ? file.name.split('.').last.toLowerCase()
      : '';
  final ct = _docExt2ct[ext];
  if (ct == null) {
    throw DocumentPickError('Use a PDF, PNG, JPG or WEBP file.');
  }
  final bytes = await file.readAsBytes();
  if (bytes.isEmpty) throw DocumentPickError('That file looks empty.');
  if (bytes.length > _kMaxDocBytes) {
    throw DocumentPickError('Document is too large — keep it under 10 MB.');
  }
  return _PickedDocument(bytes: bytes, contentType: ct, name: file.name);
}

/// A self-contained KYC document upload slot for ONE catalog document-type.
///
/// Mirrors [ImageUploadField] (the brand/avatar control): one "Upload" action that runs
/// pick → presign → PUT-to-R2 → confirm under a single busy state, surfacing errors as a
/// snackbar. The transport leg reuses [DocumentApi]'s three primitives exactly as the
/// image field reuses [UploadApi]: `presignDoc` (bearer Dio) → `uploadBytes` (bare PUT to
/// R2) → `createDoc` (persist the row).
///
/// Two things differ from the image field, by design:
///   1. These are statutory PII (Aadhaar/PAN/…), so they go to the PRIVATE R2 bucket and
///      there is NO public URL to hand back. On success we call [onUploaded] (no argument)
///      so the parent re-lists the employee's documents, rather than `onChanged(url)`.
///   2. The slot is keyed by the target [userId] + the [docTypeId] it uploads for.
///
/// There is no "Remove" here: deletion is a per-uploaded-document action owned by the
/// Documents tab (DELETE /v1/users/:id/documents/:docId), not by an empty upload slot.
class DocumentUploadField extends StatefulWidget {
  const DocumentUploadField({
    super.key,
    required this.userId, // the EMPLOYEE the document belongs to
    required this.docTypeId, // the catalog document-type this slot uploads for
    required this.onUploaded, // Future<void> Function() — parent re-lists on success
    this.label = 'Upload',
    this.enabled = true,
  });

  final String userId;
  final String docTypeId;
  final Future<void> Function() onUploaded;
  final String label;
  final bool enabled;

  @override
  State<DocumentUploadField> createState() => _DocumentUploadFieldState();
}

class _DocumentUploadFieldState extends State<DocumentUploadField> {
  bool _busy = false;

  Future<void> _pickAndUpload() async {
    if (_busy) return;
    final api = context.read<DocumentApi>();
    setState(() => _busy = true);
    try {
      final picked = await _pickDocument();
      if (picked == null) return; // user cancelled — no error
      final presign = await api.presignDoc(
        widget.userId,
        docTypeId: widget.docTypeId,
        fileName: picked.name,
        contentType: picked.contentType,
      );
      await api.uploadBytes(
        presign.uploadUrl,
        presign.contentType,
        picked.bytes,
      );
      await api.createDoc(
        widget.userId,
        docTypeId: widget.docTypeId,
        fileName: picked.name,
        r2Key: presign.key,
      );
      await widget.onUploaded();
    } on DocumentPickError catch (e) {
      if (mounted) AppSnack.warning(context, e.message);
    } on DioException catch (e) {
      if (mounted) AppSnack.error(context, _dioMsg(e));
    } catch (_) {
      if (mounted)
        AppSnack.error(
          context,
          'Could not upload the document. Please try again.',
        );
    } finally {
      if (mounted) setState(() => _busy = false);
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
        return 'Documents aren\'t available yet — the HR tables haven\'t been set up.';
      case 'forbidden':
        return 'You don\'t have permission to upload this document.';
      case 'unsupported_media_type':
        return 'That file type can\'t be stored. Use a PDF, PNG, JPG or WEBP.';
      case 'invalid_doc_type':
        return 'That document type is no longer available.';
      case 'invalid_body':
      case 'invalid_key':
        return 'That document could not be saved.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Could not reach the server. Is the backend running?';
    }
    return 'Could not upload the document. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    final preview = Container(
      width: 56,
      height: 56,
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: Icon(
              Icons.upload_file_outlined,
              size: 24,
              color: colors.fieldIconIdle,
            ),
          ),
          if (_busy)
            Container(
              color: Colors.black.withValues(alpha: 0.35),
              child: const Center(child: _MiniSpinner(light: true)),
            ),
        ],
      ),
    );

    final actions = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppButton(
          label: widget.label,
          icon: Icons.upload_outlined,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: widget.enabled && !_busy ? _pickAndUpload : null,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'PDF, PNG, JPG or WEBP · up to 10 MB',
          style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
        ),
      ],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        preview,
        const SizedBox(width: AppSpacing.lg),
        Expanded(child: actions),
      ],
    );
  }
}

class _MiniSpinner extends StatelessWidget {
  const _MiniSpinner({this.light = false});
  final bool light;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 22,
    height: 22,
    child: CircularProgressIndicator(
      strokeWidth: 2.4,
      color: light ? Colors.white : AppColors.primary,
    ),
  );
}
