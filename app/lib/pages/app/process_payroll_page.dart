import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/managed_user.dart';
import '../../models/payroll_group.dart';
import '../../models/payroll_run.dart';
import '../../models/payroll_run_line.dart';
import '../../services/branch_api.dart';
import '../../services/payroll_group_api.dart';
import '../../services/payroll_run_api.dart';
import '../../services/payslip_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_table_pagination_footer.dart';
import '../../widgets/app_table_styles.dart';
import '../../widgets/attendance_ui.dart'
    show
        AttendanceContent,
        AttendancePageHeader,
        AttendanceSearchField,
        showAttendanceDateRangeDialog;
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/payroll_cycle_stepper.dart';
import '../../widgets/payroll_line_adjustment_sheet.dart';
import '../../widgets/payroll_workspace_sheet.dart';
import 'app_shell.dart';

// The page-level gutter of the Payroll RUN register, keyed so the banded inset
// is measurable at every width. Money › Payroll run · August 2026 — Desktop
// `104:134` / DARK `107:3197`, Tablet `107:735`, Mobile `107:2291` / DARK
// `107:4060`. The screen draws the shared workforce body: 28 across and 24 down
// from 600 up at gap 16, 16 across and down below it at gap 12, banded by
// `anvBandFor` at 600 / 1024 — not by `Responsive`, whose edge is 900.
const Key processPayrollHeaderKey = ValueKey<String>('process-payroll-header');
const Key processPayrollBodyKey = ValueKey<String>('process-payroll-body');

/// The first card under the header — the payroll type / branch / group / period
/// selector panel. Keyed so a test can measure where the content the user sees
/// actually starts, which a full-bleed block's own rectangle cannot show.
const Key processPayrollControlsKey = ValueKey<String>(
  'process-payroll-controls',
);

/// ProcessPayrollPage — the monthly Payroll RUN register (HRMS Phase 3 · Days 6/7/9 ·
/// §2.4/§2.7/§5.4/§5.9). It folds three days into ONE owner of this file:
///
///   • Day 6 — the register itself: pick payroll type + Payroll Group / Branch + period →
///     Search loads (or creates) a DRAFT run. Large screens ≥1024 show the §2.4 wide money table
///     with a frozen Employee column + bounded horizontal scroll + 50/page footer pagination +
///     a PERSISTENT totals band (count + sum(Net Payable), the number finalize is done on —
///     D6.1). <1024 collapses to a per-employee CARD (code+name+branch + days summary + Net
///     Payable headline; tap-to-expand → Earnings + Deductions grouped label/value rows; Preview
///     reachable — D6.2). Cells use [formatCompactMoney]; the Preview detail uses exact [inr]
///     (D6.3). Six explicit states (D6.4). Recompute is draft-only (hidden once locked).
///
///   • Day 7 — Finalize / Definalize / Pay, each behind a confirm dialog with consequence copy
///     (Pay = "cannot be undone" — D7.2). 409s map to specific [AppSnack] (run_locked /
///     already_paid / not_finalized). Once finalized the register is READ-ONLY (recompute hidden)
///     and shows the shared [AppChip] status + a lock banner "Finalized by {name} on {date}"
///     (D7.1/D7.3). Post-finalize reads are FROZEN (persisted line columns + snapshot, never a
///     recompute — D5.4/L-IMMUT-1).
///
///   • Day 9 — a Generate-Payslips action on a FINALIZED run (409 not_finalized → AppSnack).
///
///   • Phase-4 MONEY (Days 7+9) — the new typed money dimensions are surfaced as their OWN labelled
///     rows, never buried in other_earnings / other_deductions (R3): ARREARS paid (a typed earning)
///     under Earnings; LOAN RECOVERY / EMI (a typed deduction) under Deductions; and the OVERTIME
///     column / row is now a REAL computed payout (Day 9 / R2 — no longer "tracked, not paid"),
///     annotated with the tracked minutes from the frozen snapshot. These appear in the desktop
///     register grid, the mobile expand card, and the Preview sheet. Loan recovery is computed but
///     admin-OVERRIDABLE before finalize through the audited adjustment API
///     (`loan_recovery_override` / `arrears_override`). The old generic
///     [PayrollRunApi.saveLineOverride] remains a fail-fast compatibility stub so no unaudited
///     free-form override can silently reappear.
///
/// Admin-tier writes; manager-tier reads (the backend enforces the tier + RLS — this page only
/// shapes requests/responses). The line model carries only `user_id`, so employee identity
/// (code + name + branch) is resolved client-side from [UserApi] (the salary-page idiom), never
/// a separate per-line backend join.
class ProcessPayrollPage extends StatefulWidget {
  const ProcessPayrollPage({super.key, this.initialPeriod});

  /// Optional deterministic launch window for render harnesses. Production
  /// routes omit it and continue to open on the current calendar month.
  final DateTimeRange? initialPeriod;

  @override
  State<ProcessPayrollPage> createState() => _ProcessPayrollPageState();
}

/// The payroll-run page lifecycle (D6.4 six states). [initial] = pick group + period;
/// [loading] = fetching; [error] = load failed (retry); [success] = a run is loaded
/// (which may itself have zero in-scope employees — surfaced inside the success body so
/// the resolved-but-zero reason + excluded[] stay visible alongside the totals band).
enum _RunState { initial, loading, error, success }

/// The payroll types the run header offers (hrms.md §2.4). v1 ships "without compliance"
/// (TDS manual) per D4.4; the label is stored as the run `type` for the history page.
const _kPayrollTypes = <String>[
  'Monthly Payroll',
  'Monthly Payroll (without Compliance)',
];

const int _kPageSize = 50;

String _formatPayrollDays(num value) {
  final d = value.toDouble();
  if (d == d.roundToDouble()) return d.toInt().toString();
  return d
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

class _ProcessPayrollPageState extends State<ProcessPayrollPage> {
  // ── header selectors ──────────────────────────────────────────────────────────
  String _type = _kPayrollTypes.first;
  String? _branchId; // null = ALL-BRANCH (whole-tenant) run
  String? _groupId; // optional explicit group filter
  late DateTime _from;
  late DateTime _to;

  // ── reference data for the selectors + identity join ──────────────────────────
  List<Branch> _branches = const [];
  List<PayrollGroup> _groups = const [];
  Map<String, ManagedUser> _empById = const {};
  bool _isAdmin = false;
  bool _didInit = false;

  // ── loaded run ────────────────────────────────────────────────────────────────
  _RunState _state = _RunState.initial;
  PayrollRun? _run;
  List<PayrollRunLine> _lines = const [];
  String? _errorMessage;

  // ── client search + paging over the resolved lines ────────────────────────────
  final TextEditingController _searchController = TextEditingController();
  int _page = 1;
  int _compactVisibleCount = _kPageSize;

  // ── in-flight action guards (one branded loader per user-awaited action) ───────
  bool _recomputing = false;
  bool _busyAction =
      false; // finalize / definalize / pay / generate share one guard
  bool _busyDownload = false; // payout CSV download

  @override
  void initState() {
    super.initState();
    final initialPeriod = widget.initialPeriod;
    if (initialPeriod != null) {
      _from = DateTime(
        initialPeriod.start.year,
        initialPeriod.start.month,
        initialPeriod.start.day,
      );
      _to = DateTime(
        initialPeriod.end.year,
        initialPeriod.end.month,
        initialPeriod.end.day,
      );
    } else {
      final now = DateTime.now();
      _from = DateTime(now.year, now.month);
      _to = DateTime(now.year, now.month + 1, 0);
    }
    _searchController.addListener(() {
      if (mounted) {
        setState(() {
          _page = 1;
          _compactVisibleCount = _kPageSize;
        });
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _loadReferenceData();
    _autoLoadCurrentRun();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  // ── reference data ──────────────────────────────────────────────────────────────
  Future<void> _loadReferenceData() async {
    // Branches + groups feed the header pickers; the user list resolves line identity.
    // Each is best-effort — the register still works with "All branches" / no group.
    // Read the providers synchronously up-front so no BuildContext is used across an await.
    final branchApi = context.read<BranchApi>();
    final groupApi = context.read<PayrollGroupApi>();
    final userApi = context.read<UserApi>();
    try {
      final branches = await branchApi.list(active: true, limit: 200);
      if (mounted) setState(() => _branches = branches.items);
    } catch (_) {
      /* picker is a convenience */
    }
    try {
      final groups = await groupApi.list(isActive: true, limit: 200);
      if (mounted) setState(() => _groups = groups.items);
    } catch (_) {
      /* group filter is optional */
    }
    try {
      final users = await userApi.listAll(active: true);
      if (mounted) {
        setState(() => _empById = {for (final u in users) u.id: u});
      }
    } catch (_) {
      /* identity falls back to the user id */
    }
  }

  // ── auto-load on open (READ-only) ─────────────────────────────────────────────
  // So the current month's run shows immediately without tapping Load run every
  // visit. Only adopts the ALL-branches / ALL-groups run for the default scope +
  // exact period; a brand-new period (no run yet) keeps the pick-and-Load-run
  // prompt, and any failure stays silent (the explicit Load run owns error UX).
  Future<void> _autoLoadCurrentRun() async {
    if (_state != _RunState.initial) return;
    final api = context.read<PayrollRunApi>();
    final from = _from;
    final to = _to;
    try {
      final runs = await api.list(
        periodStartFrom: from,
        periodStartTo: from,
        limit: 20,
      );
      if (!mounted || _state != _RunState.initial) return;
      PayrollRun? match;
      for (final r in runs) {
        if (r.periodStart == _ymd(from) &&
            r.periodEnd == _ymd(to) &&
            r.isAllBranch &&
            (r.groupId ?? '').isEmpty) {
          match = r;
          break;
        }
      }
      if (match == null) return; // no existing all/all run → keep the prompt
      setState(() => _state = _RunState.loading);
      final detail = await api.get(match.id);
      if (!mounted) return;
      setState(() {
        _run = detail.run;
        _lines = detail.lines;
        _state = _RunState.success;
      });
    } catch (_) {
      if (mounted && _state == _RunState.loading) {
        setState(() => _state = _RunState.initial);
      }
    }
  }

  // ── search → load (or create) a draft, then recompute ─────────────────────────
  Future<void> _search() async {
    setState(() {
      _state = _RunState.loading;
      _errorMessage = null;
      _page = 1;
      _compactVisibleCount = _kPageSize;
    });
    final api = context.read<PayrollRunApi>();
    try {
      // Try to create a fresh draft for the window; a duplicate open run → 409, in which case
      // we adopt the EXISTING run (so re-running Search re-opens the same draft / finalized run).
      PayrollRunDetail detail;
      try {
        detail = await api.createRun(
          periodStart: _ymd(_from),
          periodEnd: _ymd(_to),
          branchId: _isAdmin ? _branchId : null,
          groupId: _groupId,
          type: _type,
        );
        // A brand-new draft has no lines yet — compute them now.
        detail = await api.recompute(detail.run.id);
      } on DioException catch (e) {
        final existing = _existingRunIdFromConflict(e);
        if (existing == null) rethrow;
        detail = await api.get(existing);
      }
      if (!mounted) return;
      setState(() {
        _run = detail.run;
        _lines = detail.lines;
        _state = _RunState.success;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _state = _RunState.error;
        _errorMessage = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and try again.'
            : _payrollErrorMessage(_errorCode(e));
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _state = _RunState.error;
        _errorMessage = 'Could not load the payroll run. Please try again.';
      });
    }
  }

  /// Pull an existing run id out of a 409 `run_exists_for_period` body when the backend
  /// returns one (`{ error, run_id }`). Returns null when the conflict carries no id.
  String? _existingRunIdFromConflict(DioException e) {
    if (e.response?.statusCode != 409) return null;
    final data = e.response?.data;
    if (data is! Map) return null;
    if (data['error']?.toString() != 'run_exists_for_period') return null;
    final id = data['run_id']?.toString();
    return (id != null && id.isNotEmpty) ? id : null;
  }

  Future<void> _recompute() async {
    final run = _run;
    if (run == null || run.isLocked || _recomputing) return;
    setState(() => _recomputing = true);
    try {
      final detail = await context.read<PayrollRunApi>().recompute(run.id);
      if (!mounted) return;
      setState(() {
        _run = detail.run;
        _lines = detail.lines;
        _page = 1;
        _compactVisibleCount = _kPageSize;
      });
      AppSnack.success(
        context,
        'Recomputed ${detail.lines.length} lines.',
        title: 'Updated',
      );
    } on DioException catch (e) {
      _handleRunConflict(e, fallback: 'Could not recompute this run.');
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not recompute this run.');
    } finally {
      if (mounted) setState(() => _recomputing = false);
    }
  }

  // ── finalize / definalize / pay (Day 7) ───────────────────────────────────────
  Future<void> _finalize() async {
    final run = _run;
    if (run == null) return;
    final ok = await _confirm(
      title: 'Finalize this run?',
      body:
          'This LOCKS the period. Finalized history will NOT change even if you later edit '
          'the payroll group or salary. You can definalize a finalized run, but a PAID run is '
          'irreversible.',
      confirmLabel: 'Finalize',
      variant: AppButtonVariant.primary,
    );
    if (ok != true) return;
    await _runAction(
      () => context.read<PayrollRunApi>().finalize(run.id),
      success: 'Run finalized — the period is now locked.',
      successTitle: 'Finalized',
      fallback: 'Could not finalize this run.',
    );
  }

  Future<void> _definalize() async {
    final run = _run;
    if (run == null) return;
    final ok = await _confirm(
      title: 'Reopen this run?',
      body:
          'Definalizing returns the run to DRAFT so you can recompute it. This is only '
          'possible while the run is unpaid — a paid run cannot be reopened.',
      confirmLabel: 'Reopen as draft',
      variant: AppButtonVariant.secondary,
    );
    if (ok != true) return;
    await _runAction(
      () => context.read<PayrollRunApi>().definalize(run.id),
      success: 'Run reopened as a draft.',
      successTitle: 'Reopened',
      fallback: 'Could not reopen this run.',
    );
  }

  Future<void> _pay() async {
    final run = _run;
    if (run == null) return;
    final ok = await _confirm(
      title: 'Mark this run as paid?',
      body:
          'Marking paid CANNOT be undone. Pay only after the salaries have actually been '
          'disbursed — there is no un-pay.',
      confirmLabel: 'Mark as paid',
      variant: AppButtonVariant.danger,
    );
    if (ok != true) return;
    await _runAction(
      () => context.read<PayrollRunApi>().pay(run.id),
      success: 'Run marked as paid.',
      successTitle: 'Paid',
      fallback: 'Could not mark this run as paid.',
    );
  }

  // ── generate payslips (Day 9) ─────────────────────────────────────────────────
  Future<void> _generatePayslips() async {
    final run = _run;
    if (run == null || !run.isLocked || _busyAction) return;
    setState(() => _busyAction = true);
    try {
      final res = await context.read<PayslipApi>().generateForRun(run.id);
      if (!mounted) return;
      AppSnack.success(
        context,
        'Generated ${res.generated} payslip${res.generated == 1 ? '' : 's'} for this run.',
        title: 'Payslips ready',
      );
    } on DioException catch (e) {
      final code = _errorCode(e);
      if (!mounted) return;
      if (code == 'not_finalized') {
        AppSnack.warning(
          context,
          'Finalize the run before generating payslips.',
        );
      } else if (code == 'storage_unconfigured') {
        AppSnack.error(
          context,
          'Document storage is not configured. Ask your admin to set it up.',
        );
      } else {
        AppSnack.error(
          context,
          'Could not generate payslips. Please try again.',
        );
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not generate payslips. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  // ── payout CSV download ─────────────────────────────────────────────
  Future<void> _downloadPayoutCsv() async {
    final run = _run;
    if (run == null || !run.isLocked || _busyDownload) return;
    // Capture the api reference before the await so no BuildContext is used across it.
    final api = context.read<PayrollRunApi>();
    setState(() => _busyDownload = true);
    try {
      final bytes = await api.payoutCsv(run.id);
      await saveBytes(
        name: 'payout-${run.periodStart}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (!mounted) return;
      AppSnack.success(context, 'Downloaded the payout sheet.');
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not download the payout sheet. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _busyDownload = false);
    }
  }

  /// Run a finalize/definalize/pay mutation behind the [_busyAction] guard, refresh the
  /// loaded run on success, and map a 409 to a specific snack on failure.
  Future<void> _runAction(
    Future<PayrollRunDetail> Function() action, {
    required String success,
    required String successTitle,
    required String fallback,
  }) async {
    if (_busyAction) return;
    setState(() => _busyAction = true);
    try {
      final detail = await action();
      if (!mounted) return;
      setState(() {
        _run = detail.run;
        _lines = detail.lines;
        _page = 1;
        _compactVisibleCount = _kPageSize;
      });
      AppSnack.success(context, success, title: successTitle);
    } on DioException catch (e) {
      _handleRunConflict(e, fallback: fallback);
    } catch (_) {
      if (mounted) AppSnack.error(context, fallback);
    } finally {
      if (mounted) setState(() => _busyAction = false);
    }
  }

  /// Map the locked-run 409 family to a specific, honest snack (never a generic "oops").
  void _handleRunConflict(DioException e, {required String fallback}) {
    if (!mounted) return;
    switch (_errorCode(e)) {
      case 'run_locked':
        AppSnack.warning(
          context,
          'This run is locked and can no longer be edited.',
        );
        break;
      case 'already_paid':
        AppSnack.warning(
          context,
          'A paid run cannot be reopened — payment is irreversible.',
        );
        break;
      case 'not_finalized':
        AppSnack.warning(context, 'Finalize the run first.');
        break;
      case 'already_finalized':
        AppSnack.info(context, 'This run is already finalized.');
        break;
      case 'recompute_required':
        AppSnack.warning(context, 'Recompute the run before finalizing.');
        break;
      case 'recompute_required_after_period_close':
        AppSnack.warning(
          context,
          'The period has just closed. Recompute once more, review the final attendance, then finalize.',
        );
        break;
      case 'payroll_inputs_changed_retry_recompute':
        AppSnack.warning(
          context,
          'Attendance or payroll setup changed during calculation. Recompute again to use one consistent snapshot.',
        );
        break;
      case 'payroll_period_not_closed':
        AppSnack.warning(
          context,
          'This is still a projected period. Finalize becomes available after the period closes.',
        );
        break;
      case 'no_payroll_lines':
        AppSnack.warning(
          context,
          'There are no calculated employee lines to finalize.',
        );
        break;
      case 'monthly_period_must_be_calendar_month':
      case 'compoff_assignment_required':
      case 'compoff_leave_type_unavailable':
      case 'compoff_assignments_not_migrated':
      case 'compoff_leave_balance_not_migrated':
      case 'flex_leave_assignments_not_migrated':
      case 'adjustments_not_migrated':
        AppSnack.warning(context, _payrollErrorMessage(_errorCode(e)));
        break;
      default:
        AppSnack.error(context, fallback);
    }
  }

  Future<bool?> _confirm({
    required String title,
    required String body,
    required String confirmLabel,
    required AppButtonVariant variant,
  }) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: ctx.colors.surface,
        title: Text(title),
        content: Text(body),
        actions: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.tertiary,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          AppButton(
            label: confirmLabel,
            variant: variant,
            keepLabelOnMobile: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
  }

  // ── header actions ──────────────────────────────────────────────────────────────
  Future<void> _pickDateRange() async {
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      title: 'Payroll period',
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 2, 12, 31),
      initialRange: DateTimeRange(start: _from, end: _to),
    );
    if (picked == null) return;
    setState(() {
      _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
    });
  }

  // ── helpers ──────────────────────────────────────────────────────────────────────
  // `_ymd` is API-payload-only; every VISIBLE date renders via the canonical
  // `formatDate` (§4.7 — never a hand-rolled `_fmtYmd`/`_fmtTs` in a widget).
  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String? _errorCode(DioException e) {
    final data = e.response?.data;
    return data is Map ? data['error']?.toString() : null;
  }

  String _payrollErrorMessage(String? code) => switch (code) {
    'monthly_period_must_be_calendar_month' =>
      'Monthly-paid employees require a complete calendar month. Select the first through the last day of one month.',
    'invalid_payroll_group' =>
      'The selected payroll group is inactive or unavailable. Choose another group.',
    'compoff_assignment_required' =>
      'Comp-off is selected, but at least one employee is not assigned the active Comp Off leave type.',
    'compoff_leave_type_unavailable' =>
      'Create and activate the Comp Off leave type before using comp-off payroll treatment.',
    'not_migrated' ||
    'compoff_assignments_not_migrated' ||
    'compoff_leave_balance_not_migrated' ||
    'flex_leave_assignments_not_migrated' ||
    'adjustments_not_migrated' =>
      'The payroll migration has not been run on the server yet — the owner must run it before payroll can start.',
    'no_branch_assigned' =>
      'Your account is not assigned to a branch, so payroll cannot resolve one. Pick a branch above, or assign your account to one.',
    'branch_not_found' =>
      'The selected branch is unavailable. Choose another branch.',
    'range_too_large' =>
      'Choose a shorter payroll period (maximum about two months).',
    'payroll_inputs_changed_retry_recompute' =>
      'Attendance or payroll setup changed during calculation. Retry recompute for a consistent snapshot.',
    // Surface the real backend code (admin-facing) instead of a blind "try again",
    // so an unmapped failure is diagnosable rather than silently generic.
    _ =>
      code == null
          ? 'Could not load the payroll run. Please try again — if it persists, the payroll migration may not have been run on the server.'
          : 'Could not load the payroll run ($code). Please try again.',
  };

  bool _isPeriodOpen(PayrollRun run) {
    final end = DateTime.tryParse(run.periodEnd);
    if (end == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    return !DateTime(end.year, end.month, end.day).isBefore(today);
  }

  String get _rangeLabel => '${formatDate(_from)} → ${formatDate(_to)}';

  String _empName(String? userId) {
    if (userId == null) return 'Former employee';
    final u = _empById[userId];
    return (u != null && u.name.isNotEmpty) ? u.name : 'Employee';
  }

  String _empCode(String? userId) {
    final u = userId == null ? null : _empById[userId];
    return u?.empCode ?? '';
  }

  String _empBranch(String? userId) {
    final u = userId == null ? null : _empById[userId];
    return u?.branchName ?? '';
  }

  // ── filtered + paged lines ────────────────────────────────────────────────────
  List<PayrollRunLine> get _filteredLines {
    final q = _searchController.text.trim().toLowerCase();
    if (q.isEmpty) return _lines;
    return _lines.where((l) {
      final hay = [
        _empName(l.userId),
        _empCode(l.userId),
        _empBranch(l.userId),
      ].join(' ').toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  int get _pageCount {
    final n = _filteredLines.length;
    return n == 0 ? 1 : ((n - 1) ~/ _kPageSize) + 1;
  }

  List<PayrollRunLine> get _pagedLines {
    final all = _filteredLines;
    final start = (_page - 1) * _kPageSize;
    if (start >= all.length) return const [];
    final end = (start + _kPageSize).clamp(0, all.length);
    return all.sublist(start, end);
  }

  // ── build ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'process-payroll',
      child: Builder(
        builder: (context) => ListView(
          // The page gutter and the body's top pad now live on the two keyed
          // blocks below, so the scroll view keeps only its tail.
          padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
          children: [
            AttendanceContent(
              // The shared frame's own inset is the app-wide compact gutter
              // banded on 900 — the scheme this contract replaced. Switched off
              // here and spent inside the header / body blocks instead, so the
              // page is never inset twice.
              horizontalPadding: 0,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    key: processPayrollHeaderKey,
                    // Gutter both sides, the body's top pad above the title and
                    // the body's section gap below it.
                    padding: context.workforceHeaderPadding,
                    child: AttendancePageHeader(
                      icon: Icons.point_of_sale_outlined,
                      title: 'Run payroll',
                      trailingWidth: context.isCompact ? 104 : 170,
                      trailingStackBreakpoint: 0,
                      trailing: AppButton(
                        label: context.isCompact ? 'Setup' : 'Payroll setup',
                        icon: Icons.hub_outlined,
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        onPressed: _openPayrollWorkspace,
                      ),
                    ),
                  ),
                  Padding(
                    key: processPayrollBodyKey,
                    // The same gutter, repeated. The header already spent the
                    // top pad, so the body opens at zero and closes on the
                    // bottom pad.
                    padding: context.workforceBodyPadding,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _headerControls(),
                        const SizedBox(height: AppSpacing.lg),
                        // Approved W6 banner. The irreversible step is MARK
                        // PAID, not finalize, and the code only said so in an
                        // error snack after the attempt
                        // (finalized_payroll_page.dart:296). Said before.
                        const AppInlineNotice(
                          title:
                              'Finalizing can be undone. Marking a run paid cannot.',
                          message:
                              'A finalized run can be reopened while it is still being '
                              'checked. Once it is marked paid it is a permanent record, '
                              'and a correction is carried in a later run instead — as an '
                              'arrears entry if you owe more, as a deduction if you paid '
                              'too much.',
                          tone: AppInlineNoticeTone.warning,
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        _body(context),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openPayrollWorkspace() async {
    final route = await showPayrollWorkspaceSheet(context);
    if (!mounted || route == null) return;
    await context.push(route);
  }

  // ── header: type + group/branch + period + Search ─────────────────────────────
  Widget _headerControls() {
    final isCompact = context.isCompact;
    return HrmsClaySurface(
      key: processPayrollControlsKey,
      padding: const EdgeInsets.all(AppSpacing.lg),
      tone: HrmsClayTone.lilac,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isCompact) ...[
            _typeSelect(),
            const SizedBox(height: AppSpacing.md),
            if (_isAdmin) ...[
              _branchSelect(),
              const SizedBox(height: AppSpacing.md),
            ],
            _groupSelect(),
            const SizedBox(height: AppSpacing.md),
            _periodButton(),
            const SizedBox(height: AppSpacing.md),
            _searchButton(fullWidth: true),
          ] else ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: _typeSelect()),
                const SizedBox(width: AppSpacing.md),
                if (_isAdmin) ...[
                  Expanded(child: _branchSelect()),
                  const SizedBox(width: AppSpacing.md),
                ],
                Expanded(child: _groupSelect()),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Expanded(child: _periodButton()),
                const SizedBox(width: AppSpacing.md),
                _searchButton(),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _typeSelect() => AppSearchableSelect<String>(
    value: _type,
    label: 'Payroll type',
    icon: Icons.payments_outlined,
    items: [for (final t in _kPayrollTypes) AppSearchableItem(t, t)],
    onChanged: (v) => setState(() => _type = v ?? _kPayrollTypes.first),
  );

  Widget _branchSelect() => AppSearchableSelect<String?>(
    value: _branchId,
    label: 'Branch',
    icon: Icons.apartment_outlined,
    items: [
      const AppSearchableItem<String?>(null, 'All branches'),
      for (final b in _branches) AppSearchableItem<String?>(b.id, b.name),
    ],
    onChanged: (v) => setState(() => _branchId = v),
  );

  Widget _groupSelect() => AppSearchableSelect<String?>(
    value: _groupId,
    label: 'Payroll group',
    icon: Icons.workspaces_outline,
    items: [
      const AppSearchableItem<String?>(null, 'All groups'),
      for (final g in _groups) AppSearchableItem<String?>(g.id, g.name),
    ],
    onChanged: (v) => setState(() => _groupId = v),
  );

  Widget _periodButton() => Tooltip(
    message: _rangeLabel,
    child: AppButton(
      label: _rangeLabel,
      // On the narrowest supported phones the date VALUE is more useful than
      // repeating the calendar glyph; reclaim that width so both endpoints
      // remain visible instead of ending in an ellipsis.
      icon: MediaQuery.sizeOf(context).width <= 360
          ? null
          : Icons.date_range_rounded,
      variant: AppButtonVariant.secondary,
      keepLabelOnMobile: true,
      fullWidth: context.isCompact,
      onPressed: _pickDateRange,
    ),
  );

  Widget _searchButton({bool fullWidth = false}) => Tooltip(
    message:
        "Loads this period's run — creates a new draft if none exists yet.",
    child: AppButton(
      label: 'Load run',
      icon: Icons.play_arrow_rounded,
      loading: _state == _RunState.loading,
      keepLabelOnMobile: true,
      fullWidth: fullWidth,
      onPressed: _state == _RunState.loading ? null : _search,
    ),
  );

  // ── body: the six states ──────────────────────────────────────────────────────
  Widget _body(BuildContext context) {
    switch (_state) {
      case _RunState.initial:
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: EmptyState(
            icon: Icons.event_note_outlined,
            title: 'Pick a period to start',
            message:
                'Choose the payroll type, branch / group and period above, then tap Load run '
                "to open or create this month's run.",
          ),
        );
      case _RunState.loading:
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: BrandLoadingView(),
        );
      case _RunState.error:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: EmptyState(
            icon: Icons.cloud_off_outlined,
            title: 'Could not load the run',
            message: _errorMessage ?? 'Please try again.',
            actionLabel: 'Retry',
            onAction: _search,
          ),
        );
      case _RunState.success:
        return _runView(context);
    }
  }

  Widget _runView(BuildContext context) {
    final run = _run!;
    final searchActive = _searchController.text.trim().isNotEmpty;
    final hasLines = _lines.isNotEmpty;
    final filtered = _filteredLines;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _runHeader(run),
        const SizedBox(height: AppSpacing.md),
        PayrollCycleStepper(
          currentStep: _cycleStep(run, hasLines),
          allComplete: run.isPaid,
        ),
        if (run.isLocked) ...[
          const SizedBox(height: AppSpacing.md),
          _lockBanner(run),
        ] else if (_isPeriodOpen(run)) ...[
          const SizedBox(height: AppSpacing.md),
          _projectedBanner(),
        ],
        const SizedBox(height: AppSpacing.md),
        _actionBar(run),
        if (run.totals.excluded.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          _excludedBanner(run),
        ],
        const SizedBox(height: AppSpacing.md),
        // The PERSISTENT totals band — count + sum(Net Payable), ALWAYS visible (D6.1).
        _totalsBand(context, run),
        const SizedBox(height: AppSpacing.md),
        if (hasLines && !context.useDataTable) ...[
          _searchField(),
          const SizedBox(height: AppSpacing.md),
        ],
        if (!hasLines)
          // State 3: resolved-but-zero-employees, WITH a reason.
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: EmptyState(
              title: 'No employees in this run',
              message:
                  'No active employees with a salary and a resolvable payroll group fall in the '
                  'selected branch / group for this period.',
            ),
          )
        else if (filtered.isEmpty && searchActive)
          // State 4: no-search-results (distinct from the empty run above).
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: EmptyState(
              title: 'No matching employees',
              message: 'Try a different employee name, code, or branch.',
              actionLabel: 'Clear search',
              onAction: () => setState(() {
                _searchController.clear();
                _page = 1;
                _compactVisibleCount = _kPageSize;
              }),
            ),
          )
        else
          context.useDataTable
              ? _DesktopRegister(
                  lines: _pagedLines,
                  name: _empName,
                  code: _empCode,
                  branch: _empBranch,
                  onPreview: _showPreview,
                  page: _page,
                  pageCount: _pageCount,
                  totalRecords: filtered.length,
                  onPage: (p) => setState(() => _page = p),
                  controlBand: _searchField(),
                )
              : _mobileCards(filtered),
      ],
    );
  }

  Widget _runHeader(PayrollRun run) {
    final colors = context.colors;
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${run.type ?? 'Payroll'} · ${formatDate(run.periodStart)} → ${formatDate(run.periodEnd)}',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                run.isAllBranch
                    ? 'All branches'
                    : (_branchName(run.branchId) ?? 'One branch'),
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        _statusChip(run),
      ],
    );
  }

  String? _branchName(String? id) {
    if (id == null) return null;
    for (final b in _branches) {
      if (b.id == id) return b.name;
    }
    return null;
  }

  Widget _statusChip(PayrollRun run) {
    final (
      AppChipVariant variant,
      IconData icon,
      String label,
    ) = run.isDraft && _isPeriodOpen(run)
        ? (
            AppChipVariant.info,
            Icons.schedule_rounded,
            'Projected · period open',
          )
        : switch (run.status) {
            'paid' => (AppChipVariant.success, Icons.verified_rounded, 'Paid'),
            'finalized' => (
              AppChipVariant.warning,
              Icons.lock_rounded,
              'Finalized — locked',
            ),
            'draft' => (AppChipVariant.neutral, Icons.edit_outlined, 'Draft'),
            _ => (
              AppChipVariant.neutral,
              Icons.info_outline_rounded,
              run.status,
            ),
          };
    return AppChip(label: label, variant: variant, icon: icon);
  }

  /// Maps the run's live state to its position in the 6-step payroll cycle
  /// (Scope · Attendance · Calculate · Review · Finalize · Pay). Scope +
  /// Attendance are implicitly done once a run exists for the chosen scope.
  int _cycleStep(PayrollRun run, bool hasLines) {
    if (run.isPaid) return 6; // Pay done → allComplete handles the checks
    if (run.isFinalized) return 6; // finalized → waiting at Pay
    if (!hasLines) return 3; // draft, not computed → Calculate
    if (_isPeriodOpen(run)) return 4; // computed but period open → Review only
    return 5; // computed + period closed → ready to Finalize
  }

  Widget _projectedBanner() {
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      accent: AppColors.primary,
      radius: AppRadius.md,
      compact: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.schedule_rounded,
            size: 18,
            color: AppColors.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'Projected / to date. Attendance can still change, so you may recompute but cannot finalize until the period has closed.',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                height: 1.35,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The "Finalized by … on …" (+ "Paid by … on …") attribution banner (D7.2) — shown on a
  /// LOCKED run, paired with a lock icon so the state never reads by colour alone (§5.4).
  Widget _lockBanner(PayrollRun run) {
    final colors = context.colors;
    final lines = <String>[
      if (run.isLocked && run.finalizedAt != null)
        'Finalized by ${_empName(run.finalizedBy)} on ${formatDate(run.finalizedAt)}',
      if (run.isPaid && run.paidAt != null)
        'Paid by ${_empName(run.paidBy)} on ${formatDate(run.paidAt)}',
    ];
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      tone: HrmsClayTone.lilac,
      radius: AppRadius.md,
      compact: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 18,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in lines)
                  Text(
                    l,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                if (lines.isEmpty)
                  Text(
                    'This run is locked — read-only.',
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _excludedBanner(PayrollRun run) {
    final colors = context.colors;
    final excluded = run.totals.excluded;
    const maxShown = 12;
    final shown = excluded.take(maxShown).toList();
    final remaining = excluded.length - shown.length;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      accent: AppColors.warning,
      radius: AppRadius.md,
      compact: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.person_off_outlined,
                size: 18,
                color: AppColors.warning,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '${excluded.length} employee${excluded.length == 1 ? '' : 's'} skipped — '
                  'set them up to include them in this run',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final e in shown) _excludedRow(e),
          if (remaining > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4, left: 26),
              child: Text(
                '+$remaining more need setup',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// One skipped employee, rendered as a tappable "fix it" row — a bare reason
  /// is not enough; the admin needs a one-tap path to the exact setup screen
  /// (Compensation for a missing/ambiguous salary, Payroll Groups for no group).
  Widget _excludedRow(ExcludedEmployee e) {
    final colors = context.colors;
    final uid = e.userId;
    String? route;
    String? label;
    if (e.reason == 'no_group') {
      route = '/app/payroll-groups?source=payroll';
      label = 'Fix group';
    } else if (e.reason == 'no_active_payable_span' &&
        uid != null &&
        uid.isNotEmpty) {
      // Cause is join/leave dates (no active day in the period), not pay —
      // send to the employee profile, not the Compensation tab.
      route = '/app/users/$uid?source=payroll';
      label = 'Check dates';
    } else if (uid != null && uid.isNotEmpty) {
      route = '/app/users/$uid?tab=compensation&source=payroll';
      label =
          (e.reason == 'compensation_change_in_period' ||
              e.reason == 'compensation_not_cover_period')
          ? 'Review pay'
          : 'Set salary';
    }
    return InkWell(
      onTap: route == null ? null : () => context.push(route!),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 2),
        child: Row(
          children: [
            const SizedBox(width: 24),
            Expanded(
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: e.name.isEmpty ? 'Employee' : e.name,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    TextSpan(
                      text: '   ${e.reasonLabel}',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (label != null) ...[
              const SizedBox(width: AppSpacing.sm),
              Text(
                label,
                style: const TextStyle(
                  color: AppColors.primary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Icon(
                Icons.chevron_right_rounded,
                size: 16,
                color: AppColors.primary,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _totalsBand(BuildContext context, PayrollRun run) {
    final colors = context.colors;
    final netSurface = context.hrmsClay.semanticSurface(AppColors.primary);
    final netInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: netSurface,
          )
        : AppColors.primary;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      accent: AppColors.primary,
      radius: AppRadius.md,
      compact: true,
      child: Row(
        children: [
          Expanded(
            child: _totalCell(
              'Employees',
              '${run.totals.employeeCount}',
              colors.textPrimary,
            ),
          ),
          Container(width: 1, height: 36, color: colors.softBorder),
          Expanded(
            child: _totalCell(
              'Net payable',
              '₹${inr(run.totals.netPayable)}',
              netInk,
            ),
          ),
        ],
      ),
    );
  }

  Widget _totalCell(String label, String value, Color valueColor) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            style: TextStyle(
              color: valueColor,
              fontSize: context.prominentValueSize,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }

  // ── action bar: Recompute (draft) / Finalize / Definalize / Pay / Generate ────
  Widget _actionBar(PayrollRun run) {
    final actions = <Widget>[];
    if (run.isDraft && _isAdmin) {
      actions.add(
        AppButton(
          label: 'Recompute',
          icon: Icons.refresh_rounded,
          variant: AppButtonVariant.secondary,
          loading: _recomputing,
          onPressed: _recomputing ? null : _recompute,
        ),
      );
      if (_isPeriodOpen(run)) {
        actions.add(
          const AppButton(
            label: 'Period still open',
            icon: Icons.schedule_rounded,
            keepLabelOnMobile: true,
            onPressed: null,
          ),
        );
      } else {
        actions.add(
          AppButton(
            label: 'Finalize',
            icon: Icons.lock_rounded,
            loading: _busyAction,
            onPressed: _busyAction ? null : _finalize,
          ),
        );
      }
    }
    if (run.isFinalized && _isAdmin) {
      actions.add(
        AppButton(
          label: 'Definalize',
          icon: Icons.lock_open_rounded,
          variant: AppButtonVariant.secondary,
          loading: _busyAction,
          onPressed: _busyAction ? null : _definalize,
        ),
      );
      actions.add(
        AppButton(
          label: 'Mark as paid',
          icon: Icons.verified_rounded,
          loading: _busyAction,
          onPressed: _busyAction ? null : _pay,
        ),
      );
    }
    if (run.isLocked && _isAdmin) {
      actions.add(
        AppButton(
          label: 'Generate payslips',
          icon: Icons.receipt_long_outlined,
          variant: AppButtonVariant.secondary,
          loading: _busyAction,
          onPressed: _busyAction ? null : _generatePayslips,
        ),
      );
    }
    if (run.isLocked) {
      // The payout CSV reflects PERSISTED net_payable — only available once finalized or paid.
      actions.add(
        AppButton(
          label: _busyDownload ? 'Preparing…' : 'Download',
          icon: Icons.download_rounded,
          variant: AppButtonVariant.secondary,
          loading: _busyDownload,
          forceIconOnly: context.isCompact,
          onPressed: _busyDownload ? null : _downloadPayoutCsv,
        ),
      );
    }
    if (actions.isEmpty) return const SizedBox.shrink();
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: actions,
    );
  }

  Widget _searchField() {
    return AttendanceSearchField(
      controller: _searchController,
      hintText: 'Search employee, code, branch…',
    );
  }

  // ── mobile: per-employee card with tap-to-expand (D6.2) ───────────────────────
  Widget _mobileCards(List<PayrollRunLine> allLines) {
    final visible = _compactVisibleCount.clamp(0, allLines.length);
    final lines = allLines.take(visible);
    final hasMore = visible < allLines.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final l in lines) ...[
          _PayrollLineCard(
            line: l,
            name: _empName(l.userId),
            code: _empCode(l.userId),
            branch: _empBranch(l.userId),
            onPreview: () => _showPreview(l),
          ),
          const SizedBox(height: AppSpacing.sm),
        ],
        const SizedBox(height: AppSpacing.xs),
        if (hasMore)
          Center(
            child: AppButton(
              label: 'Load more',
              icon: Icons.expand_more_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              onPressed: () => setState(
                () => _compactVisibleCount = (_compactVisibleCount + _kPageSize)
                    .clamp(0, allLines.length),
              ),
            ),
          )
        else
          Center(
            child: Text(
              '${allLines.length} employee${allLines.length == 1 ? '' : 's'}',
              style: TextStyle(
                color: context.colors.textTertiary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
      ],
    );
  }

  // ── per-line Preview (exact inr() detail — D6.3) ──────────────────────────────
  Future<void> _showPreview(PayrollRunLine l) async {
    final shouldAdjust = await showAppSideSheet<bool>(
      context,
      child: _PreviewSheet(
        line: l,
        name: _empName(l.userId),
        code: _empCode(l.userId),
        branch: _empBranch(l.userId),
        canAdjust: _run?.isDraft == true && l.userId != null,
      ),
    );
    if (shouldAdjust != true || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _adjustLine(l);
    });
  }

  Future<void> _adjustLine(PayrollRunLine line) async {
    final run = _run;
    final userId = line.userId;
    if (run == null || !run.isDraft || userId == null) return;
    final payrollApi = context.read<PayrollRunApi>();
    final label = [
      if (_empCode(userId).isNotEmpty) _empCode(userId),
      _empName(userId),
    ].join(' · ');
    final values = await showPayrollLineAdjustmentSheet(
      context,
      line: line,
      employeeLabel: label,
    );
    if (values == null || !mounted) return;
    try {
      await payrollApi.saveAdjustments(
        run.id,
        userId,
        values.map((value) => value.toJson()).toList(),
      );
      final detail = await payrollApi.recompute(run.id);
      if (!mounted) return;
      setState(() {
        _run = detail.run;
        _lines = detail.lines;
        _page = 1;
        _compactVisibleCount = _kPageSize;
      });
      AppSnack.success(
        context,
        values.isEmpty
            ? 'Adjustments cleared and payroll recomputed.'
            : 'Adjustments saved and payroll recomputed.',
        title: 'Draft updated',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      AppSnack.error(context, switch (code) {
        'run_locked' => 'This payroll run is already locked.',
        'adjustments_not_migrated' =>
          'The payroll-adjustments migration is pending.',
        _ => 'Could not save the adjustments. Please try again.',
      });
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not save the adjustments. Try again.');
      }
    }
  }
}

// ═══════════════════════════════════════════════════════════════════════════════════
// Desktop register — frozen Employee column + bounded horizontal scroll + footer pager
// ═══════════════════════════════════════════════════════════════════════════════════

class _DesktopRegister extends StatefulWidget {
  const _DesktopRegister({
    required this.lines,
    required this.name,
    required this.code,
    required this.branch,
    required this.onPreview,
    required this.page,
    required this.pageCount,
    required this.totalRecords,
    required this.onPage,
    required this.controlBand,
  });

  final List<PayrollRunLine> lines;
  final String Function(String?) name;
  final String Function(String?) code;
  final String Function(String?) branch;
  final void Function(PayrollRunLine) onPreview;
  final int page;
  final int pageCount;
  final int totalRecords;
  final void Function(int) onPage;
  final Widget controlBand;

  @override
  State<_DesktopRegister> createState() => _DesktopRegisterState();
}

class _DesktopRegisterState extends State<_DesktopRegister> {
  final ScrollController _hScroll = ScrollController();

  static const double _empCodeColWidth = 118;
  static const double _empNameColWidth = 184;
  static const double _branchColWidth = 142;
  static const double _identityWidth =
      _empCodeColWidth + _empNameColWidth + _branchColWidth;
  static const double _numColWidth = 92;
  // Keep atomic day headers readable (especially "Off-wkd" / "Paid leave").
  // The data region already owns horizontal scrolling, so squeezing labels into
  // ellipses saves no page space and makes the payroll table harder to scan.
  static const double _dayColWidth = 86;
  static const double _previewColWidth = 60;
  // Canonical registry geometry (Organisation overview contract): 54px solid
  // brand header, roomy uniform 74px rows.
  static const double _rowHeight = 74;
  static const double _headerHeight = 54;

  // The §2.4 columns after the three frozen, atomic identity columns.
  static const _dayCols = <String>[
    'Full',
    'Half',
    'Off',
    'Off-wkd',
    'Paid leave',
    'Paid',
    'Unpaid',
  ];
  // Day 7/9: Arrears (typed earning) sits in Earnings; Loan recov. (typed deduction) sits in
  // Deductions — each its OWN column, never folded into Other earn / Other ded (R3). Overtime is
  // now a REAL payout column (Day 9 / R2).
  static const _moneyCols = <String>[
    'Daily wage',
    'Gross',
    'Earned',
    'Arrears',
    'Other earn',
    'Overtime',
    'Extras',
    'Gross earn',
    'Statutory',
    'TDS',
    'Penalties',
    'Other ded',
    'Loan recov.',
    'Net payable',
  ];

  @override
  void dispose() {
    _hScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final scrollWidth =
        _dayCols.length * _dayColWidth +
        _moneyCols.length * _numColWidth +
        _previewColWidth;
    return HrmsClaySurface(
      key: const Key('payroll-desktop-table-shell'),
      clip: Clip.antiAlias,
      child: Column(
        children: [
          Container(
            key: const Key('payroll-desktop-control-band'),
            width: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: colors.softBorder)),
            ),
            child: widget.controlBand,
          ),
          SizedBox(
            key: const Key('payroll-desktop-register'),
            height: _headerHeight + widget.lines.length * _rowHeight,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Frozen atomic identity columns, always ordered Emp code, name,
                // branch. No combined slash/dot/newline identity cell.
                SizedBox(
                  width: _identityWidth,
                  child: Column(
                    children: [
                      SizedBox(
                        height: _headerHeight,
                        child: Row(
                          children: [
                            _identityHeader('Emp code', _empCodeColWidth),
                            _identityHeader('Employee name', _empNameColWidth),
                            _identityHeader('Branch', _branchColWidth),
                          ],
                        ),
                      ),
                      for (var i = 0; i < widget.lines.length; i++)
                        _identityRow(widget.lines[i], i),
                    ],
                  ),
                ),
                VerticalDivider(width: 1, color: colors.divider),
                // The bounded horizontally-scrolled money grid. On ultra-wide
                // screens the grid stretches to the viewport so the brand
                // header band and zebra rows always reach the shell edge.
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => SingleChildScrollView(
                      controller: _hScroll,
                      scrollDirection: Axis.horizontal,
                      child: SizedBox(
                        width: math.max(scrollWidth, constraints.maxWidth),
                        child: Column(
                          children: [
                            _gridHeader(),
                            for (var i = 0; i < widget.lines.length; i++)
                              _gridRow(widget.lines[i], i),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          // Shared large-screen table footer (§3.2 / registry §2.2) — inside the
          // table shell, immediately after the rows; it paints its own top border.
          AppTablePaginationFooter(
            page: widget.page,
            pageCount: widget.pageCount,
            totalRecords: widget.totalRecords,
            onPageChanged: widget.onPage,
          ),
        ],
      ),
    );
  }

  Widget _identityHeader(String label, double width) {
    final colors = context.colors;
    return SizedBox(
      width: width,
      child: Container(
        height: _headerHeight,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
        decoration: BoxDecoration(
          color: AppTableColors.header(colors),
          border: Border(bottom: BorderSide(color: colors.softBorder)),
        ),
        child: Text(
          label.toUpperCase(),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: AppTableColors.headerInk,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
      ),
    );
  }

  Widget _identityRow(PayrollRunLine l, int index) {
    final colors = context.colors;
    final code = widget.code(l.userId);
    final branch = widget.branch(l.userId);
    return Container(
      height: _rowHeight,
      color: AppTableColors.row(colors, index),
      child: Row(
        children: [
          _identityCell(code.isEmpty ? '—' : code, _empCodeColWidth),
          _identityCell(
            widget.name(l.userId),
            _empNameColWidth,
            emphasise: true,
          ),
          _identityCell(branch.isEmpty ? '—' : branch, _branchColWidth),
        ],
      ),
    );
  }

  Widget _identityCell(String value, double width, {bool emphasise = false}) {
    final colors = context.colors;
    return Container(
      width: width,
      height: _rowHeight,
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      // No per-cell vertical hairlines — the canonical table shells keep an
      // unbroken header band and rely on padding to separate columns; the
      // frozen/grid boundary keeps its single VerticalDivider.
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: Text(
        value,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: emphasise ? colors.textPrimary : colors.textSecondary,
          fontSize: emphasise ? 13 : 11.5,
          fontWeight: emphasise ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
    );
  }

  Widget _gridHeader() {
    final colors = context.colors;
    return Container(
      height: _headerHeight,
      decoration: BoxDecoration(
        color: AppTableColors.header(colors),
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: Row(
        children: [
          for (final c in _dayCols) _headerCell(c, _dayColWidth),
          for (final c in _moneyCols) _headerCell(c, _numColWidth),
          SizedBox(width: _previewColWidth, child: _headerCellInner('')),
        ],
      ),
    );
  }

  Widget _headerCell(String label, double width) =>
      SizedBox(width: width, child: _headerCellInner(label));

  Widget _headerCellInner(String label) {
    return Container(
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Text(
        label.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.right,
        style: const TextStyle(
          color: AppTableColors.headerInk,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0,
        ),
      ),
    );
  }

  Color get _primaryInk => context.isHrmsClay
      ? context.hrmsClay.semanticInk(
          AppColors.primary,
          background: context.hrmsClay.porcelain,
        )
      : AppColors.primary;

  Widget _gridRow(PayrollRunLine l, int index) {
    final colors = context.colors;
    final statutory = l.epf + l.esi + l.pt;
    return Container(
      height: _rowHeight,
      decoration: BoxDecoration(
        color: AppTableColors.row(colors, index),
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: Row(
        children: [
          // Day-breakdown ints.
          _intCell(l.fullDays),
          _intCell(l.halfDays),
          _intCell(l.offDays),
          _intCell(l.offDaysWorked),
          _intCell(l.paidLeaveDays),
          _intCell(l.paidDays),
          _intCell(l.unpaidDays),
          // Money — compact in cells (D6.3).
          _moneyCell(l.dailyWage),
          _moneyCell(l.grossWages),
          _moneyCell(l.earnedWages),
          _moneyCell(l.arrearsPaid),
          _moneyCell(l.otherEarnings),
          _moneyCell(l.overtime),
          _moneyCell(l.extras),
          _moneyCell(l.grossEarnings),
          _moneyCell(statutory),
          _moneyCell(l.tds),
          _moneyCell(l.penalties),
          _moneyCell(l.otherDeductions),
          _moneyCell(l.loanRecovery),
          _moneyCell(l.netPayable, emphasise: true),
          SizedBox(
            width: _previewColWidth,
            child: Center(
              child: IconButton(
                tooltip: 'Preview',
                icon: const Icon(Icons.visibility_outlined, size: 18),
                color: _primaryInk,
                onPressed: () => widget.onPreview(l),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _intCell(num v) {
    final colors = context.colors;
    return SizedBox(
      width: _dayColWidth,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Align(
          alignment: Alignment.centerRight,
          child: Text(
            v == 0 ? '·' : _formatPayrollDays(v),
            style: TextStyle(
              color: v == 0 ? colors.textTertiary : colors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }

  Widget _moneyCell(num v, {bool emphasise = false}) {
    final colors = context.colors;
    return SizedBox(
      width: _numColWidth,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Align(
          alignment: Alignment.centerRight,
          child: Tooltip(
            message: '₹${inr(v)}', // exact grouped value on hover (D6.3)
            child: Text(
              formatCompactMoney(v),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: emphasise ? _primaryInk : colors.textPrimary,
                fontSize: 12.5,
                fontWeight: emphasise ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════════════
// Mobile pager (load-more style footer, no data table — §3.2)
// ═══════════════════════════════════════════════════════════════════════════════════

// ═══════════════════════════════════════════════════════════════════════════════════
// Mobile per-employee card (collapsed headline + tap-to-expand Earnings/Deductions)
// ═══════════════════════════════════════════════════════════════════════════════════

class _PayrollLineCard extends StatefulWidget {
  const _PayrollLineCard({
    required this.line,
    required this.name,
    required this.code,
    required this.branch,
    required this.onPreview,
  });

  final PayrollRunLine line;
  final String name;
  final String code;
  final String branch;
  final VoidCallback onPreview;

  @override
  State<_PayrollLineCard> createState() => _PayrollLineCardState();
}

class _PayrollLineCardState extends State<_PayrollLineCard> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l = widget.line;
    final statutory = l.epf + l.esi + l.pt;
    return HrmsClaySurface(
      clip: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _expanded = !_expanded),
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          widget.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 14.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (widget.code.isNotEmpty ||
                            widget.branch.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            [
                              if (widget.code.isNotEmpty) widget.code,
                              if (widget.branch.isNotEmpty) widget.branch,
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          'P ${_formatPayrollDays(l.paidDays)} · A ${_formatPayrollDays(l.unpaidDays)} · Leave ${_formatPayrollDays(l.paidLeaveDays)}',
                          style: TextStyle(
                            color: colors.textTertiary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'NET PAYABLE',
                        style: TextStyle(
                          color: colors.textTertiary,
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '₹${inr(l.netPayable)}',
                        style: TextStyle(
                          color: context.isHrmsClay
                              ? context.hrmsClay.semanticInk(
                                  AppColors.primary,
                                  background: context.hrmsClay.porcelain,
                                )
                              : AppColors.primary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                  Icon(
                    _expanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: colors.textTertiary,
                  ),
                ],
              ),
            ),
          ),
          if (_expanded)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Divider(height: 1, color: colors.divider),
                  const SizedBox(height: AppSpacing.sm),
                  _groupLabel('Earnings'),
                  _kv('Gross wages', l.grossWages),
                  _kv('Earned wages', l.earnedWages),
                  // Day 7: arrears paid — its OWN labelled row, not folded into other earnings.
                  if (l.arrearsPaid != 0) _kv('Arrears paid', l.arrearsPaid),
                  _kv('Other earnings', l.otherEarnings),
                  // Day 9: real OT payout (no longer "tracked, not paid"); show tracked minutes.
                  _kv('Overtime', l.overtime, hint: _otMinutesHint(l)),
                  _kv('Extras', l.extras),
                  _kv('Gross earnings', l.grossEarnings, bold: true),
                  const SizedBox(height: AppSpacing.sm),
                  _groupLabel('Deductions'),
                  _kv('EPF', l.epf),
                  _kv('ESI', l.esi),
                  _kv('Professional tax', l.pt),
                  _kv('Statutory total', statutory, bold: true),
                  _kv('TDS', l.tds),
                  _kv('Penalties', l.penalties),
                  _kv('Other deductions', l.otherDeductions),
                  // Day 7: loan/advance EMI recovered this run — its OWN labelled deduction row.
                  if (l.loanRecovery != 0)
                    _kv('Loan recovery (EMI)', l.loanRecovery),
                  const SizedBox(height: AppSpacing.sm),
                  Divider(height: 1, color: colors.divider),
                  const SizedBox(height: AppSpacing.sm),
                  _kv('Net payable', l.netPayable, bold: true, accent: true),
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerRight,
                    child: AppButton(
                      label: 'Preview',
                      icon: Icons.visibility_outlined,
                      variant: AppButtonVariant.secondary,
                      keepLabelOnMobile: true,
                      onPressed: widget.onPreview,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _groupLabel(String label) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Text(
        label.toUpperCase(),
        style: TextStyle(
          color: colors.textTertiary,
          fontSize: 10.5,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }

  Widget _kv(
    String label,
    num value, {
    bool bold = false,
    bool accent = false,
    String? hint,
  }) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 13,
                      fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (hint != null && hint.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Text(
                    hint,
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
          Text(
            '₹${inr(value)}',
            style: TextStyle(
              color: accent
                  ? (context.isHrmsClay
                        ? context.hrmsClay.semanticInk(
                            AppColors.primary,
                            background: context.hrmsClay.porcelain,
                          )
                        : AppColors.primary)
                  : colors.textPrimary,
              fontSize: 13.5,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// "· N min tracked" beside the OT amount (Day 9) — the minutes that produced the payout, frozen
  /// in the line snapshot. Empty when none tracked (no clutter on a no-OT line).
  static String _otMinutesHint(PayrollRunLine l) {
    final mins = l.overtimeMinutes;
    return mins <= 0 ? '' : '· ${mins.toStringAsFixed(0)} min';
  }
}

// ═══════════════════════════════════════════════════════════════════════════════════
// Preview sheet — exact grouped inr() detail (D6.3), reachable on desktop + mobile
// ═══════════════════════════════════════════════════════════════════════════════════

class _PreviewSheet extends StatelessWidget {
  const _PreviewSheet({
    required this.line,
    required this.name,
    required this.code,
    required this.branch,
    required this.canAdjust,
  });

  final PayrollRunLine line;
  final String name;
  final String code;
  final String branch;
  final bool canAdjust;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final l = line;
    final statutory = l.epf + l.esi + l.pt;
    final compensation = _map(l.snapshot['compensation']);
    final payBasis =
        (l.snapshot['pay_basis'] ?? compensation['pay_basis'] ?? 'monthly')
            .toString();
    final rateAmount = _snapshotNum(
      l.snapshot,
      'rate_amount',
      fallback: compensation['rate_amount'],
    );
    final divisor = _snapshotNum(l.snapshot, 'divisor');
    final activeRequiredDays = _snapshotNum(l.snapshot, 'active_required_days');
    final payableRequiredDays = _snapshotNum(
      l.snapshot,
      'payable_required_days',
    );
    final lopDays = _snapshotNum(l.snapshot, 'lop_days');
    final lopDeduction = _snapshotNum(l.snapshot, 'lop_deduction');
    final inactiveProrationDeduction = _snapshotNum(
      l.snapshot,
      'inactive_proration_deduction',
    );
    final flexEntitlement = _snapshotNum(l.snapshot, 'flex_off_entitlement');
    final activeFlexEntitlement = _snapshotNum(
      l.snapshot,
      'active_flex_off_entitlement',
      fallback: flexEntitlement,
    );
    final flexTaken = _snapshotNum(l.snapshot, 'flex_off_taken');
    final unusedFlexWorked = _snapshotNum(l.snapshot, 'unused_flex_off_days');
    final earningApplication = _map(l.snapshot['earning_application']);
    final deductionApplication = _map(l.snapshot['deduction_application']);
    final offDayPay = _snapshotNum(earningApplication, 'off_day_pay');
    final unusedFlexPay = _snapshotNum(
      earningApplication,
      'unused_flex_off_pay',
    );
    final otherEarningAdjustment = _snapshotNum(
      earningApplication,
      'other_earning_adjustment',
    );
    final residualOtherEarning = _snapshotNum(
      earningApplication,
      'residual_legacy_other_earning',
    );
    final incentive = _snapshotNum(
      l.snapshot,
      'incentive',
      fallback: _adjustmentAmount(l, 'incentive'),
    );
    final attendanceFine = _snapshotNum(
      deductionApplication,
      'attendance_fine_applied',
    );
    final manualFine = _snapshotNum(
      deductionApplication,
      'manual_fine_applied',
    );
    final recurringDeduction = _snapshotNum(
      deductionApplication,
      'recurring_legacy_deduction_applied',
    );
    final salaryDeduction = _snapshotNum(
      deductionApplication,
      'salary_deduction_applied',
    );
    final otherAdjustmentDeduction = _snapshotNum(
      deductionApplication,
      'other_adjustment_deduction_applied',
    );
    final netSurface = context.isHrmsClay
        ? context.hrmsClay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.08);
    final netInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: netSurface,
          )
        : AppColors.primary;
    return AppSideSheetScaffold(
      title: name.isEmpty ? 'Payroll preview' : name,
      onClose: () => Navigator.of(context).pop(),
      body: SafeArea(
        top: false,
        bottom: !canAdjust,
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            if (code.isNotEmpty || branch.isNotEmpty) ...[
              Text(
                [
                  if (code.isNotEmpty) code,
                  if (branch.isNotEmpty) branch,
                ].join(' · '),
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
            ],
            _section(context, 'Pay setup', [
              _row(
                context,
                'Pay basis',
                payBasis == 'daily' ? 'Daily rate' : 'Monthly salary',
              ),
              if (rateAmount > 0)
                _row(
                  context,
                  payBasis == 'daily' ? 'Rate per day' : 'Monthly rate',
                  '₹${inr(rateAmount)}',
                ),
              if (divisor > 0)
                _row(context, 'Full salary divisor', _dayText(divisor)),
              if (activeRequiredDays > 0 && activeRequiredDays != divisor)
                _row(
                  context,
                  'Active / to-date required days',
                  _dayText(activeRequiredDays),
                ),
              if (payableRequiredDays > 0 &&
                  payableRequiredDays != activeRequiredDays)
                _row(
                  context,
                  'Payable required days',
                  _dayText(payableRequiredDays),
                ),
              _row(context, 'Daily wage', '₹${inr(l.dailyWage)}'),
              if (lopDays > 0) _row(context, 'LOP days', _dayText(lopDays)),
              if (lopDeduction > 0)
                _row(
                  context,
                  payBasis == 'daily'
                      ? 'Unpaid attendance value'
                      : 'LOP salary deduction',
                  '₹${inr(lopDeduction)}',
                ),
              if (inactiveProrationDeduction > 0)
                _row(
                  context,
                  'Outside active employment period',
                  '₹${inr(inactiveProrationDeduction)}',
                ),
            ]),
            const SizedBox(height: AppSpacing.md),
            _section(context, 'Days', [
              _row(context, 'Full days', '${l.fullDays}'),
              _row(context, 'Half days', '${l.halfDays}'),
              _row(context, 'Week-offs', '${l.offDays}'),
              _row(context, 'Off-days worked', '${l.offDaysWorked}'),
              _row(context, 'Paid leave', _formatPayrollDays(l.paidLeaveDays)),
              _row(context, 'Paid days', _formatPayrollDays(l.paidDays)),
              _row(context, 'Unpaid days', _formatPayrollDays(l.unpaidDays)),
              if (flexEntitlement > 0)
                _row(
                  context,
                  'Flexible off assigned',
                  _dayText(flexEntitlement),
                ),
              if (activeFlexEntitlement > 0 &&
                  activeFlexEntitlement != flexEntitlement)
                _row(
                  context,
                  'Flexible off active/to date',
                  _dayText(activeFlexEntitlement),
                ),
              if (flexTaken > 0)
                _row(context, 'Flexible off taken', _dayText(flexTaken)),
              if (unusedFlexWorked > 0)
                _row(
                  context,
                  'Unused off worked (proved)',
                  _dayText(unusedFlexWorked),
                ),
            ]),
            const SizedBox(height: AppSpacing.md),
            _section(context, 'Earnings', [
              _row(context, 'Gross wages', '₹${inr(l.grossWages)}'),
              _row(context, 'Earned wages', '₹${inr(l.earnedWages)}'),
              if (earningApplication.isEmpty)
                _row(context, 'Other earnings', '₹${inr(l.otherEarnings)}'),
              if (offDayPay > 0)
                _row(context, 'Scheduled off worked pay', '₹${inr(offDayPay)}'),
              if (unusedFlexPay > 0)
                _row(
                  context,
                  'Unused flexible-off pay',
                  '₹${inr(unusedFlexPay)}',
                ),
              if (incentive > 0)
                _row(context, 'Incentive', '₹${inr(incentive)}'),
              // Day 7: arrears paid — its own labelled earnings row (not other earnings).
              if (l.arrearsPaid != 0)
                _row(context, 'Arrears paid', '₹${inr(l.arrearsPaid)}'),
              if (otherEarningAdjustment > 0)
                _row(
                  context,
                  'Other earning adjustment',
                  '₹${inr(otherEarningAdjustment)}',
                ),
              if (residualOtherEarning != 0)
                _row(
                  context,
                  earningApplication['other_earnings_override_applied'] == true
                      ? 'Other earnings override'
                      : 'Other earnings',
                  '₹${inr(residualOtherEarning)}',
                ),
              // Day 9: real OT payout + tracked minutes (no longer "tracked, not paid").
              _row(context, _otLabel(l), '₹${inr(l.overtime)}'),
              _row(context, 'Extras', '₹${inr(l.extras)}'),
              _row(
                context,
                'Gross earnings',
                '₹${inr(l.grossEarnings)}',
                bold: true,
              ),
            ]),
            const SizedBox(height: AppSpacing.md),
            _section(context, 'Deductions', [
              _row(context, 'EPF', '₹${inr(l.epf)}'),
              _row(context, 'ESI', '₹${inr(l.esi)}'),
              _row(context, 'Professional tax', '₹${inr(l.pt)}'),
              _row(
                context,
                'Statutory total',
                '₹${inr(statutory)}',
                bold: true,
              ),
              _row(context, 'TDS', '₹${inr(l.tds)}'),
              if (deductionApplication.isEmpty)
                _row(context, 'Penalties', '₹${inr(l.penalties)}'),
              if (attendanceFine > 0)
                _row(context, 'Attendance fine', '₹${inr(attendanceFine)}'),
              if (manualFine > 0)
                _row(context, 'Manual fine', '₹${inr(manualFine)}'),
              if (deductionApplication.isEmpty)
                _row(context, 'Other deductions', '₹${inr(l.otherDeductions)}'),
              if (recurringDeduction > 0)
                _row(
                  context,
                  'Recurring / policy deductions',
                  '₹${inr(recurringDeduction)}',
                ),
              if (salaryDeduction > 0)
                _row(context, 'Salary deduction', '₹${inr(salaryDeduction)}'),
              if (otherAdjustmentDeduction > 0)
                _row(
                  context,
                  'Other deduction adjustment',
                  '₹${inr(otherAdjustmentDeduction)}',
                ),
              // Day 7: loan/advance EMI recovered this run — its own labelled deduction row.
              if (l.loanRecovery != 0)
                _row(context, 'Loan recovery (EMI)', '₹${inr(l.loanRecovery)}'),
              _row(
                context,
                'Total deductions',
                '₹${inr(l.totalDeductions)}',
                bold: true,
              ),
            ]),
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.md),
              decoration: BoxDecoration(
                color: netSurface,
                borderRadius: BorderRadius.circular(AppRadius.md),
              ),
              child: Row(
                children: [
                  Text(
                    'Net payable',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '₹${inr(l.netPayable)}',
                    style: TextStyle(
                      color: netInk,
                      fontSize: context.prominentValueSize,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
        ),
      ),
      bottomNavigationBar: canAdjust
          ? HrmsClayControlBar(
              safeBottom: true,
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: AppButton(
                label: 'Adjust earnings or deductions',
                icon: Icons.tune_rounded,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: () => Navigator.of(context).pop(true),
              ),
            )
          : null,
    );
  }

  /// "Overtime (N min)" when minutes are tracked, else plain "Overtime" (Day 9).
  static String _otLabel(PayrollRunLine l) {
    final mins = l.overtimeMinutes;
    return mins <= 0 ? 'Overtime' : 'Overtime (${mins.toStringAsFixed(0)} min)';
  }

  static Map<String, dynamic> _map(Object? value) => value is Map
      ? Map<String, dynamic>.from(value)
      : const <String, dynamic>{};

  static num _snapshotNum(
    Map<String, dynamic> snapshot,
    String key, {
    Object? fallback,
  }) {
    final value = snapshot[key] ?? fallback;
    return value is num ? value : num.tryParse(value?.toString() ?? '') ?? 0;
  }

  static num _adjustmentAmount(PayrollRunLine line, String kind) {
    final raw = line.snapshot['adjustments'];
    if (raw is! List) return 0;
    for (final item in raw.whereType<Map>()) {
      if (item['kind']?.toString() != kind) continue;
      final value = item['amount'];
      return value is num ? value : num.tryParse(value?.toString() ?? '') ?? 0;
    }
    return 0;
  }

  static String _dayText(num value) {
    final d = value.toDouble();
    return d == d.roundToDouble()
        ? d.toInt().toString()
        : d
              .toStringAsFixed(2)
              .replaceFirst(RegExp(r'0+$'), '')
              .replaceFirst(RegExp(r'\.$'), '');
  }

  Widget _section(BuildContext context, String title, List<Widget> rows) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title.toUpperCase(),
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 4),
        ...rows,
      ],
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    String value, {
    bool bold = false,
  }) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 13,
                fontWeight: bold ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            flex: 2,
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
