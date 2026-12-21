import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/inr_format.dart';
import '../core/theme.dart';
import '../services/crm_performance_api.dart';
import 'app_button.dart';
import 'attendance_ui.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';
import 'stat_grid.dart';

// ============================================================================
// One CRM user's dashboard (21-Dec-2026, owner request).
//
// The owner's pain point is the data nobody connected, so that is what leads: how many open leads
// this person holds, how many of them were never called or never picked up, and for how long they
// have been waiting — with a way straight to those leads. Below it: the leads that arrived today
// and yesterday (and how many were called), the day's phone work split into first calls and
// follow-up calls, follow-up tasks, the month so far, and the last 7 days.
//
// Used as the body of "My performance", of the per-person page, and of the employee's CRM tab.
// ============================================================================

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// The day [by] days away from [ymd] (`YYYY-MM-DD`).
String shiftPerfDay(String ymd, int by) {
  final d = DateTime.parse(ymd);
  return _ymd(DateTime(d.year, d.month, d.day + by));
}

/// `2026-12-21` → `21-Dec-2026`; the workspace's today reads `Today · 21-Dec-2026`.
String perfDayLabel(String ymd, {String? today}) {
  final label = formatDate(DateTime.parse(ymd));
  return ymd == today ? 'Today · $label' : label;
}

/// `1 call`, `2 calls` — a count with its noun.
String perfCount(int n, String noun) => '$n ${n == 1 ? noun : '${noun}s'}';

/// Where the leads behind an "unconnected" number are listed (the Lead Inbox, filtered).
String perfLeadsLink(String callState, String agentId) =>
    '/app?call_state=$callState&assigned_to=$agentId';

class CrmPerformanceView extends StatefulWidget {
  const CrmPerformanceView({
    super.key,
    required this.userId,
    this.api,
    this.initialDate,
    this.showPerson = true,
  });

  /// A user id, or `me` for the signed-in person.
  final String userId;

  /// Test seam: an injected [CrmPerformanceApi] (else resolved from the provider tree).
  final CrmPerformanceApi? api;
  final String? initialDate;

  /// Show the person's name line (off where the page around it already names them).
  final bool showPerson;

  @override
  State<CrmPerformanceView> createState() => _CrmPerformanceViewState();
}

class _CrmPerformanceViewState extends State<CrmPerformanceView> {
  CrmPerformanceApi get _api => widget.api ?? context.read<CrmPerformanceApi>();

  CrmDashboard? _data;
  String? _date;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _date = widget.initialDate;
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
      final d = await _api.dashboard(widget.userId, date: _date);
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
        _error = 'Could not load this dashboard. Please try again.';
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

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the dashboard',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    return RefreshIndicator(
      onRefresh: () => _load(keepPainted: true),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          if (widget.showPerson) ...[
            _person(d),
            const SizedBox(height: AppSpacing.md),
          ],
          _bookKpis(d),
          const SizedBox(height: AppSpacing.lg),
          _waitingCard(d),
          const SizedBox(height: AppSpacing.lg),
          _newLeadsCard(d),
          const SizedBox(height: AppSpacing.lg),
          _dayBar(d),
          const SizedBox(height: AppSpacing.sm),
          _dayCallsCard(d),
          const SizedBox(height: AppSpacing.lg),
          _followUpsCard(d),
          const SizedBox(height: AppSpacing.lg),
          _monthCard(d),
          const SizedBox(height: AppSpacing.lg),
          _stagesCard(d),
          const SizedBox(height: AppSpacing.lg),
          _seriesCard(d),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _person(CrmDashboard d) {
    final colors = context.colors;
    final sub = [
      if ((d.empCode ?? '').isNotEmpty) d.empCode!,
      if (d.branchName.isNotEmpty) d.branchName,
    ].join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          d.name,
          key: const ValueKey('perf-person'),
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (sub.isNotEmpty)
          Text(sub, style: TextStyle(color: colors.textTertiary, fontSize: 12)),
      ],
    );
  }

  Widget _bookKpis(CrmDashboard d) => StatGrid(
    spacing: AppSpacing.md,
    children: [
      AttendanceStatCard(
        label: 'Open leads',
        value: '${d.book('open_leads')}',
        color: AppColors.primary,
        icon: Icons.groups_2_outlined,
      ),
      AttendanceStatCard(
        label: 'Connected',
        value: '${d.book('connected_leads')}',
        color: AppColors.success,
        icon: Icons.call_rounded,
      ),
      AttendanceStatCard(
        label: 'Never called',
        value: '${d.book('never_called')}',
        color: AppColors.error,
        icon: Icons.phone_disabled_rounded,
      ),
      AttendanceStatCard(
        label: 'Called, not picked',
        value: '${d.book('not_connected')}',
        color: AppColors.warning,
        icon: Icons.phone_missed_rounded,
      ),
    ],
  );

  /// The unconnected pile: how long it has been waiting, and the way to those leads.
  Widget _waitingCard(CrmDashboard d) {
    final never = d.book('never_called');
    final notPicked = d.book('not_connected');
    final total = never + notPicked;
    return AttendanceCard(
      title: 'Leads not connected yet',
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (total == 0)
            _note('Every open lead has been spoken to at least once.')
          else ...[
            _line('Arrived today', '${d.book('wait_today')}'),
            _line('Waiting 1–3 days', '${d.book('wait_1_3')}'),
            _line('Waiting 4–7 days', '${d.book('wait_4_7')}'),
            _line(
              'Waiting more than 7 days',
              '${d.book('wait_8_plus')}',
              color: d.book('wait_8_plus') > 0 ? AppColors.error : null,
            ),
            _note(
              'Oldest has waited ${d.book('oldest_wait_days')} '
              '${d.book('oldest_wait_days') == 1 ? 'day' : 'days'} since it arrived.',
            ),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [
                if (never > 0)
                  AppButton(
                    key: const ValueKey('perf-never-called-link'),
                    label: 'See $never never called',
                    icon: Icons.phone_disabled_rounded,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: () =>
                        context.go(perfLeadsLink('never_called', d.agentId)),
                  ),
                if (notPicked > 0)
                  AppButton(
                    key: const ValueKey('perf-not-connected-link'),
                    label: 'See $notPicked not picked',
                    icon: Icons.phone_missed_rounded,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: () =>
                        context.go(perfLeadsLink('not_connected', d.agentId)),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _newLeadsCard(CrmDashboard d) {
    String row(String a) {
      final got = d.book('new_$a');
      if (got == 0) return 'none';
      final called = d.book('new_${a}_called');
      final connected = d.book('new_${a}_connected');
      return '$got arrived · $called called · $connected connected · ${got - called} not called';
    }

    final isToday = d.date == d.today;
    return AttendanceCard(
      title: 'New leads',
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _line(
            isToday ? 'Today' : formatDate(DateTime.parse(d.date)),
            row('today'),
          ),
          _line(isToday ? 'Yesterday' : 'The day before', row('yesterday')),
        ],
      ),
    );
  }

  Widget _dayBar(CrmDashboard d) {
    final colors = context.colors;
    final atToday = d.date == d.today;
    return Row(
      children: [
        IconButton(
          key: const ValueKey('perf-prev-day'),
          tooltip: 'Previous day',
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: () => _go(-1),
        ),
        Expanded(
          child: Text(
            perfDayLabel(d.date, today: d.today),
            key: const ValueKey('perf-date'),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('perf-next-day'),
          tooltip: 'Next day',
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed: atToday ? null : () => _go(1),
        ),
      ],
    );
  }

  Widget _dayCallsCard(CrmDashboard d) => AttendanceCard(
    title: 'Calls that day',
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.lg,
      0,
      AppSpacing.lg,
      AppSpacing.lg,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _line('Calls', '${d.day('calls')} (${d.day('outgoing')} outgoing)'),
        _line('Connected calls', '${d.day('connected_calls')}'),
        _line('Talk time', formatDurationHms(d.day('talk_seconds'))),
        _line('Leads called', '${d.day('leads_called')}'),
        _line('First calls (new leads)', '${d.day('first_call_leads')}'),
        _line('Follow-up calls', '${d.day('followup_calls')}'),
        if (d.day('unmatched_calls') > 0)
          _line(
            'Calls to numbers that are not leads',
            '${d.day('unmatched_calls')}',
          ),
        _note(
          'A follow-up call is a call to a lead that was already called on an earlier day.',
        ),
      ],
    ),
  );

  Widget _followUpsCard(CrmDashboard d) => AttendanceCard(
    title: 'Follow-ups',
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.lg,
      0,
      AppSpacing.lg,
      AppSpacing.lg,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _line(
          'Due that day',
          '${d.day('followups_due')} (${d.day('followups_due_done')} done)',
        ),
        _line('Set that day', '${d.day('followups_set')}'),
        _line(
          'Overdue now',
          '${d.day('followups_overdue')}',
          color: d.day('followups_overdue') > 0 ? AppColors.error : null,
        ),
        _line(
          'Open leads with no follow-up set',
          '${d.book('no_follow_up')}',
          color: d.book('no_follow_up') > 0 ? AppColors.warning : null,
        ),
      ],
    ),
  );

  Widget _monthCard(CrmDashboard d) => AttendanceCard(
    title: 'This month so far',
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.lg,
      0,
      AppSpacing.lg,
      AppSpacing.lg,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _line('Bills counted', '${d.month('bills')}'),
        _line('Incentive', '₹${inr(d.monthIncentive)}'),
        _line('Calls', '${d.month('calls')}'),
        _line('Connected calls', '${d.month('connected_calls')}'),
        _line('Talk time', formatDurationHms(d.month('talk_seconds'))),
        _line('Leads connected', '${d.month('leads_connected')}'),
        _line('Follow-ups done', '${d.month('followups_done')}'),
      ],
    ),
  );

  Widget _stagesCard(CrmDashboard d) => AttendanceCard(
    title: 'All leads by stage',
    padding: const EdgeInsets.fromLTRB(
      AppSpacing.lg,
      0,
      AppSpacing.lg,
      AppSpacing.lg,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _line('Lead', '${d.book('stage_lead')}'),
        _line('Opportunity', '${d.book('stage_opportunity')}'),
        _line('Customer', '${d.book('stage_customer')}'),
        _line('Won', '${d.book('stage_won')}'),
        _line('Lost', '${d.book('stage_lost')}'),
        _line('Total', '${d.book('leads_total')}'),
        _note(
          'A lead moves to Opportunity on its first call, message or task — it means the lead was touched.',
        ),
      ],
    ),
  );

  Widget _seriesCard(CrmDashboard d) {
    final colors = context.colors;
    var most = 1;
    for (final s in d.series) {
      if (s.calls > most) most = s.calls;
    }
    return AttendanceCard(
      title: 'Last 7 days',
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        0,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final s in d.series)
            Padding(
              key: ValueKey('perf-day-${s.day}'),
              padding: const EdgeInsets.symmetric(vertical: 5),
              child: Row(
                children: [
                  SizedBox(
                    width: 88,
                    child: Text(
                      formatDate(DateTime.parse(s.day)),
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: s.calls / most,
                        minHeight: 8,
                        backgroundColor: colors.softBorder,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  SizedBox(
                    width: 150,
                    child: Text(
                      '${perfCount(s.calls, 'call')} · ${s.connectedCalls} connected',
                      textAlign: TextAlign.right,
                      style: TextStyle(color: colors.textPrimary, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _line(String label, String value, {Color? color}) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(color: colors.textSecondary, fontSize: 13.5),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: color ?? colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _note(String text) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      text,
      style: TextStyle(color: context.colors.textTertiary, fontSize: 12),
    ),
  );
}
