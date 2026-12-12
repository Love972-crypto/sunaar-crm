import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/snackbars.dart';
import '../../models/department.dart';
import '../../models/designation.dart';
import '../../services/department_api.dart';
import '../../services/designation_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/anv_form.dart';
import '../../widgets/anv_searchable_select.dart';
import '../../widgets/anv_side_sheet.dart';

/// Create / edit a designation (apptask Day-29 T2).
///   • CREATE — `DesignationFormPage()`         → `POST /v1/designations`
///   • EDIT   — `DesignationFormPage(initial:)` → `PATCH /v1/designations/:id`
/// Pops `true` on success so the list refreshes.
///
/// ## Rebuilt from the approved W2 frames (`D-371`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, family *Sheet — Add designation*, all
/// five drawn instances: `289:15038` Desktop 1280 · `289:15061` its dark twin ·
/// `289:15107` Mobile 390 · `289:15132` its dark twin · `289:15084` Tablet 834.
///
/// The reasoning is [DepartmentFormPage]'s, which this file follows exactly:
/// one chrome instead of three, [AnvSideSheetScaffold] for the content and
/// [showAnvDialog] for the shell, [AnvField] over the frame's hand-drawn field
/// approximations, and an undrawn Status row that keeps its shipped behaviour.
class DesignationFormPage extends StatefulWidget {
  const DesignationFormPage({super.key, this.initial});

  final Designation? initial;

  bool get isEdit => initial != null;

  @override
  State<DesignationFormPage> createState() => _DesignationFormPageState();
}

class _DesignationFormPageState extends State<DesignationFormPage> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _name = TextEditingController();

  String? _departmentId;
  bool _isActive = true;
  bool _deptTouched = false;

  List<Department> _departments = const <Department>[];
  Designation? _original;
  bool _submitting = false;
  bool _didInit = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _loadDepartments();
    if (widget.initial != null) _prefill(widget.initial!);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadDepartments() async {
    final DepartmentApi api = context.read<DepartmentApi>();
    try {
      final res = await api.list(active: true, limit: 200);
      if (mounted) setState(() => _departments = res.items);
    } catch (_) {
      /* picker shows the current value */
    }
  }

  void _prefill(Designation g) {
    _original = g;
    _name.text = g.name;
    _departmentId = g.departmentId;
    _isActive = g.isActive;
    if (mounted) setState(() {});
  }

  // ── dirty-state guard ───────────────────────────────────────────────────────
  bool get _isDirty {
    final Designation? o = _original;
    if (o != null) {
      return _name.text.trim() != o.name.trim() ||
          _departmentId != o.departmentId ||
          _isActive != o.isActive;
    }
    return _name.text.trim().isNotEmpty || _departmentId != null;
  }

  Future<void> _attemptClose() async {
    if (_isDirty && !_submitting) {
      final bool? discard = await showAnvDialog<bool>(
        context,
        child: Builder(
          builder: (BuildContext ctx) => AnvDiscardConfirm(
            onKeep: () => Navigator.of(ctx).pop(false),
            onDiscard: () => Navigator.of(ctx).pop(true),
          ),
        ),
      );
      if (discard != true) return;
    }
    if (!mounted) return;
    final NavigatorState nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      context.go('/app/designations');
    }
  }

  String? _nameValidator(String? v) {
    final String s = (v ?? '').trim();
    if (s.isEmpty) return 'Designation name is required';
    if (!RegExp(r"^\p{L}[\p{L}0-9 .'’&/-]*$", unicode: true).hasMatch(s)) {
      return 'Use letters, numbers, spaces, & . \' / - only';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_departmentId == null || _departmentId!.isEmpty) {
      setState(() => _deptTouched = true);
      AppSnack.warning(context, 'Select a department for this designation.');
      return;
    }
    final DesignationApi api = context.read<DesignationApi>();
    setState(() => _submitting = true);
    try {
      if (widget.isEdit) {
        final g = await context.runLoading(
          () => api.update(
            _original!.id,
            original: _original!,
            name: _name.text,
            departmentId: _departmentId,
            isActive: _isActive,
          ),
        );
        if (!mounted) return;
        if (g == null) {
          setState(() => _submitting = false);
          AppSnack.info(context, 'No changes to save.');
          return;
        }
        AppSnack.success(
          context,
          'Saved changes to “${g.name}”.',
          title: 'Updated',
        );
        _close();
      } else {
        final g = await context.runLoading(
          () => api.create(name: _name.text, departmentId: _departmentId!),
        );
        if (!mounted) return;
        AppSnack.success(
          context,
          'Designation “${g.name}” has been created.',
          title: 'Designation added',
        );
        _close();
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, _formError(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(
        context,
        'Could not save the designation. Please try again.',
      );
    }
  }

  void _close() {
    final NavigatorState nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go('/app/designations');
    }
  }

  String _formError(DioException e) {
    final data = e.response?.data;
    final String? code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'duplicate_name':
        return 'A designation with this name already exists in this department.';
      case 'invalid_department':
        return 'Pick a valid, active department.';
      case 'not_found':
        return 'This designation no longer exists.';
      case 'designation_has_users':
        final int n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        return 'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another designation before deactivating.';
      case 'forbidden':
        return 'You don\'t have permission to manage designations.';
      case 'invalid_body':
        return 'Please check the form — some values look invalid.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save the designation. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final bool isEdit = widget.isEdit;
    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (bool didPop, _) {
        if (!didPop) _attemptClose();
      },
      child: AnvSideSheetScaffold(
        title: isEdit ? 'Edit designation' : 'Add designation',
        onClose: _attemptClose,
        body: SingleChildScrollView(child: _form(isEdit)),
      ),
    );
  }

  Widget _form(bool isEdit) {
    final AnvColors c = context.anv.colors;
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // The frame's "section · Details" `289:15044` is a heading pair at
          // gap 2 — no card, border or icon — so this is not AnvSection, which
          // IS a card. 289:15045 is 14/20 Semi Bold on text/primary.
          Text(
            'Details',
            style: AnvType.labelMd.copyWith(
              color: c.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AnvSpace.s25),
          Text(
            'The role and where it belongs',
            style: AnvType.bodySm.copyWith(color: c.textTertiary),
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _name,
            label: 'Designation name *',
            hint: 'e.g. Sales Manager',
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            autofocus: !isEdit,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L}0-9 .'’&/-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
            onChanged: (_) => setState(() {}),
            validator: _nameValidator,
          ),
          const SizedBox(height: AnvSpace.s200),
          _departmentPicker(c),
          if (isEdit) ...<Widget>[
            const SizedBox(height: AnvSpace.s200),
            AnvStatusRow(
              value: _isActive,
              subtitle: _isActive
                  ? 'This designation is in use.'
                  : 'Hidden from the active list (you can re-activate anytime).',
              onChanged: (bool v) => setState(() => _isActive = v),
            ),
          ],
          const SizedBox(height: AnvSpace.s200),
          FilledButton(
            onPressed: _submitting ? null : _submit,
            child: Text(
              _submitting
                  ? 'Saving…'
                  : (isEdit ? 'Save changes' : 'Create designation'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _departmentPicker(AnvColors c) {
    final List<AnvSearchableItem<String?>> items = <AnvSearchableItem<String?>>[
      for (final Department d in _departments)
        AnvSearchableItem<String?>(
          d.id,
          d.branchName != null && d.branchName!.isNotEmpty
              ? '${d.name} · ${d.branchName}'
              : d.name,
        ),
    ];
    // A stored department missing from the loaded list still needs a name —
    // which is why AnvSearchableSelect never asserts value ∈ items.
    if (_departmentId != null &&
        !_departments.any((Department d) => d.id == _departmentId)) {
      items.add(
        AnvSearchableItem<String?>(
          _departmentId,
          _original?.departmentName ?? 'Current department',
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AnvSearchableSelect<String?>(
          value: _departmentId,
          label: 'Department *',
          icon: Icons.account_tree_outlined,
          items: items,
          onChanged: (String? v) => setState(() {
            _departmentId = v;
            _deptTouched = true;
          }),
        ),
        if (_deptTouched && (_departmentId == null || _departmentId!.isEmpty))
          Padding(
            padding: const EdgeInsets.only(
              top: AnvSpace.s75,
              left: AnvSpace.s50,
            ),
            child: Text(
              'Select a department',
              style: AnvType.caption.copyWith(color: c.statusDangerFg),
            ),
          ),
      ],
    );
  }
}
