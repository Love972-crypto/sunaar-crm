import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/snackbars.dart';
import '../../models/branch.dart';
import '../../models/department.dart';
import '../../models/managed_user.dart';
import '../../services/branch_api.dart';
import '../../services/department_api.dart';
import '../../services/user_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/anv_form.dart';
import '../../widgets/anv_searchable_select.dart';
import '../../widgets/anv_side_sheet.dart';

/// Create / edit a department (apptask Day-29 T1).
///   • CREATE — `DepartmentFormPage()`         → `POST /v1/departments`
///   • EDIT   — `DepartmentFormPage(initial:)` → `PATCH /v1/departments/:id`
/// Pops `true` on success so the list refreshes.
///
/// ## Rebuilt from the approved W2 frames (`D-371`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, family *Sheet — Add department*, all
/// five drawn instances: `289:14884` Desktop 1280 · `289:14914` its dark twin ·
/// `289:14974` Mobile 390 · `289:15006` its dark twin · `289:14944` Tablet 834.
///
/// ### One chrome, not three
///
/// This page used to render **three** presentations — a full page under
/// `AppShell`, a side sheet, and a centred dialog — and the route mounted the
/// one no frame draws. It now renders only its content inside
/// [AnvSideSheetScaffold]; the shell comes from [showAnvDialog], which is a
/// centred 520 card at and above the tablet band and a bottom sheet below it.
/// That is what the frames draw: `289:14884` is 520 wide with radius 16 on four
/// corners, and `289:14974` is a bottom sheet: rounded [16, 16, 0, 0] — top
/// only, square where it meets the screen edge — and sized to its own content
/// (its dark twin `289:15006` is 427 tall; the light frame's 844 is dead canvas).
///
/// ### Two things the frames do not settle, recorded rather than guessed
///
/// 1. **The fields in the sheet frames are hand-drawn frames, not `Text field`
///    instances** — their label reads 12 where the component's is 13, and their
///    control is 44/r10 where the component's is 40/r8 inside a 44 wrapper. The
///    governed component `13:39` is the authority for a field, so [AnvField]
///    stands and the frame's approximations are not copied.
/// 2. **Edit mode is undrawn.** There is no *Sheet — Edit department* family;
///    only Add is drawn. The Status toggle below exists in edit only, has no
///    frame, and keeps its shipped behaviour unchanged.
class DepartmentFormPage extends StatefulWidget {
  const DepartmentFormPage({super.key, this.initial});

  final Department? initial;

  bool get isEdit => initial != null;

  @override
  State<DepartmentFormPage> createState() => _DepartmentFormPageState();
}

class _DepartmentFormPageState extends State<DepartmentFormPage> {
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  final TextEditingController _name = TextEditingController();

  String? _branchId;
  String? _headId;
  bool _isActive = true;
  bool _branchTouched = false;

  List<Branch> _branches = const <Branch>[];
  List<ManagedUser> _users = const <ManagedUser>[];
  Department? _original;
  bool _submitting = false;
  bool _didInit = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _loadPickers();
    if (widget.initial != null) _prefill(widget.initial!);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _loadPickers() async {
    final BranchApi branchApi = context.read<BranchApi>();
    final UserApi userApi = context.read<UserApi>();
    try {
      final b = await branchApi.list(active: true, limit: 200);
      if (mounted) setState(() => _branches = b.items);
    } catch (_) {
      /* picker just shows the current value */
    }
    try {
      final u = await userApi.list(active: true, limit: 200);
      if (mounted) setState(() => _users = u.items);
    } catch (_) {
      /* head is optional */
    }
  }

  void _prefill(Department d) {
    _original = d;
    _name.text = d.name;
    _branchId = d.branchId;
    _headId = d.headUserId;
    _isActive = d.isActive;
    if (mounted) setState(() {});
  }

  // ── dirty-state guard ───────────────────────────────────────────────────────
  bool get _isDirty {
    final Department? o = _original;
    if (o != null) {
      return _name.text.trim() != o.name.trim() ||
          _branchId != o.branchId ||
          _headId != o.headUserId ||
          _isActive != o.isActive;
    }
    return _name.text.trim().isNotEmpty || _branchId != null || _headId != null;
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
      context.go('/app/departments');
    }
  }

  String? _nameValidator(String? v) {
    final String s = (v ?? '').trim();
    if (s.isEmpty) return 'Department name is required';
    if (!RegExp(r"^\p{L}[\p{L} .'’&-]*$", unicode: true).hasMatch(s)) {
      return 'Use letters, spaces, & . \' - only';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_branchId == null || _branchId!.isEmpty) {
      setState(() => _branchTouched = true);
      AppSnack.warning(context, 'Select a branch for this department.');
      return;
    }
    final DepartmentApi api = context.read<DepartmentApi>();
    setState(() => _submitting = true);
    try {
      if (widget.isEdit) {
        final d = await context.runLoading(
          () => api.update(
            _original!.id,
            original: _original!,
            name: _name.text,
            branchId: _branchId,
            headUserId: _headId,
            isActive: _isActive,
          ),
        );
        if (!mounted) return;
        if (d == null) {
          setState(() => _submitting = false);
          AppSnack.info(context, 'No changes to save.');
          return;
        }
        AppSnack.success(
          context,
          'Saved changes to “${d.name}”.',
          title: 'Updated',
        );
        _close();
      } else {
        final d = await context.runLoading(
          () => api.create(
            name: _name.text,
            branchId: _branchId!,
            headUserId: _headId,
          ),
        );
        if (!mounted) return;
        AppSnack.success(
          context,
          'Department “${d.name}” has been created.',
          title: 'Department added',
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
        'Could not save the department. Please try again.',
      );
    }
  }

  void _close() {
    final NavigatorState nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go('/app/departments');
    }
  }

  String _formError(DioException e) {
    final data = e.response?.data;
    final String? code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'duplicate_name':
        return 'A department with this name already exists in this branch.';
      case 'invalid_branch':
        return 'Pick a valid, active branch.';
      case 'invalid_head':
        return 'The selected head is not a valid user. Pick another.';
      case 'not_found':
        return 'This department no longer exists.';
      case 'department_has_users':
        final int n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        return 'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another department before deactivating.';
      case 'forbidden':
        return 'You don\'t have permission to manage departments.';
      case 'invalid_body':
        return 'Please check the form — some values look invalid.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save the department. Please try again.';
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
        title: isEdit ? 'Edit department' : 'Add department',
        onClose: _attemptClose,
        body: SingleChildScrollView(child: _form(isEdit)),
      ),
    );
  }

  /// The body the frames draw: a heading pair, three fields, and a full-width
  /// primary action — at gap 16, which is `AnvSpace.s200`.
  Widget _form(bool isEdit) {
    final AnvColors c = context.anv.colors;
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // NOT AnvSection: the frame's "section · Details" `289:14890` is a
          // heading pair — two texts at gap 2 — with no card, border or icon.
          // 289:14891 is 14/20 Semi Bold on text/primary, so `label/md` carries
          // the size and the weight is the frame's, not a preference.
          Text(
            'Details',
            style: AnvType.labelMd.copyWith(
              color: c.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AnvSpace.s25),
          Text(
            'What this department is and where it sits',
            style: AnvType.bodySm.copyWith(color: c.textTertiary),
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _name,
            label: 'Department name *',
            hint: 'e.g. Sales',
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            autofocus: !isEdit,
            inputFormatters: <TextInputFormatter>[
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'’&-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
            onChanged: (_) => setState(() {}),
            validator: _nameValidator,
          ),
          const SizedBox(height: AnvSpace.s200),
          _branchPicker(c),
          const SizedBox(height: AnvSpace.s200),
          _headPicker(),
          if (isEdit) ...<Widget>[
            const SizedBox(height: AnvSpace.s200),
            AnvStatusRow(
              value: _isActive,
              subtitle: _isActive
                  ? 'This department is in use.'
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
                  : (isEdit ? 'Save changes' : 'Create department'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _branchPicker(AnvColors c) {
    final List<AnvSearchableItem<String?>> items = <AnvSearchableItem<String?>>[
      for (final Branch b in _branches) AnvSearchableItem<String?>(b.id, b.name),
    ];
    // A stored branch missing from the loaded list still needs a name, not a
    // blank field — which is why AnvSearchableSelect never asserts value ∈ items.
    if (_branchId != null && !_branches.any((Branch b) => b.id == _branchId)) {
      items.add(
        AnvSearchableItem<String?>(
          _branchId,
          _original?.branchName ?? 'Current branch',
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        AnvSearchableSelect<String?>(
          value: _branchId,
          label: 'Branch *',
          icon: Icons.apartment_outlined,
          items: items,
          onChanged: (String? v) => setState(() {
            _branchId = v;
            _branchTouched = true;
            // The head must belong to the chosen branch — drop a now-invalid head.
            if (_headId != null &&
                !_users.any(
                  (ManagedUser u) => u.id == _headId && u.branchId == v,
                )) {
              _headId = null;
            }
          }),
        ),
        if (_branchTouched && (_branchId == null || _branchId!.isEmpty))
          Padding(
            padding: const EdgeInsets.only(top: AnvSpace.s75, left: AnvSpace.s50),
            child: Text(
              'Select a branch',
              style: AnvType.caption.copyWith(color: c.statusDangerFg),
            ),
          ),
      ],
    );
  }

  Widget _headPicker() {
    // Only users IN the selected branch can lead it (plan requirement). Before a
    // branch is picked the picker stays empty, so the relationship is never
    // ambiguous.
    final List<ManagedUser> inBranch = _branchId == null
        ? const <ManagedUser>[]
        : _users.where((ManagedUser u) => u.branchId == _branchId).toList();
    final List<AnvSearchableItem<String?>> items = <AnvSearchableItem<String?>>[
      const AnvSearchableItem<String?>(null, 'No head'),
      for (final ManagedUser u in inBranch)
        AnvSearchableItem<String?>(u.id, u.pickerLabel, searchText: u.roleLabel),
    ];
    if (_headId != null && !inBranch.any((ManagedUser u) => u.id == _headId)) {
      items.add(
        AnvSearchableItem<String?>(
          _headId,
          _original?.headName ?? 'Current head',
        ),
      );
    }
    return AnvSearchableSelect<String?>(
      value: _headId,
      label: 'Department head',
      icon: Icons.person_pin_circle_outlined,
      items: items,
      onChanged: (String? v) => setState(() => _headId = v),
    );
  }
}
