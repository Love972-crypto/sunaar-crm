import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/movement_request.dart';
import '../../services/branch_api.dart';
import '../../services/movement_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/movement_ui.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// Test handle for the queue's scrolling page header — the node that carries
/// `context.workforceHeaderPadding` (`D-401`, Trip approvals `92:626` desktop /
/// `93:938` tablet / `96:1679` mobile). Keyed so the banded gutter can be
/// asserted without matching on layout-internal widget types.
const Key movementQueueHeaderKey = ValueKey<String>('movement-queue-header');

/// Manager/admin movement approval queue (GPStacking Phase 1). Server-paginated (50/page via
/// [PagedListView] + `MovementApi.queue`) with the "exclude my own requests" rule server-side
/// (`exclude_self`). Mirrors [LeaveApprovalPage] (Pending/Decided tabs, searchable + branch filter,
/// per-card Approve/Reject with a required reason on reject) — trimmed for Phase 1 (no bulk / CSV /
/// date range; those arrive with the movement reports in Phase 3). Branch scope is enforced by the
/// server (a manager sees only their branch); this page just presents it.
class MovementQueuePage extends StatefulWidget {
  const MovementQueuePage({super.key});

  @override
  State<MovementQueuePage> createState() => _MovementQueuePageState();
}

class _MovementQueuePageState extends State<MovementQueuePage> {
  List<Branch> _branches = const [];
  bool _didInit = false;
  bool _isAdmin = false;
  String? _myId;
  String? _selectedBranchId;
  int _tab = 0; // 0 pending · 1 done (terminal)
  String? _busyId; // a single-row decision in flight
  int _pendingTotal = 0;

  final PagedListController _pendingController = PagedListController();
  final PagedListController _doneController = PagedListController();
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final current = context.read<AppState>().currentUser;
    _myId = current?.id;
    final role = current?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _loadBranches();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    _pendingController.dispose();
    _doneController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() => _searchQuery = _searchController.text.trim());
    });
  }

  String get _searchText => _searchQuery;
  String get _refreshKey => '$_searchText|${_selectedBranchId ?? ''}';

  Future<void> _loadBranches() async {
    if (!_isAdmin) return;
    try {
      final page = await context.read<BranchApi>().list(
        active: true,
        limit: 200,
      );
      if (mounted) setState(() => _branches = page.items);
    } catch (_) {
      // Branch loading is a filter convenience; the queue still loads.
    }
  }

  Future<PagedResult<MovementRequest>> _fetchPending(int page, int limit) {
    return context.read<MovementApi>().queue(
      page: page,
      limit: limit,
      status: 'pending',
      branchId: _isAdmin ? _selectedBranchId : null,
      search: _searchText,
    );
  }

  // The Decided tab is server-paginated across approved, rejected, and cancelled requests.
  Future<PagedResult<MovementRequest>> _fetchDone(int page, int limit) {
    return context.read<MovementApi>().queue(
      page: page,
      limit: limit,
      status: 'terminal',
      branchId: _isAdmin ? _selectedBranchId : null,
      search: _searchText,
    );
  }

  Future<void> _decide(
    MovementRequest r, {
    required bool approve,
    String? note,
  }) async {
    if (_busyId != null) return;
    setState(() => _busyId = r.id);
    try {
      await context.read<MovementApi>().decide(
        r.id,
        approve: approve,
        note: note,
      );
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(
        context,
        approve ? 'Movement approved.' : 'Movement rejected.',
        title: 'Decision saved',
      );
      _refreshActive();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 409 && code == 'invalid_state') {
        AppSnack.info(context, 'This request was just updated. Refreshing.');
        _refreshActive();
      } else if (e.response?.statusCode == 403) {
        AppSnack.error(context, 'You cannot decide this request.');
      } else {
        AppSnack.error(
          context,
          'Could not save the decision. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not save the decision. Please try again.');
    }
  }

  Future<void> _reject(MovementRequest r) async {
    final result = await showAppConfirm(
      context,
      title: 'Reject movement',
      message: '${r.employeeName ?? 'Employee'} · ${r.purpose}',
      confirmLabel: 'Reject',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason',
      noteHint: 'The employee will see this…',
    );
    if (result.confirmed) await _decide(r, approve: false, note: result.note);
  }

  void _refreshActive() {
    if (_tab == 0) {
      _pendingController.refresh();
    } else {
      _doneController.refresh();
    }
  }

  void _onPickBranch(String? id) {
    if (id == _selectedBranchId) return;
    setState(() => _selectedBranchId = id);
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'movement-queue',
      child: Builder(builder: _body),
    );
  }

  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Branch',
      allLabel: 'All branches',
      icon: Icons.apartment_rounded,
      value: _selectedBranchId,
      options: [
        for (final b in _branches) AppSearchableItem<String?>(b.id, b.name),
      ],
      onChanged: _onPickBranch,
    ),
  ];

  Widget _body(BuildContext context) {
    final compact = context.isCompact;
    return Stack(
      children: [
        // The page gutter is handed to the list itself so the header and every
        // row share ONE banded inset (`D-401`). AttendanceContent's own default
        // is `isCompact ? 16 : 24` — banded on 900, so a 700px window took a
        // phone's 16 and a 1000px window a desktop's 24, where Trip approvals
        // asks for 28 at both. Passing 0 hands the decision over rather than
        // layering the contract's gutter on top of the legacy one.
        AttendanceContent(horizontalPadding: 0, child: _list(context)),
        if (compact && _isAdmin)
          Positioned(
            right: AppSpacing.lg,
            bottom: AppSpacing.lg,
            child: FilterFab(
              heroTag: 'movement-approval-filter',
              filters: _filterSpecs(),
            ),
          ),
      ],
    );
  }

  Widget _listHeader(BuildContext context) => Padding(
    key: movementQueueHeaderKey,
    // The W4 workforce body: gutter both sides, the body's top pad above the
    // header, and the body's section gap below it (`D-401`). Tablet is 28 here,
    // not the 20 the W3 call screens use — measured, not copied.
    padding: context.workforceHeaderPadding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const MovementPageHeader(
          icon: Icons.where_to_vote_outlined,
          title: 'Movement approvals',
        ),
        const SizedBox(height: AppSpacing.md),
        const MovementWorkspaceNav(active: 'movement-queue'),
        const SizedBox(height: AppSpacing.md),
        const MovementWorkflowStrip(currentStep: 1),
        const SizedBox(height: AppSpacing.md),
        // Approved W4 banner, under the step strip whose "Track on phone" it
        // explains. Approval permits; movement.js:839-876 shows the employee
        // still has to start it themselves, on an enrolled device, with consent.
        //
        // Gated, because _listHeader is passed to BOTH tabs: the sentence
        // qualifies the Approve action, and on the Decided tab there is none
        // (actionable = !busy && r.isPending), nor on an empty Pending list.
        // Same rule and same shape as my_movement_page.dart's `_total > 0`.
        if (_tab == 0 && _pendingTotal > 0) ...[
          const AppInlineNotice(
            title:
                'Approving a trip permits it — it does not start it. The employee '
                'starts it on their phone after punching in.',
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        _filterRow(),
        const SizedBox(height: AppSpacing.md),
        _tabs(context),
        // No trailing spacer: the header padding's bottom IS the body's section
        // gap (16 / 12), which is what used to be this SizedBox's 12.
      ],
    ),
  );

  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee, code, branch, purpose...',
    filters: _isAdmin && !context.isCompact ? _filterSpecs() : const [],
  );

  /// One queue row at the page gutter. The gutter lives here and on the header
  /// rather than on the ListView's own padding, because the header owns the
  /// FULL `workforceHeaderPadding` (gutter + top pad + section gap) and would
  /// otherwise be inset twice.
  Widget _row(BuildContext context, MovementRequest r) => Padding(
    padding: EdgeInsets.symmetric(horizontal: context.workforceGutterX),
    child: InkWell(
      onTap: () => context.push('/app/movement/${r.id}'),
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: _card(context, r),
    ),
  );

  Widget _list(BuildContext context) {
    // Bottom clearance only. 96 on the mobile-nav bands is the bottom nav plus
    // the Filters FAB sitting over the last card — chrome geometry, keyed off
    // `isCompact` on purpose; the contract's `workforcePadY` closes the body
    // everywhere the nav does not.
    final pad = EdgeInsets.fromLTRB(
      0,
      0,
      0,
      context.isCompact ? 96 : context.workforcePadY,
    );
    if (_tab == 0) {
      return PagedListView<MovementRequest>(
        key: const ValueKey('movement-pending'),
        controller: _pendingController,
        refreshKey: 'pending|$_refreshKey',
        fetch: _fetchPending,
        padding: pad,
        header: _listHeader(context),
        onTotalChanged: (t) {
          if (mounted && t != _pendingTotal) {
            setState(() => _pendingTotal = t);
          }
        },
        emptyBuilder: (_) => _empty(pending: true),
        itemBuilder: (context, r, _) => _row(context, r),
      );
    }
    return PagedListView<MovementRequest>(
      key: const ValueKey('movement-decided'),
      controller: _doneController,
      refreshKey: 'decided|$_refreshKey',
      fetch: _fetchDone,
      padding: pad,
      header: _listHeader(context),
      emptyBuilder: (_) => _empty(pending: false),
      itemBuilder: (context, r, _) => _row(context, r),
    );
  }

  Widget _tabs(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: _tabChip(
            context,
            label: 'Pending',
            count: _pendingTotal,
            idx: 0,
            color: AppColors.warning,
            icon: Icons.pending_actions_rounded,
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: _tabChip(
            context,
            label: 'Decided',
            count: null,
            idx: 1,
            color: AppColors.success,
            icon: Icons.task_alt_rounded,
          ),
        ),
      ],
    );
  }

  Widget _tabChip(
    BuildContext context, {
    required String label,
    required int? count,
    required int idx,
    required Color color,
    required IconData icon,
  }) {
    final colors = context.colors;
    final active = _tab == idx;
    final bg = active
        ? Color.alphaBlend(
            color.withValues(alpha: colors.isDark ? 0.22 : 0.12),
            colors.surface,
          )
        : colors.surface;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          if (_tab == idx) return;
          setState(() => _tab = idx);
        },
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: AnimatedContainer(
          duration: AppDuration.hover,
          height: 72,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: context.isHrmsClay
              ? movementClayDecoration(
                  context,
                  accent: active ? color : colors.textSecondary,
                  radius: AppRadius.md,
                  active: active,
                )
              : BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: active
                        ? color.withValues(alpha: 0.58)
                        : colors.border,
                    width: active ? 1.4 : 1,
                  ),
                  boxShadow: colors.isDark
                      ? null
                      : (active ? AppShadow.md : AppShadow.sm),
                ),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: active ? 0.18 : 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(icon, size: 19, color: color),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      count == null ? label : '$count',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? color : colors.textPrimary,
                        fontSize: count == null
                            ? 15
                            : context.prominentValueSize,
                        height: 1,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (count != null) ...[
                      const SizedBox(height: 4),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? color : colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty({required bool pending}) {
    // The empty state stands in for the rows, so it sits at the same gutter.
    final gutter = context.workforceGutterX;
    if (_searchText.isNotEmpty) {
      return Padding(
        padding: EdgeInsets.fromLTRB(gutter, AppSpacing.lg, gutter, 0),
        child: const EmptyState(
          title: 'No matching requests',
          message: 'Try a different employee, code, branch, or purpose.',
        ),
      );
    }
    final (title, msg) = pending
        ? (
            'No pending requests',
            'New field-movement requests will appear here for review.',
          )
        : (
            'Nothing decided yet',
            'Approved, rejected, and cancelled requests are listed here.',
          );
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, AppSpacing.lg, gutter, 0),
      child: EmptyState(title: title, message: msg),
    );
  }

  Widget _card(BuildContext context, MovementRequest r) {
    final colors = context.colors;
    final compact = context.isCompact;
    final style = _MovementStatusStyle.of(r.status, colors);
    final busy = _busyId == r.id;
    final actionable =
        !busy && r.isPending && (_myId == null || r.requestedByUserId != _myId);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: movementClayDecoration(context, accent: style.color),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: style.color)),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if ((r.employeeCode ?? '').trim().isNotEmpty) ...[
                            EmployeeCodeChip(r.employeeCode, dense: true),
                            const SizedBox(width: AppSpacing.sm),
                          ],
                          Flexible(
                            child: Text(
                              r.employeeName ?? 'Employee',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (!compact) ...[
                      const SizedBox(width: AppSpacing.sm),
                      AppChip(label: style.label, variant: style.variant),
                    ],
                  ],
                ),
                if (compact) ...[
                  const SizedBox(height: AppSpacing.sm),
                  AppChip(label: style.label, variant: style.variant),
                ],
                _metadataPills(r),
                const SizedBox(height: AppSpacing.md),
                _detailItem('Purpose', r.purpose),
                if ((r.plannedDestination ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _detailItem('Destination', r.plannedDestination!.trim()),
                ],
                if (r.plannedStartAt != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _detailItem(
                    'Planned departure',
                    formatDateTime(r.plannedStartAt!),
                  ),
                ],
                if (r.plannedEndAt != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _detailItem(
                    'Expected return',
                    formatDateTime(r.plannedEndAt!),
                  ),
                ],
                if (r.createdAt != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _detailItem('Requested', formatDateTime(r.createdAt!)),
                ],
                if (r.isTerminal &&
                    (r.decisionNote ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _detailItem('Decision note', r.decisionNote!.trim()),
                ],
                if (actionable) ...[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: AppButton(
                          label: 'Reject',
                          icon: Icons.close_rounded,
                          variant: AppButtonVariant.danger,
                          keepLabelOnMobile: true,
                          onPressed: () => _reject(r),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: AppButton(
                          label: 'Approve',
                          icon: Icons.check_rounded,
                          keepLabelOnMobile: true,
                          onPressed: () => _decide(r, approve: true),
                        ),
                      ),
                    ],
                  ),
                ],
                if (busy) ...[
                  const SizedBox(height: AppSpacing.md),
                  const Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metadataPills(MovementRequest r) {
    final branch = (r.branchName ?? '').trim();
    final items = <({IconData icon, String label})>[
      (
        icon: Icons.apartment_outlined,
        label: branch.isEmpty ? 'Branch not set' : branch,
      ),
      if ((r.departmentName ?? '').trim().isNotEmpty)
        (icon: Icons.account_tree_outlined, label: r.departmentName!.trim()),
      if ((r.designationName ?? '').trim().isNotEmpty)
        (icon: Icons.work_outline_rounded, label: r.designationName!.trim()),
    ];
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          for (final item in items)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: colors.surfaceMuted.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: colors.softBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.icon, size: 13, color: colors.textSecondary),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _detailItem(String label, String value) {
    final colors = context.colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceMuted.withValues(alpha: 0.78),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}

/// Movement `status` → accent colour + label + shared [AppChip] variant (mirrors the my-movement page).
class _MovementStatusStyle {
  const _MovementStatusStyle(this.color, this.label, this.variant);
  final Color color;
  final String label;
  final AppChipVariant variant;

  static _MovementStatusStyle of(String status, AppPalette colors) {
    switch (status) {
      case 'pending':
        return const _MovementStatusStyle(
          AppColors.warning,
          'Pending',
          AppChipVariant.warning,
        );
      case 'approved':
        return const _MovementStatusStyle(
          AppColors.success,
          'Approved',
          AppChipVariant.success,
        );
      case 'rejected':
        return const _MovementStatusStyle(
          AppColors.error,
          'Rejected',
          AppChipVariant.danger,
        );
      case 'cancelled':
        return _MovementStatusStyle(
          colors.textSecondary,
          'Cancelled',
          AppChipVariant.neutral,
        );
      default:
        return _MovementStatusStyle(
          colors.textSecondary,
          'Processing',
          AppChipVariant.neutral,
        );
    }
  }
}
