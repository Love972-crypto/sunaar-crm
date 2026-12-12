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
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// Keys on the two page-gutter `Padding`s, so the W4 workforce body contract
/// (`D-401`) is assertable from a widget test rather than eyeballed.
const Key myCorrectionsHistoryHeaderKey = ValueKey<String>(
  'my-corrections-history-header',
);
const Key myCorrectionsHistoryBodyKey = ValueKey<String>(
  'my-corrections-history-body',
);

/// The employee's own attendance-correction requests (Day 58 · T2). Read-only: status
/// badge + the requested change + the reason + (on a rejection) the admin's note, plus the
/// live monthly cap. The request itself is filed from the attendance day-sheet, not here.
class MyCorrectionsHistoryPage extends StatefulWidget {
  const MyCorrectionsHistoryPage({super.key});

  @override
  State<MyCorrectionsHistoryPage> createState() =>
      _MyCorrectionsHistoryPageState();
}

class _MyCorrectionsHistoryPageState extends State<MyCorrectionsHistoryPage> {
  List<Correction>? _items;
  CorrectionCap? _cap;
  bool _loading = true;
  String? _error;
  bool _didInit = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final mine = await context.read<AttendanceApi>().myCorrections();
      if (!mounted) return;
      setState(() {
        _items = mine.corrections;
        _cap = mine.cap;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load your corrections. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your corrections. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'attendance',
      // Only opened from the attendance-history "My correction requests"
      // widget — Back pops to that exact origin; a cold deep link falls back
      // there (§4.7).
      showBack: true,
      backFallback: '/app/attendance/history',
      child: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _retry(_error!);
    final items = _items ?? const [];
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The page gutter is the measured W4 workforce body contract (`D-401`)
        // instead of the flat `AppSpacing.lg` this used to spend on all four
        // sides. This screen is PHONE-ONLY in Figma (My corrections `90:320`,
        // DARK `93:1730`, both at 390), so the mobile row is the frame-backed
        // one — and the Today family's independently measured body (pad 16,
        // gap 12) came out identical to `workforce*`'s mobile row, so one
        // getter set serves both rather than two that agree. Above 600 the
        // getters give the wave's 28/24/16: convention-backed, not
        // frame-backed, which is the right answer because the app really does
        // render this route on a desktop window inside the nav shell, where a
        // 16px gutter would sit wrong beside every other adopted screen.
        // The gutter now lives on the two children below, so the scroll view
        // itself spends nothing.
        padding: EdgeInsets.zero,
        children: [
          Padding(
            key: myCorrectionsHistoryHeaderKey,
            padding: context.workforceHeaderPadding,
            child: _capped(_pageHeader()),
          ),
          // The header already spent the body's top pad and closed with the
          // section gap, so the body starts at 0 and closes at the bottom.
          Padding(
            key: myCorrectionsHistoryBodyKey,
            padding: context.workforceBodyPadding,
            child: _capped(
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_cap != null) ...[
                    _capCard(context, _cap!),
                    const SizedBox(height: AppSpacing.lg),
                  ],
                  if (items.isEmpty)
                    _empty()
                  else
                    for (final c in items) ...[
                      _correctionCard(c),
                      const SizedBox(height: AppSpacing.md),
                    ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  // The 720 content cap sits INSIDE the page gutter, exactly as it did when the
  // ListView owned the padding.
  Widget _capped(Widget child) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: child,
    ),
  );

  Widget _pageHeader() {
    return const AttendancePageHeader(
      icon: Icons.fact_check_outlined,
      title: 'My correction requests',
    );
  }

  Widget _empty() => const Padding(
    padding: EdgeInsets.only(top: AppSpacing.lg),
    child: EmptyState(
      title: 'No correction requests yet',
      message:
          'Open your attendance calendar, tap a past day, and choose "Request correction" to fix a wrong punch.',
    ),
  );

  Widget _capCard(BuildContext context, CorrectionCap cap) {
    final atLimit = cap.atLimit;
    final color = atLimit ? AppColors.error : AppColors.primary;
    final iconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            color.withValues(alpha: 0.14),
            context.hrmsClay.porcelain,
          )
        : color.withValues(alpha: 0.14);
    final iconInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(color, background: iconSurface)
        : color;
    final headlineInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            color,
            background: context.hrmsClay.porcelain,
          )
        : color;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      accent: color,
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: iconSurface,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(
              atLimit ? Icons.block_rounded : Icons.tune_rounded,
              color: iconInk,
              size: 22,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${cap.used} of ${cap.max} used this month',
                  style: TextStyle(
                    color: headlineInk,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  atLimit
                      ? 'Monthly limit reached. You can request again next month.'
                      : 'Counts every request this month — including rejected ones. Check with your admin before re-filing.',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 12,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _correctionCard(Correction c) {
    final colors = context.colors;
    final style = CorrectionStatusStyle.of(c.finalStatus);
    final note = c.rejectionNote;
    return HrmsClaySurface(
      accent: style.color,
      clip: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: style.color)),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, box) => Row(
                    children: [
                      Icon(style.icon, color: style.color, size: 18),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          formatDate(c.attendanceDate),
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      // Cap the status pill so the long branch-approved label
                      // ellipsizes on phones instead of overflowing the row
                      // (§1.2 zero-overflow); desktop renders it in full.
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: box.maxWidth * 0.55,
                        ),
                        child: AppChip(
                          label: style.label,
                          variant: style.variant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                _row(
                  'Recorded now',
                  _span(c.currentPunchInAt, c.currentPunchOutAt),
                ),
                _row(
                  'Requested change',
                  _span(c.requestedPunchInAt, c.requestedPunchOutAt),
                ),
                if (c.reason.trim().isNotEmpty) _row('Reason', c.reason.trim()),
                if (note != null && note.trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.07),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(
                        color: AppColors.error.withValues(alpha: 0.18),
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
              ],
            ),
          ),
        ],
      ),
    );
  }

  // "in 9:30 AM → out 6:00 PM", or "— / out 6 PM" when one side is unset.
  String _span(DateTime? inAt, DateTime? outAt) {
    final i = inAt != null ? formatTime(inAt) : '—';
    final o = outAt != null ? formatTime(outAt) : '—';
    return 'In $i  ·  Out $o';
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
