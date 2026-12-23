import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/customer.dart';
import '../../services/customer_api.dart';
import '../../services/erp_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

// ============================================================================
// Showroom bills (23-Dec-2026, owner request) — owner / admin.
//
// Every bill the showroom billing made in the chosen dates, and what became of it: on a CRM
// person's account, or not — with the reason (no call before the bill, an old customer, a later
// month, no lead on that number, not a sale…). So the owner can check the automatic work instead
// of trusting it, and correct it: put a bill on a lead, take one off, or hand a hand-decided bill
// back to the rules. Every hand decision needs a reason and is kept in the audit log.
// ============================================================================

const Key erpBillsHeaderKey = ValueKey<String>('erp-bills-header');
const Key erpBillsBodyKey = ValueKey<String>('erp-bills-body');

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime _parseDay(String s) => DateTime(
  int.parse(s.substring(0, 4)),
  int.parse(s.substring(5, 7)),
  int.parse(s.substring(8, 10)),
);

String _rupees(double v) => '₹${inr(v)}';

/// The chip colour of a bill's state.
@visibleForTesting
AppChipVariant erpBillChipVariant(String status) => switch (status) {
  'credited' => AppChipVariant.success,
  'no_call' || 'old_customer' || 'later_month' => AppChipVariant.warning,
  'removed' => AppChipVariant.danger,
  _ => AppChipVariant.neutral,
};

class ErpBillsPage extends StatefulWidget {
  const ErpBillsPage({super.key, this.api});

  /// Test seam: an injected [ErpApi] (else resolved from the provider tree).
  final ErpApi? api;

  @override
  State<ErpBillsPage> createState() => _ErpBillsPageState();
}

class _ErpBillsPageState extends State<ErpBillsPage> {
  ErpApi get _api => widget.api ?? context.read<ErpApi>();

  ErpBillList? _data;
  ErpStatus? _status;
  final List<ErpBill> _bills = [];
  String _filter = 'all';
  String? _from;
  String? _to;
  final _search = TextEditingController();
  Timer? _debounce;
  bool _loading = true;
  bool _loadingMore = false;
  bool _syncing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
    _loadStatus();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    try {
      final s = await _api.status();
      if (mounted) setState(() => _status = s);
    } catch (_) {
      /* the list itself says whether the link is on */
    }
  }

  Future<void> _load({bool keepPainted = false}) async {
    if (!keepPainted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final d = await _api.bills(
        status: _filter,
        from: _from,
        to: _to,
        q: _search.text,
      );
      if (!mounted) return;
      setState(() {
        _data = d;
        _from = d.from;
        _to = d.to;
        _bills
          ..clear()
          ..addAll(d.bills);
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the showroom bills. Please try again.';
      });
    }
  }

  Future<void> _more() async {
    final d = _data;
    if (d == null || !d.hasMore || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final next = await _api.bills(
        status: _filter,
        from: _from,
        to: _to,
        q: _search.text,
        page: d.page + 1,
      );
      if (!mounted) return;
      setState(() {
        _data = next;
        _bills.addAll(next.bills);
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      AppSnack.error(context, 'Could not load more bills.');
    }
  }

  void _setFilter(String key) {
    if (_filter == key) return;
    setState(() => _filter = key);
    _load(keepPainted: true);
  }

  void _searchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load(keepPainted: true);
    });
  }

  Future<void> _pickDates() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final range = await showBrandDateRange(
      context,
      title: 'Bills dated between',
      initial: _from != null && _to != null
          ? DateTimeRange(start: _parseDay(_from!), end: _parseDay(_to!))
          : null,
      firstDate: DateTime(today.year - 5),
      lastDate: today,
    );
    if (range == null || !mounted) return;
    setState(() {
      _from = _ymd(range.start);
      _to = _ymd(range.end);
    });
    _load(keepPainted: true);
  }

  Future<void> _syncNow() async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      await _api.syncNow();
      if (!mounted) return;
      AppSnack.success(context, 'Bills fetched from the showroom billing.');
      await _load(keepPainted: true);
      await _loadStatus();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? '${data['error'] ?? ''}' : '';
      AppSnack.error(context, switch (code) {
        'erp_not_connected' =>
          'The showroom billing is not connected on this server yet.',
        'sync_running' =>
          'A fetch is already running. Try again in a minute.',
        _ => 'Could not fetch from the showroom billing.',
      });
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not fetch from the showroom billing.');
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  Future<void> _open(ErpBill bill) async {
    final changed = await showAppSideSheet<bool>(
      context,
      child: _ErpBillSheet(bill: bill, api: _api),
    );
    if (changed == true && mounted) _load(keepPainted: true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final connected = _data?.connected ?? _status?.connected ?? false;
    final title = AppPageVisualTitle(
      child: Text(
        'Showroom bills',
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final actions = <Widget>[
      AppButton(
        key: const ValueKey('erp-bills-dates'),
        label: _from == null || _to == null
            ? 'Dates'
            : '${formatDate(_from)} – ${formatDate(_to)}',
        icon: Icons.date_range_outlined,
        variant: AppButtonVariant.secondary,
        keepLabelOnMobile: true,
        onPressed: _pickDates,
      ),
      if (connected)
        AppButton(
          key: const ValueKey('erp-bills-sync'),
          label: _syncing ? 'Fetching...' : 'Fetch now',
          icon: Icons.sync_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          loading: _syncing,
          onPressed: _syncing ? null : _syncNow,
        ),
    ];
    return AppShell(
      activeNav: 'erp-bills',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: erpBillsHeaderKey,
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
          ),
          Expanded(
            child: Padding(
              key: erpBillsBodyKey,
              padding: context.workforceBodyPadding,
              child: _body(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the showroom bills',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    final colors = context.colors;
    return RefreshIndicator(
      onRefresh: () => _load(keepPainted: true),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          _linkLine(d),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            key: const ValueKey('erp-bills-filters'),
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _filterChip('all', 'All', d.total),
              for (final s in kErpBillStatuses)
                if ((d.counts[s.key] ?? 0) > 0 || _filter == s.key)
                  _filterChip(s.key, s.label, d.counts[s.key] ?? 0),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AppSearchField(
            key: const ValueKey('erp-bills-search'),
            controller: _search,
            hintText: 'Bill number, customer or mobile',
            onChanged: _searchChanged,
          ),
          const SizedBox(height: AppSpacing.md),
          if (_filter != 'all') ...[
            Text(
              erpBillStatus(_filter).why,
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          if (_bills.isEmpty)
            EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'No bills here',
              message: d.total == 0
                  ? 'No showroom bill is dated in these days yet.'
                  : 'No bill matches this filter.',
              embedded: true,
            )
          else
            AttendanceCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (var i = 0; i < _bills.length; i++) ...[
                    if (i > 0)
                      Divider(
                        height: 1,
                        thickness: 1,
                        color: colors.softBorder,
                      ),
                    _row(_bills[i]),
                  ],
                ],
              ),
            ),
          if (d.hasMore) ...[
            const SizedBox(height: AppSpacing.md),
            Center(
              child: AppButton(
                key: const ValueKey('erp-bills-more'),
                label: _loadingMore ? 'Loading...' : 'Show more',
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                loading: _loadingMore,
                onPressed: _loadingMore ? null : _more,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _linkLine(ErpBillList d) {
    final colors = context.colors;
    final s = _status;
    final from = d.creditFrom;
    final lines = <String>[
      if (!d.connected)
        'The showroom billing is not connected on this server yet — no new bills arrive.'
      else if (s?.billsSyncedAt != null)
        'Last fetched ${formatDateTime(s!.billsSyncedAt)}. New bills arrive every few minutes.'
      else
        'Connected. The first fetch has not run yet.',
      if (from == null)
        'Bills are not put on anybody by themselves: no start month is set in Incentives › Rules.'
      else
        'Bills dated ${formatDate(from)} or later are put on the CRM person by themselves.',
      if (s?.lastError != null)
        'Last problem (${formatDateTime(s!.lastErrorAt)}): the fetch failed. It is retried by itself.',
    ];
    return Column(
      key: const ValueKey('erp-bills-link'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final l in lines)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(
              l,
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
          ),
      ],
    );
  }

  Widget _filterChip(String key, String label, int count) {
    final selected = _filter == key;
    return ChoiceChip(
      key: ValueKey('erp-bills-filter-$key'),
      label: Text('$label · $count'),
      selected: selected,
      onSelected: (_) => _setFilter(key),
    );
  }

  Widget _row(ErpBill b) {
    final colors = context.colors;
    final st = erpBillStatus(b.status);
    final who = b.credited
        ? [
            if (b.agentName != null) b.agentName!,
            if (b.leadName != null) 'lead ${b.leadName}',
          ].join(' · ')
        : st.why;
    return InkWell(
      key: ValueKey('erp-bill-${b.key}'),
      onTap: () => _open(b),
      child: Padding(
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
                    '${b.showroomCode} · ${b.invoiceNo}',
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
                AppChip(
                  label: st.label,
                  variant: erpBillChipVariant(b.status),
                  icon: b.locked ? Icons.lock_outline : null,
                  dense: true,
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              [
                formatDate(b.billDate),
                _rupees(b.netAmount),
                if (b.customerName.isNotEmpty) b.customerName,
                if ((b.customerMobile ?? '').isNotEmpty) b.customerMobile!,
              ].join(' · '),
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
            if (who.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                who,
                style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ── one bill: details + the three hand decisions ──────────────────────────────────────────────
class _ErpBillSheet extends StatefulWidget {
  const _ErpBillSheet({required this.bill, required this.api});

  final ErpBill bill;
  final ErpApi api;

  @override
  State<_ErpBillSheet> createState() => _ErpBillSheetState();
}

class _ErpBillSheetState extends State<_ErpBillSheet> {
  late ErpBill _bill = widget.bill;
  bool _changed = false;
  bool _working = false;

  // "Put on a lead".
  bool _crediting = false;
  final _leadSearch = TextEditingController();
  final _reason = TextEditingController();
  Timer? _debounce;
  List<Customer> _leads = const [];
  bool _searching = false;
  Customer? _lead;
  List<LeadAssignmentAgent> _agents = const [];
  String _agentId = ''; // '' = the lead's own CRM person

  @override
  void dispose() {
    _debounce?.cancel();
    _leadSearch.dispose();
    _reason.dispose();
    super.dispose();
  }

  void _close() => Navigator.of(context).pop(_changed);

  String _errorText(DioException e, String fallback) {
    final data = e.response?.data;
    final code = data is Map ? '${data['error'] ?? ''}' : '';
    return switch (code) {
      'not_a_sale' =>
        'This is not a sale (an advance or a returned bill), so it cannot be credited.',
      'bill_has_no_mobile' =>
        'This bill has no customer mobile, so it cannot be credited.',
      'agent_required' =>
        'That lead has no CRM person. Choose who gets the bill.',
      'lead_not_found' => 'That lead was not found.',
      'invalid_agent' => 'That person is no longer active.',
      'invalid_body' => 'Write a reason of at least 3 letters.',
      _ => fallback,
    };
  }

  Future<void> _startCredit() async {
    setState(() {
      _crediting = true;
      _leadSearch.text = _bill.customerMobile ?? '';
    });
    _findLeads();
    try {
      final summary = await context.read<CustomerApi>().assignmentSummary();
      if (mounted) setState(() => _agents = summary.agents);
    } catch (_) {
      /* the bill can still go to the lead's own person */
    }
  }

  void _leadSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _findLeads);
  }

  Future<void> _findLeads() async {
    final q = _leadSearch.text.trim();
    if (q.length < 3) {
      setState(() => _leads = const []);
      return;
    }
    setState(() => _searching = true);
    try {
      final page = await context.read<CustomerApi>().list(
        search: q,
        limit: 8,
      );
      if (!mounted) return;
      setState(() {
        _leads = page.items;
        _searching = false;
        // One exact hit → chosen already.
        if (_lead == null && page.items.length == 1) _lead = page.items.first;
      });
    } catch (_) {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _credit() async {
    final lead = _lead;
    if (lead == null || _reason.text.trim().length < 3 || _working) return;
    setState(() => _working = true);
    try {
      final b = await widget.api.credit(
        billKey: _bill.key,
        leadId: lead.id,
        agentId: _agentId.isEmpty ? null : _agentId,
        reason: _reason.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _bill = b;
        _changed = true;
        _working = false;
        _crediting = false;
      });
      AppSnack.success(context, 'Bill credited.');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, _errorText(e, 'Could not credit the bill.'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not credit the bill.');
    }
  }

  Future<void> _remove() async {
    final answer = await showAppConfirm(
      context,
      title: 'Take this bill off?',
      message: _bill.credited
          ? '${_bill.agentName ?? 'The CRM person'} will no longer be paid for this bill, and '
                'the automatic rules will not put it back.'
          : 'The automatic rules will leave this bill alone from now on.',
      confirmLabel: 'Take off',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason',
      noteHint: 'e.g. Exchange, not a new sale',
      icon: Icons.remove_circle_outline,
    );
    if (!answer.confirmed || !mounted) return;
    setState(() => _working = true);
    try {
      final b = await widget.api.remove(
        billKey: _bill.key,
        reason: (answer.note ?? '').trim(),
      );
      if (!mounted) return;
      setState(() {
        _bill = b;
        _changed = true;
        _working = false;
      });
      AppSnack.success(context, 'Bill taken off.');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, _errorText(e, 'Could not take the bill off.'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not take the bill off.');
    }
  }

  Future<void> _auto() async {
    setState(() => _working = true);
    try {
      final b = await widget.api.backToAuto(billKey: _bill.key);
      if (!mounted) return;
      setState(() {
        _bill = b;
        _changed = true;
        _working = false;
      });
      AppSnack.success(
        context,
        'Handed back to the rules: ${erpBillStatus(b.status).label}.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not hand the bill back to the rules.');
    }
  }

  Widget _line(String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 112,
            child: Text(
              label,
              style: TextStyle(color: colors.textTertiary, fontSize: 12.5),
            ),
          ),
          Expanded(
            child: Text(
              value.isEmpty ? '—' : value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final b = _bill;
    final st = erpBillStatus(b.status);
    final reasonOk = _reason.text.trim().length >= 3;
    return AppSideSheetScaffold(
      title: 'Bill ${b.invoiceNo}',
      onClose: _close,
      bottomNavigationBar: _crediting
          ? Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: AppButton(
                key: const ValueKey('erp-bill-credit-save'),
                label: _working ? 'Saving...' : 'Credit this bill',
                icon: Icons.check_rounded,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _working,
                onPressed: _lead == null || !reasonOk || _working
                    ? null
                    : _credit,
              ),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          Row(
            children: [
              AppChip(
                label: st.label,
                variant: erpBillChipVariant(b.status),
                icon: b.locked ? Icons.lock_outline : null,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            st.why,
            key: const ValueKey('erp-bill-why'),
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: AppSpacing.lg),
          _line('Showroom', b.showroomCode),
          _line('Bill number', b.invoiceNo),
          _line('Bill date', formatDate(b.billDate)),
          _line('Net amount', _rupees(b.netAmount)),
          _line('Customer', b.customerName),
          _line('Mobile', b.customerMobile ?? ''),
          _line('Billing customer ID', b.erpCustomerId ?? ''),
          if (b.leadName != null) _line('Lead', b.leadName!),
          if (b.agentName != null) _line('CRM person', b.agentName!),
          if (b.locked)
            _line(
              'Decided by hand',
              [
                if (b.lockedByName != null) b.lockedByName!,
                if (b.lockReason != null) b.lockReason!,
              ].join(' — '),
            ),
          if (b.leadId != null)
            Align(
              alignment: Alignment.centerLeft,
              child: AppButton(
                key: const ValueKey('erp-bill-open-lead'),
                label: 'Open the lead',
                icon: Icons.open_in_new,
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: () {
                  final id = b.leadId!;
                  Navigator.of(context).pop(_changed);
                  context.go('/app/leads/$id');
                },
              ),
            ),
          const SizedBox(height: AppSpacing.lg),
          if (!_crediting) ...[
            if (b.canCredit)
              AppButton(
                key: const ValueKey('erp-bill-credit'),
                label: b.credited
                    ? 'Give to another lead or person'
                    : 'Put on a lead',
                icon: Icons.person_add_alt_1_outlined,
                variant: AppButtonVariant.secondary,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: _working ? null : _startCredit,
              ),
            if (b.status != 'removed') ...[
              const SizedBox(height: AppSpacing.sm),
              AppButton(
                key: const ValueKey('erp-bill-remove'),
                label: 'Take this bill off',
                icon: Icons.remove_circle_outline,
                variant: AppButtonVariant.secondary,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: _working ? null : _remove,
              ),
            ],
            if (b.locked) ...[
              const SizedBox(height: AppSpacing.sm),
              AppButton(
                key: const ValueKey('erp-bill-auto'),
                label: 'Hand back to the rules',
                icon: Icons.autorenew_rounded,
                variant: AppButtonVariant.tertiary,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: _working ? null : _auto,
              ),
            ],
          ] else
            FormSection(
              title: 'Put on a lead',
              icon: Icons.person_add_alt_1_outlined,
              subtitle:
                  'Find the lead by name or mobile. The bill goes to that lead\'s CRM person '
                  'unless you choose somebody else.',
              embedded: true,
              children: [
                AppSearchField(
                  key: const ValueKey('erp-bill-lead-search'),
                  controller: _leadSearch,
                  hintText: 'Lead name or mobile',
                  onChanged: _leadSearchChanged,
                ),
                const SizedBox(height: AppSpacing.sm),
                if (_searching)
                  const Padding(
                    padding: EdgeInsets.all(AppSpacing.md),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                else if (_leads.isEmpty)
                  Text(
                    _leadSearch.text.trim().length < 3
                        ? 'Type at least 3 letters or digits.'
                        : 'No lead found.',
                    key: const ValueKey('erp-bill-no-leads'),
                    style: TextStyle(color: colors.textSecondary),
                  )
                else
                  for (final c in _leads)
                    InkWell(
                      key: ValueKey('erp-bill-lead-${c.id}'),
                      onTap: () => setState(() => _lead = c),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(
                          children: [
                            Icon(
                              _lead?.id == c.id
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                              color: _lead?.id == c.id
                                  ? AppColors.primary
                                  : colors.textTertiary,
                            ),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    c.name.isEmpty ? 'Lead' : c.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    [
                                      if ((c.phone ?? '').isNotEmpty) c.phone!,
                                      c.assignedAgentName ?? 'No CRM person',
                                    ].join(' · '),
                                    style: TextStyle(
                                      color: colors.textSecondary,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                const SizedBox(height: AppSpacing.md),
                if (_agents.isNotEmpty) ...[
                  AppSearchableSelect<String>(
                    key: const ValueKey('erp-bill-agent'),
                    value: _agentId,
                    label: 'Who gets the bill',
                    icon: Icons.badge_outlined,
                    items: [
                      const AppSearchableItem('', 'The lead\'s own CRM person'),
                      for (final a in _agents) AppSearchableItem(a.id, a.name),
                    ],
                    onChanged: (v) => setState(() => _agentId = v ?? ''),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],
                AppTextField(
                  key: const ValueKey('erp-bill-reason'),
                  controller: _reason,
                  label: 'Reason *',
                  hint: 'e.g. Spoke on a WhatsApp call',
                  icon: Icons.edit_note_outlined,
                  maxLines: 2,
                  onChanged: (_) => setState(() {}),
                ),
                const SizedBox(height: AppSpacing.sm),
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton(
                    key: const ValueKey('erp-bill-credit-cancel'),
                    label: 'Cancel',
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    onPressed: _working
                        ? null
                        : () => setState(() => _crediting = false),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
