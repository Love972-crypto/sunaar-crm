import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/shift.dart';
import '../../services/shift_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';
import 'sheets.dart';

const List<String> _dayShort = [
  'Sun',
  'Mon',
  'Tue',
  'Wed',
  'Thu',
  'Fri',
  'Sat',
];

/// The page-level header inset — carries `context.workforceHeaderPadding`, the
/// shared W4/W5 body contract banded by `anvBandFor` at 600/1024. Tests read the
/// gutter through this key.
const Key shiftsHeaderKey = ValueKey<String>('shifts-header');

/// The compact card registry under that header — `context.workforceBodyPadding`
/// (the header already spent the top pad, so this inset opens at 0 on top).
const Key shiftsBodyKey = ValueKey<String>('shifts-body');

/// Shift management list (apptask Day-29 T3) — every shift with its time window,
/// weekly offs, and #employees, search, and all the mandatory states.
/// Admin/super_admin/manager read; admin/super_admin write.
/// Data: `GET /v1/shifts`.
class ShiftsPage extends StatefulWidget {
  const ShiftsPage({super.key});

  @override
  State<ShiftsPage> createState() => _ShiftsPageState();
}

class _ShiftsPageState extends State<ShiftsPage> {
  final _searchController = TextEditingController();
  final _tableController = PagedListController();
  final _windowController = InMemoryWindowController();
  Timer? _debounce;

  static const int _pageSize = 50;

  List<Shift> _items = const [];
  bool _loading = true;
  String? _error;
  int _total = 0;
  String _search = '';
  String? _nextDayFilter;
  String? _weeklyOffFilter;
  String? _staffingFilter;
  String? _statusFilter;
  bool? _lastUseDataTable;
  int _reqSeq = 0;

  bool get _hasFilters =>
      _nextDayFilter != null ||
      _weeklyOffFilter != null ||
      _staffingFilter != null ||
      _statusFilter != null;

  bool? get _activeFilter => switch (_statusFilter) {
    'active' => true,
    'inactive' => false,
    _ => null,
  };

  bool? get _overnightFilter => switch (_nextDayFilter) {
    'overnight' => true,
    'day' => false,
    _ => null,
  };

  String get _refreshKey =>
      '$_search|$_nextDayFilter|$_weeklyOffFilter|$_staffingFilter|$_statusFilter';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final useDataTable = context.useDataTable;
    final switchedToCompact = !useDataTable && _lastUseDataTable != false;
    _lastUseDataTable = useDataTable;
    if (switchedToCompact) {
      _fetch();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _tableController.dispose();
    _windowController.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final reqId = ++_reqSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<ShiftApi>().listRegistry(
        search: _search,
        active: _activeFilter,
        overnight: _overnightFilter,
        weeklyOffDay: _weeklyOffFilter,
        staffing: _staffingFilter,
        limit: 200,
      );
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _items = res.items;
        _total = res.total;
        _loading = false;
      });
      _windowController.reset();
    } on DioException catch (e) {
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _loading = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _loading = false;
        _error = 'Could not load shifts. Please try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? e.response!.data['error']?.toString()
        : null;
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to shift management.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load shifts. Please try again.';
  }

  void _onSearchChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _search = v);
      if (!context.useDataTable) _fetch();
    });
  }

  void _changeFilter(VoidCallback update) {
    setState(update);
    if (context.useDataTable) {
      _tableController.refresh();
    } else {
      _fetch();
    }
  }

  void _clearFilters() {
    _changeFilter(() {
      _nextDayFilter = null;
      _weeklyOffFilter = null;
      _staffingFilter = null;
      _statusFilter = null;
    });
  }

  void _clearConstraints() {
    _debounce?.cancel();
    _searchController.clear();
    _changeFilter(() {
      _search = '';
      _nextDayFilter = null;
      _weeklyOffFilter = null;
      _staffingFilter = null;
      _statusFilter = null;
    });
  }

  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Next day',
      allLabel: 'All shift types',
      icon: Icons.nights_stay_outlined,
      value: _nextDayFilter,
      options: const [
        AppSearchableItem<String?>('day', 'No · same day'),
        AppSearchableItem<String?>('overnight', 'Yes · overnight'),
      ],
      onChanged: (value) => _changeFilter(() => _nextDayFilter = value),
    ),
    FilterSpec(
      label: 'Weekly offs',
      allLabel: 'All weekly offs',
      icon: Icons.event_busy_outlined,
      value: _weeklyOffFilter,
      options: const [
        AppSearchableItem<String?>('none', 'No weekly off'),
        AppSearchableItem<String?>('0', 'Sunday'),
        AppSearchableItem<String?>('1', 'Monday'),
        AppSearchableItem<String?>('2', 'Tuesday'),
        AppSearchableItem<String?>('3', 'Wednesday'),
        AppSearchableItem<String?>('4', 'Thursday'),
        AppSearchableItem<String?>('5', 'Friday'),
        AppSearchableItem<String?>('6', 'Saturday'),
      ],
      onChanged: (value) => _changeFilter(() => _weeklyOffFilter = value),
    ),
    FilterSpec(
      label: 'Employees',
      allLabel: 'All staffing states',
      icon: Icons.people_alt_outlined,
      value: _staffingFilter,
      options: const [
        AppSearchableItem<String?>('assigned', 'Assigned'),
        AppSearchableItem<String?>('unassigned', 'Unassigned'),
      ],
      onChanged: (value) => _changeFilter(() => _staffingFilter = value),
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _statusFilter,
      options: const [
        AppSearchableItem<String?>('active', 'Active'),
        AppSearchableItem<String?>('inactive', 'Inactive'),
      ],
      onChanged: (value) => _changeFilter(() => _statusFilter = value),
    ),
  ];

  Future<void> _openAdd() async {
    final created = await openAddShiftSheet(context);
    if (created == true && mounted) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
  }

  Future<void> _openEdit(Shift s) async {
    final changed = await openEditShiftSheet(context, s);
    if (changed == true && mounted) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
  }

  Future<void> _deactivate(Shift s) async {
    final result = await showAppConfirm(
      context,
      title: 'Deactivate “${s.name}”?',
      message:
          'It will be hidden from the active list. You can reactivate it '
          'anytime from its edit form.',
      confirmLabel: 'Deactivate',
      cancelLabel: 'Cancel',
      danger: true,
      icon: Icons.block_rounded,
    );
    if (!result.confirmed || !mounted) return;
    final api = context.read<ShiftApi>();
    try {
      await context.runLoading(() => api.deactivate(s.id));
      if (!mounted) return;
      AppSnack.success(context, '“${s.name}” deactivated.');
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (code == 'shift_has_users') {
        final n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        AppSnack.error(
          context,
          'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another shift first.',
        );
      } else {
        AppSnack.error(context, 'Could not deactivate. Please try again.');
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not deactivate. Please try again.');
    }
  }

  Future<void> _reactivate(Shift s) async {
    final api = context.read<ShiftApi>();
    try {
      await context.runLoading(() => api.reactivate(s.id));
      if (!mounted) return;
      AppSnack.success(context, '“${s.name}” re-activated.');
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    } on DioException catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not re-activate. Please try again.');
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not re-activate. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = const {
      'super_admin',
      'admin',
    }.contains(context.watch<AppState>().currentUser?.role);
    final child = context.useDataTable
        ? ListView(children: [
          // Approved W5 banner, verified true against the repository.
          const AppInlineNotice(
            title:
                'A shift that ends at or before its start time crosses midnight: its end, '
                'auto-close, overtime and punch-out reminder all anchor to the next day.',
            message:
                'Punching out always starts a break; only End day closes the day with a real '
                'out-time. Forget it and the clock closes the day 6 hours after a night '
                'shift ends — as a missing punch-out, with no out-time invented and no '
                'hours paid until it is corrected.',
            tone: AppInlineNoticeTone.warning,
          ),
          const SizedBox(height: AppSpacing.lg),_header(canWrite), _body(canWrite)])
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(canWrite),
              Expanded(child: _body(canWrite)),
            ],
          );
    return AppShell(
      activeNav: 'shifts',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasFilters ? _clearFilters : null,
              heroTag: 'shifts-filter-fab',
            )
          : null,
      child: child,
    );
  }

  // Page gutter: the shared W4/W5 body contract — `workforceHeaderPadding`
  // here and `workforceBodyPadding` on the table/card list below, so the page
  // title, the control band and the rows all start at ONE x (28/24/28/16 from
  // 600 up, 16/16/16/12 on a phone). The inset this replaced banded on the
  // mobile-nav switch at 900, which is neither of the contract's edges: a 700px
  // window took a phone's gutter and a 1000px window a desktop's. Figma Shifts
  // Desktop `3906:12550` / DARK `103:2719`, Tablet `101:2105`, Mobile `102:2382`
  // / DARK `103:3627`.
  Widget _header(bool canWrite) {
    return Padding(
      key: shiftsHeaderKey,
      padding: context.workforceHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Shifts',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: context.pageTitleSize,
                          fontWeight: FontWeight.w800,
                          color: context.colors.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    if (_total > 0 && _error == null) _countPill(),
                  ],
                ),
              ),
              if (canWrite) ...[
                const SizedBox(width: AppSpacing.md),
                AppButton(
                  label: 'Add shift',
                  icon: Icons.add,
                  onPressed: _openAdd,
                ),
              ],
            ],
          ),
          if (context.showHeaderSubtitle) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Work timings + attendance rules.',
              style: TextStyle(color: context.colors.textSecondary),
            ),
          ],
          if (!context.useDataTable) ...[
            const SizedBox(height: AppSpacing.lg),
            _searchField(),
          ],
        ],
      ),
    );
  }

  // The canonical count pill (AppChip info) — matches departments/designations.
  Widget _countPill() => AppChip(
    label: '$_total ${_total == 1 ? 'shift' : 'shifts'}',
    variant: AppChipVariant.info,
    dense: true,
  );

  Widget _searchField() {
    return AttendanceSearchField(
      controller: _searchController,
      onChanged: _onSearchChanged,
      hintText: 'Search shifts by name',
    );
  }

  Widget _body(bool canWrite) {
    if (context.useDataTable) {
      return AppPagedDataTable<Shift>(
        controller: _tableController,
        refreshKey: _refreshKey,
        pageSize: _pageSize,
        naturalHeight: true,
        // The table shell owns the page gutter on this band; the header above
        // already spent the top pad.
        padding: context.workforceBodyPadding,
        minTableWidth: 1180,
        loadErrorMessage: 'Could not load shifts. Please try again.',
        fetch: (page, limit) async {
          final result = await context.read<ShiftApi>().listRegistry(
            search: _search,
            active: _activeFilter,
            overnight: _overnightFilter,
            weeklyOffDay: _weeklyOffFilter,
            staffing: _staffingFilter,
            page: page,
            limit: limit,
          );
          return PagedResult<Shift>(result.items, result.total);
        },
        onTotalChanged: (total) {
          if (mounted && total != _total) setState(() => _total = total);
        },
        controlBand: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: _searchField(),
          ),
        ),
        emptyBuilder: (_) => _emptyState(canWrite, embedded: true),
        columnFilters: {
          3: _filterSpecs()[0],
          4: _filterSpecs()[1],
          5: _filterSpecs()[2],
          6: _filterSpecs()[3],
        },
        columns: const [
          DataColumn(label: Text('SHIFT')),
          DataColumn(label: Text('START')),
          DataColumn(label: Text('END')),
          DataColumn(label: Text('NEXT DAY')),
          DataColumn(label: Text('WEEKLY OFFS')),
          DataColumn(label: Text('EMPLOYEES'), numeric: true),
          DataColumn(label: Text('STATUS')),
          DataColumn(label: Text('ACTION')),
        ],
        cellsBuilder: (context, shift, _) => [
          DataCell(
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 220),
              child: Text(
                shift.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            onTap: canWrite ? () => _openEdit(shift) : null,
          ),
          DataCell(Text(formatTime(shift.startTime))),
          DataCell(Text(formatTime(shift.endTime))),
          DataCell(Text(shift.isOvernight ? 'Yes' : 'No')),
          DataCell(Text(_weeklyOffLabel(shift))),
          DataCell(Text('${shift.employeeCount}')),
          DataCell(
            AppChip(
              label: shift.isActive ? 'Active' : 'Inactive',
              variant: shift.isActive
                  ? AppChipVariant.success
                  : AppChipVariant.neutral,
              dense: true,
            ),
          ),
          DataCell(_tableActions(shift, canWrite)),
        ],
      );
    }

    if (_loading && _items.isEmpty) return const BrandLoadingView();
    if (_error != null) return _errorState(_error!);
    if (_items.isEmpty) {
      if (_search.trim().isNotEmpty) {
        return _emptyState(canWrite);
      }
      return _emptyState(canWrite);
    }
    return InMemoryWindowedListView<Shift>(
      key: shiftsBodyKey,
      items: _items,
      pageSize: _pageSize,
      controller: _windowController,
      refreshKey: _refreshKey,
      onRefresh: _fetch,
      padding: context.workforceBodyPadding,
      itemBuilder: (context, shift, i) =>
          _ShiftCard(
                shift: shift,
                canWrite: canWrite,
                onTap: canWrite ? () => _openEdit(shift) : null,
                onDeactivate: () => _deactivate(shift),
                onReactivate: () => _reactivate(shift),
              )
              .animate()
              .fadeIn(
                duration: AppDuration.entrance,
                delay: (i.clamp(0, 8) * 70).ms,
              )
              .slideY(
                begin: 0.08,
                end: 0,
                duration: AppDuration.entrance,
                delay: (i.clamp(0, 8) * 70).ms,
                curve: AppCurve.standard,
              ),
    );
  }

  String _weeklyOffLabel(Shift shift) {
    final offs =
        shift.weeklyOffDays.where((day) => day >= 0 && day <= 6).toList()
          ..sort();
    return offs.isEmpty ? 'None' : offs.map((day) => _dayShort[day]).join(', ');
  }

  Widget _emptyState(bool canWrite, {bool embedded = false}) => Center(
    child: EmptyState(
      embedded: embedded,
      title: _search.trim().isEmpty && !_hasFilters
          ? 'No shifts yet'
          : 'No matching shifts',
      message: _search.trim().isEmpty && !_hasFilters
          ? 'Add work shifts with timings and attendance rules.'
          : 'Try another search or clear the current filters.',
      actionLabel: _search.trim().isNotEmpty || _hasFilters
          ? _hasFilters
                ? 'Clear filters & search'
                : 'Clear search'
          : canWrite
          ? 'Add your first shift'
          : null,
      onAction: _search.trim().isNotEmpty || _hasFilters
          ? _clearConstraints
          : canWrite
          ? _openAdd
          : null,
    ),
  );

  Widget _tableActions(Shift shift, bool canWrite) {
    if (!canWrite) return const Text('—');
    return PopupMenuButton<String>(
      tooltip: 'Shift actions',
      position: PopupMenuPosition.under,
      onSelected: (value) {
        if (value == 'edit') _openEdit(shift);
        if (value == 'deactivate') _deactivate(shift);
        if (value == 'reactivate') _reactivate(shift);
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'edit', child: Text('Edit')),
        PopupMenuItem(
          value: shift.isActive ? 'deactivate' : 'reactivate',
          child: Text(shift.isActive ? 'Deactivate' : 'Re-activate'),
        ),
      ],
      child: const Icon(Icons.more_vert_rounded, size: 20),
    );
  }

  Widget _errorState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: AppSpacing.xxl),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: _fetch,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }
}

class _ShiftCard extends StatefulWidget {
  const _ShiftCard({
    required this.shift,
    this.onTap,
    this.onDeactivate,
    this.onReactivate,
    this.canWrite = false,
  });
  final Shift shift;
  final VoidCallback? onTap;
  final VoidCallback? onReactivate;
  final VoidCallback? onDeactivate;
  final bool canWrite;

  @override
  State<_ShiftCard> createState() => _ShiftCardState();
}

class _ShiftCardState extends State<_ShiftCard> {
  bool _hover = false;

  String get _offLabel {
    final offs =
        widget.shift.weeklyOffDays.where((d) => d >= 0 && d <= 6).toList()
          ..sort();
    if (offs.isEmpty) return 'No weekly off';
    return 'Off: ${offs.map((d) => _dayShort[d]).join(', ')}';
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.shift;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconSurface = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.10);
    final activeIconInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: iconSurface)
        : AppColors.primary;
    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: AppDuration.hover,
        curve: AppCurve.standard,
        transform: _hover
            ? Matrix4.translationValues(0, -2, 0)
            : Matrix4.identity(),
        decoration: context.isHrmsClay
            ? context.hrmsClay.raisedDecoration(hovered: _hover)
            : BoxDecoration(
                color: context.colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(
                  color: _hover ? AppBorders.cardHover : context.colors.border,
                ),
                boxShadow: _hover ? AppShadow.cardHover : AppShadow.cardRest,
              ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Row(
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: clayEnabled
                        ? BoxDecoration(
                            color: iconSurface,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            border: Border.all(
                              color: clay.semanticBorder(AppColors.primary),
                            ),
                          )
                        : BoxDecoration(
                            color: iconSurface,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                    child: Icon(
                      s.isActive
                          ? Icons.schedule_rounded
                          : Icons.schedule_outlined,
                      color: s.isActive
                          ? activeIconInk
                          : context.colors.textSecondary,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                s.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: context.colors.textPrimary,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15,
                                ),
                              ),
                            ),
                            if (!s.isActive) ...[
                              const SizedBox(width: AppSpacing.sm),
                              const AppChip(
                                label: 'Inactive',
                                variant: AppChipVariant.neutral,
                                dense: true,
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          // Canonical AM/PM times (§4.7 — no 24-hour time in visible UI).
                          '${formatTime(s.startTime)} – ${formatTime(s.endTime)}${s.isOvernight ? ' (next day)' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.colors.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.xs,
                          children: [
                            _chip(Icons.event_busy_outlined, _offLabel),
                            _chip(
                              Icons.people_alt_outlined,
                              '${s.employeeCount} ${s.employeeCount == 1 ? 'employee' : 'employees'}',
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (widget.canWrite) ...[
                    const SizedBox(width: AppSpacing.xs),
                    PopupMenuButton<String>(
                      tooltip: 'Actions',
                      icon: Icon(
                        Icons.more_vert_rounded,
                        color: context.colors.textSecondary,
                      ),
                      position: PopupMenuPosition.under,
                      onSelected: (v) {
                        if (v == 'edit') widget.onTap?.call();
                        if (v == 'deactivate') widget.onDeactivate?.call();
                        if (v == 'reactivate') widget.onReactivate?.call();
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: 'edit',
                          child: Row(
                            children: [
                              Icon(
                                Icons.edit_outlined,
                                size: 18,
                                color: context.colors.textPrimary,
                              ),
                              const SizedBox(width: AppSpacing.sm),
                              const Text('Edit'),
                            ],
                          ),
                        ),
                        if (s.isActive)
                          const PopupMenuItem(
                            value: 'deactivate',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.block_rounded,
                                  size: 18,
                                  color: AppColors.error,
                                ),
                                SizedBox(width: AppSpacing.sm),
                                Text(
                                  'Deactivate',
                                  style: TextStyle(color: AppColors.errorInk),
                                ),
                              ],
                            ),
                          )
                        else
                          const PopupMenuItem(
                            value: 'reactivate',
                            child: Row(
                              children: [
                                Icon(
                                  Icons.refresh_rounded,
                                  size: 18,
                                  color: AppColors.success,
                                ),
                                SizedBox(width: AppSpacing.sm),
                                Text(
                                  'Re-activate',
                                  style: TextStyle(color: AppColors.successInk),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ] else if (widget.onTap != null) ...[
                    const SizedBox(width: AppSpacing.sm),
                    Icon(
                      Icons.chevron_right_rounded,
                      color: context.colors.textSecondary,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // A neutral meta chip (weekly offs / employee count) — the canonical AppChip,
  // width-capped so a long value ellipsises instead of widening the card row.
  Widget _chip(IconData icon, String text) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 220),
    child: AppChip(
      label: text,
      icon: icon,
      variant: AppChipVariant.neutral,
      dense: true,
    ),
  );
}
