import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/correction_status_style.dart';
import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/correction.dart';
import '../../services/attendance_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/correction_actions.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page-level gutter block — carries `context.workforceHeaderPadding`
/// (the W4 workforce body contract, `D-401`). Frame `503:2412` draws exactly
/// one section inside its `body` node, so this screen has a single keyed block
/// and no separate body block. Tests read the resolved inset through this key.
const Key correctionDetailGutterKey = ValueKey<String>(
  'correction-detail-gutter',
);

/// A single correction (Day 59) — the target of the `/app/attendance/corrections/:id` route
/// and the notification deep-link tap. Role-aware: read-only for the employee/terminal rows;
/// the SHARED [CorrectionActions] (Approve/Reject/Apply) appears when the viewer can act. This
/// replaces the Day-58 stub that dead-ended every admin tap onto their own (empty) list.
class CorrectionDetailPage extends StatefulWidget {
  const CorrectionDetailPage({super.key, required this.id});

  final String id;

  @override
  State<CorrectionDetailPage> createState() => _CorrectionDetailPageState();
}

class _CorrectionDetailPageState extends State<CorrectionDetailPage> {
  Correction? _c;
  bool _loading = true;
  String? _error;
  bool _notFound = false;
  bool _didInit = false;
  bool _isAdmin = false;
  bool _canQueue =
      false; // approver → back falls to the pending QUEUE, not "my corrections"

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _canQueue = _isAdmin || role == 'manager';
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
      _notFound = false;
    });
    try {
      final c = await context.read<AttendanceApi>().correctionById(widget.id);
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
              : 'Could not load this correction. Please try again.';
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this correction. Please try again.';
      });
    }
  }

  static String _span(DateTime? inAt, DateTime? outAt) {
    final i = inAt != null ? formatTime(inAt) : '—';
    final o = outAt != null ? formatTime(outAt) : '—';
    return 'In $i  ·  Out $o';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'attendance',
      title: 'Correction request',
      showBack: true,
      backFallback: _canQueue
          ? '/app/attendance/corrections/queue'
          : '/app/attendance/corrections',
      child: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_notFound) {
      return const Center(
        child: EmptyState(
          icon: Icons.search_off_rounded,
          title: 'Request not available',
          message:
              "This correction is no longer available — it may have been removed, or it isn't yours to view.",
        ),
      );
    }
    if (_error != null) return _retry(_error!);
    final colors = context.colors;
    final c = _c!;
    final style = CorrectionStatusStyle.of(c.finalStatus);
    final note = c.rejectionNote;
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The page-level inset lives on the keyed block below (the W4 body
        // contract), not on the scroll view.
        padding: EdgeInsets.zero,
        children: [
          // `D-401` — the W4 workforce body contract. This screen's only frames
          // are Correction request `503:2412` / DARK `503:2530`, both at 390, so
          // the MOBILE row (gutter 16, top pad 16) is the frame-backed one and it
          // matches the frame exactly: `body` holds one `requests` block at
          // x=16, y=16. Above 600 the same getters give the wave's 28/24/16 —
          // convention-backed rather than frame-backed, kept deliberately because
          // this route really does render in a desktop window inside the nav
          // shell, where a 16px gutter would sit wrong beside every adopted
          // sibling. The Today family's measured body (pad 16, gap 12) is
          // identical to the workforce mobile row, so one getter set serves both.
          // The old inset was a flat `EdgeInsets.all(AppSpacing.lg)` — one number
          // for every width, with no band edge at all.
          //
          // The inset stays OUTSIDE the 560 max-width box, exactly where the
          // single `EdgeInsets.all` used to sit, so the card keeps measuring the
          // same content width.
          Padding(
            key: correctionDetailGutterKey,
            padding: context.workforceHeaderPadding,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: HrmsClaySurface(
                  accent: style.color,
                  clip: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(
                        height: 4,
                        child: DecoratedBox(
                          decoration: BoxDecoration(color: style.color),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(AppSpacing.lg),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            LayoutBuilder(
                              builder: (context, box) {
                                // Icon + name + code + status can't share a phone-
                                // width row with the long branch-approved label
                                // (§1.2 zero-overflow) — below 420px the status
                                // pill moves to its own line and keeps its FULL
                                // label; wide keeps the single right-pinned row.
                                final narrow = box.maxWidth < 420;
                                final chip = ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: narrow
                                        ? box.maxWidth
                                        : box.maxWidth * 0.55,
                                  ),
                                  child: AppChip(
                                    label: style.label,
                                    variant: style.variant,
                                  ),
                                );
                                final nameRow = Row(
                                  children: [
                                    Icon(
                                      style.icon,
                                      color: style.color,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        c.employeeName ?? 'My correction',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: colors.textPrimary,
                                          fontSize: 16,
                                          fontWeight: FontWeight.w800,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    EmployeeCodeChip(
                                      c.employeeCode,
                                      dense: true,
                                    ),
                                    if (!narrow) ...[
                                      const SizedBox(width: 8),
                                      chip,
                                    ],
                                  ],
                                );
                                if (!narrow) return nameRow;
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    nameRow,
                                    const SizedBox(height: 6),
                                    chip,
                                  ],
                                );
                              },
                            ),
                            const SizedBox(height: 2),
                            Text(
                              formatDate(c.attendanceDate),
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: AppSpacing.lg),
                            _row(
                              'Recorded now',
                              _span(c.currentPunchInAt, c.currentPunchOutAt),
                            ),
                            _row(
                              'Requested change',
                              _span(
                                c.requestedPunchInAt,
                                c.requestedPunchOutAt,
                              ),
                            ),
                            // Day-5: the reason CATEGORY label + the free-text note beneath (legacy
                            // null-category rows render the 'Other' label + their original note).
                            _row(
                              'Reason',
                              c.reason.trim().isNotEmpty
                                  ? '${c.reasonCategoryLabel} — ${c.reason.trim()}'
                                  : c.reasonCategoryLabel,
                            ),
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
                            const SizedBox(height: AppSpacing.lg),
                            CorrectionActions(
                              correction: c,
                              isAdmin: _isAdmin,
                              onChanged: _fetch,
                            ),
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

  // Shared error state — replaces the old local retry block.
  Widget _retry(String message) =>
      AppErrorState(message: message, onRetry: _fetch);
}
