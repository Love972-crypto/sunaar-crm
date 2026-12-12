import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../services/branch_api.dart';
import '../../services/holiday_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/holiday_calendar_dialogs.dart';
import '../../widgets/holiday_calendar_widgets.dart';
import 'app_shell.dart';

/// Company-wide / per-branch holiday calendar on `/v1/holidays`.
///
/// Admins load the combined set and switch between Company / Branch tabs; branch
/// managers are backend-scoped to their branch. The AppShell top bar stays branded,
/// and the page title lives inside the content header.
///
/// Page gutter: the W4 workforce body contract (`D-401`) — `context.workforceHeaderPadding`
/// for the header block and `context.workforceBodyPadding` for everything under it.
/// Figma Year calendar Desktop `535:2579`, DARK `535:2779`: `Content` pads 24/28 at gap 16.
/// Banded by `anvBandFor` (edges 600 / 1024), NOT by `Responsive` (edge 900) — the page used
/// to band its gutter on a `LayoutBuilder`'s own `maxWidth < 600`, which is the CONTENT width
/// inside AppShell's 72px desktop rail, not the window, so the edge moved with the chrome.
class HolidayCalendarPage extends StatefulWidget {
  const HolidayCalendarPage({super.key});

  @override
  State<HolidayCalendarPage> createState() => _HolidayCalendarPageState();
}

/// The page header block that carries the page-level W4 gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key holidayCalendarHeaderKey = ValueKey<String>(
  'holiday-calendar-header',
);

/// The body block under that header — stats, scope tabs and the scope content —
/// at the SAME gutter (`context.workforceBodyPadding`).
const Key holidayCalendarBodyKey = ValueKey<String>('holiday-calendar-body');

class _HolidayCalendarPageState extends State<HolidayCalendarPage> {
  bool _isAdmin = false;
  bool _isManager = false;
  bool _didInit = false;

  // The calendar year in view (defaults to the current year; navigable both ways).
  late int _year = DateTime.now().year;

  List<Branch>? _branches;
  String? _selectedBranchId;

  // Sentinel for the admin combined view. It fetches with no branch_id;
  // the UI then splits company-wide and branch-specific rows into tabs.
  static const String _allBranches = '__all__';
  bool get _isAllBranches => _selectedBranchId == _allBranches;
  HolidayScopeTab _scopeTab = HolidayScopeTab.company;
  int _scopeSlideDirection = 1;

  List<Holiday>? _holidays;
  bool _loading = true;
  String? _error;
  String? _errorCode;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _isManager = role == 'manager';
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    // A manager is server-scoped to their own branch, so fetch directly.
    if (_isManager) {
      await _fetch(initial: true);
      return;
    }
    if (_isAdmin) {
      try {
        final page = await context.read<BranchApi>().list(
          active: true,
          limit: 100,
        );
        if (!mounted) return;
        setState(() {
          _branches = page.items;
          // Admin always lands on the combined tabbed view.
          _selectedBranchId = _allBranches;
          _loading = false;
        });
        await _fetch(initial: true);
      } catch (_) {
        if (!mounted) return;
        setState(() {
          _loading = false;
          _error = 'Could not load branches. Please try again.';
        });
      }
      return;
    }
    // Any other role shouldn't reach here (router-guarded), but fail safe.
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = 'You do not have access to the holiday calendar.';
    });
  }

  Future<void> _fetch({bool initial = false}) async {
    if (initial) {
      setState(() {
        _loading = true;
        _error = null;
        _errorCode = null;
      });
    }
    try {
      final rows = await context.read<HolidayApi>().list(
        // Manager is server-scoped to their branch. Admin combined view sends no
        // branch_id, so the backend returns branch holidays plus company-wide rows.
        branchId: (_isManager || _isAllBranches) ? null : _selectedBranchId,
        year: _year,
      );
      if (!mounted) return;
      setState(() {
        _holidays = rows;
        _loading = false;
        _error = null;
        _errorCode = null;
      });
    } on DioException catch (e) {
      final code = e.response?.data is Map
          ? (e.response!.data['error']?.toString())
          : null;
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorCode = code;
        _error = code == 'no_branch_assigned'
            ? 'You are not assigned to a branch yet. Contact your admin.'
            : 'Could not load holidays. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load holidays. Please try again.';
      });
    }
  }

  void _shiftYear(int delta) {
    setState(() {
      _year += delta;
      _holidays = null;
    });
    _fetch(initial: true);
  }

  // The branches an admin can assign a new/edited holiday to (the picker `_branches`).
  List<Branch> get _assignableBranches => _branches ?? const [];

  // Add / edit / delete are admin-only.
  // Holiday writes are admin-only on the backend.
  // A manager can view but not write, so show a clear message.
  bool _guardHolidayWrite() {
    if (_isAdmin) return true;
    AppSnack.info(context, 'Only an admin can add or change holidays.');
    return false;
  }

  Future<void> _add() async {
    if (!_guardHolidayWrite()) return;
    final created = await showAppFormDialog<Holiday>(
      context,
      child: HolidayFormDialog(
        branches: _assignableBranches,
        isManager: _isManager,
        // A manager's holidays go to their own branch; an admin defaults to company-wide.
        lockedBranchId: _isManager ? _selectedBranchId : null,
      ),
    );
    if (!mounted || created == null) return;
    await _fetch(initial: true);
    if (!mounted) return;
    AppSnack.success(context, 'Holiday added');
    _maybeWarnPastDate(created.date);
  }

  Future<void> _edit(Holiday h) async {
    if (!_guardHolidayWrite()) return;
    final updated = await showAppFormDialog<Holiday>(
      context,
      child: HolidayFormDialog(
        branches: _assignableBranches,
        isManager: _isManager,
        lockedBranchId: _isManager ? _selectedBranchId : null,
        existing: h,
      ),
    );
    if (!mounted || updated == null) return;
    await _fetch(initial: true);
    if (!mounted) return;
    AppSnack.success(context, 'Holiday updated');
  }

  Future<void> _delete(Holiday h) async {
    if (!_guardHolidayWrite()) return;
    final ok = await showAppFormDialog<bool>(
      context,
      child: HolidayDeleteDialog(name: h.name, date: formatDate(h.date)),
    );
    if (ok != true || !mounted) return;
    try {
      await context.read<HolidayApi>().delete(h.id);
      if (!mounted) return;
      AppSnack.success(context, 'Holiday deleted');
      await _fetch(initial: true);
    } on DioException catch (e) {
      if (!mounted) return;
      // Already gone in a race, so refresh; anything else is a generic failure.
      if (e.response?.statusCode == 404) {
        await _fetch(initial: true);
      } else {
        AppSnack.error(
          context,
          'Could not delete this holiday. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not delete this holiday. Please try again.',
      );
    }
  }

  // A non-blocking heads-up that a past-dated holiday does NOT rewrite history (the backend is
  // read-time: already-recorded attendance for that day is untouched).
  void _maybeWarnPastDate(String ymd) {
    final d = _parseYmd(ymd);
    if (d == null) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (d.isBefore(today)) {
      AppSnack.info(
        context,
        'Past date: already-recorded attendance for that day is not changed.',
      );
    }
  }

  // Parse a `YYYY-MM-DD` into a local calendar date (display formatting is the
  // canonical formatDate — never hand-rolled here).
  static DateTime? _parseYmd(String ymd) {
    final p = ymd.split('-');
    if (p.length != 3) return null;
    final y = int.tryParse(p[0]);
    final m = int.tryParse(p[1]);
    final d = int.tryParse(p[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(activeNav: 'holidays', child: _body());
  }

  bool _canShowAddAction(List<Holiday>? holidays) {
    if (holidays == null || _error != null || _loading) {
      return false;
    }
    return _isAdmin;
  }

  int get _scopeTabIndex => _scopeTab == HolidayScopeTab.company ? 0 : 1;

  HolidayScopeTab _scopeTabAt(int index) {
    return index == 0 ? HolidayScopeTab.company : HolidayScopeTab.branch;
  }

  void _selectScopeTab(HolidayScopeTab tab) {
    final nextIndex = tab == HolidayScopeTab.company ? 0 : 1;
    final currentIndex = _scopeTabIndex;
    if (nextIndex == currentIndex) return;
    setState(() {
      _scopeSlideDirection = nextIndex > currentIndex ? 1 : -1;
      _scopeTab = tab;
    });
  }

  void _shiftScopeTab(int direction) {
    final currentIndex = _scopeTabIndex;
    final nextIndex = (currentIndex + direction).clamp(0, 1).toInt();
    if (nextIndex == currentIndex) return;
    _selectScopeTab(_scopeTabAt(nextIndex));
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return _errorView(
        _error!,
        retry: _errorCode == 'no_branch_assigned' ? null : _bootstrap,
      );
    }
    final holidays = _holidays;
    if (holidays == null) return const BrandLoadingView();
    final companyHolidays = holidays.where((h) => h.isCompanyWide).toList();
    final branchHolidays = holidays.where((h) => !h.isCompanyWide).toList();
    final visibleHolidays = _scopeTab == HolidayScopeTab.company
        ? companyHolidays
        : branchHolidays;
    final isCompanyTab = _scopeTab == HolidayScopeTab.company;
    final canManage = _isAdmin;

    return RefreshIndicator(
      onRefresh: () => _fetch(),
      child: _scrollBody(
        children: [
          Padding(
            key: holidayCalendarHeaderKey,
            // `D-401` — the W4 workforce body: `535:2579` / `535:2779` pad
            // `Content` 24 down and 28 across at gap 16; the house phone body
            // pads 16 at gap 12. The header spends the body's top pad and the
            // section gap below itself, so the body below starts flush.
            padding: context.workforceHeaderPadding,
            child: _pageHeader(holidays: holidays),
          ),
          Padding(
            key: holidayCalendarBodyKey,
            padding: context.workforceBodyPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _statsStrip(holidays: holidays),
                SizedBox(height: context.workforceGap),
                HolidayScopeTabs(
                  value: _scopeTab,
                  companyCount: companyHolidays.length,
                  branchCount: branchHolidays.length,
                  onChanged: _selectScopeTab,
                ),
                SizedBox(height: context.workforceGap),
                HolidayScopeSwipeBody(
                  value: _scopeTab,
                  slideDirection: _scopeSlideDirection,
                  onSwipeDirection: _shiftScopeTab,
                  child: _scopeContent(
                    visibleHolidays: visibleHolidays,
                    isCompanyTab: isCompanyTab,
                    canManage: canManage,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The page's scroll view. `D-401` — the page gutter and the body's top pad
  /// now live on the header / body sections themselves, so the scroll view keeps
  /// only its tail. `AttendanceContent(horizontalPadding: 0)` is the house
  /// content-cap idiom with its app-wide `isCompact ? 16 : 24` inset switched
  /// off, because that switch bands on 900 and the contract bands on 600 / 1024.
  Widget _scrollBody({required List<Widget> children}) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
      children: [
        AttendanceContent(
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }

  Widget _scopeContent({
    required List<Holiday> visibleHolidays,
    required bool isCompanyTab,
    required bool canManage,
  }) {
    if (visibleHolidays.isEmpty) {
      return HolidayEmptyPanel(
        title: isCompanyTab
            ? 'No company holidays for $_year'
            : 'No branch holidays for $_year',
        message: isCompanyTab
            ? 'Add company-wide holidays that apply to every branch.'
            : 'Add branch-specific holidays from the Add holiday form.',
        minHeight: 260,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!context.isCompact) ...[
          HolidaySectionHeader(
            title: 'Year calendar',
            subtitle: isCompanyTab
                ? 'Company-wide holidays are shown here. Tap a tinted date to edit.'
                : 'Branch holidays are shown here. Tap a tinted date to edit.',
          ),
          const SizedBox(height: AppSpacing.sm),
          HolidayYearCalendar(
            year: _year,
            holidays: visibleHolidays,
            canEdit: canManage,
            onEdit: _edit,
          ),
          const SizedBox(height: AppSpacing.md),
          HolidayCalendarLegend(canEdit: canManage),
          const SizedBox(height: AppSpacing.xl),
        ],
        HolidayListPanel(
          title: isCompanyTab ? 'Company holidays' : 'Branch holidays',
          holidays: visibleHolidays,
          canManage: canManage,
          showOwningBranch: !isCompanyTab && _isAdmin,
          branchLabel: _branchLabel,
          onEdit: _edit,
          onDelete: _delete,
        ),
      ],
    );
  }

  Widget _pageHeader({required List<Holiday>? holidays}) {
    return HolidayPageHeader(
      yearControl: _yearControl(),
      compactYearControl: _compactYearControl(),
      showAddAction: _canShowAddAction(holidays),
      onAdd: _add,
    );
  }

  Widget _statsStrip({required List<Holiday>? holidays}) {
    final total = holidays?.length ?? 0;
    final paid = holidays?.where((h) => h.isPaid).length ?? 0;
    final companyWide = holidays?.where((h) => h.isCompanyWide).length ?? 0;
    return HolidayStatsStrip(
      total: total,
      paid: paid,
      companyWide: companyWide,
    );
  }

  Widget _yearControl() {
    return HolidayYearNavigator(
      year: _year,
      isCurrentYear: _year == DateTime.now().year,
      onPrevious: () => _shiftYear(-1),
      onNext: () => _shiftYear(1),
    );
  }

  Widget _compactYearControl() {
    return HolidayYearIconButton(
      year: _year,
      isCurrentYear: _year == DateTime.now().year,
      onPrevious: () => _shiftYear(-1),
      onNext: () => _shiftYear(1),
    );
  }

  String _branchLabel(String? id) {
    if (id == _allBranches) return 'All branches';
    final branches = _branches ?? const [];
    if (id == null) {
      if (branches.isEmpty) return 'No active branches';
      return 'Select a branch';
    }
    for (final b in branches) {
      if (b.id == id) return b.name;
    }
    return 'Selected branch';
  }

  Widget _errorView(String message, {Future<void> Function()? retry}) =>
      AppErrorState(
        title: _errorCode == 'no_branch_assigned'
            ? 'No branch assigned'
            : 'Could not load holidays',
        message: message,
        icon: _errorCode == 'no_branch_assigned'
            ? Icons.location_off_rounded
            : Icons.cloud_off_rounded,
        onRetry: retry == null ? null : () => retry(),
      );
}
