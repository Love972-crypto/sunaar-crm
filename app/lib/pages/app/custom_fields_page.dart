import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/custom_field_def.dart';
import '../../services/custom_field_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page-level header inset. Carries `context.workforceHeaderPadding` — the
/// gutter the intro block and the field list share (`D-401`, Custom fields
/// Desktop `99:710` / DARK `103:2797`, Tablet `101:2247`, Mobile `102:2444` /
/// DARK `103:3670`). Keyed so a widget test can read the inset instead of
/// eyeballing it.
const Key customFieldsHeaderKey = ValueKey<String>('custom-fields-header');

/// The field list (or the empty state) under that header, at the SAME gutter —
/// `context.workforceBodyPadding`. Keyed separately so a body that drifted off
/// the header's x fails loudly.
const Key customFieldsBodyKey = ValueKey<String>('custom-fields-body');

/// Admin screen (§7.23) to manage the tenant's custom field DEFINITIONS — create /
/// edit / delete the fields that appear under "Industry details" on every lead form.
/// Reached from Settings → Custom fields (admin-only). Lead VALUES live on the
/// customer; this manages the SCHEMA.
class CustomFieldsPage extends StatefulWidget {
  const CustomFieldsPage({super.key});

  @override
  State<CustomFieldsPage> createState() => _CustomFieldsPageState();
}

class _CustomFieldsPageState extends State<CustomFieldsPage> {
  List<CustomFieldDef> _fields = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fields = await context.read<CustomFieldApi>().list();
      if (!mounted) return;
      setState(() {
        _fields = fields;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load custom fields.';
      });
    }
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    if (code == 'forbidden') return 'Only an admin can manage custom fields.';
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load custom fields.';
  }

  Future<void> _openEditor([CustomFieldDef? existing]) async {
    final api = context.read<CustomFieldApi>();
    final saved = await showAppFormDialog<bool>(
      context,
      child: _FieldEditorDialog(api: api, existing: existing),
    );
    if (saved == true && mounted) _fetch();
  }

  Future<void> _delete(CustomFieldDef f) async {
    if (f.id == null) return;
    final api = context.read<CustomFieldApi>();
    final result = await showAppConfirm(
      context,
      title: 'Remove field?',
      message:
          '"${f.label}" will no longer appear on lead forms. Values already saved on '
          'leads are kept.',
      confirmLabel: 'Remove',
      danger: true,
    );
    if (!result.confirmed) return;
    try {
      await api.delete(f.id!);
      if (!mounted) return;
      AppSnack.success(context, 'Field removed.');
      _fetch();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not remove the field.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-custom-fields',
      title: 'Custom fields',
      showBack: true,
      backFallback: '/app/crm-settings',
      floatingActionButton: (_loading || _error != null)
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _openEditor(),
              backgroundColor: AppColors.primary,
              icon: const Icon(Icons.add, color: Colors.white),
              label: const Text(
                'Add field',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
      child: _body(),
    );
  }

  /// Extra scroll room under the list so the "Add field" FAB never sits on top
  /// of the last row. The body's own bottom pad supplies the rest.
  static const double _fabClearance = 96;

  /// The page-level gutter is the W4/W5 workforce body contract (`D-401`).
  ///
  /// It used to be a TWO-way switch on `Responsive`'s mobile-nav flag, whose
  /// edge is 900, spending 16 or 24. (The old expression is deliberately NOT
  /// quoted here: a source-text guard that greps for a forbidden token matches
  /// the comment explaining its absence just as happily as the code, and this
  /// programme has already shipped a guard that did exactly that.) The
  /// contract's edges are 600 and 1024 at 28 / 28 / 16, so a 700px tablet took
  /// a phone's 16 where the frame asks 28, and a 1000px window took 24 where it
  /// also asks 28. The header owns the body's top pad and the section gap below
  /// itself; the list under it starts at 0 and spends the bottom pad.
  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _errorState(_error!);
    return ListView(
      // The gutter now lives on the two keyed sections below, so the scroll
      // view itself keeps only the FAB tail.
      padding: const EdgeInsets.only(bottom: _fabClearance),
      children: [
        Padding(
          key: customFieldsHeaderKey,
          padding: context.workforceHeaderPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Approved W5 banner, verified true against the repository.
              const AppInlineNotice(
                title:
                    'Removing a field stops it appearing on lead forms. Values already saved stay '
                    'on the record until that lead\'s fields are next edited — that save drops '
                    'them.',
                tone: AppInlineNoticeTone.warning,
              ),
              const SizedBox(height: AppSpacing.lg),
              Text(
                'These fields show under "Industry details" on every lead. Add your own, '
                'rename them, or remove the ones you don\'t use.',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 13,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
        Padding(
          key: customFieldsBodyKey,
          padding: context.workforceBodyPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_fields.isEmpty)
                _emptyState()
              else
                for (final f in _fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: AppSpacing.md),
                    child: _fieldRow(f),
                  ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _fieldRow(CustomFieldDef f) {
    final colors = context.colors;
    return Container(
      key: ValueKey('custom-field-row-${f.id ?? f.key}'),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        f.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (f.required) ...[
                      const SizedBox(width: 6),
                      const Text(
                        '*',
                        style: TextStyle(
                          color: AppColors.errorInk,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 5),
                Row(
                  children: [
                    // `Flexible` on the TYPE chip only, so the row still reads
                    // as one line (the frame's shape) but can never overflow:
                    // a preset row on a 390px phone leaves this Row 236px and
                    // "Amount (₹)" + "Preset" want 248, which painted the
                    // yellow overflow stripe. AppChip already ellipsizes its
                    // own label, so the type chip gives up characters before
                    // the row gives up its width; the "Preset" chip stays
                    // non-flex and therefore keeps its full label.
                    Flexible(
                      child: AppChip(
                        label: f.type.label,
                        variant: AppChipVariant.info,
                        icon: Icons.category_outlined,
                        dense: true,
                      ),
                    ),
                    if (f.isPreset) ...[
                      const SizedBox(width: 6),
                      const AppChip(
                        label: 'Preset',
                        icon: Icons.bookmark_outline_rounded,
                        dense: true,
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Edit',
            icon: Icon(
              Icons.edit_outlined,
              color: colors.textSecondary,
              size: 20,
            ),
            onPressed: () => _openEditor(f),
          ),
          IconButton(
            tooltip: 'Remove',
            icon: const Icon(
              Icons.delete_outline,
              color: AppColors.error,
              size: 20,
            ),
            onPressed: () => _delete(f),
          ),
        ],
      ),
    );
  }

  Widget _emptyState() => EmptyState(
    title: 'No custom fields yet',
    message:
        'Create your first field — it will appear under '
        '"Industry details" on every lead form.',
    // Distinct from the FAB's "Add field" so the two affordances read apart.
    actionLabel: 'Create your first field',
    onAction: () => _openEditor(),
  );

  Widget _errorState(String message) =>
      AppErrorState(message: message, onRetry: _fetch);
}

/// Add / edit dialog. On EDIT the `type` is fixed (immutable server-side, to protect
/// values already stored against it).
class _FieldEditorDialog extends StatefulWidget {
  const _FieldEditorDialog({required this.api, this.existing});

  final CustomFieldApi api;
  final CustomFieldDef? existing;

  @override
  State<_FieldEditorDialog> createState() => _FieldEditorDialogState();
}

class _FieldEditorDialogState extends State<_FieldEditorDialog> {
  late final TextEditingController _label;
  late final TextEditingController _options;
  late CustomFieldType _type;
  bool _required = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _label = TextEditingController(text: e?.label ?? '');
    _options = TextEditingController(text: (e?.options ?? const []).join(', '));
    _type = (e != null && e.type != CustomFieldType.unknown)
        ? e.type
        : CustomFieldType.string;
    _required = e?.required ?? false;
  }

  @override
  void dispose() {
    _label.dispose();
    _options.dispose();
    super.dispose();
  }

  List<String> _parsedOptions() => _options.text
      .split(',')
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .toList();

  Future<void> _save() async {
    final label = _label.text.trim();
    if (label.isEmpty) {
      AppSnack.warning(context, 'Enter a field name.');
      return;
    }
    if (_type.hasOptions && _parsedOptions().isEmpty) {
      AppSnack.warning(context, 'Add at least one option (comma-separated).');
      return;
    }
    setState(() => _saving = true);
    try {
      final e = widget.existing;
      final opts = _type.hasOptions ? _parsedOptions() : const <String>[];
      if (e == null) {
        await widget.api.create(
          label: label,
          type: _type,
          options: opts,
          required: _required,
        );
      } else if (e.id != null) {
        await widget.api.update(
          e.id!,
          label: label,
          options: opts,
          required: _required,
        );
      } else {
        // A def with no id can't be PATCHed (shouldn't happen — the admin list always
        // returns materialised rows). Surface it instead of a silent false-success.
        if (!mounted) return;
        setState(() => _saving = false);
        AppSnack.error(
          context,
          'Could not save — please reload and try again.',
        );
        return;
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } on DioException catch (ex) {
      if (!mounted) return;
      setState(() => _saving = false);
      final code = ex.response?.data is Map
          ? (ex.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'key_exists'
            ? 'A field with that name already exists.'
            : 'Could not save the field.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save the field.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isEdit = widget.existing != null;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  isEdit ? 'Edit field' : 'Add custom field',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                AppTextField(
                  controller: _label,
                  label: 'Field name *',
                  hint: 'e.g. Carpet area',
                  icon: Icons.label_outline,
                  textCapitalization: TextCapitalization.sentences,
                ),
                const SizedBox(height: AppSpacing.lg),
                if (isEdit)
                  _readonlyTypeRow()
                else
                  AppSearchableSelect<CustomFieldType>(
                    value: _type,
                    label: 'Type',
                    icon: Icons.category_outlined,
                    items: [
                      for (final t in kCustomFieldTypes)
                        AppSearchableItem(t, t.label),
                    ],
                    onChanged: (v) =>
                        setState(() => _type = v ?? CustomFieldType.string),
                  ),
                if (_type.hasOptions) ...[
                  const SizedBox(height: AppSpacing.lg),
                  AppTextField(
                    controller: _options,
                    label: 'Options (comma-separated)',
                    hint: 'e.g. Small, Medium, Large',
                    icon: Icons.list_alt_outlined,
                    maxLines: 2,
                  ),
                ],
                const SizedBox(height: AppSpacing.lg),
                _requiredRow(),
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
                  onPressed: _saving
                      ? null
                      : () => Navigator.pop(context, false),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: isEdit ? 'Save' : 'Add',
                  loading: _saving,
                  keepLabelOnMobile: true,
                  onPressed: _saving ? null : _save,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _readonlyTypeRow() {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: 14,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          Icon(Icons.category_outlined, size: 18, color: colors.fieldIconIdle),
          const SizedBox(width: AppSpacing.sm),
          Text(
            'Type: ${_type.label}',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const Spacer(),
          Text(
            '(fixed)',
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _requiredRow() {
    final colors = context.colors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Required',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Shows a * on the form (a reminder; not blocked on save).',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        Switch(
          value: _required,
          activeThumbColor: AppColors.primary,
          onChanged: (v) => setState(() => _required = v),
        ),
      ],
    );
  }
}
