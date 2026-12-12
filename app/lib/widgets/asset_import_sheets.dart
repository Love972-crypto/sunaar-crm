import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../core/date_format.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_error_state.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';
import 'form_section.dart';

const int _assetImportPageSize = 50;
const int _maxAssetImportBytes = 25 * 1024 * 1024;
const String _skipImportTarget = '';

typedef AssetImportFilePicker = Future<AssetImportFile?> Function();
typedef AssetImportErrorCsvOpener = Future<void> Function(String importId);

/// API boundary used by the import sheets. Keeping the widgets behind this
/// narrow contract makes the complete upload/mapping/error flow testable while
/// [AssetApiImportGateway] remains the production implementation.
abstract interface class AssetImportGateway {
  Future<AssetImportUploadTicket> createAndUpload({
    required AssetType assetType,
    required AssetImportFile file,
  });

  Future<Map<String, dynamic>> preview(
    String importId,
    Map<String, String> mapping,
  );

  Future<Map<String, dynamic>> finalize(String importId);

  Future<AssetPage<Map<String, dynamic>>> history({
    int page = 1,
    int limit = _assetImportPageSize,
  });

  Future<void> undo(String importId);
}

class AssetApiImportGateway implements AssetImportGateway {
  const AssetApiImportGateway(this.api);

  final AssetApi api;

  @override
  Future<AssetImportUploadTicket> createAndUpload({
    required AssetType assetType,
    required AssetImportFile file,
  }) async {
    try {
      final response = await api.createImport(
        assetTypeId: assetType.id,
        fileName: file.name,
        contentType: file.contentType,
        sizeBytes: file.sizeBytes,
      );
      final ticket = AssetImportUploadTicket.fromJson(response);
      if (ticket.id.isEmpty || ticket.uploadUrl.isEmpty) {
        throw const AssetImportException(
          'invalid_upload_ticket',
          'The upload could not be prepared. Try again.',
        );
      }
      await api.uploadAttachmentBytes(
        AssetAttachmentPresign(
          uploadUrl: ticket.uploadUrl,
          r2Key: ticket.r2Key,
          fileName: file.name,
          contentType: ticket.contentType.isEmpty
              ? file.contentType
              : ticket.contentType,
          sizeBytes: file.sizeBytes,
        ),
        file.bytes,
      );
      return ticket;
    } catch (error) {
      throw _asImportException(error);
    }
  }

  @override
  Future<Map<String, dynamic>> preview(
    String importId,
    Map<String, String> mapping,
  ) async {
    try {
      return await api.previewImport(importId, mapping: mapping);
    } catch (error) {
      throw _asImportException(error);
    }
  }

  @override
  Future<Map<String, dynamic>> finalize(String importId) async {
    try {
      return await api.finalizeImport(importId);
    } catch (error) {
      throw _asImportException(error);
    }
  }

  @override
  Future<AssetPage<Map<String, dynamic>>> history({
    int page = 1,
    int limit = _assetImportPageSize,
  }) async {
    try {
      return await api.importHistory(page: page, limit: limit);
    } catch (error) {
      throw _asImportException(error);
    }
  }

  @override
  Future<void> undo(String importId) async {
    try {
      await api.undoImport(importId);
    } catch (error) {
      throw _asImportException(error);
    }
  }

  AssetImportException _asImportException(Object error) {
    if (error is AssetImportException) return error;
    final code = AssetApi.errorCode(error);
    return AssetImportException(
      code.isEmpty ? 'asset_import_failed' : code,
      assetImportErrorMessage(code),
      cause: error,
    );
  }
}

@immutable
class AssetImportException implements Exception {
  const AssetImportException(this.code, this.message, {this.cause});

  final String code;
  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

@immutable
class AssetImportFile {
  const AssetImportFile({
    required this.name,
    required this.bytes,
    this.contentType = 'text/csv',
  });

  final String name;
  final Uint8List bytes;
  final String contentType;

  int get sizeBytes => bytes.length;
}

@immutable
class AssetImportUploadTicket {
  const AssetImportUploadTicket({
    required this.id,
    required this.uploadUrl,
    required this.r2Key,
    required this.contentType,
    required this.schemaVersionId,
  });

  final String id;
  final String uploadUrl;
  final String r2Key;
  final String contentType;
  final String schemaVersionId;

  factory AssetImportUploadTicket.fromJson(Map<String, dynamic> json) =>
      AssetImportUploadTicket(
        id: _string(json['id']),
        uploadUrl: _string(json['upload_url']),
        r2Key: _string(json['r2_key']),
        contentType: _string(json['content_type'], fallback: 'text/csv'),
        schemaVersionId: _string(json['schema_version_id']),
      );
}

@immutable
class AssetImportTarget {
  const AssetImportTarget({
    required this.target,
    required this.label,
    this.required = false,
    this.fieldId,
    this.fieldType,
  });

  final String target;
  final String label;
  final bool required;
  final String? fieldId;
  final String? fieldType;

  factory AssetImportTarget.fromJson(Map<String, dynamic> json) =>
      AssetImportTarget(
        target: _string(json['target']),
        label: _string(json['label'], fallback: 'Unnamed field'),
        required: json['required'] == true,
        fieldId: _nullableString(json['field_id']),
        fieldType: _nullableString(json['field_type']),
      );
}

@immutable
class AssetImportErrorView {
  const AssetImportErrorView({
    this.row,
    this.field,
    required this.code,
    required this.message,
  });

  final int? row;
  final String? field;
  final String code;
  final String message;

  factory AssetImportErrorView.fromJson(Map<String, dynamic> json) {
    final code = _string(json['code'], fallback: 'invalid_value');
    return AssetImportErrorView(
      row: _integer(json['row'] ?? json['row_number']),
      field: _nullableString(json['field_id'] ?? json['field']),
      code: code,
      message: _string(
        json['message'],
        fallback: _validationErrorMessage(code),
      ),
    );
  }
}

@immutable
class AssetImportPreviewRow {
  const AssetImportPreviewRow({
    required this.row,
    required this.assetCode,
    this.branchId,
    this.location,
    this.openingQuantity,
  });

  final int row;
  final String assetCode;
  final String? branchId;
  final String? location;
  final num? openingQuantity;

  factory AssetImportPreviewRow.fromJson(Map<String, dynamic> json) =>
      AssetImportPreviewRow(
        row: _integer(json['row']) ?? 0,
        assetCode: _string(json['asset_code'], fallback: '—'),
        branchId: _nullableString(json['branch_id']),
        location: _nullableString(json['location']),
        openingQuantity: _number(json['opening_quantity']),
      );
}

@immutable
class AssetImportPreview {
  const AssetImportPreview({
    required this.id,
    required this.headers,
    required this.targets,
    required this.suggestedMapping,
    required this.rows,
    required this.errors,
    required this.total,
    required this.valid,
    required this.blockingErrors,
    required this.canFinalize,
  });

  final String id;
  final List<String> headers;
  final List<AssetImportTarget> targets;
  final Map<String, String> suggestedMapping;
  final List<AssetImportPreviewRow> rows;
  final List<AssetImportErrorView> errors;
  final int total;
  final int valid;
  final int blockingErrors;
  final bool canFinalize;

  factory AssetImportPreview.fromJson(Map<String, dynamic> json) {
    final suggestions = <String, String>{};
    final rawSuggestions = json['suggested_mapping'];
    if (rawSuggestions is Map) {
      for (final entry in rawSuggestions.entries) {
        final header = _string(entry.key);
        final target = _string(entry.value);
        if (header.isNotEmpty && target.isNotEmpty) {
          suggestions[header] = target;
        }
      }
    }
    return AssetImportPreview(
      id: _string(json['id']),
      headers: _stringList(json['headers']),
      targets: _mapList(json['targets'])
          .map(AssetImportTarget.fromJson)
          .where((target) => target.target.isNotEmpty)
          .toList(growable: false),
      suggestedMapping: suggestions,
      rows: _mapList(
        json['preview'],
      ).map(AssetImportPreviewRow.fromJson).toList(growable: false),
      errors: _mapList(
        json['errors'],
      ).map(AssetImportErrorView.fromJson).toList(growable: false),
      total: _integer(json['total']) ?? 0,
      valid: _integer(json['valid']) ?? 0,
      blockingErrors: _integer(json['blocking_errors']) ?? 0,
      canFinalize: json['can_finalize'] == true,
    );
  }
}

@immutable
class AssetImportRunView {
  const AssetImportRunView({
    required this.id,
    required this.status,
    required this.fileName,
    required this.fileSize,
    required this.rowsTotal,
    required this.rowsImported,
    required this.rowsErrored,
    required this.metadata,
    required this.undoable,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String status;
  final String fileName;
  final int fileSize;
  final int rowsTotal;
  final int rowsImported;
  final int rowsErrored;
  final Map<String, dynamic> metadata;
  final bool undoable;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  String get assetTypeName =>
      _string(metadata['asset_type_name'], fallback: 'Asset type unavailable');

  String get schemaVersion => _string(metadata['schema_version_number']);

  bool get hasErrors =>
      rowsErrored > 0 || _string(metadata['error_key']).isNotEmpty;

  Map<String, String> get mapping {
    final value = metadata['mapping'];
    if (value is! Map) return const {};
    return {
      for (final entry in value.entries)
        if (_string(entry.key).isNotEmpty && _string(entry.value).isNotEmpty)
          _string(entry.key): _string(entry.value),
    };
  }

  factory AssetImportRunView.fromJson(Map<String, dynamic> json) =>
      AssetImportRunView(
        id: _string(json['id']),
        status: _string(json['status'], fallback: 'unknown'),
        fileName: _string(json['file_name'], fallback: 'Asset import.csv'),
        fileSize: _integer(json['file_size']) ?? 0,
        rowsTotal: _integer(json['rows_total']) ?? 0,
        rowsImported: _integer(json['rows_imported']) ?? 0,
        rowsErrored: _integer(json['rows_errored']) ?? 0,
        metadata: _objectMap(json['metadata']),
        undoable: json['undoable'] == true,
        createdAt: _dateTime(json['created_at']),
        updatedAt: _dateTime(json['updated_at']),
      );

  AssetImportRunView afterUndo() => AssetImportRunView(
    id: id,
    status: 'undone',
    fileName: fileName,
    fileSize: fileSize,
    rowsTotal: rowsTotal,
    rowsImported: 0,
    rowsErrored: rowsErrored,
    metadata: metadata,
    undoable: false,
    createdAt: createdAt,
    updatedAt: DateTime.now(),
  );
}

Future<AssetImportFile?> pickAssetImportCsv() async {
  final selected = await openFile(
    acceptedTypeGroups: const [
      XTypeGroup(label: 'CSV files', extensions: ['csv']),
    ],
  );
  if (selected == null) return null;
  return AssetImportFile(
    name: selected.name,
    bytes: await selected.readAsBytes(),
  );
}

Future<bool?> showAssetImportSheet(
  BuildContext context, {
  required AssetApi api,
  required AssetType assetType,
  AssetImportFilePicker? pickFile,
  AssetImportErrorCsvOpener? onOpenErrorCsv,
}) => showAppSideSheet<bool>(
  context,
  dismissible: false,
  child: AssetImportSheet(
    gateway: AssetApiImportGateway(api),
    assetType: assetType,
    pickFile: pickFile,
    onOpenErrorCsv: onOpenErrorCsv,
  ),
);

Future<bool?> showAssetImportHistorySheet(
  BuildContext context, {
  required AssetApi api,
  AssetImportErrorCsvOpener? onOpenErrorCsv,
  VoidCallback? onChanged,
}) => showAppSideSheet<bool>(
  context,
  child: AssetImportHistorySheet(
    gateway: AssetApiImportGateway(api),
    onOpenErrorCsv: onOpenErrorCsv,
    onChanged: onChanged,
  ),
);

enum _AssetImportStep { selectFile, mapping, preview, complete }

class AssetImportSheet extends StatefulWidget {
  const AssetImportSheet({
    super.key,
    required this.gateway,
    required this.assetType,
    this.pickFile,
    this.onOpenErrorCsv,
  });

  final AssetImportGateway gateway;
  final AssetType assetType;
  final AssetImportFilePicker? pickFile;
  final AssetImportErrorCsvOpener? onOpenErrorCsv;

  @override
  State<AssetImportSheet> createState() => _AssetImportSheetState();
}

class _AssetImportSheetState extends State<AssetImportSheet> {
  _AssetImportStep _step = _AssetImportStep.selectFile;
  AssetImportFile? _file;
  AssetImportUploadTicket? _ticket;
  AssetImportPreview? _preview;
  Map<String, String> _mapping = {};
  bool _busy = false;
  String? _error;
  String? _mappingError;
  String? _schemaConflict;
  int _imported = 0;

  bool get _hasProgress =>
      _file != null || _ticket != null || _step != _AssetImportStep.selectFile;

  Future<void> _requestClose() async {
    if (_busy) return;
    if (_step == _AssetImportStep.complete || !_hasProgress) {
      Navigator.of(context).pop(_step == _AssetImportStep.complete);
      return;
    }
    final result = await showAppConfirm(
      context,
      title: 'Exit this import?',
      message:
          'The selected file and field mapping will be cleared. No assets have been created yet.',
      confirmLabel: 'Exit import',
      danger: true,
      icon: Icons.exit_to_app_rounded,
    );
    if (result.confirmed && mounted) Navigator.of(context).pop(false);
  }

  Future<void> _chooseFile() async {
    if (_busy) return;
    final file = await (widget.pickFile ?? pickAssetImportCsv)();
    if (file == null || !mounted) return;
    final issue = _fileIssue(file);
    setState(() {
      _error = issue;
      if (issue == null) {
        _file = file;
        _ticket = null;
        _preview = null;
        _mapping = {};
        _mappingError = null;
        _schemaConflict = null;
      }
    });
  }

  String? _fileIssue(AssetImportFile file) {
    if (!file.name.toLowerCase().endsWith('.csv')) {
      return 'Select a CSV file.';
    }
    if (file.sizeBytes == 0) return 'The selected CSV file is empty.';
    if (file.sizeBytes > _maxAssetImportBytes) {
      return 'The selected CSV file exceeds the 25 MB limit.';
    }
    return null;
  }

  Future<void> _uploadAndInspect() async {
    final file = _file;
    if (file == null || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _schemaConflict = null;
    });
    try {
      final ticket = await widget.gateway.createAndUpload(
        assetType: widget.assetType,
        file: file,
      );
      final raw = await widget.gateway.preview(ticket.id, const {});
      final preview = AssetImportPreview.fromJson(raw);
      if (preview.headers.isEmpty) {
        throw const AssetImportException(
          'csv_headers_missing',
          'No column headers were found in this CSV file.',
        );
      }
      if (!mounted) return;
      setState(() {
        _ticket = ticket;
        _preview = preview;
        _mapping = _usableSuggestions(preview);
        _step = _AssetImportStep.mapping;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _messageFor(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Map<String, String> _usableSuggestions(AssetImportPreview preview) {
    final targets = preview.targets.map((target) => target.target).toSet();
    return {
      for (final header in preview.headers)
        if (targets.contains(preview.suggestedMapping[header]))
          header: preview.suggestedMapping[header]!,
    };
  }

  String? _validateMapping() {
    final assigned = _mapping.values
        .where((value) => value.isNotEmpty)
        .toList();
    if (!assigned.contains('asset_code')) {
      return 'Map one CSV column to Asset code before previewing.';
    }
    if (assigned.toSet().length != assigned.length) {
      return 'Each destination field can be mapped only once.';
    }
    return null;
  }

  Future<void> _runPreview() async {
    final ticket = _ticket;
    if (ticket == null || _busy) return;
    final mappingIssue = _validateMapping();
    if (mappingIssue != null) {
      setState(() => _mappingError = mappingIssue);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _mappingError = null;
      _schemaConflict = null;
    });
    try {
      final payload = {
        for (final entry in _mapping.entries)
          if (entry.value.isNotEmpty) entry.key: entry.value,
      };
      final raw = await widget.gateway.preview(ticket.id, payload);
      final preview = AssetImportPreview.fromJson(raw);
      if (!mounted) return;
      setState(() {
        _preview = preview;
        _step = _AssetImportStep.preview;
      });
    } catch (error) {
      if (!mounted) return;
      if (_codeFor(error) == 'schema_version_conflict') {
        setState(() {
          _schemaConflict =
              'The asset type changed after this file was uploaded. Refresh the mapping to review it against the latest published fields.';
        });
      } else {
        setState(() => _error = _messageFor(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restartAfterSchemaConflict() async {
    final file = _file;
    if (file == null || _busy) return;
    final previous = Map<String, String>.from(_mapping);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ticket = await widget.gateway.createAndUpload(
        assetType: widget.assetType,
        file: file,
      );
      final raw = await widget.gateway.preview(ticket.id, const {});
      final preview = AssetImportPreview.fromJson(raw);
      final availableTargets = preview.targets
          .map((item) => item.target)
          .toSet();
      final merged = _usableSuggestions(preview);
      for (final header in preview.headers) {
        final previousTarget = previous[header];
        if (previousTarget != null &&
            availableTargets.contains(previousTarget)) {
          merged[header] = previousTarget;
        }
      }
      if (!mounted) return;
      setState(() {
        _ticket = ticket;
        _preview = preview;
        _mapping = merged;
        _mappingError = null;
        _schemaConflict = null;
        _step = _AssetImportStep.mapping;
      });
      AppSnack.info(
        context,
        'The latest schema is ready. Review the preserved mapping before previewing again.',
      );
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _messageFor(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _finalize() async {
    final ticket = _ticket;
    final preview = _preview;
    if (ticket == null || preview == null || !preview.canFinalize || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _schemaConflict = null;
    });
    try {
      final response = await widget.gateway.finalize(ticket.id);
      if (!mounted) return;
      setState(() {
        _imported = _integer(response['imported']) ?? preview.valid;
        _step = _AssetImportStep.complete;
      });
    } catch (error) {
      if (!mounted) return;
      final code = _codeFor(error);
      if (code == 'schema_version_conflict' ||
          code == 'import_conflict_repreview_required' ||
          code == 'import_file_changed_repreview_required') {
        setState(() {
          _schemaConflict = assetImportErrorMessage(code);
        });
      } else {
        setState(() => _error = _messageFor(error));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _openErrors() async {
    final action = widget.onOpenErrorCsv;
    final id = _ticket?.id;
    if (action == null || id == null || _busy) return;
    setState(() => _busy = true);
    try {
      await action(id);
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not open the error CSV. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Import ${widget.assetType.name}',
      onClose: _requestClose,
      body: Column(
        children: [
          if (_busy)
            const LinearProgressIndicator(
              minHeight: 3,
              semanticsLabel: 'Import action in progress',
            ),
          Expanded(child: _body()),
        ],
      ),
      bottomNavigationBar: _footer(),
    );
  }

  Widget _body() {
    return ListView(
      key: ValueKey('asset-import-${_step.name}'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _StepStrip(step: _step),
        const SizedBox(height: AppSpacing.lg),
        if (_error != null) ...[
          _MessagePanel(
            key: const ValueKey('asset-import-error'),
            message: _error!,
            variant: AppChipVariant.danger,
            icon: Icons.error_outline_rounded,
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        if (_schemaConflict != null) ...[
          _MessagePanel(
            key: const ValueKey('asset-import-schema-conflict'),
            title: 'Published fields changed',
            message: _schemaConflict!,
            variant: AppChipVariant.warning,
            icon: Icons.sync_problem_rounded,
            actionLabel: 'Refresh mapping',
            onAction: _busy ? null : _restartAfterSchemaConflict,
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        switch (_step) {
          _AssetImportStep.selectFile => _selectFileBody(),
          _AssetImportStep.mapping => _mappingBody(),
          _AssetImportStep.preview => _previewBody(),
          _AssetImportStep.complete => _completeBody(),
        },
        const SizedBox(height: AppSpacing.xxl),
      ],
    );
  }

  Widget _selectFileBody() {
    final file = _file;
    return FormSection(
      title: 'Select a CSV file',
      subtitle:
          'This create-only import uses the current published ${widget.assetType.name} fields.',
      icon: Icons.upload_file_rounded,
      embedded: true,
      children: [
        _InfoRow(label: 'Asset type', value: widget.assetType.name),
        const SizedBox(height: AppSpacing.sm),
        _InfoRow(
          label: 'Tracking mode',
          value: _readableEnum(widget.assetType.trackingMode.api),
        ),
        const SizedBox(height: AppSpacing.lg),
        _FilePickerCard(file: file, onChoose: _busy ? null : _chooseFile),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'CSV requirements',
          style: TextStyle(
            color: context.colors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        const _BulletText('The first row must contain column headings.'),
        const _BulletText('Asset code must be mapped for every row.'),
        const _BulletText('Maximum file size is 25 MB.'),
        const _BulletText('All rows must pass preview before import.'),
      ],
    );
  }

  Widget _mappingBody() {
    final preview = _preview;
    if (preview == null) {
      return const BrandLoadingView(message: 'Preparing field mapping…');
    }
    final items = [
      const AppSearchableItem<String>(
        _skipImportTarget,
        'Do not import this column',
        icon: Icons.remove_circle_outline_rounded,
      ),
      ...preview.targets.map(
        (target) => AppSearchableItem<String>(
          target.target,
          '${target.label}${target.required ? ' (required)' : ''}',
          icon: target.target == 'asset_code'
              ? Icons.key_rounded
              : Icons.view_column_outlined,
          searchText: '${target.fieldType ?? ''} ${target.fieldId ?? ''}',
        ),
      ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormSection(
          title: 'Map CSV columns',
          subtitle:
              '${preview.headers.length} columns found. Each destination field can be used once.',
          icon: Icons.account_tree_outlined,
          embedded: true,
          children: [
            if (_mappingError != null) ...[
              _MessagePanel(
                key: const ValueKey('asset-import-mapping-error'),
                message: _mappingError!,
                variant: AppChipVariant.warning,
                icon: Icons.warning_amber_rounded,
              ),
              const SizedBox(height: AppSpacing.lg),
            ],
            for (var index = 0; index < preview.headers.length; index++) ...[
              _MappingRow(
                key: ValueKey('asset-import-map-${preview.headers[index]}'),
                header: preview.headers[index],
                value: _mapping[preview.headers[index]] ?? _skipImportTarget,
                items: items,
                enabled: !_busy,
                onChanged: (value) {
                  setState(() {
                    _mapping[preview.headers[index]] =
                        value ?? _skipImportTarget;
                    _mappingError = null;
                  });
                },
              ),
              if (index != preview.headers.length - 1)
                const SizedBox(height: AppSpacing.md),
            ],
          ],
        ),
      ],
    );
  }

  Widget _previewBody() {
    final preview = _preview;
    if (preview == null) {
      return const BrandLoadingView(message: 'Preparing preview…');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormSection(
          title: preview.canFinalize ? 'Ready to import' : 'Review required',
          subtitle: preview.canFinalize
              ? 'Every row passed the current schema and inventory checks.'
              : 'Resolve every blocking error in the CSV and preview it again.',
          icon: preview.canFinalize
              ? Icons.task_alt_rounded
              : Icons.rule_rounded,
          embedded: true,
          children: [
            _MetricWrap(
              items: [
                _MetricValue('Rows', preview.total.toString()),
                _MetricValue('Valid', preview.valid.toString()),
                _MetricValue('Blocking', preview.blockingErrors.toString()),
              ],
            ),
            if (preview.errors.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.lg),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Blocking errors',
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  if (widget.onOpenErrorCsv != null)
                    AppButton(
                      label: 'Error CSV',
                      icon: Icons.download_rounded,
                      variant: AppButtonVariant.secondary,
                      forceIconOnly: MediaQuery.sizeOf(context).width <= 390,
                      onPressed: _busy ? null : _openErrors,
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final error in preview.errors.take(20)) ...[
                _ImportErrorTile(error: error),
                const SizedBox(height: AppSpacing.sm),
              ],
              if (preview.errors.length > 20)
                Text(
                  '${preview.errors.length - 20} more errors are available in the error CSV.',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ],
        ),
        if (preview.rows.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          FormSection(
            title: 'Row preview',
            subtitle: 'A sample of the rows that passed normalization.',
            icon: Icons.preview_outlined,
            embedded: true,
            children: [
              for (var index = 0; index < preview.rows.length; index++) ...[
                _PreviewRowCard(row: preview.rows[index]),
                if (index != preview.rows.length - 1)
                  const SizedBox(height: AppSpacing.sm),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _completeBody() {
    return EmptyState(
      title: 'Asset import completed',
      message:
          '$_imported ${_imported == 1 ? 'asset record was' : 'asset records were'} created. The import is available in Import history.',
      icon: Icons.inventory_2_rounded,
      embedded: true,
    );
  }

  Widget _footer() {
    final colors = context.colors;
    final preview = _preview;
    final (String primaryLabel, VoidCallback? primaryAction) = switch (_step) {
      _AssetImportStep.selectFile => (
        'Upload & map',
        _file == null || _busy ? null : _uploadAndInspect,
      ),
      _AssetImportStep.mapping => (
        'Preview import',
        _busy ? null : _runPreview,
      ),
      _AssetImportStep.preview => (
        'Import assets',
        _busy || preview?.canFinalize != true ? null : _finalize,
      ),
      _AssetImportStep.complete => (
        'Close',
        _busy ? null : () => Navigator.of(context).pop(true),
      ),
    };
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: colors.surface,
          border: Border(top: BorderSide(color: colors.border)),
        ),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Row(
          children: [
            if (_step != _AssetImportStep.complete) ...[
              Expanded(
                child: AppButton(
                  label: _step == _AssetImportStep.preview
                      ? 'Back to mapping'
                      : 'Cancel',
                  variant: AppButtonVariant.secondary,
                  fullWidth: true,
                  keepLabelOnMobile: true,
                  onPressed: _busy
                      ? null
                      : _step == _AssetImportStep.preview
                      ? () => setState(() {
                          _step = _AssetImportStep.mapping;
                          _schemaConflict = null;
                        })
                      : _requestClose,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
            ],
            Expanded(
              child: AppButton(
                key: const ValueKey('asset-import-primary-action'),
                label: primaryLabel,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _busy,
                onPressed: primaryAction,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AssetImportHistorySheet extends StatefulWidget {
  const AssetImportHistorySheet({
    super.key,
    required this.gateway,
    this.onOpenErrorCsv,
    this.onChanged,
  });

  final AssetImportGateway gateway;
  final AssetImportErrorCsvOpener? onOpenErrorCsv;
  final VoidCallback? onChanged;

  @override
  State<AssetImportHistorySheet> createState() =>
      _AssetImportHistorySheetState();
}

class _AssetImportHistorySheetState extends State<AssetImportHistorySheet> {
  List<AssetImportRunView> _runs = const [];
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;
  int _page = 1;
  int _total = 0;

  bool get _hasMore => _runs.length < _total;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.gateway.history(
        page: 1,
        limit: _assetImportPageSize,
      );
      if (!mounted) return;
      setState(() {
        _runs = page.data.map(AssetImportRunView.fromJson).toList();
        _page = page.page;
        _total = page.total;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = _messageFor(error));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final page = await widget.gateway.history(
        page: _page + 1,
        limit: _assetImportPageSize,
      );
      if (!mounted) return;
      final newRuns = page.data.map(AssetImportRunView.fromJson);
      setState(() {
        _runs = [..._runs, ...newRuns];
        _page = page.page;
        _total = page.total;
      });
    } catch (error) {
      if (mounted) AppSnack.error(context, _messageFor(error));
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<bool> _undo(AssetImportRunView run) async {
    if (!run.undoable) return false;
    final result = await showAppConfirm(
      context,
      title: 'Undo this asset import?',
      message:
          'This removes only records created by this import. Undo is blocked if any record has later assignments or stock movements.',
      confirmLabel: 'Undo import',
      danger: true,
      icon: Icons.undo_rounded,
    );
    if (!result.confirmed || !mounted) return false;
    try {
      await widget.gateway.undo(run.id);
      if (!mounted) return false;
      setState(() {
        _runs = [
          for (final item in _runs)
            if (item.id == run.id) item.afterUndo() else item,
        ];
      });
      widget.onChanged?.call();
      AppSnack.success(context, 'The asset import was undone.');
      return true;
    } catch (error) {
      if (mounted) AppSnack.error(context, _messageFor(error));
      return false;
    }
  }

  Future<void> _openErrorCsv(String importId) async {
    final action = widget.onOpenErrorCsv;
    if (action == null) return;
    try {
      await action(importId);
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not open the error CSV. Try again.');
      }
    }
  }

  Future<void> _openDetail(AssetImportRunView run) async {
    final changed = await showAppSideSheet<bool>(
      context,
      barrierColor: Colors.transparent,
      child: AssetImportDetailSheet(
        run: run,
        onOpenErrorCsv: widget.onOpenErrorCsv == null ? null : _openErrorCsv,
        onUndo: run.undoable ? () => _undo(run) : null,
      ),
    );
    if (changed == true && mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Asset import history',
      onClose: () => Navigator.of(context).pop(false),
      actions: [
        Padding(
          padding: const EdgeInsets.only(right: AppSpacing.sm),
          child: AppButton(
            label: 'Refresh',
            icon: Icons.refresh_rounded,
            forceIconOnly: true,
            variant: AppButtonVariant.tertiary,
            onPressed: _loading ? null : _load,
          ),
        ),
      ],
      body: _historyBody(),
    );
  }

  Widget _historyBody() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading import history…');
    }
    if (_error != null) {
      return AppErrorState(message: _error!, onRetry: _load, scrollable: false);
    }
    if (_runs.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: AppSpacing.xxl),
            EmptyState(
              title: 'No asset imports yet',
              message:
                  'Completed and in-progress CSV imports will appear here.',
              embedded: true,
            ),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.builder(
        key: const ValueKey('asset-import-history-list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.lg),
        itemCount: _runs.length + (_hasMore ? 1 : 0),
        itemBuilder: (context, index) {
          if (index == _runs.length) {
            return Padding(
              padding: const EdgeInsets.only(top: AppSpacing.sm),
              child: AppButton(
                label: 'Load next 50',
                icon: Icons.expand_more_rounded,
                variant: AppButtonVariant.secondary,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _loadingMore,
                onPressed: _loadingMore ? null : _loadMore,
              ),
            );
          }
          final run = _runs[index];
          return Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _ImportRunCard(
              run: run,
              onDetails: () => _openDetail(run),
              onUndo: run.undoable ? () => _undo(run) : null,
              onOpenErrorCsv: widget.onOpenErrorCsv == null || !run.hasErrors
                  ? null
                  : () => _openErrorCsv(run.id),
            ),
          );
        },
      ),
    );
  }
}

class AssetImportDetailSheet extends StatefulWidget {
  const AssetImportDetailSheet({
    super.key,
    required this.run,
    this.onOpenErrorCsv,
    this.onUndo,
  });

  final AssetImportRunView run;
  final AssetImportErrorCsvOpener? onOpenErrorCsv;
  final Future<bool> Function()? onUndo;

  @override
  State<AssetImportDetailSheet> createState() => _AssetImportDetailSheetState();
}

class _AssetImportDetailSheetState extends State<AssetImportDetailSheet> {
  bool _busy = false;

  Future<void> _openErrors() async {
    final action = widget.onOpenErrorCsv;
    if (action == null || _busy) return;
    setState(() => _busy = true);
    try {
      await action(widget.run.id);
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not open the error CSV. Try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _undo() async {
    final action = widget.onUndo;
    if (action == null || _busy) return;
    setState(() => _busy = true);
    final changed = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    if (changed) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    return AppSideSheetScaffold(
      title: 'Import details',
      onClose: _busy ? () {} : () => Navigator.of(context).pop(false),
      body: Column(
        children: [
          if (_busy)
            const LinearProgressIndicator(
              minHeight: 3,
              semanticsLabel: 'Import action in progress',
            ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                FormSection(
                  title: run.fileName,
                  subtitle: run.assetTypeName,
                  icon: Icons.description_outlined,
                  embedded: true,
                  children: [
                    Align(
                      alignment: Alignment.centerLeft,
                      child: _RunStatusChip(status: run.status),
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    _InfoRow(
                      label: 'Created on',
                      value: formatDateTime(run.createdAt).isEmpty
                          ? 'Unavailable'
                          : formatDateTime(run.createdAt),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    _InfoRow(
                      label: 'File size',
                      value: _formatBytes(run.fileSize),
                    ),
                    if (run.schemaVersion.isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.sm),
                      _InfoRow(
                        label: 'Schema version',
                        value: run.schemaVersion,
                      ),
                    ],
                    const SizedBox(height: AppSpacing.lg),
                    _MetricWrap(
                      items: [
                        _MetricValue('Rows', run.rowsTotal.toString()),
                        _MetricValue('Imported', run.rowsImported.toString()),
                        _MetricValue('Errors', run.rowsErrored.toString()),
                      ],
                    ),
                  ],
                ),
                if (run.mapping.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.lg),
                  FormSection(
                    title: 'Field mapping',
                    subtitle: 'CSV heading to destination field.',
                    icon: Icons.account_tree_outlined,
                    embedded: true,
                    children: [
                      for (final entry in run.mapping.entries) ...[
                        _InfoRow(
                          label: entry.key,
                          value: _readableTarget(entry.value),
                        ),
                        if (entry.key != run.mapping.keys.last)
                          const Divider(height: AppSpacing.lg),
                      ],
                    ],
                  ),
                ],
                if (run.undoable) ...[
                  const SizedBox(height: AppSpacing.lg),
                  const _MessagePanel(
                    title: 'Undo window is open',
                    message:
                        'Undo remains available for 24 hours only while imported records have no later assignment or stock movement.',
                    variant: AppChipVariant.warning,
                    icon: Icons.schedule_rounded,
                  ),
                ],
                const SizedBox(height: AppSpacing.xxl),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          decoration: BoxDecoration(
            color: context.colors.surface,
            border: Border(top: BorderSide(color: context.colors.border)),
          ),
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.md,
            AppSpacing.lg,
            AppSpacing.lg,
          ),
          child: Row(
            children: [
              if (widget.onOpenErrorCsv != null && run.hasErrors) ...[
                Expanded(
                  child: AppButton(
                    label: 'Error CSV',
                    icon: Icons.download_rounded,
                    variant: AppButtonVariant.secondary,
                    fullWidth: true,
                    keepLabelOnMobile: true,
                    onPressed: _busy ? null : _openErrors,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
              ],
              Expanded(
                child: AppButton(
                  label: widget.onUndo == null ? 'Close' : 'Undo import',
                  icon: widget.onUndo == null ? null : Icons.undo_rounded,
                  variant: widget.onUndo == null
                      ? AppButtonVariant.primary
                      : AppButtonVariant.danger,
                  fullWidth: true,
                  keepLabelOnMobile: true,
                  loading: _busy,
                  onPressed: _busy
                      ? null
                      : widget.onUndo == null
                      ? () => Navigator.of(context).pop(false)
                      : _undo,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StepStrip extends StatelessWidget {
  const _StepStrip({required this.step});

  final _AssetImportStep step;

  @override
  Widget build(BuildContext context) {
    final selected = switch (step) {
      _AssetImportStep.selectFile => 0,
      _AssetImportStep.mapping => 1,
      _AssetImportStep.preview => 2,
      _AssetImportStep.complete => 3,
    };
    const labels = ['File', 'Map', 'Review', 'Done'];
    return Semantics(
      label:
          'Import step ${selected + 1} of ${labels.length}: ${labels[selected]}',
      child: Row(
        children: [
          for (var index = 0; index < labels.length; index++) ...[
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    height: 4,
                    decoration: BoxDecoration(
                      color: index <= selected
                          ? AppColors.primary
                          : context.colors.border,
                      borderRadius: BorderRadius.circular(AppRadius.pill),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    labels[index],
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: index == selected
                          ? context.colors.textPrimary
                          : context.colors.textSecondary,
                      fontSize: 11,
                      fontWeight: index == selected
                          ? FontWeight.w800
                          : FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            if (index != labels.length - 1)
              const SizedBox(width: AppSpacing.xs),
          ],
        ],
      ),
    );
  }
}

class _FilePickerCard extends StatelessWidget {
  const _FilePickerCard({required this.file, required this.onChoose});

  final AssetImportFile? file;
  final VoidCallback? onChoose;

  @override
  Widget build(BuildContext context) {
    final selected = file;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                selected == null
                    ? Icons.table_view_outlined
                    : Icons.check_circle_rounded,
                color: selected == null ? AppColors.primary : AppColors.success,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      selected?.name ?? 'No file selected',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (selected != null)
                      Text(
                        _formatBytes(selected.sizeBytes),
                        style: TextStyle(
                          color: context.colors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            key: const ValueKey('asset-import-choose-file'),
            label: selected == null ? 'Choose CSV file' : 'Choose another file',
            icon: Icons.folder_open_rounded,
            variant: AppButtonVariant.secondary,
            fullWidth: true,
            keepLabelOnMobile: true,
            onPressed: onChoose,
          ),
        ],
      ),
    );
  }
}

class _MappingRow extends StatelessWidget {
  const _MappingRow({
    super.key,
    required this.header,
    required this.value,
    required this.items,
    required this.enabled,
    required this.onChanged,
  });

  final String header;
  final String value;
  final List<AppSearchableItem<String>> items;
  final bool enabled;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            header,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          IgnorePointer(
            ignoring: !enabled,
            child: Opacity(
              opacity: enabled ? 1 : 0.65,
              child: AppSearchableSelect<String>(
                value: value,
                label: 'Destination for $header',
                icon: Icons.arrow_forward_rounded,
                items: items,
                searchHint: 'Search destination fields…',
                onChanged: onChanged,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MessagePanel extends StatelessWidget {
  const _MessagePanel({
    super.key,
    this.title,
    required this.message,
    required this.variant,
    required this.icon,
    this.actionLabel,
    this.onAction,
  });

  final String? title;
  final String message;
  final AppChipVariant variant;
  final IconData icon;
  final String? actionLabel;
  final VoidCallback? onAction;

  Color _accent() => switch (variant) {
    AppChipVariant.success => AppColors.success,
    AppChipVariant.warning => AppColors.warning,
    AppChipVariant.danger => AppColors.error,
    AppChipVariant.info || AppChipVariant.neutral => AppColors.primary,
  };

  @override
  Widget build(BuildContext context) {
    final accent = _accent();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: context.colors.isDark ? 0.18 : 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: accent.withValues(alpha: 0.34)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: accent, size: 21),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (title != null) ...[
                  Text(
                    title!,
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                Text(
                  message,
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                if (actionLabel != null && onAction != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  AppButton(
                    label: actionLabel!,
                    icon: Icons.refresh_rounded,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: onAction,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ImportErrorTile extends StatelessWidget {
  const _ImportErrorTile({required this.error});

  final AssetImportErrorView error;

  @override
  Widget build(BuildContext context) {
    final location = [
      if (error.row != null) 'Row ${error.row}',
      if ((error.field ?? '').isNotEmpty) error.field!,
    ].join(' · ');
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppColors.error,
            size: 20,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (location.isNotEmpty) ...[
                  Text(
                    location,
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                ],
                Text(
                  error.message,
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PreviewRowCard extends StatelessWidget {
  const _PreviewRowCard({required this.row});

  final AssetImportPreviewRow row;

  @override
  Widget build(BuildContext context) {
    final metadata = [
      if ((row.location ?? '').isNotEmpty) row.location!,
      if (row.openingQuantity != null) 'Opening: ${row.openingQuantity}',
    ];
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Text(
              row.row.toString(),
              style: const TextStyle(
                color: AppColors.primary,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.assetCode,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                if (metadata.isNotEmpty)
                  Text(
                    metadata.join(' · '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.colors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricValue {
  const _MetricValue(this.label, this.value);

  final String label;
  final String value;
}

class _MetricWrap extends StatelessWidget {
  const _MetricWrap({required this.items});

  final List<_MetricValue> items;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final itemWidth = width < 300 ? width : (width - AppSpacing.sm * 2) / 3;
        return Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (final item in items)
              SizedBox(
                width: itemWidth,
                child: Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: context.colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: context.colors.border),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        item.value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        item.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textSecondary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 4,
          child: Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          flex: 6,
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

class _BulletText extends StatelessWidget {
  const _BulletText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.check_rounded,
            size: 17,
            color: context.colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: context.colors.textSecondary,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ImportRunCard extends StatelessWidget {
  const _ImportRunCard({
    required this.run,
    required this.onDetails,
    this.onUndo,
    this.onOpenErrorCsv,
  });

  final AssetImportRunView run;
  final VoidCallback onDetails;
  final Future<bool> Function()? onUndo;
  final Future<void> Function()? onOpenErrorCsv;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.colors.border),
        boxShadow: context.colors.isDark ? null : AppShadow.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: const Icon(
                  Icons.table_view_rounded,
                  color: AppColors.primary,
                  size: 21,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      run.fileName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      '${run.assetTypeName} · ${formatDateTime(run.createdAt).isEmpty ? 'Date unavailable' : formatDateTime(run.createdAt)}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Flexible(child: _RunStatusChip(status: run.status)),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _MetricWrap(
            items: [
              _MetricValue('Rows', run.rowsTotal.toString()),
              _MetricValue('Imported', run.rowsImported.toString()),
              _MetricValue('Errors', run.rowsErrored.toString()),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 360;
              final actions = <Widget>[
                AppButton(
                  label: 'Details',
                  icon: Icons.open_in_new_rounded,
                  variant: AppButtonVariant.secondary,
                  fullWidth: compact,
                  keepLabelOnMobile: true,
                  onPressed: onDetails,
                ),
                if (onOpenErrorCsv != null)
                  AppButton(
                    label: 'Error CSV',
                    icon: Icons.download_rounded,
                    variant: AppButtonVariant.secondary,
                    fullWidth: compact,
                    keepLabelOnMobile: true,
                    onPressed: () async => onOpenErrorCsv!(),
                  ),
                if (onUndo != null)
                  AppButton(
                    label: 'Undo',
                    icon: Icons.undo_rounded,
                    variant: AppButtonVariant.danger,
                    fullWidth: compact,
                    keepLabelOnMobile: true,
                    onPressed: () async => onUndo!(),
                  ),
              ];
              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var index = 0; index < actions.length; index++) ...[
                      actions[index],
                      if (index != actions.length - 1)
                        const SizedBox(height: AppSpacing.sm),
                    ],
                  ],
                );
              }
              return Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                alignment: WrapAlignment.end,
                children: actions,
              );
            },
          ),
        ],
      ),
    );
  }
}

class _RunStatusChip extends StatelessWidget {
  const _RunStatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final normalized = status.toLowerCase();
    final (label, variant, icon) = switch (normalized) {
      'done' => ('Completed', AppChipVariant.success, Icons.check_rounded),
      'previewed' => ('Previewed', AppChipVariant.info, Icons.preview_rounded),
      'uploading' => (
        'Uploading',
        AppChipVariant.warning,
        Icons.upload_rounded,
      ),
      'processing' => (
        'Processing',
        AppChipVariant.warning,
        Icons.sync_rounded,
      ),
      'undone' => ('Undone', AppChipVariant.neutral, Icons.undo_rounded),
      'failed' => (
        'Failed',
        AppChipVariant.danger,
        Icons.error_outline_rounded,
      ),
      _ => (
        _readableEnum(normalized),
        AppChipVariant.neutral,
        Icons.info_outline_rounded,
      ),
    };
    return AppChip(label: label, variant: variant, icon: icon);
  }
}

String assetImportErrorMessage(String code) => switch (code) {
  'schema_version_conflict' =>
    'The published asset fields changed. Refresh the mapping and preview the file again.',
  'import_conflict_repreview_required' =>
    'Inventory changed while this file was being reviewed. Preview it again before importing.',
  'import_file_changed_repreview_required' =>
    'The uploaded file changed after preview. Upload and preview it again.',
  'import_has_blocking_errors' =>
    'This import still has blocking errors. Correct the CSV and preview it again.',
  'preview_required' => 'Preview the current mapping before importing.',
  'import_locked' => 'This import can no longer be changed.',
  'undo_not_available' => 'This import is no longer eligible for undo.',
  'undo_window_expired' => 'The 24-hour undo window has expired.',
  'import_records_changed' =>
    'Undo is blocked because an imported record has a later assignment or stock movement.',
  'storage_unavailable' =>
    'File storage is temporarily unavailable. Try again later.',
  'asset_type_not_found' =>
    'This asset type is no longer available for import.',
  'not_migrated' => 'Asset imports are not available for this company yet.',
  'csv_headers_missing' => 'No column headers were found in this CSV file.',
  'invalid_upload_ticket' => 'The upload could not be prepared. Try again.',
  _ => 'Could not complete the asset import action. Try again.',
};

String _messageFor(Object error) {
  if (error is AssetImportException) return error.message;
  return 'Could not complete the asset import action. Try again.';
}

String _codeFor(Object error) =>
    error is AssetImportException ? error.code : '';

String _validationErrorMessage(String code) => switch (code) {
  'asset_code_mapping_required' => 'Map a CSV column to Asset code.',
  'duplicate_target' => 'This destination field is mapped more than once.',
  'unknown_header' => 'The CSV heading is no longer available.',
  'unknown_target' => 'The mapped destination field is no longer available.',
  'required' || 'required_field' => 'A required value is missing.',
  'duplicate_asset_code' => 'This asset code is duplicated or already exists.',
  'invalid_branch' || 'branch_not_found' => 'The branch could not be matched.',
  'not_unique' => 'This value must be unique.',
  'invalid_format' => 'The value does not match the field format.',
  'out_of_range' => 'The value is outside the allowed range.',
  _ => 'This value is not valid for the selected asset type.',
};

String _readableTarget(String value) {
  if (value.startsWith('field:')) return 'Custom field · ${value.substring(6)}';
  return _readableEnum(value);
}

String _readableEnum(String value) {
  final words = value
      .trim()
      .replaceAll(RegExp(r'[_-]+'), ' ')
      .split(RegExp(r'\s+'))
      .where((word) => word.isNotEmpty)
      .toList();
  if (words.isEmpty) return 'Unavailable';
  return words
      .map(
        (word) =>
            '${word.substring(0, 1).toUpperCase()}${word.substring(1).toLowerCase()}',
      )
      .join(' ');
}

String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

List<Map<String, dynamic>> _mapList(Object? value) => value is List
    ? value
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(growable: false)
    : const [];

Map<String, dynamic> _objectMap(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};

List<String> _stringList(Object? value) => value is List
    ? value
          .map(_string)
          .where((item) => item.isNotEmpty)
          .toList(growable: false)
    : const [];

String _string(Object? value, {String fallback = ''}) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? fallback : text;
}

String? _nullableString(Object? value) {
  final text = _string(value);
  return text.isEmpty ? null : text;
}

int? _integer(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

num? _number(Object? value) {
  if (value is num) return value;
  return num.tryParse(value?.toString() ?? '');
}

DateTime? _dateTime(Object? value) {
  if (value is DateTime) return value;
  return DateTime.tryParse(value?.toString() ?? '');
}
