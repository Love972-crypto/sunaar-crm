import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/managed_user.dart';
import '../../services/report_schedule_api.dart';
import '../../services/user_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/page_header.dart';
import '../../widgets/app_side_sheet.dart';
import 'app_shell.dart';

/// Canonical `dd-MMM-yyyy, hh:mm AM/PM` via the shared formatter (never
/// hand-roll a date/month/time format in a widget); '—' when unset.
String _when(DateTime? d) {
  final s = formatDateTime(d);
  return s.isEmpty ? '—' : s;
}

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key and
/// measure the block it belongs to.
const Key reportSchedulesHeaderKey = ValueKey<String>(
  'report-schedules-header',
);

/// Everything under that header — the sharing notice, the empty state and the
/// schedule cards — at the SAME gutter (`context.workforceBodyPadding`). The
/// header already spent the body's top pad and the section gap below itself, so
/// this block opens flush at 0 and spends only the bottom pad.
const Key reportSchedulesBodyKey = ValueKey<String>('report-schedules-body');

/// The gap between the sharing notice and the first schedule card. Keyed only so
/// a test can see how wide it is: it is the one child of the body block with no
/// width of its own, so it measures whether that block's Column still stretches
/// its children to the full inner width the scroll view used to give them. Every
/// other child fills the row on its own and would hide a Column that stopped.
const Key reportSchedulesNoticeGapKey = ValueKey<String>(
  'report-schedules-notice-gap',
);

/// Scheduled reports (Day 177) — admin page to manage which CRM reports are emailed to which in-tenant
/// recipients, daily/weekly/monthly. CRUD over /v1/report-schedules; the backend sweeper sends the CSV.
///
/// Page gutter: the shared W4/W5/W6 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the scrolling body, so the header action
/// and the cards beneath it sit on ONE inset: 28 across / 24 down at gap 16 from
/// 600px up, 16 across / 16 down at gap 12 on a phone. Figma file 00
/// (`bIRI07j8SI8A8AOzCxHGfg`), Insight › Scheduled & shared reports — Desktop
/// `105:915` / DARK `107:3939`, Tablet `107:2085`, Mobile `107:3044` / DARK
/// `107:4519`.
///
/// Banded by `anvBandFor` (edges 600 and 1024), NOT by `Responsive` (edge 900).
/// The header used to take the app-wide compact header inset, whose switch turns
/// over at 900, while the body took a flat scroll inset that never moved at all:
/// a 700px window was handed a phone's number and a 1000px window a desktop's,
/// and neither matched the contract's edges. Only the 599 → 600 edge moves the
/// number now. (The superseded expressions are deliberately not quoted here — a
/// source-text guard matches a comment as happily as it matches code.)
class ReportSchedulesPage extends StatefulWidget {
  const ReportSchedulesPage({super.key, this.api, this.userApi});

  final ReportScheduleApi? api;
  final UserApi? userApi;

  @override
  State<ReportSchedulesPage> createState() => _ReportSchedulesPageState();
}

class _ReportSchedulesPageState extends State<ReportSchedulesPage> {
  ReportScheduleApi get _api => widget.api ?? context.read<ReportScheduleApi>();
  UserApi get _userApi => widget.userApi ?? context.read<UserApi>();

  List<ReportSchedule>? _schedules;
  List<ManagedUser> _users = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _schedules == null;
      _error = null;
    });
    try {
      final results = await Future.wait([
        _api.list(),
        _userApi.list(active: true, limit: 200),
      ]);
      if (!mounted) return;
      setState(() {
        _schedules = results[0] as List<ReportSchedule>;
        _users = (results[1] as UserPage).items;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load schedules. Please try again.';
      });
    }
  }

  Map<String, String> get _userNames => {for (final u in _users) u.id: u.name};

  Future<void> _openEditor({ReportSchedule? existing}) async {
    final saved = await showAppSideSheet<bool>(
      context,
      child: _ScheduleEditorDialog(
        api: _api,
        users: _users,
        existing: existing,
      ),
    );
    if (saved == true) _load();
  }

  Future<void> _toggleActive(ReportSchedule s, bool active) async {
    try {
      await _api.update(s.id, isActive: active);
      if (mounted) _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not update the schedule.');
    }
  }

  Future<void> _delete(ReportSchedule s) async {
    final confirmation = await showAppConfirm(
      context,
      title: 'Delete schedule?',
      message:
          'Stop emailing the ${reportKeyLabel(s.reportKey)} report (${cadenceLabel(s.cadence)})?',
      confirmLabel: 'Delete',
      danger: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmation.confirmed) return;
    try {
      await _api.delete(s.id);
      if (mounted) {
        AppSnack.success(context, 'Schedule deleted.');
        _load();
      }
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not delete the schedule.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-reports',
      title: 'Scheduled reports',
      showBack: true,
      backFallback: '/app/reports/crm',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _header() {
    final newBtn = AppButton(
      label: 'New schedule',
      icon: Icons.add_rounded,
      onPressed: _schedules == null ? null : () => _openEditor(),
    );
    return Padding(
      key: reportSchedulesHeaderKey,
      padding: context.workforceHeaderPadding,
      child: context.isCompact
          ? Align(alignment: Alignment.centerRight, child: newBtn)
          : PageHeaderRow(
              title: const SizedBox.shrink(),
              actions: [newBtn],
              showPageVisual: false,
            ),
    );
  }

  Widget _body() {
    if (_loading && _schedules == null) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final list = _schedules ?? const [];
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        // The page gutter moved onto the keyed block below, so the scroll view
        // itself owns no inset: an over-scroll glow still paints edge to edge
        // and exactly ONE widget carries the contract number.
        padding: EdgeInsets.zero,
        children: [
          Padding(
            key: reportSchedulesBodyKey,
            padding: context.workforceBodyPadding,
            child: Column(
              // The scroll view used to stretch these children to its full
              // cross-axis width; the Column has to keep doing that.
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Approved W6 notice, inside the scroll view and only when there is
                // something for it to qualify. A notice explains the data on screen
                // (D-305); on the empty state there are no shared links yet, and a
                // rigid placement also overflowed by 103px at 320.
                if (list.isNotEmpty) ...[
                  const AppInlineNotice(
                    title:
                        'A shared link works for anyone who has it, until you revoke it '
                        'or it expires. Each page load fetches current numbers — up to '
                        'five minutes old — but the embed does not refresh itself; it '
                        'updates when the page is reloaded.',
                    message:
                        'It is not signed in as the viewer, so it does not re-check their '
                        'permissions. Share a link only with people you would show the '
                        'numbers to directly — and expire it when you are done.',
                    tone: AppInlineNoticeTone.warning,
                  ),
                  const SizedBox(
                    key: reportSchedulesNoticeGapKey,
                    height: AppSpacing.lg,
                  ),
                ],
                if (list.isEmpty) ...[
                  const SizedBox(height: 48),
                  EmptyState(
                    title: 'No scheduled reports',
                    message:
                        'Create a schedule to email a report to your team daily, weekly or monthly.',
                    actionLabel: 'New schedule',
                    onAction: () => _openEditor(),
                  ),
                ] else
                  for (var i = 0; i < list.length; i++) ...[
                    if (i > 0) const SizedBox(height: AppSpacing.md),
                    _scheduleCard(list[i]),
                  ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _scheduleCard(ReportSchedule s) {
    final colors = context.colors;
    final names = _userNames;
    final recipients = s.recipientUserIds
        .map((id) => names[id] ?? 'User')
        .toList();
    final recipLabel = recipients.isEmpty
        ? 'No recipients'
        : recipients.length <= 2
        ? recipients.join(', ')
        : '${recipients.take(2).join(', ')} +${recipients.length - 2}';
    return AttendanceCard(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Every pill here is Flexible, not just the title. The action
                // cluster beside this column (a Switch and two icon buttons) is
                // a fixed 156px, so on a 320px phone the column is ~106px wide:
                // an inflexible pill took more than the whole column, starved
                // the title to zero width and still painted an overflow stripe.
                // AppChip ellipsizes its own label once it is given a bounded
                // width, so sharing the row keeps both readable. At any width
                // where the intrinsic sizes fit — every band the frames cover —
                // this lays out exactly as before.
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        reportKeyLabel(s.reportKey),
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
                    Flexible(
                      child: AppChip(
                        label: cadenceLabel(s.cadence),
                        variant: AppChipVariant.info,
                        icon: Icons.schedule_rounded,
                      ),
                    ),
                    if (s.lastStatus == 'error') ...[
                      const SizedBox(width: 6),
                      const Flexible(
                        child: AppChip(
                          label: 'Last send failed',
                          variant: AppChipVariant.danger,
                          icon: Icons.error_outline_rounded,
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'To $recipLabel',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
                const SizedBox(height: 2),
                Text(
                  'Next: ${s.isActive ? _when(s.nextRunAt) : 'paused'}'
                  '${s.lastRunAt != null ? '   ·   Last: ${_when(s.lastRunAt)}' : ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
                ),
              ],
            ),
          ),
          Switch(value: s.isActive, onChanged: (v) => _toggleActive(s, v)),
          IconButton(
            tooltip: 'Edit',
            icon: const Icon(Icons.edit_outlined, size: 20),
            onPressed: () => _openEditor(existing: s),
          ),
          IconButton(
            tooltip: 'Delete',
            icon: const Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: AppColors.error,
            ),
            onPressed: () => _delete(s),
          ),
        ],
      ),
    );
  }
}

/// The create/edit dialog: pick a report, a cadence, and recipients (multi-select in-tenant users).
class _ScheduleEditorDialog extends StatefulWidget {
  const _ScheduleEditorDialog({
    required this.api,
    required this.users,
    this.existing,
  });

  final ReportScheduleApi api;
  final List<ManagedUser> users;
  final ReportSchedule? existing;

  @override
  State<_ScheduleEditorDialog> createState() => _ScheduleEditorDialogState();
}

class _ScheduleEditorDialogState extends State<_ScheduleEditorDialog> {
  late String _reportKey;
  late String _cadence;
  late Set<String> _recipients;
  String _search = '';
  bool _saving = false;
  String? _formError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _reportKey = e?.reportKey ?? reportScheduleKeys.first;
    _cadence = e?.cadence ?? 'weekly';
    // Drop any seeded recipient the picker can't show (a since-deactivated user) — else Save would
    // resubmit it and the backend (active-users-only) would 400, bricking the edit. The sweeper already
    // skips inactive recipients at send time, so removing them here is consistent.
    _recipients = {
      ...?e?.recipientUserIds,
    }.where((id) => widget.users.any((u) => u.id == id)).toSet();
  }

  Future<void> _save() async {
    if (_recipients.isEmpty) {
      setState(() => _formError = 'Pick at least one recipient.');
      return;
    }
    setState(() {
      _saving = true;
      _formError = null;
    });
    try {
      if (widget.existing == null) {
        await widget.api.create(
          reportKey: _reportKey,
          cadence: _cadence,
          recipientUserIds: _recipients.toList(),
        );
      } else {
        await widget.api.update(
          widget.existing!.id,
          cadence: _cadence,
          recipientUserIds: _recipients.toList(),
        );
      }
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _formError = 'Could not save. Please try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final editing = widget.existing != null;
    // Search covers the real identity fields — name, employee code and branch (§3.3).
    final filtered = _search.isEmpty
        ? widget.users
        : widget.users
              .where(
                (u) => '${u.name} ${u.empCode ?? ''} ${u.branchName ?? ''}'
                    .toLowerCase()
                    .contains(_search.toLowerCase()),
              )
              .toList();
    return AppSideSheetScaffold(
      title: editing ? 'Edit schedule' : 'New scheduled report',
      onClose: () {
        if (!_saving) Navigator.pop(context, false);
      },
      body: SafeArea(
        top: false,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            // Report (locked when editing — changing the report = a new schedule).
            if (!editing) ...[
              _label('Report'),
              AppSearchableSelect<String>(
                value: _reportKey,
                label: 'Report',
                showLabel: false,
                items: [
                  for (final k in reportScheduleKeys)
                    AppSearchableItem<String>(k, reportKeyLabel(k)),
                ],
                onChanged: (v) => setState(() => _reportKey = v ?? _reportKey),
              ),
              const SizedBox(height: AppSpacing.md),
            ] else ...[
              _label('Report'),
              Text(
                reportKeyLabel(_reportKey),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
            ],
            _label('Frequency'),
            AppSearchableSelect<String>(
              value: _cadence,
              label: 'Frequency',
              showLabel: false,
              items: [
                for (final c in reportScheduleCadences)
                  AppSearchableItem<String>(c, cadenceLabel(c)),
              ],
              onChanged: (v) => setState(() => _cadence = v ?? _cadence),
            ),
            const SizedBox(height: AppSpacing.md),
            _label('Recipients (${_recipients.length})'),
            const SizedBox(height: AppSpacing.xs),
            AppSearchField(
              hintText: 'Search team…',
              onChanged: (v) => setState(() => _search = v),
            ),
            if (_formError != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Text(
                _formError!,
                style: const TextStyle(
                  color: AppColors.errorInk,
                  fontSize: 12.5,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.sm),
            Container(
              decoration: BoxDecoration(
                border: Border.all(color: colors.softBorder),
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: widget.users.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(AppSpacing.lg),
                      child: Text(
                        'No active users to send to.',
                        style: TextStyle(color: colors.textTertiary),
                      ),
                    )
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final u in filtered)
                          CheckboxListTile(
                            dense: true,
                            controlAffinity: ListTileControlAffinity.leading,
                            value: _recipients.contains(u.id),
                            // Employee identity = code + name + branch together (§1.1 #12).
                            title: Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    u.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                if ((u.empCode ?? '').trim().isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  EmployeeCodeChip(u.empCode, dense: true),
                                ],
                              ],
                            ),
                            subtitle: (u.branchName ?? '').trim().isEmpty
                                ? null
                                : Text(
                                    u.branchName!,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.textTertiary,
                                      fontSize: 11.5,
                                    ),
                                  ),
                            onChanged: (on) => setState(() {
                              if (on == true) {
                                _recipients.add(u.id);
                              } else {
                                _recipients.remove(u.id);
                              }
                            }),
                          ),
                      ],
                    ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: HrmsClayControlBar(
        safeBottom: true,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.sm,
          AppSpacing.lg,
          AppSpacing.md,
        ),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: _saving ? null : () => Navigator.pop(context, false),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: editing ? 'Save' : 'Create',
                loading: _saving,
                keepLabelOnMobile: true,
                onPressed: _saving ? null : _save,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String t) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      t,
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}
