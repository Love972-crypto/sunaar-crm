import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/calling_api.dart';
import '../../state/app_state.dart';
import '../../widgets/anv_window_tabs.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/calling_duties_sheet.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

// ============================================================================
// Calling (23-Dec-2026, owner request) — the CRM-Lite desk.
//
// Three lists the server builds by itself from the showroom billing and shares among the people
// ticked for each: Thank you (bought yesterday), Birthday / anniversary (today), Kitty instalment
// (pending this month). A person sees only the calls given to them, taps Call, and records how
// it went. Whether a call was made and picked up is read from the phone's own call log.
// Owner/admin see everybody's calls, can give a call to somebody else, and set who does what.
// ============================================================================

const Key callingHeaderKey = ValueKey<String>('calling-header');
const Key callingBodyKey = ValueKey<String>('calling-body');

String _rupees(double v) => '₹${inr(v)}';

/// Why this customer is on the list — the one line under their name.
@visibleForTesting
String callingReason(CallingTask t) {
  switch (t.kind) {
    case 'thank_you':
      final bills = t.bills;
      final where = bills.isEmpty
          ? ''
          : ' · bill ${bills.map((b) => b.number).join(' + ')}';
      return 'Bought for ${_rupees(t.amount)} on ${formatDate(t.detail['bill_date'])}$where';
    case 'kitty':
      final n = t.pendingInstalments;
      final acc = t.accounts
          .map((a) => '${a.scheme} ${a.account} (${a.pending})'.trim())
          .join(', ');
      return '$n instalment${n == 1 ? '' : 's'} pending · ${_rupees(t.amount)}'
          '${acc.isEmpty ? '' : ' · $acc'}';
    case 'anniversary':
    case 'birthday':
      final what = t.kind == 'birthday' ? 'Birthday' : 'Anniversary';
      final names = t.names;
      return names.length > 1 ? '$what today — ${names.join(', ')}' : '$what today';
  }
  return '';
}

/// The state chip of a call: the recorded result, else what the call log shows.
@visibleForTesting
(String, AppChipVariant) callingState(CallingTask t) {
  final outcome = t.outcome;
  if (outcome != null) {
    final good = const {'spoke', 'wished', 'will_pay', 'paid'}.contains(outcome);
    return (
      kCallingOutcomeLabels[outcome] ?? outcome,
      good ? AppChipVariant.success : AppChipVariant.warning,
    );
  }
  if (t.spoke) return ('Spoke', AppChipVariant.success);
  if (t.calls > 0) return ('Called, not picked', AppChipVariant.warning);
  return ('To call', AppChipVariant.info);
}

bool _isAdminRole(String role) => role == 'super_admin' || role == 'admin';

class CallingPage extends StatefulWidget {
  const CallingPage({super.key, this.api, this.dial});

  /// Test seam: an injected [CallingApi] (else resolved from the provider tree).
  final CallingApi? api;

  /// Test seam: what "Call" does (else the phone's dialer).
  final Future<void> Function(String mobile)? dial;

  @override
  State<CallingPage> createState() => _CallingPageState();
}

class _CallingPageState extends State<CallingPage> with WidgetsBindingObserver {
  CallingApi get _api => widget.api ?? context.read<CallingApi>();

  CallingSummary? _summary;
  CallingTasks? _data;
  final List<CallingTask> _tasks = [];
  List<CallingDutyUser> _roster = const [];
  String _duty = 'thank_you';
  String _status = 'pending';
  String _userId = ''; // admin: '' everybody · 'unassigned' · a user id
  final _search = TextEditingController();
  Timer? _debounce;
  bool _loading = true;
  bool _loadingMore = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  // Back from the dialer: the call that was just made shows up from the call log.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && _data != null) {
      _refresh();
    }
  }

  bool get _admin =>
      _isAdminRole(context.read<AppState>().currentUser?.role ?? '');

  /// The tabs this person gets: every duty for owner/admin, else the ones they hold or have
  /// calls waiting in.
  List<({String key, String label})> get _tabs {
    final s = _summary;
    if (s == null || !s.mine) return kCallingDuties;
    return [
      for (final d in kCallingDuties)
        if (s.myDuties.contains(d.key) || (s.duties[d.key]?.total ?? 0) > 0) d,
    ];
  }

  Future<void> _start() async {
    try {
      final s = await _api.summary();
      if (!mounted) return;
      setState(() => _summary = s);
      // Keep the menu in step: "Calling" shows for somebody who holds a duty.
      if (s.mine) context.read<AppState>().setCallingDuties(s.myDuties);
      final tabs = _tabs;
      if (tabs.isEmpty) {
        setState(() => _loading = false);
        return;
      }
      if (!tabs.any((t) => t.key == _duty)) _duty = tabs.first.key;
      if (_admin) {
        _api.duties().then((r) {
          if (mounted) setState(() => _roster = r);
        }).catchError((_) {});
      }
      await _load();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the calling list. Please try again.';
      });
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
      final d = await _api.tasks(
        duty: _duty,
        status: _status,
        userId: _userId.isEmpty ? null : _userId,
        q: _search.text,
      );
      if (!mounted) return;
      setState(() {
        _data = d;
        _tasks
          ..clear()
          ..addAll(d.tasks);
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the calling list. Please try again.';
      });
    }
  }

  Future<void> _refresh() async {
    try {
      final s = await _api.summary();
      if (mounted) setState(() => _summary = s);
    } catch (_) {
      /* the list below still refreshes */
    }
    await _load(keepPainted: true);
  }

  Future<void> _more() async {
    final d = _data;
    if (d == null || !d.hasMore || _loadingMore) return;
    setState(() => _loadingMore = true);
    try {
      final next = await _api.tasks(
        duty: _duty,
        status: _status,
        userId: _userId.isEmpty ? null : _userId,
        q: _search.text,
        page: d.page + 1,
      );
      if (!mounted) return;
      setState(() {
        _data = next;
        _tasks.addAll(next.tasks);
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _loadingMore = false);
      AppSnack.error(context, 'Could not load more calls.');
    }
  }

  void _searchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load(keepPainted: true);
    });
  }

  Future<void> _dial(CallingTask t) async {
    final custom = widget.dial;
    if (custom != null) return custom(t.mobile);
    try {
      final ok = await launchUrl(Uri(scheme: 'tel', path: t.mobile));
      if (!ok && mounted) AppSnack.warning(context, 'Could not open the dialer.');
    } catch (_) {
      if (mounted) AppSnack.warning(context, 'Could not open the dialer.');
    }
  }

  Future<void> _result(CallingTask t) async {
    final saved = await showAppSideSheet<CallingTask>(
      context,
      child: _CallResultSheet(task: t, api: _api),
    );
    if (saved != null && mounted) _refresh();
  }

  Future<void> _give(CallingTask t) async {
    final people = [
      for (final u in _roster)
        if (u.duties.contains(_duty)) u,
    ];
    final picked = await showAppSideSheet<String>(
      context,
      child: _GiveSheet(
        task: t,
        people: people.isEmpty ? _roster : people,
      ),
    );
    if (picked == null || !mounted) return;
    try {
      await _api.assign(taskIds: [t.id], userId: picked);
      if (!mounted) return;
      AppSnack.success(context, 'Call given.');
      _refresh();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not give the call.');
    }
  }

  Future<void> _openDuties() async {
    final changed = await showCallingDutiesSheet(context, api: _api);
    if (changed && mounted) _start();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final admin = _isAdminRole(
      context.watch<AppState>().currentUser?.role ?? '',
    );
    final tabs = _tabs;
    final index = tabs.indexWhere((t) => t.key == _duty);
    final title = AppPageVisualTitle(
      child: Text(
        admin ? 'Calling' : 'My calling',
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final actions = <Widget>[
      if (admin)
        AppButton(
          key: const ValueKey('calling-open-duties'),
          label: 'Who calls what',
          icon: Icons.manage_accounts_outlined,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: _openDuties,
        ),
    ];
    return AppShell(
      activeNav: 'calling',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: callingHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (context.isCompact) ...[
                  title,
                  if (actions.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    Wrap(spacing: AppSpacing.sm, children: actions),
                  ],
                ] else
                  PageHeaderRow(
                    title: title,
                    actions: actions,
                    showPageVisual: false,
                  ),
                if (tabs.length > 1) ...[
                  const SizedBox(height: AppSpacing.md),
                  AnvWindowTabs(
                    key: const ValueKey('calling-tabs'),
                    tabs: [for (final t in tabs) t.label],
                    counts: [
                      for (final t in tabs) _summary?.pendingOf(t.key),
                    ],
                    selected: index < 0 ? 0 : index,
                    onSelected: (i) {
                      if (tabs[i].key == _duty) return;
                      setState(() => _duty = tabs[i].key);
                      _load();
                    },
                  ),
                ],
              ],
            ),
          ),
          Expanded(
            child: Padding(
              key: callingBodyKey,
              padding: context.workforceBodyPadding,
              child: _body(admin, tabs),
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(bool admin, List<({String key, String label})> tabs) {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the calling list',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _start,
      );
    }
    if (tabs.isEmpty) {
      return const EmptyState(
        key: ValueKey('calling-no-duty'),
        icon: Icons.phone_disabled_rounded,
        title: 'No calling is given to you',
        message:
            'Thank-you, birthday and kitty calls appear here once your admin gives you that calling.',
      );
    }
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    final colors = context.colors;
    final single = tabs.length == 1 ? tabs.first.label : null;
    return RefreshIndicator(
      onRefresh: _refresh,
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          if (single != null) ...[
            Text(
              single,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
          Text(
            '${d.total} on the list · ${d.pending} to call · ${d.called} called · ${d.spoke} spoke',
            key: const ValueKey('calling-counts'),
            style: TextStyle(color: colors.textSecondary, fontSize: 13),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final (key, label) in const [
                ('pending', 'To call'),
                ('done', 'Called'),
                ('all', 'All'),
              ])
                ChoiceChip(
                  key: ValueKey('calling-status-$key'),
                  label: Text(label),
                  selected: _status == key,
                  onSelected: (_) {
                    if (_status == key) return;
                    setState(() => _status = key);
                    _load(keepPainted: true);
                  },
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (admin && _roster.isNotEmpty) ...[
            AppSearchableSelect<String>(
              key: const ValueKey('calling-person'),
              value: _userId,
              label: 'Given to',
              icon: Icons.badge_outlined,
              items: [
                const AppSearchableItem('', 'Everybody'),
                const AppSearchableItem('unassigned', 'Not given to anybody'),
                for (final u in _roster)
                  if (u.duties.contains(_duty) || u.id == _userId)
                    AppSearchableItem(u.id, u.name),
              ],
              onChanged: (v) {
                setState(() => _userId = v ?? '');
                _load(keepPainted: true);
              },
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          AppSearchField(
            key: const ValueKey('calling-search'),
            controller: _search,
            hintText: 'Customer name or mobile',
            onChanged: _searchChanged,
          ),
          const SizedBox(height: AppSpacing.md),
          if (_tasks.isEmpty)
            EmptyState(
              key: const ValueKey('calling-empty'),
              icon: Icons.task_alt_rounded,
              title: _status == 'pending' && d.total > 0
                  ? 'All calls made'
                  : 'No calls here',
              message: _status == 'pending' && d.total > 0
                  ? 'Nothing is left to call on this list.'
                  : _duty == 'thank_you'
                  ? 'Customers who bought yesterday appear here every morning.'
                  : _duty == 'kitty'
                  ? 'Customers with a kitty instalment pending appear here.'
                  : 'Customers whose birthday or anniversary is today appear here.',
              embedded: true,
            )
          else
            for (final t in _tasks) ...[
              _card(t, admin),
              const SizedBox(height: AppSpacing.md),
            ],
          if (d.hasMore)
            Center(
              child: AppButton(
                key: const ValueKey('calling-more'),
                label: _loadingMore ? 'Loading...' : 'Show more',
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                loading: _loadingMore,
                onPressed: _loadingMore ? null : _more,
              ),
            ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _card(CallingTask t, bool admin) {
    final colors = context.colors;
    final (label, variant) = callingState(t);
    final log = t.calls == 0
        ? null
        : 'Called ${t.calls}×'
              '${t.connectedCalls > 0 ? ' · talked ${formatDurationHms(t.talkSeconds)}' : ' · not picked up'}'
              '${t.lastCallAt == null ? '' : ' · ${formatDateTime(t.lastCallAt)}'}';
    final small = TextStyle(color: colors.textSecondary, fontSize: 12.5);
    return AttendanceCard(
      key: ValueKey('calling-task-${t.id}'),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  t.customerName.isEmpty ? 'Customer' : t.customerName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 15,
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
              t.mobile,
              if ((t.showroomCode ?? '').isNotEmpty) t.showroomCode!,
              if (_duty == 'celebration') kCallingKindLabels[t.kind] ?? t.kind,
            ].join(' · '),
            style: small,
          ),
          const SizedBox(height: 4),
          Text(
            callingReason(t),
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              height: 1.3,
            ),
          ),
          if (log != null) ...[
            const SizedBox(height: 4),
            Text(log, style: small),
          ],
          if ((t.note ?? '').isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Note: ${t.note}', style: small),
          ],
          if (admin) ...[
            const SizedBox(height: 4),
            Text(
              t.assignedToName == null
                  ? 'Not given to anybody'
                  : 'Given to ${t.assignedToName}',
              style: TextStyle(
                color: t.assignedToName == null
                    ? AppColors.error
                    : colors.textTertiary,
                fontSize: 12,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              AppButton(
                key: ValueKey('calling-call-${t.id}'),
                label: 'Call',
                icon: Icons.call_rounded,
                keepLabelOnMobile: true,
                onPressed: () => _dial(t),
              ),
              AppButton(
                key: ValueKey('calling-result-${t.id}'),
                label: t.outcome == null ? 'Result' : 'Change result',
                icon: Icons.fact_check_outlined,
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                onPressed: () => _result(t),
              ),
              if (admin)
                AppButton(
                  key: ValueKey('calling-give-${t.id}'),
                  label: 'Give to',
                  icon: Icons.swap_horiz_rounded,
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => _give(t),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── how the call went ─────────────────────────────────────────────────────────────────────────
class _CallResultSheet extends StatefulWidget {
  const _CallResultSheet({required this.task, required this.api});

  final CallingTask task;
  final CallingApi api;

  @override
  State<_CallResultSheet> createState() => _CallResultSheetState();
}

class _CallResultSheetState extends State<_CallResultSheet> {
  late String? _outcome = widget.task.outcome;
  late final _note = TextEditingController(text: widget.task.note ?? '');
  bool _working = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _save({bool clear = false}) async {
    if (_working || (!clear && _outcome == null)) return;
    setState(() => _working = true);
    try {
      final saved = await widget.api.setOutcome(
        widget.task.id,
        outcome: clear ? null : _outcome,
        note: _note.text.trim(),
      );
      if (!mounted) return;
      AppSnack.success(context, clear ? 'Result cleared.' : 'Result saved.');
      Navigator.of(context).pop(saved);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _working = false);
      final data = e.response?.data;
      final code = data is Map ? '${data['error'] ?? ''}' : '';
      AppSnack.error(
        context,
        code == 'task_closed'
            ? 'This call is closed — the customer has already paid.'
            : code == 'not_found'
            ? 'This call is no longer yours.'
            : 'Could not save the result.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not save the result.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final t = widget.task;
    return AppSideSheetScaffold(
      title: 'How did the call go?',
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: AppButton(
          key: const ValueKey('calling-result-save'),
          label: _working ? 'Saving...' : 'Save result',
          icon: Icons.check_rounded,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _working,
          onPressed: _outcome == null || _working ? null : _save,
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          FormSection(
            title: t.customerName.isEmpty ? 'Customer' : t.customerName,
            icon: Icons.call_rounded,
            subtitle: '${t.mobile} · ${callingReason(t)}',
            embedded: true,
            children: [
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  for (final o in callingOutcomes(t.kind))
                    ChoiceChip(
                      key: ValueKey('calling-outcome-${o.key}'),
                      label: Text(o.label),
                      selected: _outcome == o.key,
                      onSelected: (_) => setState(() => _outcome = o.key),
                    ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              AppTextField(
                key: const ValueKey('calling-note'),
                controller: _note,
                label: 'Note (optional)',
                hint: 'e.g. Will pay on Monday',
                icon: Icons.edit_note_outlined,
                maxLines: 3,
              ),
              if (t.outcome != null) ...[
                const SizedBox(height: AppSpacing.md),
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton(
                    key: const ValueKey('calling-result-clear'),
                    label: 'Clear the result',
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    onPressed: _working ? null : () => _save(clear: true),
                  ),
                ),
              ],
              const SizedBox(height: AppSpacing.sm),
              Text(
                'Whether the call was made and picked up is taken from your phone\'s call log '
                'by itself.',
                style: TextStyle(color: colors.textTertiary, fontSize: 12),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ── owner/admin: give one call to somebody else ───────────────────────────────────────────────
class _GiveSheet extends StatelessWidget {
  const _GiveSheet({required this.task, required this.people});

  final CallingTask task;
  final List<CallingDutyUser> people;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Give this call to',
      onClose: () => Navigator.of(context).pop(),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          Text(
            '${task.customerName} · ${task.mobile}',
            style: TextStyle(color: colors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          if (people.isEmpty)
            Text(
              'Nobody is on the calling roster yet. Use “Who calls what” first.',
              style: TextStyle(color: colors.textSecondary),
            ),
          for (final u in people)
            ListTile(
              key: ValueKey('calling-give-to-${u.id}'),
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                u.id == task.assignedToUserId
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: u.id == task.assignedToUserId
                    ? AppColors.primary
                    : colors.textTertiary,
              ),
              title: Text(
                u.name,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: Text('${u.pending} waiting'),
              onTap: u.id == task.assignedToUserId
                  ? null
                  : () => Navigator.of(context).pop(u.id),
            ),
        ],
      ),
    );
  }
}
