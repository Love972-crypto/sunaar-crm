import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/nav_source.dart';
import '../../core/theme.dart';
import '../../models/billing.dart';
import '../../services/billing_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// The page header block — the page title — carrying the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key billingHeaderKey = ValueKey<String>('billing-header');

/// Everything under that header — the Meta-billing notice, the current-plan
/// banner, the WhatsApp usage link, the cycle toggle and the plan grid — at the
/// SAME gutter (`context.workforceBodyPadding`). The header already spent the
/// body's top pad and the section gap below itself, so this block opens flush
/// at 0.
const Key billingBodyKey = ValueKey<String>('billing-body');

/// Billing & plans (apptask Day-32, §7.15). A premium pricing table: equal-height
/// plan cards (IntrinsicHeight) with a highlighted "popular" plan, hover-lift,
/// staged entrance via flutter_animate (the app's motion standard — see
/// landing_style.dart), and a shimmer skeleton while loading. Subscribing opens the
/// Razorpay-hosted checkout (UPI AutoPay mandate). Admin-tier (route + backend gate).
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the scrolling body, so the page title and
/// everything under it sit on ONE inset: 28 across / 24 down at gap 16 from
/// 600px up, 16 across / 16 down at gap 12 on a phone. Figma Money › Billing &
/// plans — Desktop `104:573` / DARK `107:3488`, Tablet `107:1225`, Mobile
/// `107:2544` / DARK `107:4239`.
///
/// Banded by `anvBandFor` (edges 600 and 1024), NOT by `Responsive` (edge 900).
/// The scroll view used to carry ONE flat symmetric inset — 24 across, 32 down —
/// at every width, so a phone got a desktop's gutter and no band edge existed at
/// all. Only the 599 → 600 edge moves the number now.
///
/// The 1120 content cap is unchanged and still owns the wide-window centring; it
/// wraps both keyed blocks, so the gutter is spent INSIDE the cap exactly where
/// the scroll view's own padding used to be.
class BillingPage extends StatefulWidget {
  const BillingPage({super.key});

  @override
  State<BillingPage> createState() => _BillingPageState();
}

class _BillingPageState extends State<BillingPage> {
  bool _loading = true;
  Object? _error;
  List<BillingPlan> _plans = const [];
  BillingSubscription? _sub;
  String _cycle = 'monthly';
  String? _busyCode; // the plan currently being subscribed

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<BillingApi>();
      // The CATALOG is essential (error if it fails). A subscription-read blip must NOT
      // hide the plans — degrade to "on Free" so the user can still see + buy a plan.
      final plans = await api.getPlans();
      BillingSubscription? sub;
      try {
        sub = await api.getSubscription();
      } catch (_) {
        sub = null;
      }
      if (!mounted) return;
      setState(() {
        _plans = plans;
        _sub = sub;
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

  // [cycle] is passed by the card: a NEW subscribe uses the toggle's cycle; a Renew /
  // Complete-payment on the CURRENT plan uses that plan's existing cycle (never silently
  // flips yearly→monthly). [seats] preserves the tenant's current seat count (Razorpay
  // bills quantity=seats) — a Renew must NOT reset 5 seats back to 1.
  Future<void> _subscribe(BillingPlan plan, String cycle) async {
    if (_busyCode != null) return;
    setState(() => _busyCode = plan.code);
    try {
      final r = await context.read<BillingApi>().subscribe(
        planCode: plan.code,
        billingCycle: cycle,
        seats: _sub?.seats ?? 1,
      );
      var opened = false;
      // Prefer OUR Standard-Checkout bridge page — Razorpay's rzp.io hosted page
      // (short_url) is not enabled on every account ("Hosted page is not available");
      // short_url stays only as a legacy fallback.
      final checkoutUrl = (r.checkoutUrl != null && r.checkoutUrl!.isNotEmpty)
          ? r.checkoutUrl
          : r.shortUrl;
      if (checkoutUrl != null && checkoutUrl.isNotEmpty) {
        // A launch failure must NOT collapse into "subscribe failed" — the subscription IS
        // created server-side by now; we still want the success message + reload below.
        try {
          opened = await launchUrl(
            Uri.parse(checkoutUrl),
            mode: LaunchMode.externalApplication,
          );
        } catch (_) {
          opened = false;
        }
      }
      if (!mounted) return;
      AppSnack.success(
        context,
        opened
            ? 'Checkout opened — finish the payment there; your plan updates once confirmed.'
            : 'Subscription created — tap "Complete payment" on your plan to authorize it.',
        title: 'Almost there',
      );
      await _load();
    } on DioException catch (e) {
      if (!mounted) return;
      AppSnack.error(context, _err(e));
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not start checkout. Please try again.');
    } finally {
      if (mounted) setState(() => _busyCode = null);
    }
  }

  String _err(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'billing_unconfigured':
        return 'Billing isn\'t set up on the server yet.';
      case 'plan_not_configured':
        return 'This plan isn\'t available for checkout yet.';
      case 'razorpay_error':
        final m = data is Map ? data['message']?.toString() : null;
        return m ?? 'Razorpay could not create the subscription.';
      case 'forbidden':
        return 'Only an admin can manage billing.';
    }
    if (e.type == DioExceptionType.connectionError) {
      return 'Couldn\'t connect. Check your internet and try again.';
    }
    return 'Could not start checkout. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    // A FOCUSED page (own AppBar + back arrow, NO nav rail) — mirrors the Import History
    // page so the chrome is uniform. The back arrow pops if there's a stack, else falls
    // back to the app home. The scroll view sits at the TOP (the old `Center(child:
    // scroll)` vertically-centered short content → the big top gap).
    return AppShell(
      activeNav: 'billing',
      child: SafeArea(child: _stateBody()),
    );
  }

  /// Loading uses the SAME branded loader as every other page (BrandLoadingView — NOT a
  /// grey skeleton; uniform UI). Error + empty are full-height centered (no blank region);
  /// data scrolls from the top.
  Widget _stateBody() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading plans…');
    }
    if (_error != null) {
      return Center(child: SingleChildScrollView(child: _errorBox()));
    }
    if (_plans.isEmpty) {
      return Center(child: SingleChildScrollView(child: _emptyBox()));
    }
    // The page gutter moved off the scroll view and onto the two keyed blocks
    // below, so ONE widget owns each and the inset stays inside the scrollable
    // (an over-scroll still paints to the edge). Both blocks sit inside the
    // 1120 cap, exactly where the scroll view's own padding used to.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1120),
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(left: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: billingHeaderKey,
                padding: context.workforceHeaderPadding,
                child: _headerBlock(),
              ),
              Padding(
                key: billingBodyKey,
                padding: context.workforceBodyPadding,
                child: _body(),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The page title. It carries no bottom spacer of its own: the gap down to
  /// the body is the header block's bottom pad (`context.workforceGap`).
  Widget _headerBlock() {
    return Text(
      'Billing & plans',
      style: TextStyle(
        color: context.colors.textPrimary,
        fontSize: context.pageTitleSize,
        fontWeight: FontWeight.w800,
      ),
    );
  }

  Widget _body() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Approved W6 notice, reduced to the half the page cannot already show:
        // the frame's first line is the live plan summary, which this page
        // renders below. What was missing is WHO bills WhatsApp — the link at
        // :337 routes there but never says the charge is Meta's, not ours.
        const AppInlineNotice(
          title:
              'WhatsApp usage & cost is billed by Meta and shown on its own '
              'screen.',
        ),
        if (context.showHeaderSubtitle) ...[
          const SizedBox(height: 4),
          _anim(_titleBlock(), 0),
        ],
        const SizedBox(height: AppSpacing.xl),
        _anim(_currentBanner(), 60),
        const SizedBox(height: AppSpacing.md),
        _anim(_waUsageLink(), 90),
        const SizedBox(height: AppSpacing.xl),
        _anim(Center(child: _cycleToggle()), 120),
        const SizedBox(height: AppSpacing.xl),
        _anim(_planGrid(), 180),
      ],
    );
  }

  /// Staged entrance — the app's motion standard (AppDuration.entrance /
  /// AppCurve.standard, the same fade+slide the landing/auth pages use).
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

  Widget _emptyBox() {
    return const EmptyState(
      icon: Icons.inbox_outlined,
      title: 'No plans available',
      message: 'Plans aren\'t configured yet. Please check back soon.',
    );
  }

  Widget _titleBlock() {
    // The page title lives in the AppBar; this is the supporting lead-in below it.
    return Align(
      alignment: Alignment.centerLeft,
      child: Text(
        'Choose the plan that fits your team — upgrade or downgrade anytime.',
        style: TextStyle(color: context.colors.textSecondary, fontSize: 13.5),
      ),
    );
  }

  Widget _errorBox() {
    return EmptyState(
      icon: Icons.error_outline,
      title: 'Could not load billing',
      message: 'Please check your connection and try again.',
      actionLabel: 'Retry',
      onAction: _load,
    );
  }

  Widget _currentBanner() {
    final s = _sub;
    final paid = s != null && s.planCode != 'free';
    // "Recoverable" = still attached to the paid plan (active/trial, or the dunning
    // states past_due/suspended). expired/cancelled = truly lapsed → back on Free.
    final recoverable =
        paid &&
        (s.status == 'active' ||
            s.status == 'trial' ||
            s.status == 'past_due' ||
            s.status == 'suspended');
    final seatsTxt = (s?.seats != null)
        ? ' · ${s!.seats} seat${s.seats == 1 ? '' : 's'}'
        : '';
    // Single Text per branch (reads cleanly AND stays assertable as one widget). A free
    // tenant never shows a paid status like "Pending activation".
    final String text;
    if (s == null || s.planCode == 'free') {
      text = 'You are on the Free plan.';
    } else if (recoverable) {
      text = 'Current plan: ${s.planName} · ${_statusLabel(s.status)}$seatsTxt';
    } else {
      text =
          'Your ${s.planName} plan '
          '${s.status == 'cancelled' ? 'was cancelled' : 'has expired'}'
          ' — you are on the Free plan.';
    }
    final tint = (s?.isActive ?? false)
        ? AppColors.success
        : (recoverable ? AppColors.primary : context.colors.textSecondary);
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
        boxShadow: context.colors.isDark ? null : AppShadow.sm,
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: tint.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(
              Icons.workspace_premium_outlined,
              size: 19,
              color: tint,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Day 77 — entry point to the WhatsApp usage & cost report (admin-tier).
  Widget _waUsageLink() {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: () =>
            context.push(withNavSource('/app/billing/wa-usage', 'billing')),
        icon: const FaIcon(
          FontAwesomeIcons.whatsapp,
          size: 18,
          color: AppColors.whatsapp,
        ),
        label: const Text('WhatsApp usage & cost'),
      ),
    );
  }

  Widget _cycleToggle() {
    // A CUSTOM pill toggle (not Material SegmentedButton, whose subtle secondaryContainer
    // tint made it ambiguous which side was selected): the selected option is a SOLID
    // indigo pill with white text, the other is plain grey — unmistakable. The long
    // "· 2 months free" label collapses under 480px so it never wraps on a phone.
    final narrow = MediaQuery.sizeOf(context).width < 480;
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: context.colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _cycleOption('monthly', 'Monthly'),
          _cycleOption('yearly', narrow ? 'Yearly' : 'Yearly · 2 months free'),
        ],
      ),
    );
  }

  Widget _cycleOption(String value, String label) {
    final selected = _cycle == value;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          onTap: selected ? null : () => setState(() => _cycle = value),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            curve: AppCurve.standard,
            constraints: const BoxConstraints(
              minHeight: 44,
            ), // >= 44px tap target
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.lg,
              vertical: 10,
            ),
            decoration: BoxDecoration(
              color: selected ? AppColors.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(AppRadius.pill),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected
                    ? AppColors.onPrimary
                    : context.colors.textSecondary,
                fontWeight: FontWeight.w600,
                fontSize: 13.5,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _planGrid() {
    return LayoutBuilder(
      builder: (ctx, c) {
        final w = c.maxWidth;
        if (w >= 980) {
          return _equalRow(_plans);
        } else if (w >= 620) {
          final rows = <Widget>[];
          for (var i = 0; i < _plans.length; i += 2) {
            if (i > 0) rows.add(const SizedBox(height: AppSpacing.lg));
            rows.add(
              _equalRow(_plans.sublist(i, (i + 2).clamp(0, _plans.length))),
            );
          }
          return Column(children: rows);
        }
        return Column(
          children: [
            for (var i = 0; i < _plans.length; i++) ...[
              if (i > 0) const SizedBox(height: AppSpacing.lg),
              _cardFor(_plans[i], fill: false),
            ],
          ],
        );
      },
    );
  }

  /// A row of equal-height cards: IntrinsicHeight stretches every card to the tallest,
  /// and each card's CTA is pushed to the bottom (Spacer) → all CTAs align on one line.
  Widget _equalRow(List<BillingPlan> items) {
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: AppSpacing.lg),
            Expanded(child: _cardFor(items[i], fill: true)),
          ],
        ],
      ),
    );
  }

  Widget _cardFor(BillingPlan p, {required bool fill}) {
    final s = _sub;
    // "Attached" = still on a paid plan (active/trial, or the recoverable dunning states
    // past_due/suspended). expired/cancelled fall back to Free, so the lapsed plan's card
    // shows "Subscribe" (renew) again instead of an inert "current" chip.
    final attached =
        s != null &&
        s.planCode != 'free' &&
        (s.status == 'active' ||
            s.status == 'trial' ||
            s.status == 'past_due' ||
            s.status == 'suspended');
    final effectivePlan = attached ? s.planCode : 'free';
    final isCurrent = p.code == effectivePlan;
    // A current plan that is NOT healthily active needs an ACTION, not an inert chip:
    //   trial              -> mandate not yet authorized/charged -> "Complete payment"
    //   past_due/suspended -> failed renewal (dunning)           -> "Renew"
    // Only 'active' stays the healthy green "Current plan" chip.
    final needsAction =
        isCurrent &&
        attached &&
        (s.status == 'trial' ||
            s.status == 'past_due' ||
            s.status == 'suspended');
    final actionLabel = (s != null && s.status == 'trial')
        ? 'Complete payment'
        : 'Renew';
    // The current plan shows + renews on ITS OWN billing cycle (never silently flipped to
    // the toggle); other cards follow the Monthly/Yearly toggle.
    final effectiveCycle = (isCurrent && attached) ? s.billingCycle : _cycle;
    final subscribeLabel = _subscribeLabel(effectivePlan, p.code);
    return _PlanCard(
      plan: p,
      cycle: effectiveCycle,
      isCurrent: isCurrent,
      needsAction: needsAction,
      actionLabel: actionLabel,
      subscribeLabel: subscribeLabel,
      isPopular: p.code == 'growth',
      fill: fill,
      busy: _busyCode == p.code,
      canTap: _busyCode == null,
      onSubscribe: _subscribe,
    );
  }

  static String _statusLabel(String s) {
    switch (s) {
      case 'active':
        return 'Active';
      case 'trial':
        return 'Pending activation';
      case 'past_due':
        return 'Payment due';
      case 'suspended':
        return 'Suspended';
      case 'expired':
        return 'Expired';
      case 'cancelled':
        return 'Cancelled';
      default:
        return s;
    }
  }

  static String _subscribeLabel(String current, String target) {
    final currentRank = _planRank(current);
    final targetRank = _planRank(target);
    if (targetRank > currentRank) return 'Upgrade';
    if (targetRank < currentRank) return 'Downgrade';
    return 'Subscribe';
  }

  static int _planRank(String code) {
    switch (code) {
      case 'starter':
        return 1;
      case 'growth':
        return 2;
      case 'enterprise':
        return 3;
      default:
        return 0;
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Plan card — premium, equal-height, hover-lift.
// ─────────────────────────────────────────────────────────────────────────────
class _PlanCard extends StatefulWidget {
  const _PlanCard({
    required this.plan,
    required this.cycle,
    required this.isCurrent,
    required this.needsAction,
    required this.actionLabel,
    required this.subscribeLabel,
    required this.isPopular,
    required this.fill,
    required this.busy,
    required this.canTap,
    required this.onSubscribe,
  });

  final BillingPlan plan;
  final String cycle;
  final bool isCurrent;
  final bool needsAction;
  final String actionLabel;
  final String subscribeLabel;
  final bool isPopular;
  final bool fill;
  final bool busy;
  final bool canTap;
  final void Function(BillingPlan plan, String cycle) onSubscribe;

  @override
  State<_PlanCard> createState() => _PlanCardState();
}

class _PlanCardState extends State<_PlanCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final p = widget.plan;
    // Green border = your healthy current plan; indigo = the recommended (popular) plan
    // OR a current plan that needs attention (dunning). Distinct emphases so "you're
    // here" and "consider this" never read as the same signal.
    final healthyCurrent = widget.isCurrent && !widget.needsAction;
    final showBadge = widget.isPopular && !widget.isCurrent;
    final emphasized = healthyCurrent || widget.isPopular || widget.needsAction;
    final Color borderColor = _hover
        ? AppColors.primary
        : healthyCurrent
        ? AppColors.success
        : (widget.isPopular || widget.needsAction)
        ? AppColors.primary
        : context.colors.border;
    final borderWidth = (_hover || emphasized) ? 1.5 : 1.0;
    final shadow = _hover
        ? AppShadow.lg
        : (emphasized ? AppShadow.md : AppShadow.sm);
    final price = widget.cycle == 'yearly' ? p.priceYearly : p.priceMonthly;
    final features = _features(p);

    final col = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: widget.fill ? MainAxisSize.max : MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                p.name,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (showBadge) const _PopularBadge(),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          _tagline(p),
          style: TextStyle(color: context.colors.textSecondary, fontSize: 12.5),
        ),
        const SizedBox(height: AppSpacing.lg),
        _priceBlock(p, price),
        const SizedBox(height: AppSpacing.lg),
        Container(height: 1, color: context.colors.border),
        const SizedBox(height: AppSpacing.lg),
        for (final f in features) _featureLine(f),
        const SizedBox(height: AppSpacing.lg),
        if (widget.fill) const Spacer(),
        _cta(p),
      ],
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: AppDuration.hover,
        curve: AppCurve.standard,
        transform: Matrix4.translationValues(0, _hover ? -4 : 0, 0),
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: borderColor, width: borderWidth),
          boxShadow: shadow,
        ),
        child: col,
      ),
    );
  }

  Widget _priceBlock(BillingPlan p, double price) {
    // Every plan shows a CLEAR price (no "Custom") — Enterprise has a real ₹ price too.
    // Shared Indian-grouped formatter (§4.7) — never hand-rolled grouping in a widget.
    final big = price <= 0 ? '₹0' : '₹${inr(price)}';
    final suffix = '/${widget.cycle == 'yearly' ? 'yr' : 'mo'}';
    final sav = _savingsPct(p);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              big,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: context.prominentValueSize,
                fontWeight: FontWeight.w800,
                height: 1.0,
              ),
            ),
            const SizedBox(width: 4),
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                suffix,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ),
          ],
        ),
        if (widget.cycle == 'yearly' && sav != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _SavePill(sav),
        ],
      ],
    );
  }

  Widget _featureLine(String f) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 18,
            height: 18,
            decoration: BoxDecoration(
              color: AppColors.success.withValues(alpha: 0.12),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_rounded,
              size: 12,
              color: AppColors.success,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              f,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 12.5,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cta(BillingPlan p) {
    // A current plan that is not healthily active needs an action, NOT an inert chip:
    // trial -> "Complete payment", dunning -> "Renew". It re-runs subscribe on the plan's
    // OWN cycle (widget.cycle) and preserves the seat count (handled in _subscribe).
    if (widget.isCurrent && widget.needsAction) {
      return AppButton(
        label: widget.busy ? 'Starting…' : widget.actionLabel,
        icon: Icons.autorenew_rounded,
        fullWidth: true,
        loading: widget.busy,
        onPressed: widget.canTap
            ? () => widget.onSubscribe(p, widget.cycle)
            : null,
      );
    }
    if (widget.isCurrent) {
      return const _StateChip(
        label: 'Current plan',
        color: AppColors.success,
        inkColor: AppColors.successInk,
        icon: Icons.check_circle_rounded,
      );
    }
    if (p.isFree) {
      // On a paid plan, Free is the always-available fallback — an inert INFO chip (not a
      // greyed-out disabled button, which reads as "unavailable/broken") keeps every card
      // bottom-aligned to a pill.
      return _StateChip(
        label: 'Free forever',
        color: context.colors.textSecondary,
        icon: Icons.all_inclusive_rounded,
      );
    }
    if (!p.isFree) {
      return AppButton(
        label: widget.busy ? 'Starting...' : widget.subscribeLabel,
        icon: Icons.bolt_outlined,
        fullWidth: true,
        loading: widget.busy,
        onPressed: widget.canTap
            ? () => widget.onSubscribe(p, widget.cycle)
            : null,
      );
    }
    return AppButton(
      label: widget.busy ? 'Starting…' : 'Subscribe',
      icon: Icons.bolt_outlined,
      fullWidth: true,
      loading: widget.busy,
      onPressed: widget.canTap
          ? () => widget.onSubscribe(p, widget.cycle)
          : null,
    );
  }

  // ── data helpers ──────────────────────────────────────────────────────────
  static List<String> _features(BillingPlan p) {
    final f = <String>[];
    final users = p.limits['max_users'];
    f.add(users == null ? 'Unlimited users' : '$users users');
    final leads = p.limits['max_leads'];
    f.add(leads == null ? 'Unlimited leads' : '${_compact(leads)} leads');
    if (p.features['whatsapp'] == true) f.add('WhatsApp BSP');
    if (p.features['calls'] == true) f.add('Call recording');
    if (p.features['ai_followups'] == true) f.add('AI follow-ups');
    if (p.features['erp'] == true) f.add('ERP integration');
    return f;
  }

  static String _tagline(BillingPlan p) {
    switch (p.code) {
      case 'free':
        return 'Everything to get started';
      case 'starter':
        return 'For small, growing teams';
      case 'growth':
        return 'For scaling sales teams';
      case 'enterprise':
        return 'For large organizations';
      default:
        return '';
    }
  }

  /// Yearly savings vs paying monthly ×12, rounded — drives the "Save N%" pill.
  static int? _savingsPct(BillingPlan p) {
    if (p.isFree) return null;
    if (p.priceMonthly <= 0 || p.priceYearly <= 0) return null;
    final full = p.priceMonthly * 12;
    if (full <= p.priceYearly) return null;
    return (((full - p.priceYearly) / full) * 100).round();
  }

  static String _compact(Object n) {
    final v = (n is num) ? n.toInt() : int.tryParse(n.toString()) ?? 0;
    if (v >= 1000) {
      // Uppercase K per the §4.6 compact-number spec (1.2K / 45K).
      return '${(v / 1000).toStringAsFixed(v % 1000 == 0 ? 0 : 1)}K';
    }
    return '$v';
  }
}

class _PopularBadge extends StatelessWidget {
  const _PopularBadge();
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      // Solid primary fill — white on the brand indigo is 6.7:1 (a primary→teal gradient
      // dropped white legibility to ~1.9:1 over the teal end).
      decoration: BoxDecoration(
        color: AppColors.primary,
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.star_rounded, size: 12, color: AppColors.onPrimary),
          SizedBox(width: 3),
          Text(
            'POPULAR',
            style: TextStyle(
              color: AppColors.onPrimary,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
            ),
          ),
        ],
      ),
    );
  }
}

class _SavePill extends StatelessWidget {
  const _SavePill(this.pct);
  final int pct;
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: AppColors.success.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      // Dark-green ink (AA ~6:1 on the tint); the bright success green was only 3:1.
      child: Text(
        'Save $pct%',
        style: const TextStyle(
          color: AppColors.successInk,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

/// A full-width, bottom-aligned inert pill for the non-button card states (current plan,
/// Free-forever). Tinted by [color] so every card still ends on an aligned affordance.
class _StateChip extends StatelessWidget {
  const _StateChip({
    required this.label,
    required this.color,
    this.inkColor,
    this.icon,
  });
  final String label;

  /// Drives the tint fill + border.
  final Color color;

  /// Text + icon color — defaults to [color], but pass an AA-safe ink (e.g.
  /// successInk) when [color] is too bright on its own tint.
  final Color? inkColor;
  final IconData? icon;
  @override
  Widget build(BuildContext context) {
    final ink = inkColor ?? color;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 13),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 16, color: ink),
            const SizedBox(width: AppSpacing.sm),
          ],
          Text(
            label,
            style: TextStyle(
              color: ink,
              fontWeight: FontWeight.w700,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}
