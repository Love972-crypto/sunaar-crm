import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/save_bytes.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/crm_performance_api.dart';
import '../../state/app_state.dart';
import '../../widgets/anv_window_tabs.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/calling_report_view.dart';
import '../../widgets/crm_performance_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

// ============================================================================
// Team performance (21-Dec-2026, owner request).
//
// Owner / admin: two views of the whole CRM team —
//   • Leaderboard — one month, ranked by the bills that counted for incentive, with each
//     person's calls, connects, follow-ups and the leads they have NOT connected yet;
//   • Daily report — one day: new leads and how many were called, first calls vs follow-up
//     calls, follow-ups due / done, and what is still lying uncalled. Downloadable as CSV.
// Tapping a person opens their dashboard (widgets/crm_performance_view.dart).
//
// Every other role opens the same menu item and sees only their own dashboard.
// ============================================================================

const Key crmPerformanceHeaderKey = ValueKey<String>('crm-performance-header');
const Key crmPerformanceBodyKey = ValueKey<String>('crm-performance-body');

const _monthNames = [
  'January', 'February', 'March', 'April', 'May', 'June', //
  'July', 'August', 'September', 'October', 'November', 'December',
];

String _monthLabel(String month) {
  final y = int.tryParse(month.substring(0, 4));
  final m = int.tryParse(month.substring(5, 7));
  if (y == null || m == null || m < 1 || m > 12) return month;
  return '${_monthNames[m - 1]} $y';
}

String _shiftMonth(String month, int by) {
  final d = DateTime(
    int.parse(month.substring(0, 4)),
    int.parse(month.substring(5, 7)) + by,
  );
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
}

String _who(String name, String? empCode) =>
    empCode == null || empCode.isEmpty ? name : '$name · $empCode';

bool _isAdminRole(String role) => role == 'super_admin' || role == 'admin';

/// How the leaderboard can be ordered. [rank] is the server's order (bills, then connects).
enum LeaderSort { rank, connected, talk, followUps, unconnected }

const _sortLabels = {
  LeaderSort.rank: 'Bills',
  LeaderSort.connected: 'Connected calls',
  LeaderSort.talk: 'Talk time',
  LeaderSort.followUps: 'Follow-ups done',
  LeaderSort.unconnected: 'Not connected',
};

/// The rows in the chosen order (a tie keeps the server's rank order).
@visibleForTesting
List<LeaderRow> sortLeaderRows(List<LeaderRow> rows, LeaderSort by) {
  int key(LeaderRow r) => switch (by) {
    LeaderSort.rank => 0,
    LeaderSort.connected => r.connectedCalls,
    LeaderSort.talk => r.talkSeconds,
    LeaderSort.followUps => r.followupsDone,
    LeaderSort.unconnected => r.unconnected,
  };
  final out = [...rows];
  out.sort((a, b) {
    final c = key(b).compareTo(key(a));
    return c != 0 ? c : (a.rank ?? 0).compareTo(b.rank ?? 0);
  });
  return out;
}

class CrmPerformancePage extends StatefulWidget {
  const CrmPerformancePage({super.key, this.api});

  /// Test seam: an injected [CrmPerformanceApi] (else resolved from the provider tree).
  final CrmPerformanceApi? api;

  @override
  State<CrmPerformancePage> createState() => _CrmPerformancePageState();
}

class _CrmPerformancePageState extends State<CrmPerformancePage> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final role = context.watch<AppState>().currentUser?.role ?? '';
    final admin = _isAdminRole(role);
    return AppShell(
      activeNav: 'crm-performance',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: crmPerformanceHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                PageHeaderRow(
                  title: _title(admin ? 'Team performance' : 'My performance'),
                  showPageVisual: false,
                ),
                if (admin) ...[
                  const SizedBox(height: AppSpacing.md),
                  AnvWindowTabs(
                    key: const ValueKey('crm-performance-tabs'),
                    tabs: const ['Leaderboard', 'Daily report', 'Calling report'],
                    selected: _tab,
                    onSelected: (i) => setState(() => _tab = i),
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: Padding(
              key: crmPerformanceBodyKey,
              padding: context.workforceBodyPadding,
              child: !admin
                  ? CrmPerformanceView(
                      userId: 'me',
                      api: widget.api,
                      showPerson: false,
                    )
                  : _tab == 0
                  ? _LeaderboardTab(api: widget.api)
                  : _tab == 1
                  ? _DailyTab(api: widget.api)
                  // CRM-Lite calling (23-Dec-2026): thank-you / birthday / kitty calls made.
                  : const CallingReportView(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _title(String text) => AppPageVisualTitle(
    child: Text(
      text,
      style: TextStyle(
        color: context.colors.textPrimary,
        fontSize: context.pageTitleSize,
        fontWeight: FontWeight.w800,
      ),
    ),
  );
}

/// One CRM user's dashboard on its own page (reached from the leaderboard, the daily report, the
/// call report and the employee profile).
class CrmUserPerformancePage extends StatelessWidget {
  const CrmUserPerformancePage({
    super.key,
    required this.userId,
    this.date,
    this.api,
  });

  final String userId;
  final String? date;
  final CrmPerformanceApi? api;

  @override
  Widget build(BuildContext context) {
    final role = context.watch<AppState>().currentUser?.role ?? '';
    return AppShell(
      activeNav: 'crm-performance',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: crmPerformanceHeaderKey,
            padding: context.workforceHeaderPadding,
            child: PageHeaderRow(
              title: AppPageVisualTitle(
                child: Text(
                  'CRM dashboard',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: context.pageTitleSize,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              actions: [
                if (_isAdminRole(role))
                  AppButton(
                    key: const ValueKey('crm-performance-back'),
                    label: 'Team performance',
                    icon: Icons.arrow_back_rounded,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: () => context.go('/app/crm-performance'),
                  ),
              ],
              showPageVisual: false,
            ),
          ),
          Expanded(
            child: Padding(
              key: crmPerformanceBodyKey,
              padding: context.workforceBodyPadding,
              child: CrmPerformanceView(
                key: ValueKey('perf-view-$userId'),
                userId: userId,
                initialDate: date,
                api: api,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Leaderboard ───────────────────────────────────────────────────────
class _LeaderboardTab extends StatefulWidget {
  const _LeaderboardTab({this.api});

  final CrmPerformanceApi? api;

  @override
  State<_LeaderboardTab> createState() => _LeaderboardTabState();
}

class _LeaderboardTabState extends State<_LeaderboardTab> {
  CrmPerformanceApi get _api => widget.api ?? context.read<CrmPerformanceApi>();

  Leaderboard? _data;
  String? _month;
  bool _loading = true;
  String? _error;
  LeaderSort _sort = LeaderSort.rank;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool keepPainted = false}) async {
    if (!keepPainted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final d = await _api.leaderboard(month: _month);
      if (!mounted) return;
      setState(() {
        _data = d;
        _month = d.month;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the leaderboard. Please try again.';
      });
    }
  }

  void _go(int by) {
    final m = _month;
    if (m == null) return;
    setState(() => _month = _shiftMonth(m, by));
    _load(keepPainted: _data != null);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the leaderboard',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    final rows = sortLeaderRows(d.agents, _sort);
    final colors = context.colors;
    return RefreshIndicator(
      onRefresh: () => _load(keepPainted: true),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          Row(
            children: [
              IconButton(
                key: const ValueKey('leaderboard-prev-month'),
                tooltip: 'Previous month',
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: () => _go(-1),
              ),
              Expanded(
                child: Text(
                  _monthLabel(d.month),
                  key: const ValueKey('leaderboard-month'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('leaderboard-next-month'),
                tooltip: 'Next month',
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: () => _go(1),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (rows.isEmpty)
            const EmptyState(
              icon: Icons.leaderboard_outlined,
              title: 'No CRM users yet',
              message:
                  'People appear here once they are marked as CRM users or hold leads.',
            )
          else ...[
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  'Order by',
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
                for (final s in LeaderSort.values)
                  ChoiceChip(
                    key: ValueKey('leaderboard-sort-${s.name}'),
                    label: Text(_sortLabels[s]!),
                    selected: _sort == s,
                    onSelected: (_) => setState(() => _sort = s),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            AttendanceCard(
              title: 'CRM users',
              trailing: AppChip(label: '${rows.length}', dense: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < rows.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.softBorder,
                      ),
                    _row(rows[i]),
                  ],
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Rank is by the month’s counted bills, then connected calls. '
              '“Not connected” is the lead book as it stands now.',
              style: TextStyle(color: colors.textTertiary, fontSize: 12),
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _row(LeaderRow r) {
    final colors = context.colors;
    final top = r.rank != null && r.rank! <= 3 && r.bills > 0;
    return InkWell(
      key: ValueKey('leaderboard-row-${r.agentId}'),
      onTap: () => context.go('/app/crm-performance/user/${r.agentId}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 30,
              height: 30,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: (top ? AppColors.warning : AppColors.primary).withValues(
                  alpha: colors.isDark ? 0.28 : 0.14,
                ),
              ),
              child: Text(
                '${r.rank ?? '–'}',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _who(r.name, r.empCode),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${perfCount(r.calls, 'call')} · ${r.connectedCalls} connected · '
                    '${formatDurationHms(r.talkSeconds)} talk · '
                    '${perfCount(r.followupsDone, 'follow-up')} done',
                    style: TextStyle(color: colors.textTertiary, fontSize: 12),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    r.openLeads == 0
                        ? 'No open leads'
                        : r.unconnected == 0
                        ? '${perfCount(r.openLeads, 'open lead')} · all connected'
                        : '${perfCount(r.openLeads, 'open lead')} · ${r.unconnected} not connected '
                              '(${r.neverCalled} never called, ${r.notConnected} not picked)',
                    style: TextStyle(
                      color: r.unconnected == 0
                          ? colors.textTertiary
                          : AppColors.error,
                      fontSize: 12,
                      fontWeight: r.unconnected == 0
                          ? FontWeight.w400
                          : FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${r.bills} ${r.bills == 1 ? 'bill' : 'bills'}',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  '₹${inr(r.incentiveAmount)}',
                  style: TextStyle(color: colors.textTertiary, fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ── Daily report ──────────────────────────────────────────────────────
class _DailyTab extends StatefulWidget {
  const _DailyTab({this.api});

  final CrmPerformanceApi? api;

  @override
  State<_DailyTab> createState() => _DailyTabState();
}

class _DailyTabState extends State<_DailyTab> {
  CrmPerformanceApi get _api => widget.api ?? context.read<CrmPerformanceApi>();

  DailyReport? _data;
  String? _date;
  bool _loading = true;
  String? _error;
  bool _exporting = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool keepPainted = false}) async {
    if (!keepPainted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final d = await _api.daily(date: _date);
      if (!mounted) return;
      setState(() {
        _data = d;
        _date = d.date;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the daily report. Please try again.';
      });
    }
  }

  void _go(int by) {
    final d = _data;
    if (d == null) return;
    final next = shiftPerfDay(d.date, by);
    if (next.compareTo(d.today) > 0) return;
    setState(() => _date = next);
    _load(keepPainted: true);
  }

  Future<void> _export() async {
    final d = _data;
    if (d == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _api.dailyCsv(date: d.date);
      await saveBytes(
        name: 'crm-daily-report-${d.date}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Daily report downloaded.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download the daily report.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the daily report',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    final colors = context.colors;
    var newLeads = 0,
        newCalled = 0,
        calls = 0,
        connected = 0,
        never = 0,
        notPicked = 0;
    for (final r in d.agents) {
      newLeads += r.newLeads;
      newCalled += r.newLeadsCalled;
      calls += r.calls;
      connected += r.connectedCalls;
      never += r.neverCalled;
      notPicked += r.notConnected;
    }
    return RefreshIndicator(
      onRefresh: () => _load(keepPainted: true),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          Row(
            children: [
              IconButton(
                key: const ValueKey('daily-prev-day'),
                tooltip: 'Previous day',
                icon: const Icon(Icons.chevron_left_rounded),
                onPressed: () => _go(-1),
              ),
              Expanded(
                child: Text(
                  perfDayLabel(d.date, today: d.today),
                  key: const ValueKey('daily-date'),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('daily-next-day'),
                tooltip: 'Next day',
                icon: const Icon(Icons.chevron_right_rounded),
                onPressed: d.date == d.today ? null : () => _go(1),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerRight,
            child: AppButton(
              key: const ValueKey('daily-export'),
              label: _exporting ? 'Preparing...' : 'Download CSV',
              icon: Icons.download_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              loading: _exporting,
              onPressed: _exporting ? null : _export,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          StatGrid(
            spacing: AppSpacing.md,
            children: [
              AttendanceStatCard(
                label: 'New leads (called)',
                value: '$newLeads ($newCalled)',
                color: AppColors.primary,
                icon: Icons.person_add_alt_1_outlined,
              ),
              AttendanceStatCard(
                label: 'Calls (connected)',
                value: '$calls ($connected)',
                color: AppColors.success,
                icon: Icons.call_rounded,
              ),
              AttendanceStatCard(
                label: 'Never called now',
                value: '$never',
                color: AppColors.error,
                icon: Icons.phone_disabled_rounded,
              ),
              AttendanceStatCard(
                label: 'Called, not picked now',
                value: '$notPicked',
                color: AppColors.warning,
                icon: Icons.phone_missed_rounded,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (d.agents.isEmpty)
            const EmptyState(
              icon: Icons.groups_2_outlined,
              title: 'No CRM users yet',
              message:
                  'People appear here once they are marked as CRM users or hold leads.',
            )
          else
            AttendanceCard(
              title: 'By CRM user',
              trailing: AppChip(label: '${d.agents.length}', dense: true),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < d.agents.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.softBorder,
                      ),
                    _row(d, d.agents[i]),
                  ],
                ],
              ),
            ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'The biggest uncalled pile is listed first. “Never called” and “not picked” are the '
            'lead book as it stands now, whatever day is shown.',
            style: TextStyle(color: colors.textTertiary, fontSize: 12),
          ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _row(DailyReport d, DailyRow r) {
    final colors = context.colors;
    final small = TextStyle(color: colors.textTertiary, fontSize: 12);
    return InkWell(
      key: ValueKey('daily-row-${r.agentId}'),
      onTap: () =>
          context.go('/app/crm-performance/user/${r.agentId}?date=${d.date}'),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.lg,
          vertical: AppSpacing.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _who(r.name, r.empCode),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              r.newLeads == 0
                  ? 'No new leads'
                  : 'New leads ${r.newLeads} · called ${r.newLeadsCalled} · '
                        'connected ${r.newLeadsConnected}',
              style: small,
            ),
            Text(
              '${perfCount(r.calls, 'call')} · ${r.connectedCalls} connected · '
              '${formatDurationHms(r.talkSeconds)} talk · '
              '${perfCount(r.firstCallLeads, 'first call')} · '
              '${perfCount(r.followupCalls, 'follow-up call')}',
              style: small,
            ),
            Text(
              'Follow-ups due ${r.followupsDue} · done ${r.followupsDueDone} · '
              'overdue now ${r.followupsOverdue}',
              style: small,
            ),
            Text(
              r.openLeads == 0
                  ? 'No open leads'
                  : r.unconnected == 0
                  ? '${perfCount(r.openLeads, 'open lead')} · all connected'
                  : '${perfCount(r.openLeads, 'open lead')} · never called ${r.neverCalled} · '
                        'not picked ${r.notConnected}',
              style: TextStyle(
                color: r.unconnected == 0
                    ? colors.textTertiary
                    : AppColors.error,
                fontSize: 12,
                fontWeight: r.unconnected == 0
                    ? FontWeight.w400
                    : FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
