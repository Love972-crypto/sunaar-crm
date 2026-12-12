import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/leave_balance.dart';
import '../../models/leave_request.dart';
import '../../services/leave_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/leave_balance_chip.dart';
import '../../widgets/leave_request_dialog.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level gutter of the employee leave hub, keyed so the banded padding
/// is measurable at every width. Named on the W4 workforce body contract
/// (`D-401`) — My leave `90:440`, DARK `93:1813`, both at 390.
const Key leaveHistoryHeaderKey = ValueKey<String>('leave-history-header');

/// The EMPLOYEE leave hub (Day 63) — their own requests + apply + a balance summary.
///
/// Mirrors [MyCorrectionsHistoryPage] 1:1 (uniform-UI standard): the same AppBar with a
/// guaranteed back escape, the same bordered top-accent request cards, the same server-side
/// status filter, the red "Admin note:" box on a rejection, the per-row busy guard and the
/// 409 silent-recovery. Two surfaces refresh together — the list AND the balance — because a
/// cancel/withdraw response is only `{id, status}` (the re-credit lands server-side).
///
/// Defaults to the CURRENT financial year (Apr-1 anchor, computed client-side); that range is sent
/// to the paged API. Apply opens the shared [LeaveRequestDialog] with the non-gender-restricted
/// balances only (ML/PtL stay hidden until a gender-capture field ships).
class LeaveHistoryPage extends StatefulWidget {
  const LeaveHistoryPage({super.key});

  @override
  State<LeaveHistoryPage> createState() => _LeaveHistoryPageState();
}

class _LeaveHistoryPageState extends State<LeaveHistoryPage> {
  List<LeaveBalance>? _balances;
  bool _loading = true;
  String? _error;
  bool _didInit = false;
  String? _busyId; // a cancel/withdraw in flight for this leave-request id
  String _status =
      'all'; // all · pending · approved · rejected · cancelled · withdrawn
  String? _leaveTypeId;
  String? _halfDayValue; // true · false · null (all)
  DateTimeRange? _dateRange; // null keeps the current-FY default scope
  Map<String, String> _leaveTypeOptions = const {};

  // The current financial year's first day (Apr-1; before April → the previous year's Apr-1).
  // Sent to the server so pagination and the footer total cover the same range.
  late final DateTime _fyStart = _computeFyStart();
  final PagedListController _historyController = PagedListController();

  static DateTime _computeFyStart() {
    final now = DateTime.now();
    return now.month >= 4
        ? DateTime(now.year, 4, 1)
        : DateTime(now.year - 1, 4, 1);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _fetch();
  }

  @override
  void dispose() {
    _historyController.dispose();
    super.dispose();
  }

  Future<void> _fetch({bool showLoading = true}) async {
    if (showLoading && _balances == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final api = context.read<LeaveApi>();
      final balances = await api.balance();
      Map<String, String> requestTypes = const {};
      try {
        requestTypes = await api.requestFilterOptions(from: _ymd(_fyStart));
      } catch (_) {
        // Current balance rows remain an honest assignment fallback while an
        // older backend rolls forward to the complete history catalogue.
      }
      final mergedTypes = <String, String>{...requestTypes};
      for (final balance in balances) {
        if (balance.leaveTypeId.trim().isNotEmpty) {
          mergedTypes.putIfAbsent(balance.leaveTypeId, () => balance.name);
        }
      }
      if (!mounted) return;
      setState(() {
        _balances = balances;
        _leaveTypeOptions = mergedTypes;
        _loading = false;
        _error = null;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      if (_balances == null) {
        setState(() {
          _loading = false;
          _error = e.type == DioExceptionType.connectionError
              ? 'Could not reach the server. Check your connection and retry.'
              : 'Could not load your leave. Please try again.';
        });
      }
    } catch (_) {
      if (!mounted) return;
      if (_balances == null) {
        setState(() {
          _loading = false;
          _error = 'Could not load your leave. Please try again.';
        });
      }
    }
  }

  Future<PagedResult<LeaveRequest>> _fetchHistoryPage(int page, int limit) {
    return context.read<LeaveApi>().myRequestsPage(
      page: page,
      limit: limit,
      status: _status == 'all' ? null : _status,
      from: _ymd(_dateRange?.start ?? _fyStart),
      to: _dateRange == null ? null : _ymd(_dateRange!.end),
      leaveTypeId: _leaveTypeId,
      isHalfDay: _halfDayValue == null ? null : _halfDayValue == 'true',
    );
  }

  Future<void> _refreshAll() async {
    await _fetch(showLoading: false);
    _historyController.refresh();
  }

  // ── apply ───────────────────────────────────────────────────────────────────────
  Future<void> _apply() async {
    final balances = _balances ?? const <LeaveBalance>[];
    // ML/PtL stay hidden until a gender-capture field ships (Vipin decision, Day 62).
    final usable = balances.where((b) => !b.isGenderRestricted).toList();
    final r = await showAppFormDialog<LeaveSubmitResult>(
      context,
      child: LeaveRequestDialog(balances: usable),
    );
    if (!mounted || r == null) return;
    await _refreshAll();
    if (!mounted) return;
    AppSnack.success(context, 'Leave applied');
  }

  // ── cancel / withdraw (own rows only) ─────────────────────────────────────────────
  Future<void> _cancel(LeaveRequest r) async {
    if (_busyId != null) return;
    setState(() => _busyId = r.id);
    try {
      await context.read<LeaveApi>().cancel(r.id);
      if (!mounted) return;
      AppSnack.success(
        context,
        r.isApproved ? 'Leave cancelled' : 'Request withdrawn',
      );
      // A cancel re-credits the balance server-side; the response is only {id,status}, so
      // refetch BOTH the list and the balance strip.
      await _refreshAll();
    } on DioException catch (e) {
      if (!mounted) return;
      if (e.response?.statusCode == 409) {
        // A race: someone already decided/cancelled it. Recover silently.
        AppSnack.info(context, 'This request was just updated — refreshing.');
        await _refreshAll();
      } else {
        AppSnack.error(
          context,
          'Could not update this request. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not update this request. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _confirmCancel(LeaveRequest r) async {
    final ok = await showAppFormDialog<bool>(
      context,
      child: _CancelConfirmDialog(
        days: _days(r.totalDays),
        dates: _dateLine(r),
      ),
    );
    if (ok == true) await _cancel(r);
  }

  // ── filtering ─────────────────────────────────────────────────────────────────────
  void _setStatus(String? value) {
    final next = value ?? 'all';
    if (next == _status) return;
    setState(() => _status = next);
  }

  void _setLeaveType(String? value) {
    if (value == _leaveTypeId) return;
    setState(() => _leaveTypeId = value);
  }

  void _setHalfDay(String? value) {
    if (value == _halfDayValue) return;
    setState(() => _halfDayValue = value);
  }

  DateTime get _today => DateUtils.dateOnly(DateTime.now());

  DateTimeRange _datePreset(String value) {
    final today = _today;
    switch (value) {
      case 'today':
        return DateTimeRange(start: today, end: today);
      case 'last_7_days':
        return DateTimeRange(
          start: today.subtract(const Duration(days: 6)),
          end: today,
        );
      case 'last_30_days':
        return DateTimeRange(
          start: today.subtract(const Duration(days: 29)),
          end: today,
        );
      case 'this_month':
        return DateTimeRange(
          start: DateTime(today.year, today.month),
          end: today,
        );
      default:
        return DateTimeRange(start: _fyStart, end: today);
    }
  }

  bool _sameRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  String? get _dateFilterValue {
    final range = _dateRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameRange(range, _datePreset(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  void _setDateRange(String? value) {
    if (value == null) {
      if (_dateRange == null) return;
      setState(() => _dateRange = null);
      return;
    }
    if (value == 'choose') {
      _pickDateRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _datePreset(value);
    if (_dateRange != null && _sameRange(_dateRange!, next)) return;
    setState(() => _dateRange = next);
  }

  Future<void> _pickDateRange() async {
    final today = _today;
    final picked = await showBrandDateRange(
      context,
      initial: _dateRange,
      firstDate: DateTime(today.year - 10),
      lastDate: DateTime(today.year + 2, 12, 31),
      title: 'Leave date range',
    );
    if (picked == null || !mounted) return;
    if (_dateRange != null && _sameRange(_dateRange!, picked)) return;
    setState(() => _dateRange = picked);
  }

  bool get _hasActiveFilters =>
      _leaveTypeId != null ||
      _dateRange != null ||
      _halfDayValue != null ||
      _status != 'all';

  void _clearFilters() {
    if (!_hasActiveFilters) return;
    setState(() {
      _leaveTypeId = null;
      _dateRange = null;
      _halfDayValue = null;
      _status = 'all';
    });
  }

  List<FilterSpec> get _filterSpecs {
    final typeEntries = _leaveTypeOptions.entries.toList()
      ..sort((left, right) => left.value.compareTo(right.value));
    final range = _dateRange;
    final dateValue = _dateFilterValue;
    return [
      FilterSpec(
        label: 'Leave type',
        allLabel: 'All leave types',
        value: _leaveTypeId,
        icon: Icons.event_note_outlined,
        options: [
          for (final entry in typeEntries)
            AppSearchableItem<String?>(entry.key, entry.value),
        ],
        onChanged: _setLeaveType,
      ),
      FilterSpec(
        label: 'From date',
        allLabel: 'Current FY',
        value: dateValue,
        icon: Icons.date_range_outlined,
        options: [
          const AppSearchableItem<String?>('today', 'Today'),
          const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
          const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
          const AppSearchableItem<String?>('this_month', 'This month'),
          if (range != null && dateValue?.startsWith('selected:') == true)
            AppSearchableItem<String?>(
              dateValue,
              formatDateRange(range.start, range.end),
            ),
          const AppSearchableItem<String?>('choose', 'Choose date range...'),
        ],
        onChanged: _setDateRange,
      ),
      FilterSpec(
        label: 'Half day',
        allLabel: 'All requests',
        value: _halfDayValue,
        icon: Icons.timelapse_outlined,
        options: const [
          AppSearchableItem<String?>('true', 'Half day'),
          AppSearchableItem<String?>('false', 'Full day'),
        ],
        onChanged: _setHalfDay,
      ),
      FilterSpec(
        label: 'Status',
        allLabel: 'All statuses',
        value: _status == 'all' ? null : _status,
        icon: Icons.filter_list_rounded,
        options: const [
          AppSearchableItem<String?>('pending', 'Pending'),
          AppSearchableItem<String?>('approved', 'Approved'),
          AppSearchableItem<String?>('rejected', 'Rejected'),
          AppSearchableItem<String?>('cancelled', 'Cancelled'),
          AppSearchableItem<String?>('withdrawn', 'Withdrawn'),
        ],
        onChanged: _setStatus,
      ),
    ];
  }

  // ── formatting ──────────────────────────────────────────────────────────────────
  static String _days(double n) {
    final s = n == n.roundToDouble()
        ? n.toStringAsFixed(0)
        : n.toStringAsFixed(1);
    return '$s ${n == 1 ? 'day' : 'days'}';
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// The human date line: a single day (with the half-day session) or a span.
  String _dateLine(LeaveRequest r) {
    if (r.isHalfDay) {
      final s = (r.halfDaySession ?? '').toUpperCase();
      final suffix = (s == 'AM' || s == 'PM')
          ? ' · half day $s'
          : ' · half day';
      return '${formatDate(r.fromDate)}$suffix';
    }
    if (r.fromDate == r.toDate) return formatDate(r.fromDate);
    return '${formatDate(r.fromDate)}  →  ${formatDate(r.toDate)}';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'leave',
      floatingActionButton: context.useCompactDataFilters
          ? Padding(
              padding: const EdgeInsets.only(bottom: 72),
              child: FilterFab(
                filters: _filterSpecs,
                onClearAll: _hasActiveFilters ? _clearFilters : null,
                heroTag: 'leave-history-filters',
              ),
            )
          : null,
      child: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _retry(_error!);
    return context.useDataTable
        ? _desktopHistory(context)
        : _compactHistory(context);
  }

  Widget _compactHistory(BuildContext context) {
    return Column(
      children: [
        // The gutter now lives INSIDE the 720 cap, so the header, the balance
        // strip and the list below all start at the same x. Before `D-401` the
        // header block was padded outside the cap and the list inside it, so on
        // any window wider than 752 the two disagreed by 32px.
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageHeader(context),
                Padding(
                  // The header already spent the body's top pad; this section
                  // carries the gutter and the gap to the list (`D-401`).
                  padding: EdgeInsets.fromLTRB(
                    context.workforceGutterX,
                    0,
                    context.workforceGutterX,
                    context.workforceGap,
                  ),
                  child: _balanceStrip(context),
                ),
              ],
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: PagedListView<LeaveRequest>(
                controller: _historyController,
                refreshKey:
                    '$_leaveTypeId|$_dateFilterValue|$_halfDayValue|$_status|${_ymd(_fyStart)}',
                pageSize: 50,
                fetch: _fetchHistoryPage,
                padding: context.workforceBodyPadding,
                emptyBuilder: (_) => _empty(),
                itemBuilder: (context, request, _) => _card(context, request),
              ),
            ),
          ),
        ),
        _applyBar(),
      ],
    );
  }

  Widget _desktopHistory(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AttendanceContent(
          // `horizontalPadding: 0` — the sections below own the contract gutter
          // now; leaving the default would stack it on top of the app-wide
          // `isCompact ? 16 : 24`.
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _pageHeader(context),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  context.workforceGutterX,
                  0,
                  context.workforceGutterX,
                  context.workforceGap,
                ),
                child: _balanceStrip(context),
              ),
            ],
          ),
        ),
        Expanded(
          child: Padding(
            // `D-401` — the table shell is a child of the body at the SAME
            // inset as the header, not flush to the window edge as before.
            padding: context.workforceBodyPadding,
            child: AppPagedDataTable<LeaveRequest>(
              controller: _historyController,
              refreshKey:
                  '$_leaveTypeId|$_dateFilterValue|$_halfDayValue|$_status|${_ymd(_fyStart)}',
              pageSize: 50,
              minTableWidth: 1560,
              fetch: _fetchHistoryPage,
              columnFilters: {
                0: _filterSpecs[0],
                1: _filterSpecs[1],
                4: _filterSpecs[2],
                7: _filterSpecs[3],
              },
              emptyBuilder: (_) => _empty(embedded: true),
              columns: const [
                DataColumn(label: Text('LEAVE TYPE')),
                DataColumn(label: Text('FROM')),
                DataColumn(label: Text('TO')),
                DataColumn(label: Text('DURATION'), numeric: true),
                DataColumn(label: Text('HALF DAY')),
                DataColumn(label: Text('SESSION')),
                DataColumn(label: Text('REASON')),
                DataColumn(label: Text('STATUS')),
                DataColumn(label: Text('DECISION NOTE')),
                DataColumn(label: Text('SUBMITTED')),
                DataColumn(label: Text('ACTION')),
              ],
              cellsBuilder: (context, request, _) =>
                  _historyTableCells(context, request),
            ),
          ),
        ),
        _applyBar(),
      ],
    );
  }

  /// The page header — the ONE widget that carries the W4 body contract's
  /// header inset (`D-401`), keyed so the band is measurable.
  ///
  /// My leave is a PHONE-ONLY screen in Figma (`90:440` / DARK `93:1813`, both
  /// at 390), so only the mobile row here is frame-backed: 16 across, 16 down,
  /// gap 12. Above 600 the getters give the wave's 28 / 24 / 16, which is
  /// convention-backed rather than frame-backed — and deliberately so: the app
  /// really does render `/app/leave/history` in a desktop window inside the nav
  /// shell, where a 16px gutter would sit wrong next to every other adopted
  /// screen. These are the `workforce*` getters, not a second set: the Today
  /// family's independently-measured body (pad 16, gap 12) came out identical
  /// to the workforce family's mobile row, so one getter serves both.
  Widget _pageHeader(BuildContext context) => Padding(
    key: leaveHistoryHeaderKey,
    padding: context.workforceHeaderPadding,
    child: const AttendancePageHeader(
      icon: Icons.event_available_outlined,
      title: 'My leave',
    ),
  );

  // The primary action pinned at the BOTTOM (always reachable, never scrolled past) — sits
  // below the list, above the home indicator (SafeArea).
  Widget _applyBar() {
    final colors = context.colors;
    return HrmsClayControlBar(
      safeBottom: true,
      fallbackBorderColor: colors.softBorder,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: AppButton(
            label: 'Apply for leave',
            icon: Icons.add_rounded,
            fullWidth: true,
            keepLabelOnMobile: true,
            onPressed: _apply,
          ),
        ),
      ),
    );
  }

  // A compact horizontal strip of balance chips for the non-restricted types, plus a
  // "View balances" link to the full per-type cards.
  Widget _balanceStrip(BuildContext context) {
    final colors = context.colors;
    final primaryInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.porcelain,
          )
        : AppColors.primary;
    final balances = (_balances ?? const <LeaveBalance>[])
        .where((b) => !b.isGenderRestricted)
        .toList();
    // Approved W4 qualifier, inside the strip it describes so the two render
    // paths (:456 and :502) cannot drift. Verified true: `used` increments on
    // APPROVE (leave.js:16-17) and `closing` is GENERATED from it
    // (migrate-leave-tables.sql:74), so approved future leave is already
    // deducted here while a pending request is not.
    final strip = Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration()
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Your balances',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => context.push('/app/leave/balance'),
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  minimumSize: const Size(0, 0),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  'View balances',
                  style: TextStyle(
                    color: primaryInk,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (balances.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 2),
              child: Text(
                'No leave types available yet.',
                style: TextStyle(
                  color: colors.hintText,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 2, right: 4),
              child: Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  for (final b in balances) LeaveBalanceChip(balance: b),
                ],
              ),
            ),
        ],
      ),
    );
    if (balances.isEmpty) return strip;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const AppInlineNotice(
          title: 'Balance for the current financial year.',
          message:
              'Leave already approved for future dates is included; requests '
              'still pending are not.',
          dense: true,
        ),
        const SizedBox(height: AppSpacing.md),
        strip,
      ],
    );
  }

  Widget _empty({bool embedded = false}) {
    final filtered = _hasActiveFilters;
    return Padding(
      padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
      child: EmptyState(
        embedded: embedded,
        title: filtered ? 'No matching leave' : 'No leave yet',
        message: filtered
            ? 'No requests match this filter for the current year.'
            : 'Tap "Apply for leave" to request time off.',
        actionLabel: filtered ? 'Clear filters' : null,
        onAction: filtered ? _clearFilters : null,
      ),
    );
  }

  List<DataCell> _historyTableCells(
    BuildContext context,
    LeaveRequest request,
  ) {
    final style = _LeaveStatusStyle.of(request.status, context.colors);
    return [
      DataCell(_tableText(request.leaveTypeName, maxWidth: 180)),
      DataCell(Text(formatDate(request.fromDate))),
      DataCell(Text(formatDate(request.toDate))),
      DataCell(Text(_days(request.totalDays))),
      DataCell(Text(request.isHalfDay ? 'Yes' : 'No')),
      DataCell(
        Text(
          request.isHalfDay && (request.halfDaySession ?? '').trim().isNotEmpty
              ? request.halfDaySession!.trim().toUpperCase()
              : '—',
        ),
      ),
      DataCell(_tableText(request.reason, maxWidth: 220)),
      DataCell(
        AppChip(label: style.label, variant: style.variant, dense: true),
      ),
      DataCell(_tableText(request.rejectedReason, maxWidth: 220)),
      DataCell(
        Text(
          request.createdAt == null ? '—' : formatDateTime(request.createdAt),
        ),
      ),
      DataCell(_historyTableActions(context, request)),
    ];
  }

  Widget _tableText(String? value, {required double maxWidth}) {
    final text = value?.trim() ?? '';
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Text(
        text.isEmpty ? '—' : text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _historyTableActions(BuildContext context, LeaveRequest request) {
    if (_busyId == request.id) {
      return const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.4),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          label: 'View leave request',
          icon: Icons.visibility_outlined,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: true,
          onPressed: () => context.push('/app/leave/${request.id}'),
        ),
        if (request.status == 'pending') ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Withdraw request',
            icon: Icons.undo_rounded,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: () => _cancel(request),
          ),
        ] else if (request.status == 'approved') ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Cancel leave',
            icon: Icons.event_busy_rounded,
            variant: AppButtonVariant.danger,
            forceIconOnly: true,
            onPressed: () => _confirmCancel(request),
          ),
        ],
      ],
    );
  }

  Widget _card(BuildContext context, LeaveRequest r) {
    final colors = context.colors;
    final style = _LeaveStatusStyle.of(r.status, colors);
    final busy = _busyId == r.id;
    final note = r.rejectedReason;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: style.color)
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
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
                  children: [
                    Expanded(
                      child: Text(
                        r.leaveTypeName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    AppChip(label: style.label, variant: style.variant),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                _row('Dates', _dateLine(r)),
                _row('Duration', _days(r.totalDays)),
                if ((r.reason ?? '').trim().isNotEmpty)
                  _row('Reason', r.reason!.trim()),
                if (note != null && note.trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(
                        color: AppColors.error.withValues(alpha: 0.18),
                      ),
                    ),
                    child: Text(
                      'Admin note: ${note.trim()}',
                      style: const TextStyle(
                        color: AppColors.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                      ),
                    ),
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
                ] else if (r.status == 'pending') ...[
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => _cancel(r),
                      icon: const Icon(Icons.undo_rounded, size: 18),
                      label: const Text('Withdraw'),
                      style: TextButton.styleFrom(
                        foregroundColor: colors.textSecondary,
                      ),
                    ),
                  ),
                ] else if (r.status == 'approved') ...[
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => _confirmCancel(r),
                      icon: const Icon(Icons.event_busy_rounded, size: 18),
                      label: const Text('Cancel leave'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.error,
                      ),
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

  Widget _row(String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Shared error state — replaces the old local retry block.
  Widget _retry(String message) =>
      AppErrorState(message: message, onRetry: _fetch);
}

/// Leave `status` → colour + label for the row pill. Mirrors the approval page's helper:
/// approved=green · rejected=red · cancelled/withdrawn=grey · pending=amber. An unknown value
/// falls through to a neutral pill — never a blank / crash.
class _LeaveStatusStyle {
  const _LeaveStatusStyle(this.color, this.label, this.variant);
  final Color color; // drives the card's top accent stripe
  final String label;
  final AppChipVariant variant; // drives the shared status AppChip

  static _LeaveStatusStyle of(String status, AppPalette colors) {
    switch (status) {
      case 'pending':
        return const _LeaveStatusStyle(
          AppColors.warning,
          'Pending review',
          AppChipVariant.warning,
        );
      case 'approved':
        return const _LeaveStatusStyle(
          AppColors.success,
          'Approved',
          AppChipVariant.success,
        );
      case 'rejected':
        return const _LeaveStatusStyle(
          AppColors.error,
          'Rejected',
          AppChipVariant.danger,
        );
      case 'cancelled':
        return _LeaveStatusStyle(
          colors.textSecondary,
          'Cancelled',
          AppChipVariant.neutral,
        );
      case 'withdrawn':
        return _LeaveStatusStyle(
          colors.textSecondary,
          'Withdrawn',
          AppChipVariant.neutral,
        );
      default:
        return _LeaveStatusStyle(
          colors.textSecondary,
          'Processing…',
          AppChipVariant.neutral,
        );
    }
  }
}

/// Compact confirm for cancelling an ALREADY-APPROVED leave — it re-credits the balance, so
/// we ask first (a pending withdraw changes no balance and skips this). Pops `true` on confirm.
class _CancelConfirmDialog extends StatelessWidget {
  const _CancelConfirmDialog({required this.days, required this.dates});

  final String days;
  final String dates;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final primaryInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.recessed,
          )
        : AppColors.primary;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Cancel this leave?',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            dates,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: context.isHrmsClay
                ? context.hrmsClay.recessedDecoration(radius: AppRadius.sm)
                : BoxDecoration(
                    color: AppColors.primary.withValues(alpha: 0.07),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    border: Border.all(
                      color: AppColors.primary.withValues(alpha: 0.18),
                    ),
                  ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: primaryInk),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '$days will be returned to your balance.',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Keep leave',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Cancel leave',
                  icon: Icons.event_busy_rounded,
                  variant: AppButtonVariant.danger,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(true),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
