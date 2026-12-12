import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/leave_assignment.dart';
import '../models/leave_type.dart';
import '../models/managed_user.dart';
import '../services/leave_type_api.dart';
import '../services/user_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_searchable_multi_select.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'brand_date_range_picker.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';
import 'employee_label.dart';
import 'form_section.dart';

Future<bool?> showLeaveAssignmentSheet(
  BuildContext context, {
  required LeaveType leaveType,
}) => showAppSideSheet<bool>(
  context,
  child: LeaveAssignmentSheet(leaveType: leaveType),
);

class LeaveAssignmentSheet extends StatefulWidget {
  const LeaveAssignmentSheet({super.key, required this.leaveType});

  final LeaveType leaveType;

  @override
  State<LeaveAssignmentSheet> createState() => _LeaveAssignmentSheetState();
}

class _LeaveAssignmentSheetState extends State<LeaveAssignmentSheet> {
  final Set<String> _selected = {};
  final TextEditingController _entitlement = TextEditingController();
  final TextEditingController _effectiveFrom = TextEditingController();
  final TextEditingController _effectiveTo = TextEditingController();

  List<ManagedUser> _employees = const [];
  List<LeaveAssignment> _assignments = const [];
  bool _loading = true;
  bool _saving = false;
  String? _error;
  DateTime _fromDate = DateTime.now();
  DateTime? _toDate;

  @override
  void initState() {
    super.initState();
    _entitlement.text = _num(widget.leaveType.defaultEntitlementAmount);
    _effectiveFrom.text = formatDate(_fromDate);
    _load();
  }

  @override
  void dispose() {
    _entitlement.dispose();
    _effectiveFrom.dispose();
    _effectiveTo.dispose();
    super.dispose();
  }

  static String _num(num value) {
    final d = value.toDouble();
    return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
  }

  static String _iso(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  List<LeaveAssignment> _withState(LeaveAssignmentState state) => _assignments
      .where((assignment) => assignment.stateOn(_today) == state)
      .toList();

  bool _overlapsSelectedRange(LeaveAssignment assignment) =>
      assignment.overlaps(_fromDate, _toDate);

  void _pruneSelection() {
    final blocked = _assignments
        .where(_overlapsSelectedRange)
        .map((assignment) => assignment.userId)
        .toSet();
    _selected.removeWhere(blocked.contains);
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait<dynamic>([
        context.read<UserApi>().listAll(active: true, excludeOwner: true),
        context.read<LeaveTypeApi>().listAllAssignments(widget.leaveType.id),
      ]);
      if (!mounted) return;
      final users = results[0] as List<ManagedUser>;
      final assignments = results[1] as List<LeaveAssignment>;
      setState(() {
        _employees = users;
        _assignments = assignments;
        _pruneSelection();
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load leave assignments. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load leave assignments. Please try again.';
      });
    }
  }

  Future<void> _pickFrom() async {
    final picked = await showBrandDatePicker(
      context,
      initial: _fromDate,
      title: 'Effective from',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _fromDate = picked;
      _effectiveFrom.text = formatDate(picked);
      if (_toDate != null && _toDate!.isBefore(picked)) {
        _toDate = null;
        _effectiveTo.clear();
      }
      _pruneSelection();
    });
  }

  Future<void> _pickTo() async {
    final picked = await showBrandDatePicker(
      context,
      initial: _toDate ?? _fromDate,
      firstDate: _fromDate,
      title: 'Effective until',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _toDate = picked;
      _effectiveTo.text = formatDate(picked);
      _pruneSelection();
    });
  }

  Future<void> _assign() async {
    if (_saving || _selected.isEmpty) return;
    if (_selected.length > 200) {
      AppSnack.warning(
        context,
        'Assign at most 200 employees in one batch, then continue with the next batch.',
      );
      return;
    }
    final earned = widget.leaveType.accrualPattern == 'per_present_days';
    final amount = earned ? 1.0 : double.tryParse(_entitlement.text.trim());
    final maxEntitlement = widget.leaveType.accrualPattern == 'monthly'
        ? 31
        : 365;
    if (amount == null || amount < 0 || amount > maxEntitlement) {
      AppSnack.warning(
        context,
        'Enter an entitlement from 0 to $maxEntitlement days.',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final assigned = await context.read<LeaveTypeApi>().assignEmployees(
        widget.leaveType.id,
        userIds: _selected.toList(),
        entitlementAmount: amount,
        effectiveFrom: _iso(_fromDate),
        effectiveTo: _toDate == null ? null : _iso(_toDate!),
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        '$assigned ${assigned == 1 ? 'employee' : 'employees'} assigned.',
        title: 'Leave assigned',
      );
      setState(() {
        _saving = false;
        _selected.clear();
      });
      await _load();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      AppSnack.error(
        context,
        code == 'assignment_overlap'
            ? 'An employee already has an overlapping assignment.'
            : code == 'flexible_off_assignment_overlap'
            ? 'An employee already has another flexible-off policy for these dates.'
            : code == 'invalid_employee' || code == 'employees_not_found'
            ? 'One selected employee is not active or is outside your scope.'
            : 'Could not assign leave. Please try again.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not assign leave. Please try again.');
    }
  }

  Future<void> _end(LeaveAssignment assignment) async {
    final result = await showAppConfirm(
      context,
      title: 'End this assignment?',
      message:
          '${assignment.employeeName} will stop receiving new "${widget.leaveType.name}" entitlement after today. Existing approved leave and history stay unchanged.',
      confirmLabel: 'End assignment',
      cancelLabel: 'Keep',
      danger: true,
      icon: Icons.event_busy_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      final ended = await context.read<LeaveTypeApi>().endAssignments(
        widget.leaveType.id,
        userIds: [assignment.userId],
        effectiveTo: _iso(_today),
      );
      if (!mounted) return;
      if (ended == 0) {
        AppSnack.warning(
          context,
          'This assignment was already ending or could not be changed.',
        );
        await _load();
        return;
      }
      final tomorrow = _today.add(const Duration(days: 1));
      setState(() {
        _fromDate = tomorrow;
        _effectiveFrom.text = formatDate(tomorrow);
        _toDate = null;
        _effectiveTo.clear();
        _selected.clear();
      });
      AppSnack.success(
        context,
        'Assignment remains valid through today. A replacement can start tomorrow.',
      );
      await _load();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not end the assignment. Try again.');
    }
  }

  Future<void> _cancelScheduled(LeaveAssignment assignment) async {
    final result = await showAppConfirm(
      context,
      title: 'Cancel scheduled assignment?',
      message:
          '${assignment.employeeName} has not started this assignment. Cancelling keeps the audit record and removes the scheduled entitlement.',
      confirmLabel: 'Cancel assignment',
      cancelLabel: 'Keep',
      danger: true,
      icon: Icons.event_busy_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      final cancelled = await context
          .read<LeaveTypeApi>()
          .cancelScheduledAssignment(widget.leaveType.id, assignment.id);
      if (!mounted) return;
      if (cancelled == 0) {
        AppSnack.warning(
          context,
          'This scheduled assignment was already cancelled.',
        );
      } else {
        AppSnack.success(context, 'Scheduled assignment cancelled.');
      }
      await _load();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      AppSnack.error(
        context,
        code == 'assignment_already_effective'
            ? 'This assignment has started. End it with an effective date instead.'
            : code == 'assignment_has_leave_requests'
            ? 'Cancel or decide its pending/approved leave requests first.'
            : 'Could not cancel the scheduled assignment. Try again.',
      );
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not cancel the scheduled assignment. Try again.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Assign ${widget.leaveType.name}',
      onClose: () => Navigator.of(context).maybePop(true),
      body: SafeArea(child: _body()),
      bottomNavigationBar: _loading || _error != null
          ? null
          : SafeArea(top: false, child: _actionBar()),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Could not load assignments',
          message: _error!,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.xl + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        _policySummary(),
        const SizedBox(height: AppSpacing.lg),
        _assignmentForm(),
        const SizedBox(height: AppSpacing.lg),
        _assignmentSection(
          title: 'Currently assigned',
          emptyMessage: 'No employee is assigned for today.',
          assignments: _withState(LeaveAssignmentState.active),
          state: LeaveAssignmentState.active,
        ),
        const SizedBox(height: AppSpacing.lg),
        _assignmentSection(
          title: 'Scheduled',
          emptyMessage: 'No future assignments are scheduled.',
          assignments: _withState(LeaveAssignmentState.scheduled),
          state: LeaveAssignmentState.scheduled,
        ),
        if (_withState(LeaveAssignmentState.expired).isNotEmpty ||
            _withState(LeaveAssignmentState.cancelled).isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          _assignmentSection(
            title: 'History',
            emptyMessage: 'No previous assignments.',
            assignments: [
              ..._withState(LeaveAssignmentState.expired),
              ..._withState(LeaveAssignmentState.cancelled),
            ],
            state: LeaveAssignmentState.expired,
          ),
        ],
      ],
    );
  }

  Widget _policySummary() {
    final t = widget.leaveType;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      accent: AppColors.primary,
      compact: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            t.name,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [
              AppChip(
                label: switch (t.accrualPattern) {
                  'monthly' => '${_num(t.defaultEntitlementAmount)} / month',
                  'per_present_days' => '1 day / earned unit',
                  _ => '${_num(t.defaultEntitlementAmount)} / cycle',
                },
                variant: AppChipVariant.info,
                dense: true,
              ),
              if (t.isFlexibleOff)
                const AppChip(
                  label: 'Payroll flexible off',
                  icon: Icons.calculate_outlined,
                  variant: AppChipVariant.success,
                  dense: true,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _assignmentForm() {
    if (!widget.leaveType.isActive) {
      return FormSection(
        title: 'Assign employees',
        subtitle: 'This leave type is inactive.',
        icon: Icons.group_add_outlined,
        children: [
          Text(
            'Reactivate the leave type before creating a new assignment. Existing assignments can still be ended or reviewed below.',
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
        ],
      );
    }
    final assignedIds = _assignments
        .where(_overlapsSelectedRange)
        .map((assignment) => assignment.userId)
        .toSet();
    final items = <AppSearchableItem<String>>[
      for (final employee in _employees)
        if (!assignedIds.contains(employee.id))
          AppSearchableItem(
            employee.id,
            [
              if ((employee.empCode ?? '').trim().isNotEmpty)
                employee.empCode!.trim(),
              employee.name,
              if ((employee.branchName ?? '').trim().isNotEmpty)
                employee.branchName!.trim(),
            ].join(' · '),
            searchText: '${employee.name} ${employee.email ?? ''}',
          ),
    ];
    return FormSection(
      title: 'Assign employees',
      subtitle: 'One employee or a bulk selection uses the same policy.',
      icon: Icons.group_add_outlined,
      children: [
        if (items.isEmpty)
          Text(
            'No active employee is available for the selected dates. Change the range or end an overlapping assignment first.',
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          )
        else
          AppSearchableMultiSelect<String>(
            values: _selected,
            label: 'Employees',
            allLabel: 'Choose employees',
            searchHint: 'Search employee code, name or branch',
            items: items,
            icon: Icons.groups_outlined,
            showLabel: true,
            showSelectAll: true,
            onChanged: (next) => setState(() {
              _selected
                ..clear()
                ..addAll(next);
            }),
          ),
        const SizedBox(height: AppSpacing.md),
        if (widget.leaveType.accrualPattern == 'per_present_days')
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const AppChip(
                label: '1 day per earned unit',
                icon: Icons.event_repeat_outlined,
                variant: AppChipVariant.info,
              ),
              Text(
                'The amount is fixed; the leave type controls the required present-day count.',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12.5,
                ),
              ),
            ],
          )
        else
          AppTextField(
            controller: _entitlement,
            label: widget.leaveType.accrualPattern == 'monthly'
                ? 'Days per month'
                : 'Days per cycle',
            hint: 'e.g. 4',
            icon: Icons.event_repeat_outlined,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
            ],
          ),
        const SizedBox(height: AppSpacing.md),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: AppTextField(
                controller: _effectiveFrom,
                label: 'Effective from',
                icon: Icons.event_available_outlined,
                readOnly: true,
                onTap: _pickFrom,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppTextField(
                controller: _effectiveTo,
                label: 'Until (optional)',
                icon: Icons.event_busy_outlined,
                readOnly: true,
                onTap: _pickTo,
                suffixIcon: _toDate == null
                    ? null
                    : IconButton(
                        tooltip: 'Clear end date',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => setState(() {
                          _toDate = null;
                          _effectiveTo.clear();
                          _pruneSelection();
                        }),
                      ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _assignmentSection({
    required String title,
    required String emptyMessage,
    required List<LeaveAssignment> assignments,
    required LeaveAssignmentState state,
  }) {
    return FormSection(
      title: title,
      subtitle: assignments.isEmpty
          ? null
          : '${assignments.length} ${assignments.length == 1 ? 'assignment' : 'assignments'}',
      icon: switch (state) {
        LeaveAssignmentState.active => Icons.assignment_ind_outlined,
        LeaveAssignmentState.scheduled => Icons.schedule_outlined,
        _ => Icons.history_rounded,
      },
      children: [
        if (assignments.isEmpty)
          Text(
            emptyMessage,
            style: TextStyle(color: context.colors.textSecondary, fontSize: 13),
          )
        else
          for (final assignment in assignments) ...[
            _assignmentRow(assignment),
            if (assignment != assignments.last)
              const Divider(height: AppSpacing.lg),
          ],
      ],
    );
  }

  Widget _assignmentRow(LeaveAssignment assignment) {
    final state = assignment.stateOn(_today);
    final entitlementPeriod = switch (assignment.accrualPattern) {
      'monthly' => 'month',
      'quarterly' => 'quarter',
      'annual' => 'year',
      'on_join' => 'joining grant',
      'per_present_days' => 'earned unit',
      'on_earn' => 'earned grant',
      _ => 'cycle',
    };
    final dateLabel = switch (state) {
      LeaveAssignmentState.scheduled =>
        'Starts ${formatDate(assignment.effectiveFrom)}',
      LeaveAssignmentState.expired =>
        assignment.effectiveTo == null
            ? 'From ${formatDate(assignment.effectiveFrom)}'
            : '${formatDate(assignment.effectiveFrom)} – ${formatDate(assignment.effectiveTo!)}',
      LeaveAssignmentState.cancelled =>
        'Cancelled before ${formatDate(assignment.effectiveFrom)}',
      LeaveAssignmentState.active =>
        assignment.effectiveTo == null
            ? 'From ${formatDate(assignment.effectiveFrom)}'
            : 'Until ${formatDate(assignment.effectiveTo!)}',
    };
    final meta = [
      if ((assignment.branchName ?? '').trim().isNotEmpty)
        assignment.branchName!.trim(),
      '${_num(assignment.entitlementAmount)} / $entitlementPeriod',
      dateLabel,
    ].join(' · ');
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  EmployeeCodeChip(assignment.employeeCode),
                  if ((assignment.employeeCode ?? '').trim().isNotEmpty)
                    const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      assignment.employeeName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [
                  AppChip(
                    label: assignment.endsOn(_today)
                        ? 'Ends today'
                        : switch (state) {
                            LeaveAssignmentState.active => 'Active',
                            LeaveAssignmentState.scheduled => 'Scheduled',
                            LeaveAssignmentState.expired => 'Expired',
                            LeaveAssignmentState.cancelled => 'Cancelled',
                          },
                    variant: switch (state) {
                      LeaveAssignmentState.active => AppChipVariant.success,
                      LeaveAssignmentState.scheduled => AppChipVariant.info,
                      LeaveAssignmentState.expired => AppChipVariant.neutral,
                      LeaveAssignmentState.cancelled => AppChipVariant.warning,
                    },
                  ),
                  if (assignment.isFlexibleOff)
                    const AppChip(
                      label: 'Payroll flexible off',
                      icon: Icons.calculate_outlined,
                      variant: AppChipVariant.info,
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                meta,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
        if (state == LeaveAssignmentState.scheduled)
          IconButton(
            tooltip: 'Cancel scheduled assignment',
            icon: const Icon(Icons.event_busy_outlined, size: 19),
            color: AppColors.error,
            onPressed: () => _cancelScheduled(assignment),
          )
        else if (state == LeaveAssignmentState.active &&
            !assignment.endsOn(_today))
          IconButton(
            tooltip: 'End assignment after today',
            icon: const Icon(Icons.link_off_rounded, size: 19),
            color: AppColors.error,
            onPressed: () => _end(assignment),
          ),
      ],
    );
  }

  Widget _actionBar() {
    return HrmsClayControlBar(
      padding: const EdgeInsets.all(AppSpacing.lg),
      fallbackBorderColor: context.colors.border,
      child: AppButton(
        label: !widget.leaveType.isActive
            ? 'Leave type inactive'
            : _selected.isEmpty
            ? 'Choose employees'
            : 'Assign ${_selected.length} ${_selected.length == 1 ? 'employee' : 'employees'}',
        icon: Icons.check_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        loading: _saving,
        onPressed: _selected.isEmpty || _saving || !widget.leaveType.isActive
            ? null
            : _assign,
      ),
    );
  }
}
