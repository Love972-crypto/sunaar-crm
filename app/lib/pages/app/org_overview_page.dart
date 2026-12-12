import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/org_today_logins_filters.dart';
import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/hr_overview.dart';
import '../../services/dashboard_api.dart';
import '../../widgets/app_download_button.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/org_attendance_breakdown_row.dart';
import '../../widgets/org_today_logins_surface.dart';
import '../../widgets/org_overview_widgets.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level W5 gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key orgOverviewHeaderKey = ValueKey<String>('org-overview-header');

/// Everything under that header — the KPI grid, the Today-logins surface and the
/// shift/branch breakdown — at the SAME gutter (`context.workforceBodyPadding`).
/// Keyed separately so a body that drifted off the header's inset is visible.
const Key orgOverviewBodyKey = ValueKey<String>('org-overview-body');

/// OrgOverviewPage is the HR / Org overview surface. It is separate from the
/// team-WIP CRM dashboard (`dashboard_page.dart`) and renders today's people
/// picture for the owner / HR / branch managers:
/// - KPI cards: headcount + present / on-leave / not-yet today.
/// - Today logins: the live punch-in table on desktop, compact employee cards
///   on mobile/tablet.
/// - Shift/branch breakdown: scrollable half-height panels below the table.
///
/// Data comes from `DashboardApi.hrOverview()` (`GET /v1/dashboard/hr`),
/// role-scoped server-side. The data is a snapshot; only open login timers tick
/// client-side so the table does not need to poll the backend.
///
/// Page gutter: the shared workforce body contract (`D-401`) —
/// `context.workforceHeaderPadding` for the header block and
/// `context.workforceBodyPadding` for everything under it. Figma Organisation
/// Desktop `97:3` / DARK `103:2021`, Tablet `101:787`, Mobile `102:1572` / DARK
/// `103:3108`: 28 / 28 / 16 across, 24 / 24 / 16 down, gap 16 / 16 / 12.
/// Banded by `anvBandFor` (edges 600 / 1024), NOT by `Responsive` (edge 900).
/// The page used to inherit `AttendanceContent`'s app-wide
/// `context.isCompact ? 16 : 24`, so a 700px tablet took a phone's 16 and a
/// 1000px window took a desktop's 24 — both wrong against edges of 600 / 1024.
class OrgOverviewPage extends StatefulWidget {
  const OrgOverviewPage({super.key, this.todayLoginsFilterController});

  /// Optional owner used by integration/widget tests. Production owns one
  /// controller in this page state and shares it with the surface + download.
  final ValueNotifier<OrgTodayLoginsFilterState>? todayLoginsFilterController;

  @override
  State<OrgOverviewPage> createState() => _OrgOverviewPageState();
}

class _OrgOverviewPageState extends State<OrgOverviewPage> {
  bool _didInit = false;
  bool _loading = true;
  String? _error;
  HrOverview? _overview;
  DateTime _now = DateTime.now();
  Timer? _loginTicker;
  bool _exporting = false;
  late ValueNotifier<OrgTodayLoginsFilterState> _todayLoginsFilters;
  late bool _ownsTodayLoginsFilters;

  @override
  void initState() {
    super.initState();
    _ownsTodayLoginsFilters = widget.todayLoginsFilterController == null;
    _todayLoginsFilters =
        widget.todayLoginsFilterController ??
        ValueNotifier<OrgTodayLoginsFilterState>(
          const OrgTodayLoginsFilterState(),
        );
  }

  @override
  void didUpdateWidget(covariant OrgOverviewPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.todayLoginsFilterController ==
        widget.todayLoginsFilterController) {
      return;
    }
    if (_ownsTodayLoginsFilters) _todayLoginsFilters.dispose();
    _ownsTodayLoginsFilters = widget.todayLoginsFilterController == null;
    _todayLoginsFilters =
        widget.todayLoginsFilterController ??
        ValueNotifier<OrgTodayLoginsFilterState>(
          const OrgTodayLoginsFilterState(),
        );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await context.read<DashboardApi>().hrOverview();
      if (!mounted) return;
      setState(() {
        _overview = data;
        _loading = false;
        _now = DateTime.now();
      });
      _syncLoginTicker(data);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the organisation overview. Please try again.';
      });
      _syncLoginTicker(null);
    }
  }

  void _syncLoginTicker(HrOverview? overview) {
    final shouldTick = overview?.todayLogins.any((row) => row.isOpen) ?? false;
    if (!shouldTick) {
      _loginTicker?.cancel();
      _loginTicker = null;
      return;
    }
    _loginTicker ??= Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _loginTicker?.cancel();
    if (_ownsTodayLoginsFilters) _todayLoginsFilters.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(activeNav: 'org-overview', child: _body());
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return AppErrorState(message: _error!, onRetry: _load);
    final overview = _overview;
    if (overview == null) return const BrandLoadingView();

    // An org with no employees yet (a brand-new tenant) -> a friendly empty state
    // instead of a wall of zeros.
    if (overview.headcount == 0 && overview.branches.isEmpty) {
      return const OrgOverviewEmptyState();
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The body's own top pad now lives on the header block
        // (`workforceHeaderPadding`), so the scroll view keeps only its tail.
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          // `horizontalPadding: 0` is the house content-cap idiom: keep
          // AttendanceContent's max-width cap, switch off its app-wide
          // `isCompact ? 16 : 24` inset, which bands on 900 where the contract
          // bands on 600 / 1024.
          AttendanceContent(
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  key: orgOverviewHeaderKey,
                  // `D-401` — the header spends the body's top pad above itself
                  // and the section gap below it, so the body starts flush.
                  padding: context.workforceHeaderPadding,
                  child: AttendancePageHeader(
                    icon: Icons.corporate_fare_rounded,
                    title: 'Organisation',
                    trailingStackBreakpoint: 0,
                    trailing: AppDownloadButton(
                      loading: _exporting,
                      onPressed: _exporting ? null : _downloadTodayLogins,
                    ),
                  ),
                ),
                Padding(
                  key: orgOverviewBodyKey,
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      OrgOverviewKpiGrid(overview: overview),
                      // Vertical rhythm INSIDE the body, not a page inset — the
                      // gutter contract does not govern these.
                      const SizedBox(height: AppSpacing.xl),
                      const AttendanceSectionLabel('Today logins'),
                      const SizedBox(height: AppSpacing.sm),
                      OrgTodayLoginsSurface(
                        rows: overview.todayLogins,
                        now: _now,
                        filterController: _todayLoginsFilters,
                      ),
                      // A content gate (the breakdown panels are desktop-only),
                      // not a gutter decision, so it stays on `Responsive`.
                      if (!context.isCompact) ...[
                        const SizedBox(height: AppSpacing.xl),
                        OrgAttendanceBreakdownRow(
                          shifts: overview.shifts,
                          branches: overview.branches,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _downloadTodayLogins() async {
    if (_exporting) return;
    final rows = _overview?.todayLogins ?? const <HrTodayLogin>[];
    if (rows.isEmpty) {
      AppSnack.warning(context, 'No today logins to download.');
      return;
    }
    final filters = _todayLoginsFilters.value;
    final stamp = _ymd(DateTime.now());
    final table = buildOrgTodayLoginsExportTable(
      rows: rows,
      filters: filters,
      now: _now,
      dateStamp: stamp,
    );
    if (table.rows.isEmpty) {
      AppSnack.warning(context, 'No matching today logins to download.');
      return;
    }
    setState(() => _exporting = true);
    try {
      await saveReport(
        table: table,
        format: ReportExportFormat.csv,
        filename: orgTodayLoginsExportFilename(
          dateStamp: stamp,
          filtered: filters.hasConstraints,
        ),
      );
      if (mounted) {
        AppSnack.success(context, 'Downloaded today logins.');
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not download today logins. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  static String _ymd(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}
