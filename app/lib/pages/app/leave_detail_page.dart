import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/leave_request.dart';
import '../../services/leave_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page-level gutter on `/app/leave/:id` — the one inset the whole body
/// shares. Carries `context.workforceHeaderPadding` (the W4 workforce body
/// contract, `D-401`); keyed so a widget test can read the number instead of
/// eyeballing it. Frames: Leave request detail `90:521`, DARK `93:1870`, and
/// the REJECTED pair `554:16840` / `554:16898`, all at 390.
const Key leaveDetailGutterKey = ValueKey<String>('leave-detail-gutter');

/// A single leave request (Day 63) — the target of the `/app/leave/:id` route and the
/// `anvatrix://leave/<id>` notification deep-link tap. Role-aware: an APPROVER (anyone who is
/// not the requester) sees Approve/Reject on a pending row; the OWNER sees Withdraw (pending) or
/// Cancel (approved); terminal rows with no applicable action show no buttons. Mirrors the
/// correction detail page verbatim in structure (bare Scaffold, accent card, role-aware back).
class LeaveDetailPage extends StatefulWidget {
  const LeaveDetailPage({super.key, required this.id});

  final String id;

  @override
  State<LeaveDetailPage> createState() => _LeaveDetailPageState();
}

class _LeaveDetailPageState extends State<LeaveDetailPage> {
  LeaveRequest? _c;
  bool _loading = true;
  String? _error;
  bool _notFound = false;
  bool _didInit = false;
  bool _busy = false;
  String? _myId;

  /// The viewer is NOT the requester → they may be able to approve/reject.
  bool get _isApprover => _c != null && _c!.userId != _myId;

  /// The viewer IS the requester → they may be able to withdraw/cancel.
  bool get _isOwn => _c != null && _c!.userId == _myId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final me = context.read<AppState>().currentUser;
    _myId = me?.id;
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
      _notFound = false;
    });
    try {
      final c = await context.read<LeaveApi>().requestById(widget.id);
      if (!mounted) return;
      setState(() {
        _c = c;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (e.response?.statusCode == 404) {
          _notFound = true;
        } else {
          _error = e.type == DioExceptionType.connectionError
              ? 'Could not reach the server. Check your connection and retry.'
              : 'Could not load this leave request. Please try again.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this leave request. Please try again.';
      });
    }
  }

  /// A half-day reads as "12-Jun-2026 · half day AM"; a multi-day reads as a from→to range; a
  /// single full day collapses to one date.
  static String _dates(LeaveRequest c) {
    if (c.isHalfDay) {
      final s = c.halfDaySession;
      final tag = (s == 'AM' || s == 'PM') ? 'half day $s' : 'half day';
      return '${formatDate(c.fromDate)} · $tag';
    }
    if (c.fromDate == c.toDate) return formatDate(c.fromDate);
    return '${formatDate(c.fromDate)} → ${formatDate(c.toDate)}';
  }

  /// `total_days` is a NUMERIC double (0.5 for a half day) — show "0.5" but "2" not "2.0".
  static String _days(double d) {
    final s = d.toStringAsFixed(1);
    final out = s.endsWith('.0') ? s.substring(0, s.length - 2) : s;
    return '$out ${d == 1 ? 'day' : 'days'}';
  }

  (IconData, Color, String, AppChipVariant) _statusStyle(String status) {
    switch (status) {
      case 'approved':
        return (
          Icons.check_circle_rounded,
          AppColors.success,
          'Approved',
          AppChipVariant.success,
        );
      case 'rejected':
        return (
          Icons.cancel_rounded,
          AppColors.error,
          'Rejected',
          AppChipVariant.danger,
        );
      case 'pending':
        return (
          Icons.schedule_rounded,
          AppColors.warning,
          'Pending',
          AppChipVariant.warning,
        );
      case 'cancelled':
        return (
          Icons.block_rounded,
          context.colors.textSecondary,
          'Cancelled',
          AppChipVariant.neutral,
        );
      case 'withdrawn':
        return (
          Icons.undo_rounded,
          context.colors.textSecondary,
          'Withdrawn',
          AppChipVariant.neutral,
        );
      default:
        return (
          Icons.help_outline_rounded,
          context.colors.textSecondary,
          status,
          AppChipVariant.neutral,
        );
    }
  }

  // ── Actions ────────────────────────────────────────────────────────────────

  Future<void> _approve() => _decide(approve: true);

  Future<void> _reject() async {
    final note = await showAppFormDialog<String>(
      context,
      child: _LeaveRejectDialog(dates: _dates(_c!)),
    );
    if (note != null && note.trim().isNotEmpty) {
      await _decide(approve: false, note: note.trim());
    }
  }

  Future<void> _decide({required bool approve, String? note}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final status = await context.read<LeaveApi>().decide(
        widget.id,
        approve: approve,
        note: note,
      );
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.success(
        context,
        status == 'approved' ? 'Leave approved.' : 'Leave rejected.',
        title: 'Done',
      );
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      await _handleActionError(e, ownAction: false);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(context, 'Could not save the decision. Please try again.');
    }
  }

  Future<void> _withdraw() => _cancel(confirm: false);

  Future<void> _cancelApproved() => _cancel(confirm: true);

  Future<void> _cancel({required bool confirm}) async {
    if (_busy) return;
    if (confirm) {
      final ok = await showAppFormDialog<bool>(
        context,
        child: _CancelConfirmDialog(days: _days(_c!.totalDays)),
      );
      if (ok != true) return;
      if (!mounted) return;
    }
    setState(() => _busy = true);
    try {
      await context.read<LeaveApi>().cancel(widget.id);
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.success(
        context,
        confirm
            ? 'Leave cancelled — your balance was returned.'
            : 'Request withdrawn.',
        title: 'Done',
      );
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      await _handleActionError(e, ownAction: true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(
        context,
        'Could not update this request. Please try again.',
      );
    }
  }

  /// A 409 invalid_state means the row moved out from under us (decided/cancelled elsewhere) —
  /// recover silently by re-fetching. A 403 on a decision is the self-approval guard.
  Future<void> _handleActionError(
    DioException e, {
    required bool ownAction,
  }) async {
    final code = e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    if (e.response?.statusCode == 409 && code == 'invalid_state') {
      AppSnack.info(context, 'This request was just updated — refreshing.');
      await _fetch();
    } else if (e.response?.statusCode == 403 &&
        code == 'cannot_approve_own_request') {
      AppSnack.error(context, "You can't approve your own leave request.");
      await _fetch();
    } else {
      AppSnack.error(
        context,
        ownAction
            ? 'Could not update this request. Please try again.'
            : 'Could not save the decision. Please try again.',
      );
    }
  }

  // ── Build ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'leave',
      title: 'Leave request',
      showBack: true,
      backFallback: _isApprover ? '/app/leave/queue' : '/app/leave/history',
      child: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_notFound) {
      return const Center(
        child: EmptyState(
          icon: Icons.search_off_rounded,
          title: 'Request not available',
          message:
              "This leave request is no longer available — it may have been removed, or it isn't yours to view.",
        ),
      );
    }
    if (_error != null) return _retry(_error!);
    final colors = context.colors;
    final c = _c!;
    final (icon, color, label, variant) = _statusStyle(c.status);
    // _statusStyle greys are already mode-aware (textSecondary), so use as-is.
    final statusInk = color;
    final note = c.rejectedReason;
    final reason = c.reason;
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The page gutter moved to the keyed child below; this scroll view now
        // spends only the REMAINDER of the closing inset. The page has exactly
        // one body block, so nothing follows the header for its section gap to
        // separate — adding `padY - gap` (4 phone / 8 wide) brings the bottom
        // back up to the body's own bottom pad, which is what the flat
        // `AppSpacing.lg` used to give on all four sides.
        padding: EdgeInsets.only(
          bottom: context.workforcePadY - context.workforceGap,
        ),
        children: [
          Padding(
            key: leaveDetailGutterKey,
            // `D-401` — the W4 workforce body, banded by `anvBandFor` (edges
            // 600 / 1024), NOT by `Responsive` (edge 900). This screen is
            // PHONE-ONLY in Figma (`90:521`, DARK `93:1870`, REJECTED
            // `554:16840` / `554:16898`, all at 390), so the mobile row is the
            // frame-backed one — and the Today family's independently measured
            // body (pad 16, gap 12) came out identical to `workforce*`'s
            // mobile row, so one getter set serves both. Above 600 the getters
            // give the wave's 28/24/16: convention-backed rather than
            // frame-backed, which is right because the app really does render
            // this route on a desktop window inside the nav shell, where a
            // 16px gutter would sit wrong beside every other adopted screen.
            padding: context.workforceHeaderPadding,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: context.isHrmsClay
                      ? context.hrmsClay.raisedDecoration(accent: color)
                      : BoxDecoration(
                          gradient: context.colors.isDark
                              ? null
                              : AppGradients.surfaceSheen,
                          color: context.colors.isDark
                              ? context.colors.surface
                              : null,
                          borderRadius: BorderRadius.circular(AppRadius.lg),
                          border: Border.all(color: colors.softBorder),
                          boxShadow: AppShadow.sm,
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: color),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(icon, color: statusInk, size: 20),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    c.employeeName ?? 'My leave',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontSize: 16,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                                EmployeeCodeChip(c.employeeCode, dense: true),
                                const SizedBox(width: 8),
                                AppChip(label: label, variant: variant),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              c.leaveTypeName,
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            _metadataPills(c),
                            const SizedBox(height: AppSpacing.lg),
                            _row('Type', c.leaveTypeName),
                            _row('Dates', _dates(c)),
                            _row('Days', _days(c.totalDays)),
                            if (reason != null && reason.trim().isNotEmpty)
                              _row('Reason', reason.trim()),
                            if (note != null && note.trim().isNotEmpty) ...[
                              const SizedBox(height: AppSpacing.sm),
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(AppSpacing.sm),
                                decoration: BoxDecoration(
                                  color: AppColors.error.withValues(
                                    alpha: 0.07,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppRadius.sm,
                                  ),
                                  border: Border.all(
                                    color: AppColors.error.withValues(
                                      alpha: 0.18,
                                    ),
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
                            _actions(c),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Role-aware buttons at the card bottom. Approver+pending → Approve/Reject; owner+pending →
  /// Withdraw; owner+approved → Cancel (re-credits the balance). Terminal with no applicable
  /// action → nothing.
  Widget _actions(LeaveRequest c) {
    if (_busy) {
      return const Padding(
        padding: EdgeInsets.only(top: AppSpacing.lg),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }

    if (_isApprover && c.isPending) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.lg),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Reject',
                icon: Icons.close_rounded,
                variant: AppButtonVariant.danger,
                keepLabelOnMobile: true,
                onPressed: _reject,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: 'Approve',
                icon: Icons.check_rounded,
                keepLabelOnMobile: true,
                onPressed: _approve,
              ),
            ),
          ],
        ),
      );
    }

    if (_isOwn && c.isPending) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Approved W4 banner, on the SAME condition as the action it
            // explains: a PENDING request never debited the balance, so
            // withdrawing returns nothing. (Cancelling an APPROVED one does
            // re-credit — that is the other branch below.)
            const AppInlineNotice(
              title:
                  'Nothing was deducted when you applied, so withdrawing returns '
                  'nothing to your balance. You would need to apply again.',
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Withdraw request',
              icon: Icons.undo_rounded,
              variant: AppButtonVariant.tertiary,
              fullWidth: true,
              onPressed: _withdraw,
            ),
          ],
        ),
      );
    }

    if (_isOwn && c.isApproved) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.lg),
        child: AppButton(
          label: 'Cancel leave',
          icon: Icons.event_busy_rounded,
          variant: AppButtonVariant.danger,
          fullWidth: true,
          onPressed: _cancelApproved,
        ),
      );
    }

    return const SizedBox.shrink();
  }

  Widget _row(String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 122,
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

  Widget _metadataPills(LeaveRequest c) {
    final colors = context.colors;
    final code = (c.employeeCode ?? '').trim();
    final branch = (c.branchName ?? '').trim();
    final items = <({IconData icon, String label})>[
      (
        icon: Icons.apartment_outlined,
        label: branch.isEmpty ? 'Branch not set' : branch,
      ),
      if ((c.departmentName ?? '').trim().isNotEmpty)
        (icon: Icons.account_tree_outlined, label: c.departmentName!.trim()),
      if ((c.designationName ?? '').trim().isNotEmpty)
        (icon: Icons.work_outline_rounded, label: c.designationName!.trim()),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          EmployeeCodeChip(code.isEmpty ? null : code, dense: true),
          for (final item in items)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: colors.surfaceMuted.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: colors.softBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.icon, size: 13, color: colors.textSecondary),
                  const SizedBox(width: 5),
                  // Flexible so a long branch/department name ellipsizes inside
                  // the pill instead of overflowing it at phone widths (§1.2).
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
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

/// Compact dialog that collects the REQUIRED rejection note (the employee sees it). Pops the
/// trimmed note on confirm, or `null` on cancel. Confirm is disabled until ≥3 chars. Mirrors
/// the correction reject dialog.
class _LeaveRejectDialog extends StatefulWidget {
  const _LeaveRejectDialog({required this.dates});

  final String dates;

  @override
  State<_LeaveRejectDialog> createState() => _LeaveRejectDialogState();
}

class _LeaveRejectDialogState extends State<_LeaveRejectDialog> {
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _note.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  bool get _valid => _note.text.trim().length >= 3;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Reject leave',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            widget.dates,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _note,
            label: 'Reason',
            hint: 'The employee will see this…',
            icon: Icons.notes_rounded,
            maxLines: 3,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Reject',
                  icon: Icons.close_rounded,
                  variant: AppButtonVariant.danger,
                  keepLabelOnMobile: true,
                  onPressed: _valid
                      ? () => Navigator.of(context).pop(_note.text.trim())
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Compact confirm dialog for cancelling an APPROVED leave — spells out that the days return to
/// the balance. Pops `true` to proceed, `null`/`false` to abort.
class _CancelConfirmDialog extends StatelessWidget {
  const _CancelConfirmDialog({required this.days});

  final String days;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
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
          const SizedBox(height: AppSpacing.sm),
          Text(
            '$days will be returned to your balance.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Keep',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(false),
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
