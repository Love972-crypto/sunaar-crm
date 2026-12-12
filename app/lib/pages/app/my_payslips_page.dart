import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/payslip.dart';
import '../../services/payslip_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page-level header inset — carries `context.workforceHeaderPadding`
/// (the W4 body contract, `D-401`). Tests read the gutter through this key.
const Key myPayslipsHeaderKey = ValueKey<String>('my-payslips-header');

/// The list block under that header — `context.workforceBodyPadding` (the
/// header already spent the top pad).
const Key myPayslipsBodyKey = ValueKey<String>('my-payslips-body');

/// The EMPLOYEE "My Payslips" self-service page (HRMS Phase 3 · Day 9 —
/// §5.1 "Me" → My Payslips).
///
/// Lists the SIGNED-IN employee's own payslips (newest first), grouped/labelled by
/// month, each with an Open/Download action. A payslip is salary PII in the PRIVATE
/// R2 bucket; the list rows carry a short-lived presigned `download_url` that
/// expires (~300s), so on tap we re-mint a FRESH url via [PayslipApi.downloadUrl]
/// and open it with `url_launcher` (a new browser tab on web / the OS handler on
/// mobile). No money is ever shown here — only the period + publish state + the
/// download (mirrors the [DataExportPage] download idiom 1:1).
///
/// States: branded loading while the first fetch runs; a retryable error
/// [EmptyState]; an empty [EmptyState] when the employee has no payslips yet.
/// Self-scoped — the server returns ONLY the caller's rows, so there is no
/// employee selector here (admin/manager distribution lives elsewhere, Day 9 (d)).
class MyPayslipsPage extends StatefulWidget {
  const MyPayslipsPage({super.key});

  @override
  State<MyPayslipsPage> createState() => _MyPayslipsPageState();
}

class _MyPayslipsPageState extends State<MyPayslipsPage> {
  bool _loading = true;
  Object? _error;
  List<Payslip> _payslips = const [];

  // The id currently being re-minted/opened — drives the per-row spinner so a
  // double-tap can't fire two launches.
  String? _busyId;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await context.read<PayslipApi>().myPayslips();
      if (!mounted) return;
      setState(() {
        _payslips = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  /// Re-mint a FRESH presigned url for [payslip] (the list one may have expired)
  /// and open it. A `null` url means storage is unconfigured or the row has no
  /// file yet — surfaced as a clear, non-fatal snack.
  Future<void> _open(Payslip payslip) async {
    if (_busyId != null) return; // a download is already in flight
    setState(() => _busyId = payslip.id);
    try {
      final fresh = await context.read<PayslipApi>().downloadUrl(payslip.id);
      if (!mounted) return;
      final url = fresh ?? payslip.downloadUrl;
      if (url == null || url.isEmpty) {
        AppSnack.error(
          context,
          'This payslip isn\'t available to download yet.',
        );
        return;
      }
      final uri = Uri.tryParse(url);
      if (uri == null) {
        AppSnack.error(context, 'Invalid download link.');
        return;
      }
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        if (mounted) AppSnack.error(context, 'Could not open the payslip.');
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not open the payslip. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      title: 'My Payslips',
      activeNav: 'my-payslips',
      showBack: true,
      backFallback: '/app',
      child: _loading
          ? const BrandLoadingView()
          : _error != null
          ? _ErrorBody(onRetry: _fetch)
          : _Body(
              payslips: _payslips,
              busyId: _busyId,
              onOpen: _open,
              onRefresh: _fetch,
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// Error body
// ---------------------------------------------------------------------------

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.error_outline_rounded,
      title: 'Could not load your payslips',
      message: 'Check your connection and try again.',
      actionLabel: 'Retry',
      onAction: onRetry,
    );
  }
}

// ---------------------------------------------------------------------------
// Main body
// ---------------------------------------------------------------------------

class _Body extends StatelessWidget {
  const _Body({
    required this.payslips,
    required this.busyId,
    required this.onOpen,
    required this.onRefresh,
  });

  final List<Payslip> payslips;
  final String? busyId;
  final void Function(Payslip) onOpen;
  final Future<void> Function() onRefresh;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    if (payslips.isEmpty) {
      return RefreshIndicator(
        onRefresh: onRefresh,
        child: ListView(
          // AlwaysScrollable so pull-to-refresh works even with a single empty child.
          physics: const AlwaysScrollableScrollPhysics(),
          children: const [
            SizedBox(height: 80),
            EmptyState(
              title: 'No payslips yet',
              message:
                  'Your monthly payslips will appear here once payroll is '
                  'processed and published.',
            ),
          ],
        ),
      );
    }

    // Page gutter: the W4 workforce body contract (`D-401`) —
    // `context.workforceHeaderPadding` above, `context.workforceBodyPadding`
    // below, so the header block and the list sit on ONE inset. This screen is
    // phone-only in Figma (My payslips `90:643` / DARK `93:1950` / DOWNLOADING
    // `404:1652`+`404:1729`, all at 390), so only the mobile row (16/16/12) is
    // frame-backed; the 28/24/16 the getters give above 600 is the wave's
    // convention, kept deliberately because the app really does render this
    // route in a desktop window inside the nav shell, where a 16px gutter would
    // sit wrong beside every adopted screen. The old inset switched on
    // `isCompact` (boundary 900) — wrong on both sides of the contract's 600
    // and 1024 edges.
    //
    // The insets stay OUTSIDE the 720 max-width box, exactly where the single
    // `EdgeInsets.all` used to sit, so the card keeps its measured width on a
    // wide window.
    return RefreshIndicator(
      onRefresh: onRefresh,
      child: SingleChildScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              key: myPayslipsHeaderKey,
              padding: context.workforceHeaderPadding,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Payslips',
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: colors.textPrimary,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        'Download or open any of your monthly payslips below.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          color: colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              key: myPayslipsBodyKey,
              padding: context.workforceBodyPadding,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: HrmsClaySurface(
                    clip: Clip.antiAlias,
                    child: ListView.separated(
                      shrinkWrap: true,
                      physics: const NeverScrollableScrollPhysics(),
                      itemCount: payslips.length,
                      separatorBuilder: (_, _) =>
                          Divider(height: 1, color: colors.divider),
                      itemBuilder: (context, i) => _PayslipTile(
                        payslip: payslips[i],
                        busy: busyId == payslips[i].id,
                        // Any in-flight download disables the other rows' actions.
                        disabled: busyId != null && busyId != payslips[i].id,
                        onOpen: onOpen,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Single payslip tile
// ---------------------------------------------------------------------------

class _PayslipTile extends StatelessWidget {
  const _PayslipTile({
    required this.payslip,
    required this.busy,
    required this.disabled,
    required this.onOpen,
  });

  final Payslip payslip;
  final bool busy;
  final bool disabled;
  final void Function(Payslip) onOpen;

  static const _mon = [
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

  /// `2026-06` → `June 2026`; falls back to the raw value (or a dash) on a
  /// malformed/empty month so a bad row never blanks the tile.
  static String _monthLabel(String ym) {
    final parts = ym.split('-');
    if (parts.length < 2) return ym.isEmpty ? '—' : ym;
    final m = int.tryParse(parts[1]) ?? 0;
    if (m < 1 || m > 12) return ym;
    return '${_mon[m - 1]} ${parts[0]}';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final theme = Theme.of(context);
    final published = payslip.publishedAt != null;
    final iconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.10),
            context.hrmsClay.porcelain,
          )
        : AppColors.primary.withValues(alpha: 0.10);
    final iconInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: iconSurface,
          )
        : AppColors.primary;

    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: context.isCompact ? AppSpacing.lg : AppSpacing.xl,
        vertical: AppSpacing.md,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // Leading document glyph.
          Container(
            width: 38,
            height: 38,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: iconSurface,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(Icons.receipt_long_outlined, size: 20, color: iconInk),
          ),
          const SizedBox(width: AppSpacing.md),

          // Month + publish state.
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _monthLabel(payslip.periodMonth),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                AppChip(
                  label: published ? 'Published' : 'Pending',
                  variant: published
                      ? AppChipVariant.success
                      : AppChipVariant.warning,
                  icon: published
                      ? Icons.check_circle_outline_rounded
                      : Icons.schedule_rounded,
                  dense: true,
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),

          // Open / Download action (re-mints a fresh presigned url on tap).
          AppButton(
            label: 'Download',
            icon: Icons.download_rounded,
            variant: AppButtonVariant.secondary,
            loading: busy,
            onPressed: disabled ? null : () => onOpen(payslip),
          ),
        ],
      ),
    );
  }
}
