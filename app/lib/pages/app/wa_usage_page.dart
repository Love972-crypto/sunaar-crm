import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/nav_source.dart';
import '../../core/theme.dart';
import '../../models/wa_usage.dart';
import '../../services/billing_api.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

/// Tenant-facing WhatsApp Cloud API usage and estimated Meta charges.
class WaUsagePage extends StatefulWidget {
  const WaUsagePage({super.key, this.debugUsage});

  /// Test seam: inject a usage payload to render deterministic states without the network.
  final WaUsage? debugUsage;

  @override
  State<WaUsagePage> createState() => _WaUsagePageState();
}

class _WaUsagePageState extends State<WaUsagePage> {
  bool _loading = true;
  Object? _error;
  WaUsage? _data;
  String? _month; // null = current; set when stepping months

  @override
  void initState() {
    super.initState();
    if (widget.debugUsage != null) {
      _data = widget.debugUsage;
      _month = widget.debugUsage!.month;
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
    try {
      final data = await context.read<BillingApi>().fetchWaUsage(month: _month);
      if (!mounted) return;
      setState(() {
        _data = data;
        _month = data.month;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  void _stepMonth(int delta) {
    final cur = _data?.month ?? _month ?? _currentMonth();
    final p = cur.split('-');
    final y = int.tryParse(p[0]) ?? DateTime.now().year;
    final m = int.tryParse(p.length > 1 ? p[1] : '') ?? DateTime.now().month;
    final d = DateTime(y, m + delta, 1);
    _month =
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}';
    _load();
  }

  bool get _atCurrentMonth {
    final cur = _data?.month ?? _month ?? _currentMonth();
    return cur.compareTo(_currentMonth()) >= 0;
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'wa-usage',
      // Fixed standard header above the scroll (no card) — matches Call report.
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: context.pageHeaderPadding, child: _header()),
          Padding(
            padding: context.pageHeaderPadding,
            child: const AppInlineNotice(
              title:
                  'A WhatsApp conversation is charged once per customer per 24 '
                  'hours, whatever the message count inside it.',
              message:
                  'The figures here are an estimate from Meta’s published rate '
                  'card. Meta’s invoice is the authority.',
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
              if (_loading && _data == null)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 56),
                  child: BrandLoadingView(message: 'Loading usage...'),
                )
              else if (_error != null)
                _errorBox()
              else if (_data != null)
                _content(_data!)
              else
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 56),
                  child: BrandLoadingView(message: 'Loading usage...'),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _header() {
    final title = AppPageVisualTitle(
      child: Text(
        'WhatsApp usage & cost',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final refresh = _IconAction(
      icon: Icons.refresh_rounded,
      tooltip: 'Refresh usage',
      onTap: _loading ? null : _load,
    );
    if (context.isCompact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          title,
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(child: _monthSelector()),
              const SizedBox(width: AppSpacing.sm),
              refresh,
            ],
          ),
        ],
      );
    }
    return PageHeaderRow(
      title: title,
      showPageVisual: false,
      actions: [
        SizedBox(width: 320, child: _monthSelector()),
        refresh,
      ],
    );
  }

  Widget _monthSelector() {
    final colors = context.colors;
    final ym = _data?.month ?? _month ?? _currentMonth();
    return Container(
      height: 44,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        children: [
          _StepperButton(
            icon: Icons.chevron_left_rounded,
            tooltip: 'Previous month',
            onTap: _loading ? null : () => _stepMonth(-1),
          ),
          Expanded(
            child: Text(
              _monthLabel(ym),
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 14.5,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          _StepperButton(
            icon: Icons.chevron_right_rounded,
            tooltip: 'Next month',
            onTap: (_loading || _atCurrentMonth) ? null : () => _stepMonth(1),
          ),
        ],
      ),
    );
  }

  Widget _errorBox() {
    return EmptyState(
      icon: Icons.cloud_off_outlined,
      title: 'Could not load usage',
      message: 'Please check your connection and try again.',
      actionLabel: 'Retry',
      onAction: _load,
    );
  }

  Widget _content(WaUsage u) {
    if (!u.whatsappEnabled) {
      return _anim(_notEntitledCard(), 40);
    }

    final blocks = <Widget>[
      _anim(_kpiGrid(u), 40),
      const SizedBox(height: AppSpacing.lg),
    ];

    if (!u.hasActivity) {
      blocks.add(_anim(_noActivityCard(u), 80));
      blocks.add(const SizedBox(height: AppSpacing.lg));
      blocks.add(_anim(_rateSourceCard(u), 120));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: blocks,
      );
    }

    blocks.add(_anim(_detailsGrid(u), 80));
    blocks.add(const SizedBox(height: AppSpacing.md));
    blocks.add(_anim(_footnote(u), 140));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: blocks,
    );
  }

  Widget _kpiGrid(WaUsage u) {
    final items = [
      _MetricData(
        'Billable messages',
        _compactCount(u.billableMessageTotal),
        Icons.mark_email_read_outlined,
        AppColors.primary,
        'Delivered-message basis',
      ),
      _MetricData(
        'Meta estimate',
        _inr(u.estimatedMetaCharges),
        Icons.receipt_long_outlined,
        AppColors.tertiary,
        u.estimated ? 'Until Meta reconciliation' : 'Finalized',
      ),
      _MetricData(
        'Free service replies',
        _compactCount(u.freeServiceMessages),
        Icons.support_agent_rounded,
        AppColors.success,
        'No Meta charge',
      ),
      _MetricData(
        'Overage estimate',
        _inr(u.overageEstimateInr),
        Icons.trending_up_rounded,
        u.hasOverage ? AppColors.warning : AppColors.success,
        u.hasOverage
            ? '${u.overageMessageTotal} extra messages'
            : 'Within allowance',
      ),
    ];
    return LayoutBuilder(
      builder: (_, constraints) {
        final columns = constraints.maxWidth >= 1120
            ? 4
            : constraints.maxWidth >= 700
            ? 2
            : 1;
        const gap = AppSpacing.sm;
        final w = (constraints.maxWidth - (gap * (columns - 1))) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final item in items)
              SizedBox(width: w, child: _metricCard(item)),
          ],
        );
      },
    );
  }

  Widget _metricCard(_MetricData data) {
    final colors = context.colors;
    return _Hoverable(
      builder: (hover) => LiquidGlassSurface(
        accent: data.color,
        hover: hover,
        padding: const EdgeInsets.all(AppSpacing.md),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 118),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: data.color,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  boxShadow: [
                    BoxShadow(
                      color: data.color.withValues(alpha: hover ? 0.40 : 0.26),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                      spreadRadius: -4,
                    ),
                  ],
                ),
                child: Icon(data.icon, size: 18, color: Colors.white),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                data.value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: context.prominentValueSize,
                  fontWeight: FontWeight.w800,
                  color: colors.textPrimary,
                  letterSpacing: 0,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                data.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
              ),
              Text(
                data.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: colors.textTertiary, fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailsGrid(WaUsage u) {
    return LayoutBuilder(
      builder: (_, constraints) {
        if (constraints.maxWidth < 900) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _allowanceCard(u),
              const SizedBox(height: AppSpacing.lg),
              _categoriesCard(u),
              const SizedBox(height: AppSpacing.lg),
              _rateSourceCard(u),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: 3,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _allowanceCard(u),
                  const SizedBox(height: AppSpacing.lg),
                  _categoriesCard(u),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.lg),
            Expanded(flex: 2, child: _rateSourceCard(u)),
          ],
        );
      },
    );
  }

  Widget _notEntitledCard() {
    return _card(
      title: 'WhatsApp is not on this plan',
      icon: Icons.lock_outline_rounded,
      accent: AppColors.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Cloud API usage and cost tracking appears here once WhatsApp messaging is enabled for this workspace.',
            style: TextStyle(color: context.colors.textSecondary, height: 1.45),
          ),
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () =>
                  context.push(withNavSource('/app/billing', 'wa-usage')),
              icon: const Icon(Icons.arrow_upward_rounded, size: 18),
              label: const Text('See plans'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _noActivityCard(WaUsage u) {
    return _card(
      title: 'No WhatsApp activity in ${_monthLabel(u.month)}',
      icon: Icons.forum_outlined,
      accent: context.colors.textSecondary,
      child: Text(
        'No delivered Cloud API messages were recorded for this month. Pick another month or refresh after Meta delivery receipts arrive.',
        style: TextStyle(color: context.colors.textSecondary, height: 1.45),
      ),
    );
  }

  Widget _allowanceCard(WaUsage u) {
    final limit = u.includedMessageLimit;
    if (u.unlimited || limit == null) {
      return _card(
        title: 'No platform overage',
        icon: Icons.all_inclusive_rounded,
        accent: AppColors.success,
        child: Text(
          'This plan includes unlimited WhatsApp message allowance in Anvatrix. Meta pass-through rates are still shown for visibility.',
          style: TextStyle(color: context.colors.textSecondary, height: 1.45),
        ),
      );
    }

    final used = u.billableMessageTotal;
    final pct = limit > 0 ? (used / limit).clamp(0.0, 1.0) : 0.0;
    final over = u.hasOverage;
    return _card(
      title: u.allFree
          ? 'No billable messages yet'
          : '$used of $limit included messages used',
      icon: Icons.donut_large_rounded,
      accent: over ? AppColors.warning : AppColors.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            u.allFree
                ? 'All recorded WhatsApp activity this month is free service reply traffic.'
                : 'After $limit included messages, extra delivered messages are estimated at the active Meta rate card.',
            style: TextStyle(color: context.colors.textSecondary, height: 1.45),
          ),
          const SizedBox(height: AppSpacing.md),
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 8,
              backgroundColor: context.colors.border,
              valueColor: AlwaysStoppedAnimation<Color>(
                over ? AppColors.warning : AppColors.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _categoriesCard(WaUsage u) {
    final paidRows = u.categories.where((c) => c.messageCount > 0).toList();
    final rows = <Widget>[];
    for (final c in paidRows) {
      if (rows.isNotEmpty) {
        rows.add(Divider(height: AppSpacing.lg, color: context.colors.border));
      }
      rows.add(_categoryRow(c));
    }
    if (u.freeServiceMessages > 0) {
      if (rows.isNotEmpty) {
        rows.add(Divider(height: AppSpacing.lg, color: context.colors.border));
      }
      rows.add(_freeServiceRow(u.freeServiceMessages));
    }
    if (rows.isEmpty) {
      rows.add(
        Text(
          'No billable category rows yet.',
          style: TextStyle(color: context.colors.textSecondary),
        ),
      );
    }
    return _card(
      title: 'By category',
      icon: Icons.category_outlined,
      accent: AppColors.accentViolet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
  }

  Widget _categoryRow(WaCategoryUsage c) {
    final cost = c.estimatedCostInr ?? ((c.rateInr ?? 0) * c.messageCount);
    return LayoutBuilder(
      builder: (_, constraints) {
        final narrow = constraints.maxWidth < 520;
        final label = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _catLabel(c.category),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              c.rateInr == null
                  ? 'Meta rate card'
                  : '${_rate(c.rateInr!)} / delivered msg',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
              ),
            ),
          ],
        );
        final numbers = Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _miniValue('${c.messageCount}', 'messages'),
            const SizedBox(width: AppSpacing.md),
            _miniValue(_inr(cost), 'estimate', alignEnd: true),
          ],
        );
        if (narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              label,
              const SizedBox(height: AppSpacing.sm),
              numbers,
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: label),
            const SizedBox(width: AppSpacing.md),
            numbers,
          ],
        );
      },
    );
  }

  Widget _freeServiceRow(int count) {
    return Row(
      children: [
        Expanded(
          child: Text(
            'Free service replies',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Text(
          '$count free',
          style: const TextStyle(
            color: AppColors.successInk,
            fontSize: 13,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }

  Widget _rateSourceCard(WaUsage u) {
    final source =
        u.pricingSource ?? 'Meta WhatsApp Business Platform rate card';
    // Canonical dd-MMM-yyyy; falls back to the raw value if unparseable.
    final effectiveDate = formatDate(u.ratesEffectiveFrom);
    final effective = u.ratesEffectiveFrom == null
        ? 'Active rate card'
        : 'Effective ${effectiveDate.isEmpty ? u.ratesEffectiveFrom : effectiveDate}';
    final currency = u.rateCurrency ?? 'INR';
    return _card(
      title: 'Cloud API pricing source',
      icon: Icons.cloud_sync_outlined,
      accent: AppColors.secondary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sourceLine(Icons.verified_outlined, source),
          const SizedBox(height: AppSpacing.sm),
          _sourceLine(Icons.event_available_outlined, '$effective - $currency'),
          const SizedBox(height: AppSpacing.sm),
          _sourceLine(
            Icons.sync_rounded,
            u.autoUpdateNote ??
                'Page refreshes from active database rate-card rows whenever Meta rates are synced.',
          ),
        ],
      ),
    );
  }

  Widget _sourceLine(IconData icon, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 17, color: context.colors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 13,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  Widget _miniValue(String value, String label, {bool alignEnd = false}) {
    return Column(
      crossAxisAlignment: alignEnd
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.colors.textPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
        Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: context.colors.textTertiary, fontSize: 11.5),
        ),
      ],
    );
  }

  Widget _footnote(WaUsage u) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      child: Text(
        'Meta bills Cloud API traffic when a message is delivered, not when queued. This report is estimated until delivery receipts and Meta billing reconciliation settle.',
        style: TextStyle(
          color: context.colors.textSecondary,
          fontSize: 12,
          fontStyle: FontStyle.italic,
        ),
      ),
    );
  }

  Widget _card({
    required String title,
    required IconData icon,
    required Color accent,
    required Widget child,
  }) {
    return _Hoverable(
      builder: (hover) => LiquidGlassSurface(
        accent: accent,
        hover: hover,
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 32,
                  height: 32,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: accent.withValues(
                      alpha: context.colors.isDark ? 0.20 : 0.12,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    border: Border.all(color: accent.withValues(alpha: 0.20)),
                  ),
                  child: Icon(icon, size: 18, color: accent),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.md),
            child,
          ],
        ),
      ),
    );
  }

  Widget _anim(Widget child, int delayMs) => child
      .animate()
      .fadeIn(duration: AppDuration.entrance, delay: delayMs.ms)
      .slideY(
        begin: 0.06,
        end: 0,
        duration: AppDuration.entrance,
        delay: delayMs.ms,
        curve: AppCurve.standard,
      );

  static String _currentMonth() {
    final now = DateTime.now();
    return '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
  }

  static const _months = [
    '',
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

  static String _monthLabel(String ym) {
    final p = ym.split('-');
    if (p.length < 2) return ym;
    final m = int.tryParse(p[1]) ?? 0;
    return '${m >= 1 && m <= 12 ? _months[m] : p[1]} ${p[0]}';
  }

  static String _catLabel(String c) {
    switch (c) {
      case 'marketing':
        return 'Marketing';
      case 'utility':
        return 'Utility';
      case 'authentication':
        return 'Authentication';
      case 'service':
        return 'Service';
      default:
        return c.isEmpty ? 'Unknown' : c;
    }
  }

  static String _compactCount(int n) {
    if (n >= 10000000) return '${(n / 10000000).toStringAsFixed(1)}cr';
    if (n >= 100000) return '${(n / 100000).toStringAsFixed(1)}L';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }

  static String _inr(double v) {
    final neg = v < 0;
    final cents = (v.abs() * 100).round();
    final rupees = cents ~/ 100;
    final paise = (cents % 100).toString().padLeft(2, '0');
    final s = rupees.toString();
    String grouped;
    if (s.length <= 3) {
      grouped = s;
    } else {
      final last3 = s.substring(s.length - 3);
      final rest = s.substring(0, s.length - 3);
      final b = StringBuffer();
      for (var i = 0; i < rest.length; i++) {
        if (i > 0 && (rest.length - i) % 2 == 0) b.write(',');
        b.write(rest[i]);
      }
      grouped = '$b,$last3';
    }
    return '${neg ? '-' : ''}\u20b9$grouped.$paise';
  }

  static String _rate(double v) {
    var s = v.toStringAsFixed(4);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '');
      s = s.replaceFirst(RegExp(r'\.$'), '');
    }
    return '\u20b9$s';
  }
}

class _MetricData {
  const _MetricData(
    this.label,
    this.value,
    this.icon,
    this.color,
    this.caption,
  );
  final String label;
  final String value;
  final IconData icon;
  final Color color;
  final String caption;
}

class _IconAction extends StatefulWidget {
  const _IconAction({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  State<_IconAction> createState() => _IconActionState();
}

class _IconActionState extends State<_IconAction> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    final colors = context.colors;
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: enabled ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) {
          if (enabled) setState(() => _hover = true);
        },
        onExit: (_) {
          if (enabled) setState(() => _hover = false);
        },
        child: GestureDetector(
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: AppDuration.hover,
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: _hover ? colors.surfaceMuted : colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(
                color: _hover
                    ? AppColors.primary.withValues(alpha: 0.30)
                    : colors.border,
              ),
            ),
            child: Icon(
              widget.icon,
              color: enabled ? colors.textSecondary : colors.textTertiary,
            ),
          ),
        ),
      ),
    );
  }
}

class _StepperButton extends StatelessWidget {
  const _StepperButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: onTap,
        icon: Icon(icon),
        color: context.colors.textSecondary,
        disabledColor: context.colors.textTertiary.withValues(alpha: 0.55),
        splashRadius: 22,
      ),
    );
  }
}

class _Hoverable extends StatefulWidget {
  const _Hoverable({required this.builder});
  final Widget Function(bool hover) builder;

  @override
  State<_Hoverable> createState() => _HoverableState();
}

class _HoverableState extends State<_Hoverable> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final child = widget.builder(_hover);
    return MouseRegion(
      cursor: MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: child,
    );
  }
}
