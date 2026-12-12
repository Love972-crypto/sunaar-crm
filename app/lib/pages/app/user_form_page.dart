import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/department.dart';
import '../../models/designation.dart';
import '../../models/managed_user.dart';
import '../../models/shift.dart';
import '../../models/payroll_group.dart';
import '../../services/branch_api.dart';
import '../../services/department_api.dart';
import '../../services/designation_api.dart';
import '../../services/shift_api.dart';
import '../../services/payroll_group_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/field_label.dart';
import '../../widgets/form_section.dart';
import '../../widgets/employee_assets_panel.dart';
import 'app_shell.dart';
import 'user_role_ui.dart';

/// Invite / edit a user (apptask Day-27 T2). One page, two modes:
///   • INVITE — `UserFormPage()`          → `POST /auth/signup` (emails a set-pw link)
///   • EDIT   — `UserFormPage(initial:)`   → `PATCH /v1/users/:id` (diff)
/// Pops `true` on success so the list/detail refreshes (live auto-reflect).
/// The form body's scroll view, keyed so a test can read the `EdgeInsets` the
/// contract produced at each band (`D-399`).
const Key employeeFormBodyKey = ValueKey<String>('employee-form-body');

class UserFormPage extends StatefulWidget {
  const UserFormPage({super.key, this.initial, this.inSheet = false});

  final ManagedUser? initial;

  /// True when hosted in a side-sheet (shows a close-X instead of a back arrow).
  final bool inSheet;

  bool get isEdit => initial != null;

  @override
  State<UserFormPage> createState() => _UserFormPageState();
}

class _UserFormPageState extends State<UserFormPage> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _mobile = TextEditingController();
  final _empCode = TextEditingController();
  final _payRate = TextEditingController();

  String _role = 'user';
  String _partnerType = 'employee';
  String? _branchId;
  bool _isCrmUser = false;
  bool _receivesLeads = true;
  bool _isActive = true;
  String _payBasis = 'monthly';
  String? _payrollGroupId;
  bool _pfApplicable = false;
  bool _esiApplicable = false;

  List<Branch> _branches = const [];
  String? _departmentId;
  String? _designationId;
  String? _shiftId;
  String? _reportingToUserId;
  DateTime? _dateOfJoining;
  List<Department> _departments = const [];
  List<Designation> _designations = const [];
  List<Shift> _shifts = const [];
  List<ManagedUser> _managers = const [];
  List<PayrollGroup> _payrollGroups = const [];
  bool _loadingDesignations = false;
  ManagedUser? _original;
  bool _isSuperAdmin = false;
  bool _submitting = false;
  bool _isDirty = false;
  bool _didInit = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _isSuperAdmin = context.read<AppState>().currentUser?.role == 'super_admin';
    _loadBranches();
    _loadPayrollGroups();
    // On EDIT, _prefill sets _branchId THEN loads the branch-scoped org lists (so the
    // department dropdown is filtered to the user's branch from the first frame).
    if (widget.initial != null) _prefill(widget.initial!);
  }

  @override
  void dispose() {
    for (final c in [_name, _email, _mobile, _empCode, _payRate]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadBranches() async {
    try {
      final res = await context.read<BranchApi>().list(
        active: true,
        limit: 200,
      );
      if (!mounted) return;
      setState(() => _branches = res.items);
    } catch (_) {
      // Branch is optional — a failed list just means the picker shows "No branch"
      // (+ the current branch on edit). Don't block the form.
    }
  }

  Future<void> _loadPayrollGroups() async {
    try {
      final page = await context.read<PayrollGroupApi>().list(
        isActive: true,
        limit: 200,
      );
      if (mounted) setState(() => _payrollGroups = page.items);
    } catch (_) {
      // Pay can still be initialized and inherit the branch/default group.
    }
  }

  // ── Org-placement loads (Day-46). Departments are branch-scoped; designations
  // cascade off the chosen department; shifts + managers are tenant-wide. ──────────────
  Future<void> _loadDepartments() async {
    try {
      final res = await context.read<DepartmentApi>().list(
        active: true,
        branchId: _branchId,
        limit: 200,
      );
      if (mounted) setState(() => _departments = res.items);
    } catch (_) {
      /* picker just shows "No department" */
    }
  }

  Future<void> _loadDesignations(String? deptId) async {
    if (deptId == null) {
      if (mounted) setState(() => _designations = const []);
      return;
    }
    setState(() => _loadingDesignations = true);
    try {
      final res = await context.read<DesignationApi>().list(
        active: true,
        departmentId: deptId,
        limit: 200,
      );
      if (mounted) {
        setState(() {
          _designations = res.items;
          _loadingDesignations = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loadingDesignations = false);
    }
  }

  Future<void> _loadShifts() async {
    try {
      final res = await context.read<ShiftApi>().list(active: true, limit: 200);
      if (mounted) setState(() => _shifts = res.items);
    } catch (_) {
      /* a hidden picker is the safe default */
    }
  }

  Future<void> _loadManagers() async {
    try {
      // excludeOwner: the super_admin (workspace owner) isn't a reportable manager and
      // isn't in the directory — keep them out of the "Reports to" picker too.
      final res = await context.read<UserApi>().list(
        active: true,
        limit: 200,
        excludeOwner: true,
      );
      if (mounted) setState(() => _managers = res.items);
    } catch (_) {
      /* picker shows "No manager" */
    }
  }

  void _onBranchChanged(String? v) {
    setState(() {
      _isDirty =
          true; // AppSearchableSelect doesn't fire Form.onChanged → mark dirty
      _branchId = v;
      // STRICT coherence — a dept/designation belongs to a branch, so clear them when
      // the branch changes (the admin re-picks; never a silent stale mismatch).
      _departmentId = null;
      _designationId = null;
      _designations = const [];
    });
    _loadDepartments();
  }

  void _onDepartmentChanged(String? v) {
    setState(() {
      _isDirty = true;
      _departmentId = v;
      _designationId =
          null; // a designation belongs to a department → clear on change
      _designations = const [];
    });
    _loadDesignations(v);
  }

  void _prefill(ManagedUser u) {
    _original = u;
    _name.text = u.name;
    _email.text = u.email ?? '';
    _mobile.text = u.mobile ?? '';
    _empCode.text = u.empCode ?? '';
    _role = u.role;
    _partnerType = u.partnerType ?? 'employee';
    _branchId = u.branchId;
    _departmentId = u.departmentId;
    _designationId = u.designationId;
    _shiftId = u.shiftId;
    _reportingToUserId = u.reportingToUserId;
    _dateOfJoining = u.dateOfJoining;
    _isCrmUser = u.isCrmUser;
    _receivesLeads = u.receivesLeads;
    _isActive = u.isActive;
    // Load the org-placement lists now that _branchId is set (departments are
    // branch-scoped; designations cascade off the user's current department).
    _loadDepartments();
    _loadShifts();
    _loadManagers();
    if (u.departmentId != null) _loadDesignations(u.departmentId);
    if (mounted) setState(() {});
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;

    final api = context.read<UserApi>();
    setState(() => _submitting = true);
    try {
      if (widget.isEdit) {
        final u = await context.runLoading(
          () => api.update(
            _original!.id,
            original: _original!,
            name: _name.text,
            mobile: _mobile.text,
            role: _role,
            branchId: _branchId,
            departmentId: _departmentId,
            designationId: _designationId,
            reportingToUserId: _reportingToUserId,
            shiftId: _shiftId,
            dateOfJoining: _dojIso(),
            isCrmUser: _isCrmUser,
            receivesLeads: _receivesLeads,
            isActive: _isActive,
          ),
        );
        if (!mounted) return;
        if (u == null) {
          // Nothing actually changed — don't claim a save that never happened.
          setState(() => _submitting = false);
          AppSnack.info(context, 'No changes to save.');
          return;
        }
        AppSnack.success(
          context,
          'Saved changes to “${u.name}”.',
          title: 'Updated',
        );
        _close();
      } else {
        final result = await context.runLoading(
          () => api.invite(
            name: _name.text,
            email: _email.text,
            mobile: _mobile.text,
            role: _role,
            partnerType: _partnerType,
            empCode: _partnerType == 'employee' ? _empCode.text : null,
            branchId: _branchId,
            departmentId: _departmentId,
            designationId: _designationId,
            isCrmUser: _isCrmUser,
            payBasis: _payRate.text.trim().isEmpty ? null : _payBasis,
            rateAmount: double.tryParse(_payRate.text.trim()),
            payrollGroupId: _payrollGroupId,
            compensationEffectiveFrom: _todayIso(),
            pfApplicable: _pfApplicable,
            esiApplicable: _esiApplicable,
          ),
        );
        if (!mounted) return;
        if (result.emailed) {
          AppSnack.success(
            context,
            'We emailed ${_email.text.trim()} a link to set their password.',
            title: 'Invitation sent',
          );
        } else {
          // SMTP off (dev) — hand the admin the link + temp password to share.
          await _showInviteLinkDialog(result);
        }
        if (mounted) await _offerAssetAssignment(result);
        if (mounted) _close();
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, _formError(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, 'Could not save. Please try again.');
    }
  }

  void _close() {
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go('/app/users');
    }
  }

  Future<void> _showInviteLinkDialog(InviteResult r) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        title: const Text('User invited'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Email isn\'t configured, so share this set-password link with the '
              'user. It expires in 24 hours.',
              style: TextStyle(
                color: context.colors.textSecondary,
                height: 1.4,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            if (r.verificationLink != null)
              _copyRow('Set-password link', r.verificationLink!),
            if (r.defaultPassword != null) ...[
              const SizedBox(height: AppSpacing.sm),
              _copyRow('Temporary password', r.defaultPassword!),
            ],
          ],
        ),
        actions: [
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _offerAssetAssignment(InviteResult result) async {
    final user = result.user;
    if (user == null) return;
    final assign = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
        title: const Text('Employee created'),
        content: Text(
          'Would you like to hand over company assets to ${user.name} now?',
          style: TextStyle(color: context.colors.textSecondary, height: 1.4),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Skip for now'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: AppColors.primary),
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.devices_other_outlined),
            label: const Text('Assign assets'),
          ),
        ],
      ),
    );
    if (assign != true || !mounted) return;

    final issued = await showBatchAssetIssueSheet(
      context,
      employeeId: user.id,
      employeeName: user.name,
    );
    if (!mounted) return;
    if (issued == true) {
      AppSnack.success(
        context,
        'Assets assigned to ${user.name}.',
        title: 'Handover created',
      );
    } else {
      AppSnack.info(
        context,
        'The employee is safe. Resume later from Employee 360 → Assets.',
        title: 'Asset assignment not completed',
      );
    }
  }

  Widget _copyRow(String label, String value) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration(radius: AppRadius.sm)
          : BoxDecoration(
              color: context.colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(color: context.colors.border),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  value,
                  maxLines: 2,
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: 12.5,
                  ),
                ),
              ),
              AppCopyIconButton(label: label, value: value),
            ],
          ),
        ],
      ),
    );
  }

  String _formError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final field = data is Map ? data['field']?.toString() : null;
    switch (code) {
      case 'plan_limit_reached':
        final lim = data is Map ? (data['limit'] as num?)?.toInt() : null;
        return 'You\'ve reached your plan\'s limit${lim != null ? ' of $lim users' : ''}. '
            'Upgrade your plan in Billing to add more.';
      case 'duplicate':
        final what = field == 'email'
            ? 'email'
            : field == 'mobile'
            ? 'mobile number'
            : field == 'emp_code'
            ? 'employee code'
            : 'detail';
        return 'A user with this $what already exists.';
      case 'forbidden_role':
        return 'Only a super admin can grant the Admin role.';
      case 'forbidden_target':
        return 'You can\'t modify a super admin.';
      case 'cannot_change_own_role':
        return 'You can\'t change your own role.';
      case 'cannot_deactivate_self':
        return 'You can\'t deactivate your own account.';
      case 'invalid_branch':
        return 'Pick a valid, active branch.';
      case 'invalid_department':
        return 'Pick a valid, active department.';
      case 'invalid_designation':
        return 'Pick a valid, active designation.';
      case 'invalid_shift':
        return 'Pick a valid, active shift.';
      case 'invalid_payroll_group':
        return 'Pick a valid, active payroll group.';
      case 'compensation_not_migrated':
        return 'The owner must run the Payroll V2 compensation migration before pay can be set during invite.';
      case 'payroll_group_assignment_not_migrated':
        return 'The owner must run the payroll-group assignment migration before this payroll setup can be saved.';
      case 'statutory_profile_not_migrated':
        return 'The owner must run the statutory employee-profile migration before PF/ESI setup can be saved.';
      case 'manager_without_branch':
        return 'Assign a branch before creating a manager.';
      case 'invalid_manager':
        return 'Pick a valid, active user as the manager.';
      case 'cannot_report_to_self':
        return 'A user can\'t report to themselves.';
      case 'department_branch_mismatch':
        return 'That department isn\'t in the selected branch — pick a matching one.';
      case 'designation_department_mismatch':
        return 'That designation isn\'t in the selected department — pick a matching one.';
      case 'forbidden':
        return 'You don\'t have permission to manage users.';
      case 'invalid_body':
        return 'Please check the form — some values look invalid.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save. Please try again.';
  }

  Future<void> _attemptClose() async {
    if (_isDirty && !_submitting) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => HrmsClayAlertDialog(
          backgroundColor: context.colors.surface,
          title: const Text('Discard changes?'),
          content: const Text('Your unsaved changes will be lost.'),
          actions: [
            AppButton(
              label: 'Keep editing',
              variant: AppButtonVariant.tertiary,
              onPressed: () => Navigator.pop(ctx, false),
            ),
            AppButton(
              label: 'Discard',
              variant: AppButtonVariant.danger,
              keepLabelOnMobile: true,
              onPressed: () => Navigator.pop(ctx, true),
            ),
          ],
        ),
      );
      if (discard != true) return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      context.go('/app/users');
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.isEdit;
    Widget bodyBuilder(BuildContext bodyContext) => Center(
      child: SingleChildScrollView(
        key: employeeFormBodyKey,
        // `21:302` (Desktop `21:192`) pads 24 down and 28 across; `27:701`
        // (Mobile `27:695`) pads 16 both ways (`D-399`).
        padding: EdgeInsets.symmetric(
          horizontal: bodyContext.employeeFormGutterX,
          vertical: bodyContext.employeeFormPadY,
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Form(
            key: _formKey,
            onChanged: () {
              if (!_isDirty) setState(() => _isDirty = true);
            },
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _detailsSection(isEdit),
                const SizedBox(height: AppSpacing.lg),
                _accessSection(),
                const SizedBox(height: AppSpacing.lg),
                _orgSection(bodyContext, forInvite: !isEdit),
                if (!isEdit) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _employmentSection(),
                  if (_partnerType == 'employee') ...[
                    const SizedBox(height: AppSpacing.lg),
                    _inviteCompensationSection(),
                  ],
                ],
                if (isEdit) ...[
                  const SizedBox(height: AppSpacing.lg),
                  _statusSection(),
                ],
                const SizedBox(height: AppSpacing.xl),
                AppButton(
                  label: _submitting
                      ? 'Saving…'
                      : (isEdit ? 'Save changes' : 'Send invite'),
                  icon: isEdit ? Icons.save_outlined : Icons.send_rounded,
                  fullWidth: true,
                  loading: _submitting,
                  onPressed: _submit,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return PopScope(
      canPop: !_isDirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _attemptClose();
      },
      // In a side-sheet the form keeps its own compact close-X chrome; as a full route it
      // adopts the shared app shell (sidebar + topbar + standard backdrop).
      child: widget.inSheet
          ? AppSideSheetScaffold(
              title: isEdit ? 'Edit user' : 'Invite user',
              onClose: _attemptClose,
              body: bodyBuilder(context),
            )
          : AppShell(
              activeNav: 'users',
              title: isEdit ? 'Edit user' : 'Invite user',
              showBack: true,
              child: Builder(builder: bodyBuilder),
            ),
    );
  }

  Widget _detailsSection(bool isEdit) {
    return FormSection(
      title: 'User details',
      icon: Icons.badge_outlined,
      children: [
        AppTextField(
          controller: _name,
          label: 'Full name *',
          hint: 'e.g. Ravi Kumar',
          icon: Icons.person_outline,
          textCapitalization: TextCapitalization.words,
          inputFormatters: [
            FilteringTextInputFormatter.allow(
              RegExp(r"[\p{L} .'’-]", unicode: true),
            ),
            LengthLimitingTextInputFormatter(120),
          ],
          validator: (v) {
            final s = (v ?? '').trim();
            if (s.isEmpty) return 'Name is required';
            if (!RegExp(
              r"^\p{L}+(?:[ .'’-]+\p{L}+)*$",
              unicode: true,
            ).hasMatch(s)) {
              return 'Enter a valid name';
            }
            return null;
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        if (isEdit)
          // Email is the login identity + tied to verification — not editable here.
          _readOnlyRow(
            Icons.mail_outline,
            'Email',
            _email.text.isEmpty ? '—' : _email.text,
          )
        else
          AppTextField(
            controller: _email,
            label: 'Email *',
            hint: 'name@company.com',
            icon: Icons.mail_outline,
            keyboardType: TextInputType.emailAddress,
            validator: (v) {
              final s = (v ?? '').trim();
              if (s.isEmpty) return 'Email is required';
              // Match the backend's z.string().email() strictness so the user gets
              // inline feedback instead of a generic server-side rejection.
              if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s)) {
                return 'Enter a valid email';
              }
              return null;
            },
          ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _mobile,
          label: 'Mobile *',
          hint: 'e.g. 9876543210',
          icon: Icons.phone_outlined,
          keyboardType: TextInputType.phone,
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]')),
          ],
          validator: (v) {
            final s = (v ?? '').trim();
            if (s.isEmpty) return 'Mobile is required';
            final digits = s.replaceAll(RegExp(r'[^0-9]'), '').length;
            // Match the backend (trim().min(6).max(20)) so an over-long number fails
            // inline, not as a generic server reject.
            if (digits < 6 || digits > 15 || s.length > 20) {
              return 'Enter a valid mobile number';
            }
            return null;
          },
        ),
      ],
    );
  }

  Widget _accessSection() {
    return FormSection(
      title: 'Role & access',
      icon: Icons.admin_panel_settings_outlined,
      children: [
        _roleDropdown(),
        const SizedBox(height: AppSpacing.lg),
        _branchDropdown(),
        const SizedBox(height: AppSpacing.md),
        _switchTile(
          value: _isCrmUser,
          title: 'CRM user',
          subtitle:
              'Can work leads and customers in the CRM (counts toward CRM seats).',
          onChanged: (v) => setState(() {
            _isCrmUser = v;
            _isDirty = true;
          }),
        ),
        // A CRM login and a calling seat are not the same thing.
        if (_isCrmUser)
          _switchTile(
            value: _receivesLeads,
            title: 'Receives new leads',
            subtitle:
                'Off for people who use the CRM but should never be given a lead — managers, '
                'accounts, or the owner. They can still be given leads by hand.',
            onChanged: (v) => setState(() {
              _receivesLeads = v;
              _isDirty = true;
            }),
          ),
      ],
    );
  }

  // A SwitchListTile wrapped in a transparent Material — the _FormSection card paints
  // a coloured DecoratedBox, and a ListTile's ink needs its own Material between it and
  // that colour (else Flutter asserts "wrap the ListTile in its own Material widget").
  Widget _switchTile({
    required bool value,
    required String title,
    required String subtitle,
    required ValueChanged<bool> onChanged,
  }) {
    return Material(
      type: MaterialType.transparency,
      child: SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: value,
        activeThumbColor: AppColors.primary,
        title: Text(
          title,
          style: TextStyle(
            color: context.colors.textPrimary,
            fontWeight: FontWeight.w600,
            fontSize: 14.5,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: TextStyle(color: context.colors.textSecondary, fontSize: 12.5),
        ),
        onChanged: onChanged,
      ),
    );
  }

  Widget _roleDropdown() {
    // Assignable roles, gated by the caller's tier (only a super_admin grants admin).
    final roles = <String>[if (_isSuperAdmin) 'admin', 'manager', 'user'];
    // Surface the user's CURRENT role even if the caller can't assign it (e.g. an
    // admin editing another admin) so the trigger isn't blank — leaving it untouched
    // sends no change (diff), so it can't accidentally demote them.
    if (!roles.contains(_role)) roles.insert(0, _role);
    return AppSearchableSelect<String>(
      value: _role,
      label: 'Role *',
      icon: Icons.shield_outlined,
      items: [for (final r in roles) AppSearchableItem(r, roleLabelOf(r))],
      onChanged: (v) => setState(() {
        _role = v ?? 'user';
        _isDirty = true;
      }),
    );
  }

  Widget _branchDropdown() {
    final items = <AppSearchableItem<String?>>[
      const AppSearchableItem(null, 'No branch'),
      for (final b in _branches) AppSearchableItem(b.id, b.name),
    ];
    // Surface a stored branch that isn't in the loaded list (e.g. inactive) so the
    // trigger isn't blank (which invites an accidental unassign).
    if (_branchId != null && !_branches.any((b) => b.id == _branchId)) {
      items.add(
        AppSearchableItem(_branchId, _original?.branchName ?? 'Current branch'),
      );
    }
    return AppSearchableSelect<String?>(
      value: _branchId,
      label: 'Branch',
      icon: Icons.apartment_outlined,
      items: items,
      onChanged: _onBranchChanged,
    );
  }

  Widget _orgSection(BuildContext context, {bool forInvite = false}) {
    return FormSection(
      title: 'Org placement',
      icon: Icons.account_tree_outlined,
      children: [
        _departmentDropdown(),
        const SizedBox(height: AppSpacing.lg),
        _designationDropdown(),
        // Shift / manager / joining-date are NOT in the invite (signup) payload — showing
        // them here would silently DROP them on save. They're set after inviting from the
        // employee's profile; on EDIT the full set persists via PATCH.
        if (forInvite)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.md),
            child: Text(
              'Set the shift, manager and joining date after inviting — from the new '
              'employee\'s profile.',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          )
        else ...[
          const SizedBox(height: AppSpacing.lg),
          _shiftDropdown(),
          const SizedBox(height: AppSpacing.lg),
          _reportingToDropdown(),
          const SizedBox(height: AppSpacing.lg),
          _dateOfJoiningField(context),
        ],
      ],
    );
  }

  Widget _departmentDropdown() {
    final items = <AppSearchableItem<String?>>[
      const AppSearchableItem(null, 'No department'),
      for (final d in _departments) AppSearchableItem(d.id, d.name),
    ];
    if (_departmentId != null &&
        !_departments.any((d) => d.id == _departmentId)) {
      items.add(
        AppSearchableItem(
          _departmentId,
          _original?.departmentName ?? 'Current department',
        ),
      );
    }
    return AppSearchableSelect<String?>(
      value: _departmentId,
      label: 'Department',
      icon: Icons.account_tree_outlined,
      items: items,
      onChanged: _onDepartmentChanged,
    );
  }

  Widget _designationDropdown() {
    final hasDept = _departmentId != null;
    final items = <AppSearchableItem<String?>>[
      const AppSearchableItem(null, 'No designation'),
      for (final g in _designations) AppSearchableItem(g.id, g.name),
    ];
    if (_designationId != null &&
        !_designations.any((g) => g.id == _designationId)) {
      items.add(
        AppSearchableItem(
          _designationId,
          _original?.designationName ?? 'Current designation',
        ),
      );
    }
    return AppSearchableSelect<String?>(
      value: _designationId,
      label: hasDept
          ? (_loadingDesignations ? 'Designation (loading…)' : 'Designation')
          : 'Designation (pick a department first)',
      icon: Icons.badge_outlined,
      items: items,
      onChanged: (v) => setState(() {
        _isDirty = true;
        _designationId = v;
      }),
    );
  }

  Widget _shiftDropdown() {
    final items = <AppSearchableItem<String?>>[
      const AppSearchableItem(null, 'No shift'),
      for (final s in _shifts) AppSearchableItem(s.id, s.name),
    ];
    if (_shiftId != null && !_shifts.any((s) => s.id == _shiftId)) {
      items.add(
        AppSearchableItem(_shiftId, _original?.shiftName ?? 'Current shift'),
      );
    }
    return AppSearchableSelect<String?>(
      value: _shiftId,
      label: 'Shift',
      icon: Icons.schedule_outlined,
      items: items,
      onChanged: (v) => setState(() {
        _isDirty = true;
        _shiftId = v;
      }),
    );
  }

  // ── Seniority filter for the "Reports to" picker (T2). A manager must OUTRANK the
  // employee — LOWER designation level = MORE senior. Unranked (null) managers are always
  // eligible; if the filter would empty the list, fall back to ALL (never an empty picker).
  int? _employeeLevel() {
    for (final d in _designations) {
      if (d.id == _designationId) return d.level;
    }
    return _original?.designationLevel;
  }

  List<ManagedUser> _eligibleManagers() {
    final all = _managers.where((m) => m.id != _original?.id).toList();
    final empLevel = _employeeLevel();
    if (empLevel == null) return all; // employee has no rank yet → no filter
    final senior = all
        .where(
          (m) => m.designationLevel == null || m.designationLevel! < empLevel,
        )
        .toList();
    return senior.isEmpty ? all : senior; // never collapse to an empty picker
  }

  Widget _reportingToDropdown() {
    final managers = _eligibleManagers();
    final items = <AppSearchableItem<String?>>[
      const AppSearchableItem(null, 'No manager'),
      for (final m in managers)
        AppSearchableItem(m.id, m.pickerLabel, searchText: m.roleLabel),
    ];
    if (_reportingToUserId != null &&
        !managers.any((m) => m.id == _reportingToUserId)) {
      items.add(
        AppSearchableItem(
          _reportingToUserId,
          _original?.reportingToName ?? 'Current manager',
        ),
      );
    }
    return AppSearchableSelect<String?>(
      value: _reportingToUserId,
      label: 'Reports to',
      icon: Icons.supervisor_account_outlined,
      items: items,
      onChanged: (v) => setState(() {
        _isDirty = true;
        _reportingToUserId = v;
      }),
    );
  }

  String? _dojIso() {
    final d = _dateOfJoining;
    if (d == null) return null;
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  // Human-readable date for DISPLAY (e.g. "15 Jan 2024") — matches the user-detail
  // page so the same field reads identically there and here. The PAYLOAD still uses
  // the ISO _dojIso(). Keep the two in sync if the detail page's format changes.
  String? _dojPretty() {
    final d = _dateOfJoining;
    if (d == null) return null;
    return formatDate(d);
  }

  // Pixel-matches the lead form's date field + every AppTextField (fieldRest
  // shadow, fieldFill, no off-spec outline) — was a one-off OutlineInputBorder.
  Widget _dateOfJoiningField(BuildContext context) {
    final colors = context.colors;
    final hasValue = _dateOfJoining != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: _pickDateOfJoining,
          behavior: HitTestBehavior.opaque,
          child: const FieldLabel('Date of joining'),
        ),
        AnimatedContainer(
          duration: AppDuration.fieldFocus,
          curve: AppCurve.standard,
          decoration: context.isHrmsClay
              ? context.hrmsClay.recessedDecoration()
              : BoxDecoration(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  boxShadow: colors.isDark ? null : AppShadow.fieldRest,
                ),
          child: Material(
            color: context.isHrmsClay
                ? context.hrmsClay.recessed
                : colors.fieldFill,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: InkWell(
              onTap: _pickDateOfJoining,
              borderRadius: BorderRadius.circular(AppRadius.md),
              child: InputDecorator(
                decoration: InputDecoration(
                  filled: true,
                  fillColor: context.isHrmsClay
                      ? context.hrmsClay.recessed
                      : colors.fieldFill,
                  prefixIcon: Icon(
                    Icons.event_available_outlined,
                    size: 20,
                    color: colors.fieldIconIdle,
                  ),
                  suffixIcon: hasValue
                      ? IconButton(
                          tooltip: 'Clear',
                          icon: Icon(
                            Icons.close_rounded,
                            size: 18,
                            color: colors.fieldIconIdle,
                          ),
                          onPressed: () => setState(() {
                            _dateOfJoining = null;
                            _isDirty = true;
                          }),
                        )
                      : Icon(
                          Icons.calendar_today_outlined,
                          size: 18,
                          color: colors.fieldIconIdle,
                        ),
                ),
                child: Text(
                  hasValue ? _dojPretty()! : 'Select date',
                  style: TextStyle(
                    color: hasValue ? colors.textPrimary : colors.hintText,
                    fontSize: 15,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _pickDateOfJoining() async {
    final now = DateTime.now();
    final picked = await showBrandDatePicker(
      context,
      initial: _dateOfJoining ?? now,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 1, 12, 31),
      title: 'Date of joining',
    );
    if (picked != null) {
      setState(() {
        _dateOfJoining = picked;
        _isDirty = true;
      });
    }
  }

  Widget _employmentSection() {
    final isEmployee = _partnerType == 'employee';
    return FormSection(
      title: 'Employment',
      icon: Icons.work_outline,
      children: [
        AppSearchableSelect<String>(
          value: _partnerType,
          label: 'Type',
          icon: Icons.category_outlined,
          items: const [
            AppSearchableItem('employee', 'Employee'),
            AppSearchableItem('partner', 'Partner / Associate'),
          ],
          onChanged: (v) => setState(() {
            _partnerType = v ?? 'employee';
            _isDirty = true;
          }),
        ),
        if (isEmployee) ...[
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _empCode,
            label: 'Employee code *',
            hint: 'e.g. EMP-014',
            icon: Icons.numbers_outlined,
            helper: 'A unique staff ID (A–Z, 0–9, -).',
            textCapitalization: TextCapitalization.characters,
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9-]')),
              TextInputFormatter.withFunction(
                (_, n) => n.copyWith(text: n.text.toUpperCase()),
              ),
              LengthLimitingTextInputFormatter(50),
            ],
            validator: (v) {
              if (_partnerType != 'employee') return null;
              final s = (v ?? '').trim();
              if (s.isEmpty) return 'Employee code is required';
              return RegExp(r'^[A-Z0-9-]+$').hasMatch(s)
                  ? null
                  : 'Use A–Z, 0–9 and - only';
            },
          ),
        ],
      ],
    );
  }

  String _todayIso() {
    final d = DateTime.now();
    return '${d.year.toString().padLeft(4, '0')}-'
        '${d.month.toString().padLeft(2, '0')}-'
        '${d.day.toString().padLeft(2, '0')}';
  }

  Widget _inviteCompensationSection() {
    return FormSection(
      title: 'Compensation & statutory',
      subtitle:
          'Optional now; this initializes the same effective pay record used by payroll.',
      icon: Icons.payments_outlined,
      children: [
        AppSearchableSelect<String>(
          value: _payBasis,
          label: 'Pay basis',
          icon: Icons.schedule_outlined,
          items: const [
            AppSearchableItem('monthly', 'Monthly salary'),
            AppSearchableItem('daily', 'Daily rate'),
          ],
          onChanged: (value) => setState(() {
            _payBasis = value ?? 'monthly';
            _isDirty = true;
          }),
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _payRate,
          label: _payBasis == 'daily'
              ? 'Rate per day (₹)'
              : 'Monthly gross salary (₹)',
          hint: 'Optional',
          icon: Icons.currency_rupee_rounded,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          validator: (value) {
            final text = (value ?? '').trim();
            if (text.isEmpty) return null;
            final rate = double.tryParse(text);
            if (rate == null || rate <= 0) return 'Enter a rate above zero';
            return null;
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        AppSearchableSelect<String?>(
          value: _payrollGroupId,
          label: 'Payroll group',
          icon: Icons.workspaces_outline,
          items: [
            const AppSearchableItem<String?>(
              null,
              'Inherit branch/default group',
            ),
            for (final group in _payrollGroups)
              AppSearchableItem<String?>(group.id, group.name),
          ],
          onChanged: (value) => setState(() {
            _payrollGroupId = value;
            _isDirty = true;
          }),
        ),
        const SizedBox(height: AppSpacing.md),
        _switchTile(
          value: _pfApplicable,
          title: 'PF applicable',
          subtitle: 'Include the employee when the resolved group enables EPF.',
          onChanged: (value) => setState(() {
            _pfApplicable = value;
            _isDirty = true;
          }),
        ),
        _switchTile(
          value: _esiApplicable,
          title: 'ESI applicable',
          subtitle:
              'Apply ESI when eligibility and the resolved group allow it.',
          onChanged: (value) => setState(() {
            _esiApplicable = value;
            _isDirty = true;
          }),
        ),
        Text(
          'Effective from the invite date. Future changes are versioned from Employee 360 → Compensation.',
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 12.5,
            height: 1.35,
          ),
        ),
      ],
    );
  }

  Widget _statusSection() {
    return FormSection(
      title: 'Status',
      icon: Icons.toggle_on_outlined,
      children: [
        _switchTile(
          value: _isActive,
          title: 'Active',
          subtitle: _isActive
              ? 'This user can sign in.'
              : 'Blocked from signing in; their session ends within a few minutes (reversible).',
          onChanged: (v) => setState(() {
            _isActive = v;
            _isDirty = true;
          }),
        ),
      ],
    );
  }

  Widget _readOnlyRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: context.colors.fieldIconIdle),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          width: 64,
          child: Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
      ],
    );
  }
}
