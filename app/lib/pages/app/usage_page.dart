import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/nav_source.dart';
import '../../core/theme.dart';
import '../../models/usage_summary.dart';
import '../../models/wa_usage.dart';
import '../../services/billing_api.dart';
import '../../services/sync_health_api.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/page_header.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

/// Day 202 — tenant "Plan usage" dashboard: live plan-cap consumption on HONEST,
/// already-existing data only (docs/DAY202-PLAN.md).
///
/// Three parallel reads with per-section degradation:
///   • core   `GET /v1/billing/usage`        — seats/leads vs caps (page errors only on this)
///   • wa     `GET /v1/billing/wa-usage`     — the ONE source of WA numbers (never re-derived)
///   • storage `GET /v1/calls/storage-summary` — the one real per-tenant storage figure (R2)
/// Current period only — NO month stepper (live counts under a past month's label would lie).
class UsagePage extends StatefulWidget {
  const UsagePage({
    super.key,
    this.debugSummary,
    this.debugWa,
    this.debugStorage,
    this.debugError,
  });

  /// Test seams: inject payloads to render deterministic states without the network.
  final UsageSummary? debugSummary;
  final WaUsage? debugWa;
  final StorageSummary? debugStorage;
  final Object? debugError;

  bool get _debug => debugSummary != null || debugError != null;

  @override
  State<UsagePage> createState() => _UsagePageState();
}

class _UsagePageState extends State<UsagePage> {
  bool _loading = true;
  Object? _error; // core-call failure only — WA/storage degrade per-tile
  UsageSummary? _summary;
  WaUsage? _wa;
  StorageSummary? _storage;

  @override
  void initState() {
    super.initState();
    if (widget._debug) {
      _summary = widget.debugSummary;
      _wa = widget.debugWa;
      _storage = widget.debugStorage;
      _error = widget.debugError;
      _loading = false;
    } else {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final billing = context.read<BillingApi>();
    final sync = context.read<SyncHealthApi>();
    // Kick all three together; WA/storage failures mute their tiles, never the page.
    final waF = billing
        .fetchWaUsage()
        .then<WaUsage?>((v) => v)
        .catchError((_) => null);
    final stF = sync
        .fetchStorageSummary()
        .then<StorageSummary?>((v) => v)
        .catchError((_) => null);
    try {
      final core = await billing.fetchUsageSummary();
      final wa = await waF;
      final st = await stF;
      if (!mounted) return;
      setState(() {
        _summary = core;
        _wa = wa;
        _storage = st;
        _loading = false;
      });
    } catch (e) {
      await waF;
      await stF;
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'usage',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: context.pageHeaderPadding,
            child: PageHeaderRow(
              title: Text(
                'Plan usage',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: context.pageTitleSize,
                  fontWeight: FontWeight.w800,
                ),
              ),
              actions: [
                IconButton(
                  tooltip: 'Refresh usage',
                  onPressed: _loading ? null : _load,
                  icon: Icon(
                    Icons.refresh_rounded,
                    color: context.colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          // Approved W6 notice. A limit is a STOP on new records, not a delete —
          // and the WhatsApp figure on this page is Meta's estimate, not a bill
          // Anvatrix issues.
          Padding(
            padding: context.pageHeaderPadding,
            child: const AppInlineNotice(
              title:
                  'A limit reached does not delete anything. New records stop '
                  'being accepted until seats or storage are raised.',
              message:
                  'Estimated charges follow Meta’s rate card and settle on your '
                  'Meta invoice, not ours.',
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    return RefreshIndicator(
      onRefresh: _load,
      child: LayoutBuilder(
        builder: (_, constraints) {
          final compact = constraints.maxWidth < 700;
          final pad = compact ? AppSpacing.md : AppSpacing.xl;
          return ListView(
            padding: EdgeInsets.fromLTRB(
              pad,
              AppSpacing.md,
              pad,
              AppSpacing.xxl,
            ),
            children: [
              if (_loading && _summary == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 56),
                  child: BrandLoadingView(message: 'Loading usage...'),
                )
              else if (_error != null)
                _errorBox()
              else if (_summary != null)
                ..._content(_summary!),
            ],
          );
        },
      ),
    );
  }

  // ── error (core call only) ───────────────────────────────────────────────────
  bool get _forbidden =>
      _error is DioException &&
      (_error as DioException).response?.statusCode == 403;

  Widget _errorBox() {
    final colors = context.colors;
    return Container(
      margin: const EdgeInsets.only(top: AppSpacing.lg),
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        children: [
          Icon(
            _forbidden ? Icons.lock_outline : Icons.wifi_off_rounded,
            size: 32,
            color: colors.textSecondary,
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            _forbidden
                ? 'Only admins can view plan usage.'
                : 'Could not load usage. Check your connection and try again.',
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.textPrimary, fontSize: 14),
          ),
          if (!_forbidden) ...[
            const SizedBox(height: AppSpacing.md),
            OutlinedButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
            ),
          ],
        ],
      ),
    );
  }

  // ── content ──────────────────────────────────────────────────────────────────
  List<Widget> _content(UsageSummary s) {
    final colors = context.colors;
    return [
      Padding(
        padding: const EdgeInsets.only(bottom: AppSpacing.md),
        child: Text(
          'Current billing period · ${_monthLabel(s.periodLabel)}',
          style: TextStyle(fontSize: 12.5, color: colors.textSecondary),
        ),
      ),
      StatGrid(
        minTileWidth: 220,
        children: [
          _planTile(s),
          _capTile(
            label: 'Seats used',
            cap: s.seats,
            icon: Icons.group_outlined,
            noun: 'seat',
            capReachedHint: 'Seat limit reached — upgrade to add users',
            onTap: () => context.push(withNavSource('/app/users', 'usage')),
          ),
          _capTile(
            label: 'Leads stored',
            cap: s.leads,
            icon: Icons.contact_page_outlined,
            noun: 'lead',
            capReachedHint: 'Lead limit reached — upgrade for more',
            onTap: () => context.go('/app'),
            zeroCaption: 'No leads yet — add your first lead',
          ),
          _waMessagesTile(s),
          if (s.whatsappEnabled && _wa != null) _waCostTile(_wa!),
          _storageTile(),
        ],
      ),
    ];
  }

  Widget _planTile(UsageSummary s) {
    final plan = s.planCode.isEmpty
        ? 'Free'
        : s.planCode[0].toUpperCase() + s.planCode.substring(1);
    final sub = s.subscriptionStatus;
    final caption = sub == null
        ? 'No subscription — Free plan'
        : sub == 'trial'
        ? 'Trial subscription'
        : sub == 'active'
        ? (s.purchasedSeats != null
              ? 'Active · ${s.purchasedSeats} seat${s.purchasedSeats == 1 ? '' : 's'} purchased'
              : 'Active subscription')
        : 'Subscription $sub';
    return StatTile(
      label: 'Plan',
      value: plan,
      color: AppColors.primary,
      icon: Icons.workspace_premium_outlined,
      caption: caption,
      onTap: () => context.push(withNavSource('/app/billing', 'usage')),
    );
  }

  // Cap tile with the honesty rules: null cap = "Unlimited plan" (no X/null, no bar);
  // >=80% amber, at/over red — ALWAYS with words+icon (never color alone).
  Widget _capTile({
    required String label,
    required UsageCap cap,
    required IconData icon,
    required String noun,
    required String capReachedHint,
    VoidCallback? onTap,
    String? zeroCaption,
  }) {
    String value;
    String caption;
    Color color = AppColors.success;
    if (cap.unlimited) {
      value = '${cap.used}';
      caption = 'Unlimited plan';
    } else {
      value = '${cap.used} / ${cap.max}';
      final left = cap.remaining ?? 0;
      if (cap.used >= cap.max!) {
        color = AppColors.error;
        caption = capReachedHint;
      } else if ((cap.fraction ?? 0) >= 0.8) {
        color = AppColors.warning;
        caption = '$left $noun${left == 1 ? '' : 's'} left';
      } else {
        caption = '$left $noun${left == 1 ? '' : 's'} remaining';
      }
    }
    if (cap.used == 0 && zeroCaption != null) caption = zeroCaption;
    return StatTile(
      label: label,
      value: value,
      color: color,
      icon: icon,
      caption: caption,
      onTap: onTap,
    );
  }

  Widget _waMessagesTile(UsageSummary s) {
    if (!s.whatsappEnabled) {
      return StatTile(
        label: 'WhatsApp messages',
        value: '—',
        color: AppColors.whatsapp,
        icon: Icons.lock_outline,
        caption: 'WhatsApp not enabled on this plan',
        onTap: () => context.push(
          withNavSource('/app/settings/whatsapp-connect', 'usage'),
        ),
      );
    }
    final wa = _wa;
    if (wa == null) {
      return const StatTile(
        label: 'WhatsApp messages',
        value: '—',
        color: AppColors.whatsapp,
        icon: Icons.chat_outlined,
        caption: 'Usage unavailable right now',
      );
    }
    final included = wa.included;
    final value = included == null
        ? '${wa.billableConversations}'
        : '${wa.billableConversations} / $included';
    final over = wa.overageConversations > 0;
    return StatTile(
      label: 'WhatsApp messages',
      value: value,
      color: over ? AppColors.warning : AppColors.whatsapp,
      icon: Icons.chat_outlined,
      caption: over
          ? '${wa.overageConversations} over plan — billed at month end'
          : (included == null
                ? 'Unlimited on this plan · this month'
                : 'This month'),
      onTap: () =>
          context.push(withNavSource('/app/billing/wa-usage', 'usage')),
    );
  }

  Widget _waCostTile(WaUsage wa) {
    return StatTile(
      label: 'WhatsApp est. charges',
      value: '₹${(wa.estimatedMetaChargesInr ?? 0).toStringAsFixed(2)}',
      color: AppColors.secondary,
      icon: Icons.currency_rupee_rounded,
      caption: 'Estimated — final per Meta invoice',
      onTap: () =>
          context.push(withNavSource('/app/billing/wa-usage', 'usage')),
    );
  }

  Widget _storageTile() {
    final st = _storage;
    if (st == null || !st.r2Configured) {
      return const StatTile(
        label: 'Recording storage',
        value: '—',
        color: AppColors.accentViolet,
        icon: Icons.mic_none_outlined,
        caption: 'Not available',
      );
    }
    final approx = st.unsizedCount > 0 ? '~' : '';
    final kept = st.retentionDays == null
        ? 'kept indefinitely'
        : 'kept ${st.retentionDays} days';
    return StatTile(
      label: 'Recording storage',
      value: '$approx${_formatBytes(st.totalBytes)}',
      color: AppColors.accentViolet,
      icon: Icons.mic_none_outlined,
      caption:
          '${st.recordingCount} recording${st.recordingCount == 1 ? '' : 's'} · $kept',
      onTap: () =>
          context.push(withNavSource('/app/calls/sync-health', 'usage')),
    );
  }
}

String _formatBytes(int bytes) {
  if (bytes >= 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
  if (bytes >= 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  if (bytes >= 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '$bytes B';
}

const _monthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String _monthLabel(String ym) {
  final p = ym.split('-');
  if (p.length < 2) return ym;
  final m = int.tryParse(p[1]);
  if (m == null || m < 1 || m > 12) return ym;
  return '${_monthNames[m - 1]} ${p[0]}';
}
