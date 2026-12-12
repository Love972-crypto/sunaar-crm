import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../core/snackbars.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';

/// Shared private attachment picker: choose -> presign -> direct R2 PUT ->
/// server HEAD-confirm. The returned attachment IDs are safe to claim in the
/// later asset lifecycle mutation.
Future<List<AssetAttachmentValue>?> pickAndUploadAssetAttachments(
  BuildContext context, {
  required AssetApi api,
  required String assetTypeId,
  required AssetFieldDefinition field,
  required List<AssetAttachmentValue> current,
}) async {
  final maxCount = field.validation.maxFileCount ?? 1;
  if (current.length >= maxCount) {
    AppSnack.warning(context, 'The attachment limit has been reached.');
    return current;
  }

  final extensions = _extensions(field);
  final selected = await openFile(
    acceptedTypeGroups: [
      XTypeGroup(
        label: field.type == AssetFieldType.image ? 'Images' : 'Documents',
        extensions: extensions,
      ),
    ],
  );
  if (selected == null || !context.mounted) return null;

  final bytes = await selected.readAsBytes();
  final maxSize = field.validation.maxFileSizeMb;
  if (maxSize != null && bytes.length > maxSize * 1024 * 1024) {
    if (context.mounted) {
      AppSnack.error(context, 'The selected file exceeds the allowed size.');
    }
    return current;
  }

  final contentType = _contentType(selected.name);
  final allowed = field.validation.allowedFileTypes
      .map((value) => value.toLowerCase())
      .toSet();
  if (allowed.isNotEmpty && !allowed.contains(contentType.toLowerCase())) {
    if (context.mounted) {
      AppSnack.error(context, 'This file type is not allowed.');
    }
    return current;
  }

  try {
    final definitionId = field.definitionId ?? field.id;
    final presign = await api.presignAttachment(
      assetTypeId: assetTypeId,
      fieldId: definitionId,
      fileName: selected.name,
      contentType: contentType,
      sizeBytes: bytes.length,
    );
    await api.uploadAttachmentBytes(presign, bytes);
    final attachment = await api.confirmAttachment(
      presign: presign,
      fieldId: definitionId,
    );
    return [...current, attachment];
  } catch (_) {
    if (context.mounted) {
      AppSnack.error(context, 'Could not upload the attachment. Try again.');
    }
    return current;
  }
}

List<String> _extensions(AssetFieldDefinition field) {
  if (field.type == AssetFieldType.image) {
    return const ['jpg', 'jpeg', 'png', 'webp'];
  }
  final allowed = field.validation.allowedFileTypes;
  if (allowed.isEmpty) {
    return const ['pdf', 'jpg', 'jpeg', 'png', 'webp'];
  }
  final extensions = allowed.map(_extensionForMime).whereType<String>().toSet();
  return extensions.isEmpty
      ? const ['pdf', 'jpg', 'jpeg', 'png', 'webp']
      : extensions.toList();
}

String? _extensionForMime(String mime) => switch (mime.toLowerCase()) {
  'application/pdf' => 'pdf',
  'image/jpeg' => 'jpg',
  'image/png' => 'png',
  'image/webp' => 'webp',
  'application/msword' => 'doc',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document' =>
    'docx',
  _ => null,
};

String _contentType(String fileName) {
  final extension = fileName.toLowerCase().split('.').last;
  return switch (extension) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    'pdf' => 'application/pdf',
    'doc' => 'application/msword',
    'docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    _ => 'application/octet-stream',
  };
}
