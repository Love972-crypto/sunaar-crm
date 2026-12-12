import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/leave_balance.dart';
import '../../services/leave_api.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page-level header inset — carries `context.workforceHeaderPadding` (the
/// W4 workforce body contract, `D-401`). Keyed so the banded gutter is
/// measurable at every width; named on Leave balance `535:2979` / DARK
/// `535:3060`, both at 390.
const Key leaveBalanceHeaderKey = ValueKey<String>('leave-balance-header');

/// Everything under that header — the qualifier notice and the balance cards
/// (or the empty state). Carries `context.workforceBodyPadding`: the same
/// gutter, no top pad (the header already spent it).
const Key leaveBalanceBodyKey = ValueKey<String>('leave-balance-body');

/// Per-leave-type balance cards (Day 63) — the target of `/app/leave/balance`. Mirrors
/// [CorrectionDetailPage]'s bordered top-accent card 1:1 (uniform-UI standard). Read-only:
/// one card per type showing Accrued · Used · Available for the current FY.
///
/// Three special renders the spec calls out:
///  • a MONTHLY type with `available <= 0` is "accrues monthly" (a 0 early in the FY isn't empty);
///  • a gender-restricted type (ML/PtL) is STILL shown, but greyed with the "ask your admin" note
///    (it stays hidden in the *apply* dropdown, but the balance page surfaces it so it's not lost);
///  • an empty list → an [EmptyState].
class LeaveBalancePage extends StatefulWidget {
  const LeaveBalancePage({super.key});

  @override
  State<LeaveBalancePage> createState() => _LeaveBalancePageState();
}

class _LeaveBalancePageState extends State<LeaveBalancePage> {
  List<LeaveBalance>? _balances;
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
      final b = await context.read<LeaveApi>().balance();
      if (!mounted) return;
      setState(() {
        _balances = b;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load your leave balance. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your leave balance. Please try again.';
      });
    }
  }

  /// 0 decimals when whole, else 1 — so 12 reads "12" and a 0.5 half-day reads "0.5".
  static String _amount(double n) =>
      n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'leave',
      // Only opened from the Leave history "View balance" widget — Back pops
      // to that exact origin; a cold deep link falls back there (§4.7).
      showBack: true,
      backFallback: '/app/leave/history',
      child: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _retry(_error!);
    final balances = _balances ?? const <LeaveBalance>[];
    if (balances.isEmpty) {
      return RefreshIndicator(
        onRefresh: _fetch,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          // The page gutter moved onto the two keyed blocks below — see the
          // note on the loaded branch.
          padding: EdgeInsets.zero,
          children: [
            Padding(
              key: leaveBalanceHeaderKey,
              padding: context.workforceHeaderPadding,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: const AttendancePageHeader(
                    icon: Icons.account_balance_wallet_outlined,
                    title: 'Leave balance',
                  ),
                ),
              ),
            ),
            Padding(
              key: leaveBalanceBodyKey,
              padding: context.workforceBodyPadding,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: const Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // The header block already supplies the contract's gap;
                      // this is the empty state's own extra air, unchanged.
                      SizedBox(height: AppSpacing.xxl),
                      EmptyState(
                        icon: Icons.beach_access_outlined,
                        title: 'No leave types',
                        message:
                            "You don't have any leave types set up yet. Once your admin configures them, your balances will show here.",
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      );
    }
    // Page gutter: the W4 workforce body contract (`D-401`) —
    // `context.workforceHeaderPadding` above, `context.workforceBodyPadding`
    // below, so the header and everything under it sit on ONE inset. The old
    // `EdgeInsets.all(AppSpacing.lg)` on the scroll view was a flat 16 at every
    // width, which is right only on a phone.
    //
    // This screen is phone-only in Figma (Leave balance `535:2979` / DARK
    // `535:3060`, both at 390), so only the mobile row (16/16/12) is
    // frame-backed. The 28/24/16 the getters give above 600 is the wave's
    // convention, kept deliberately: the app really does render this route in a
    // desktop window inside the nav shell, where a 16px gutter would sit wrong
    // beside every other adopted screen. These are the `workforce*` getters and
    // not a second set — the Today family's independently measured body
    // (pad 16, gap 12) came out identical to the workforce family's mobile row,
    // so one getter set serves both.
    //
    // The insets stay OUTSIDE the 560 max-width box, exactly where the single
    // `EdgeInsets.all` used to sit, so the cards keep their measured width on a
    // wide window.
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.zero,
        children: [
          Padding(
            key: leaveBalanceHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: const AttendancePageHeader(
                  icon: Icons.account_balance_wallet_outlined,
                  title: 'Leave balance',
                ),
              ),
            ),
          ),
          Padding(
            key: leaveBalanceBodyKey,
            padding: context.workforceBodyPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Approved W4 qualifier, restored after B-3 removed the header slot it
                // used to sit in. Verified true: the balance query is driven by
                // employee_leave_assignments (leave.js:700-703), so a type nobody
                // assigned you is absent rather than shown as zero — which reads as a
                // missing entitlement unless the screen says otherwise.
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: AppInlineNotice(
                      title:
                          'Current financial year · ${balances.length} leave '
                          '${balances.length == 1 ? 'type' : 'types'}.',
                      message:
                          'A type you have not been given does not appear.',
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                for (final b in balances) ...[
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 560),
                      child: _card(context, b),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(BuildContext context, LeaveBalance b) {
    final colors = context.colors;
    final restricted = b.isGenderRestricted;
    final accent = restricted ? colors.hintText : AppColors.primary;
    final accentInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            accent,
            background: context.hrmsClay.porcelain,
          )
        : accent;
    // Monthly types accrue over the FY — a non-positive "available" is "accrues monthly", not 0.
    final accruesMonthly = b.isMonthly && b.available <= 0;
    // Earned types start at 0 by design — "earns 1 per N present days", not an empty balance.
    final earnsByAttendance = b.isEarned && b.available <= 0;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: accent)
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: accent)),
          ),
          Opacity(
            opacity: restricted ? 0.7 : 1,
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        restricted
                            ? Icons.lock_outline_rounded
                            : Icons.event_available_rounded,
                        color: accentInk,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          b.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: restricted
                                ? colors.textSecondary
                                : colors.textPrimary,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      // The centralized identity pill (§1.2 chip system): the
                      // brand info variant for a usable type, neutral when the
                      // type is gender-locked (muted, matching the card accent).
                      AppChip(
                        label: b.key,
                        variant: restricted
                            ? AppChipVariant.neutral
                            : AppChipVariant.info,
                      ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  Row(
                    children: [
                      Expanded(
                        child: _stat(
                          context,
                          'Accrued',
                          _amount(b.accrued),
                          false,
                        ),
                      ),
                      _divider(),
                      Expanded(
                        child: _stat(context, 'Used', _amount(b.used), false),
                      ),
                      _divider(),
                      Expanded(
                        // Unpaid (LWP) types have no balance cap — a raw (possibly negative)
                        // number here would be misleading; pay deduction is the real ledger.
                        child: !b.isPaid
                            ? _stat(
                                context,
                                'Available',
                                'No limit',
                                true,
                                sub: 'unpaid — pay is deducted',
                              )
                            : earnsByAttendance
                            ? _stat(
                                context,
                                'Available',
                                _amount(b.available),
                                true,
                                sub: b.accrualEveryNPresentDays != null
                                    ? 'earns 1 per ${b.accrualEveryNPresentDays} present days'
                                    : 'earned by attendance',
                              )
                            : accruesMonthly
                            ? _stat(
                                context,
                                'Available',
                                _amount(b.available),
                                true,
                                sub: 'accrues monthly',
                              )
                            : _stat(
                                context,
                                'Available',
                                _amount(b.available),
                                true,
                              ),
                      ),
                    ],
                  ),
                  if (restricted) ...[
                    const SizedBox(height: AppSpacing.lg),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(AppSpacing.sm),
                      decoration: BoxDecoration(
                        color: colors.hintText.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(AppRadius.sm),
                        border: Border.all(
                          color: colors.hintText.withValues(alpha: 0.2),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Icon(
                            Icons.info_outline_rounded,
                            size: 15,
                            color: colors.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Maternity/Paternity leave becomes available once your gender is recorded in your profile — ask your admin.',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// One labelled stat. [emphasise] paints the value in the brand colour (Available); [sub] is the
  /// muted "accrues monthly" caption shown under a monthly type's not-yet-credited balance.
  Widget _stat(
    BuildContext context,
    String label,
    String value,
    bool emphasise, {
    String? sub,
  }) {
    final colors = context.colors;
    final primaryInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.porcelain,
          )
        : AppColors.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: emphasise ? primaryInk : colors.textPrimary,
            fontSize: context.prominentValueSize,
            fontWeight: FontWeight.w800,
            height: 1,
          ),
        ),
        if (sub != null) ...[
          const SizedBox(height: 3),
          Text(
            sub,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.hintText,
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ],
    );
  }

  Widget _divider() => Container(
    width: 1,
    height: 34,
    margin: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
    color: context.colors.softBorder,
  );

  // Shared error state — replaces the old local retry block.
  Widget _retry(String message) =>
      AppErrorState(message: message, onRetry: _fetch);
}
