import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/save_bytes.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/incentive_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/incentive_rules_sheet.dart';
import '../../widgets/page_header.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

// ============================================================================
// Incentives (20-Dec-2026, owner request) — owner / admin.
//
// One month at a time: what each CRM user earns on the bills they converted, worked out by the
// server from the Conversion Details staff entered. A "bill" is a CUSTOMER (showroom code +
// Customer ID): counted once for all time, split bills added together, a big purchase counted
// as 2 or 3 bills. The page shows the result per person AND every entry of the month with why it
// counted or was left out — so the owner can check the sum instead of trusting it.
//
// Also here: the rules (owner / admin edit), and the Conversion report CSV (the old site's export).
// From the rules' start month (23-Dec-2026) bills arrive from the showroom billing by themselves;
// "Showroom bills" opens the list of them.
// ============================================================================

const Key incentivesHeaderKey = ValueKey<String>('incentives-header');
const Key incentivesBodyKey = ValueKey<String>('incentives-body');

const _monthNames = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

/// `2026-01` → `January 2026`.
@visibleForTesting
String incentiveMonthLabel(String month) {
  final y = int.tryParse(month.substring(0, 4));
  final m = int.tryParse(month.substring(5, 7));
  if (y == null || m == null || m < 1 || m > 12) return month;
  return '${_monthNames[m - 1]} $y';
}

/// The month [by] months away from [month] (`YYYY-MM`).
@visibleForTesting
String shiftIncentiveMonth(String month, int by) {
  final y = int.parse(month.substring(0, 4));
  final m = int.parse(month.substring(5, 7));
  final d = DateTime(y, m + by);
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
}

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

String _rupees(double v) => '₹${inr(v)}';

class IncentivesPage extends StatefulWidget {
  const IncentivesPage({super.key, this.api});

  /// Test seam: an injected [IncentiveApi] (else resolved from the provider tree).
  final IncentiveApi? api;

  @override
  State<IncentivesPage> createState() => _IncentivesPageState();
}

class _IncentivesPageState extends State<IncentivesPage> {
  IncentiveApi get _api => widget.api ?? context.read<IncentiveApi>();

  IncentiveMonth? _data;
  String? _month; // null = the server's current month
  bool _loading = true;
  String? _error;
  bool _exporting = false;

  /// Show only one person's entries (tap their card); null = everyone.
  String? _onlyAgentId;
  bool _filterOn = false;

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
      final d = await _api.getMonth(month: _month);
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
        _error = 'Could not load the incentives. Please try again.';
      });
    }
  }

  void _go(int by) {
    final m = _month;
    if (m == null) return;
    setState(() {
      _month = shiftIncentiveMonth(m, by);
      _filterOn = false;
      _onlyAgentId = null;
    });
    _load(keepPainted: _data != null);
  }

  Future<void> _editRules() async {
    final d = _data;
    if (d == null) return;
    final saved = await showIncentiveRulesSheet(context, rules: d.rules);
    if (saved != null && mounted) _load(keepPainted: true);
  }

  /// The Conversion report CSV — pick the dates the conversions were entered between.
  Future<void> _exportConversions() async {
    if (_exporting) return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final m = _month;
    final first = m == null
        ? DateTime(today.year, today.month)
        : DateTime(int.parse(m.substring(0, 4)), int.parse(m.substring(5, 7)));
    final last = DateTime(first.year, first.month + 1, 0);
    final range = await showBrandDateRange(
      context,
      title: 'Conversion report — entered between',
      initial: DateTimeRange(
        start: first.isAfter(today) ? today : first,
        end: last.isAfter(today) ? today : last,
      ),
      firstDate: DateTime(today.year - 5),
      lastDate: today,
    );
    if (range == null || !mounted) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _api.exportConversionsCsv(
        from: _ymd(range.start),
        to: _ymd(range.end),
      );
      await saveBytes(
        name: 'conversion-report-${_ymd(today)}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Conversion report downloaded.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download the conversion report.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'incentives',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(
            child: Padding(
              key: incentivesBodyKey,
              padding: context.workforceBodyPadding,
              child: _body(),
            ),
          ),
        ],
      ),
    );
  }

  /// Personal view ("My incentive"): what the server said, or — before its first answer, and
  /// when the month could not be loaded — what the signed-in role implies.
  bool get _mine {
    final d = _data;
    if (d != null) return d.mine;
    final role = context.read<AppState>().currentUser?.role ?? '';
    return role != 'super_admin' && role != 'admin';
  }

  Widget _header() {
    final colors = context.colors;
    final title = AppPageVisualTitle(
      child: Text(
        _mine ? 'My incentive' : 'Incentives',
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final d = _data;
    final actions = <Widget>[
      if (d != null && d.canEditRules)
        AppButton(
          key: const ValueKey('incentives-edit-rules'),
          label: 'Rules',
          icon: Icons.tune_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: _editRules,
        ),
      // The showroom bills behind the incentive, each with why it was or was not credited.
      if (d != null && d.canEditRules)
        AppButton(
          key: const ValueKey('incentives-open-erp-bills'),
          label: 'Showroom bills',
          icon: Icons.receipt_long_outlined,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: () => context.go('/app/erp-bills'),
        ),
      // The Conversion report is the whole workspace's — not offered on a personal view.
      if (!_mine)
        AppButton(
          key: const ValueKey('incentives-export-conversions'),
          label: _exporting ? 'Preparing...' : 'Conversion CSV',
          icon: Icons.download_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          loading: _exporting,
          onPressed: _exporting ? null : _exportConversions,
        ),
    ];
    return Padding(
      key: incentivesHeaderKey,
      padding: context.workforceHeaderPadding,
      child: context.isCompact
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: actions,
                ),
              ],
            )
          : PageHeaderRow(
              title: title,
              actions: actions,
              showPageVisual: false,
            ),
    );
  }

  Widget _body() {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the incentives',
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
          _monthBar(d),
          const SizedBox(height: AppSpacing.lg),
          if (!d.available)
            const EmptyState(
              icon: Icons.hourglass_empty_rounded,
              title: 'Incentives are not switched on yet',
              message:
                  'Conversion details are not set up for this workspace yet.',
            )
          else if (d.totalEntries == 0) ...[
            const SizedBox(height: 32),
            EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'No purchase bills in ${incentiveMonthLabel(d.month)}',
              message: d.mine
                  ? 'Your bills appear here once you save the conversion details of a Won lead.'
                  : 'Bills appear here once a Won lead\'s conversion details are saved.',
            ),
            const SizedBox(height: AppSpacing.xl),
            _rulesCard(d.rules),
          ] else ...[
            _kpis(d),
            const SizedBox(height: AppSpacing.lg),
            _agentsCard(d),
            const SizedBox(height: AppSpacing.lg),
            _entriesCard(d),
            const SizedBox(height: AppSpacing.lg),
            _rulesCard(d.rules),
          ],
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _monthBar(IncentiveMonth d) {
    final colors = context.colors;
    return Row(
      children: [
        IconButton(
          key: const ValueKey('incentives-prev-month'),
          tooltip: 'Previous month',
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: () => _go(-1),
        ),
        Expanded(
          child: Text(
            incentiveMonthLabel(d.month),
            key: const ValueKey('incentives-month'),
            textAlign: TextAlign.center,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('incentives-next-month'),
          tooltip: 'Next month',
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed: () => _go(1),
        ),
      ],
    );
  }

  Widget _kpis(IncentiveMonth d) => StatGrid(
    spacing: AppSpacing.md,
    children: [
      AttendanceStatCard(
        label: 'Incentive',
        value: _rupees(d.totalAmount),
        color: AppColors.success,
        icon: Icons.payments_outlined,
      ),
      AttendanceStatCard(
        label: 'Bills counted',
        value: '${d.totalBills}',
        color: AppColors.primary,
        icon: Icons.receipt_long_outlined,
      ),
      AttendanceStatCard(
        label: 'Entries',
        value: '${d.totalEntries}',
        color: AppColors.accentViolet,
        icon: Icons.list_alt_rounded,
      ),
      AttendanceStatCard(
        label: 'Left out',
        value: '${d.totalRemoved}',
        color: AppColors.warning,
        icon: Icons.content_copy_rounded,
      ),
    ],
  );

  Widget _agentsCard(IncentiveMonth d) {
    final colors = context.colors;
    return AttendanceCard(
      title: d.mine ? 'This month' : 'By CRM user',
      trailing: d.mine
          ? null
          : AppChip(label: '${d.agents.length}', dense: true),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < d.agents.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: colors.softBorder),
            _agentRow(d.agents[i], tappable: !d.mine),
          ],
        ],
      ),
    );
  }

  Widget _agentRow(IncentiveAgent a, {bool tappable = true}) {
    final colors = context.colors;
    final selected = _filterOn && _onlyAgentId == a.agentId;
    final parts = <String>[
      '${a.bills} ${a.bills == 1 ? 'bill' : 'bills'} × ${_rupees(a.rate)}',
      '${a.customers} ${a.customers == 1 ? 'customer' : 'customers'}',
      if (a.bigBills > 0) '${a.bigBills} big',
      if (a.removed > 0) '${a.removed} left out',
    ];
    return Material(
      color: selected
          ? AppColors.primary.withValues(alpha: colors.isDark ? 0.18 : 0.07)
          : Colors.transparent,
      child: InkWell(
        key: ValueKey('incentive-agent-${a.agentId ?? 'none'}'),
        onTap: !tappable
            ? null
            : () => setState(() {
                if (selected) {
                  _filterOn = false;
                  _onlyAgentId = null;
                } else {
                  _filterOn = true;
                  _onlyAgentId = a.agentId;
                }
              }),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.empCode == null || a.empCode!.isEmpty
                          ? a.name
                          : '${a.name} · ${a.empCode}',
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
                      parts.join(' · '),
                      style: TextStyle(
                        color: colors.textTertiary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Text(
                _rupees(a.amount),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _entriesCard(IncentiveMonth d) {
    final colors = context.colors;
    final list = _filterOn
        ? d.entries.where((e) => e.agentId == _onlyAgentId).toList()
        : d.entries;
    String who = 'everyone';
    if (_filterOn) {
      for (final a in d.agents) {
        if (a.agentId == _onlyAgentId) who = a.name;
      }
    }
    return AttendanceCard(
      title: d.mine ? 'My purchase entries' : 'Purchase entries — $who',
      trailing: AppChip(label: '${list.length}', dense: true),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!d.mine)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.sm,
              ),
              child: Text(
                _filterOn
                    ? 'Tap the person again to see everyone.'
                    : 'Tap a person above to see only their entries.',
                style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
              ),
            ),
          for (var i = 0; i < list.length; i++) ...[
            Divider(height: 1, thickness: 1, color: colors.softBorder),
            _entryRow(list[i]),
          ],
        ],
      ),
    );
  }

  Widget _entryRow(IncentiveEntry e) {
    final colors = context.colors;
    final (String label, AppChipVariant variant) = switch (e.status) {
      'counted' when e.countedBills > 1 => (
        'Counted × ${e.countedBills}',
        AppChipVariant.success,
      ),
      'counted' => ('Counted', AppChipVariant.success),
      'split' => ('Split bill', AppChipVariant.info),
      'later_month' => ('Later month', AppChipVariant.neutral),
      _ => ('Duplicate', AppChipVariant.warning),
    };
    final why = switch (e.status) {
      'counted' when e.countedBills > 1 =>
        'Total ${_rupees(e.countedValue ?? e.purchaseAmount)} → counts as ${e.countedBills} bills',
      'counted' => null,
      'split' =>
        'Added to the bill of ${formatDate(e.countedBillDate)}'
            '${e.countedAgentName == null ? '' : ' (${e.countedAgentName})'}',
      'later_month' =>
        'Only the month of the first purchase counts — this customer first bought on '
            '${formatDate(e.countedBillDate)}'
            '${e.countedAgentName == null ? '' : ' (${e.countedAgentName})'}',
      _ =>
        'Customer already counted on ${formatDate(e.countedBillDate)}'
            '${e.countedAgentName == null ? '' : ' (${e.countedAgentName})'}',
    };
    return Padding(
      key: ValueKey('incentive-entry-${e.id}'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  e.uniqueId,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              AppChip(label: label, variant: variant, dense: true),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (e.leadName.isNotEmpty) e.leadName,
              formatDate(e.billDate),
              _rupees(e.purchaseAmount),
              if (e.agentName != null) e.agentName!,
              if (e.fromErp) 'from billing',
            ].join(' · '),
            style: TextStyle(color: colors.textSecondary, fontSize: 12),
          ),
          if (why != null) ...[
            const SizedBox(height: 2),
            Text(
              why,
              style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
            ),
          ],
        ],
      ),
    );
  }

  Widget _rulesCard(IncentiveRules r) {
    final colors = context.colors;
    final from = r.monthRuleFrom;
    final lines = <String>[
      'A bill is a customer (showroom code + Customer ID). Each customer counts once, for all time.',
      if (from == null)
        'Bills of the same customer within ${r.splitWindowDays} days are split bills: their amounts are added together.'
      else ...[
        'From ${incentiveMonthLabel(from)}: every bill of a customer in the month of their FIRST purchase is added together; purchases in later months do not count.',
        'From ${incentiveMonthLabel(from)} bills come from the showroom billing by themselves'
            '${r.callRuleEnabled ? ', for a new customer the CRM person spoke to before the bill${r.callRuleMaxDays > 0 ? ' (within ${r.callRuleMaxDays} days)' : ''}' : ''}'
            '${r.minBillAmount > 0 ? ', of ${_rupees(r.minBillAmount)} or more' : ''}.',
        'Before ${incentiveMonthLabel(from)}: bills within ${r.splitWindowDays} days are split bills, added together.',
      ],
      for (final t in r.bigBillTiers)
        '${_rupees(t.amount)} or more counts as ${t.bills} bills.',
      [
        for (var i = 0; i < r.slabs.length; i++)
          '${r.slabRange(i)} bills ${_rupees(r.slabs[i].rate)}',
      ].join(' · '),
      'Kitty earns no incentive.',
    ];
    return AttendanceCard(
      title: 'How it is worked out',
      trailing: r.isDefault
          ? null
          : const AppChip(label: 'Edited', dense: true),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          key: const ValueKey('incentives-rules-summary'),
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final l in lines)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '• $l',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
