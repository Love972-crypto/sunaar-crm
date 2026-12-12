import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../landing_style.dart';
import '../landing_widgets.dart';

/// Pricing — the four REAL plans, transparently priced (matches the in-app billing
/// page exactly). "Growth" highlighted. Every tier is self-serve: NO "Custom" price
/// and NO "Contact sales" — every CTA routes to sign-up.
class PricingSection extends StatelessWidget {
  const PricingSection({super.key, required this.onGetStarted});

  /// All CTAs route here (→ /signup).
  final VoidCallback onGetStarted;

  // Prices mirror the backend catalog (subscription_plans): Free 0, Starter 799,
  // Growth 999, Enterprise 1499 — monthly, in INR. Kept in sync with the billing page.
  static const _plans = <_Plan>[
    _Plan(
      name: 'Free',
      price: '₹0',
      period: '/mo',
      tagline: 'Everything you need to get started.',
      cta: 'Start free',
      features: [
        'Up to 3 users',
        '500 leads',
        'Visual pipeline',
        'Email support',
      ],
    ),
    _Plan(
      name: 'Starter',
      price: '₹799',
      period: '/user/mo',
      tagline: 'For small, growing teams.',
      cta: 'Start free',
      features: [
        'Up to 10 users',
        '2,000 leads',
        'WhatsApp Business',
        'Pipeline & tasks',
        'Email support',
      ],
    ),
    _Plan(
      name: 'Growth',
      price: '₹999',
      period: '/user/mo',
      tagline: 'For scaling sales teams.',
      cta: 'Start free',
      highlighted: true,
      features: [
        'Up to 50 users',
        '20,000 leads',
        'WhatsApp Business',
        'Call recording',
        'AI follow-ups',
        'Priority support',
      ],
    ),
    _Plan(
      name: 'Enterprise',
      price: '₹1,499',
      period: '/user/mo',
      tagline: 'For large organizations.',
      cta: 'Start free',
      features: [
        'Unlimited users',
        'Unlimited leads',
        'WhatsApp Business',
        'Call recording',
        'AI follow-ups',
        'ERP integration',
      ],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return SectionShell(
      child: Column(
        children: [
          const Reveal(
            child: SectionHeading(
              eyebrow: 'Pricing',
              title: 'Simple, transparent',
              titleAccent: 'pricing.',
              subtitle: 'Start free. Upgrade when you grow. No hidden fees.',
              eyebrowIcon: Icons.sell_rounded,
            ),
          ),
          const SizedBox(height: AppSpacing.xxl),
          LayoutBuilder(
            builder: (context, constraints) {
              final cards = [
                for (final p in _plans)
                  _PriceCard(plan: p, onCta: onGetStarted),
              ];
              final w = constraints.maxWidth;
              if (w >= 980) {
                // All four across.
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < cards.length; i++) ...[
                        if (i > 0) const SizedBox(width: AppSpacing.lg),
                        Expanded(
                          child: Reveal(delayMs: i * 90, child: cards[i]),
                        ),
                      ],
                    ],
                  ),
                );
              }
              if (w >= 640) {
                // 2 x 2.
                final rows = <Widget>[];
                for (var i = 0; i < cards.length; i += 2) {
                  if (i > 0) rows.add(const SizedBox(height: AppSpacing.lg));
                  rows.add(
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: Reveal(delayMs: i * 60, child: cards[i]),
                          ),
                          const SizedBox(width: AppSpacing.lg),
                          if (i + 1 < cards.length)
                            Expanded(
                              child: Reveal(
                                delayMs: (i + 1) * 60,
                                child: cards[i + 1],
                              ),
                            )
                          else
                            const Expanded(child: SizedBox()),
                        ],
                      ),
                    ),
                  );
                }
                return Column(children: rows);
              }
              return Column(
                children: [
                  for (var i = 0; i < cards.length; i++) ...[
                    if (i > 0) const SizedBox(height: AppSpacing.lg),
                    Reveal(delayMs: i * 60, child: cards[i]),
                  ],
                ],
              );
            },
          ),
          const SizedBox(height: AppSpacing.lg),
          const Text(
            'Paid plans are billed per user, per month • All prices in INR • GST extra • Start free, upgrade anytime',
            textAlign: TextAlign.center,
            style: TextStyle(color: LandingStyle.textMuted, fontSize: 12.5),
          ),
          const SizedBox(height: AppSpacing.xxl),
          const Reveal(child: RoiCalculator()),
        ],
      ),
    );
  }
}

/// D209 — an honest, self-contained ROI estimator. It does NOT promise revenue; it
/// answers a concrete question a buyer actually has: "for my team size, what does
/// Anvatrix cost per month, and how many extra deals must it help me close to pay for
/// itself?" All inputs are the buyer's own; the only Anvatrix number is the real Growth
/// per-seat price (₹999), so nothing here can over-promise.
class RoiCalculator extends StatefulWidget {
  const RoiCalculator({super.key});

  @override
  State<RoiCalculator> createState() => _RoiCalculatorState();
}

class _RoiCalculatorState extends State<RoiCalculator> {
  static const int _pricePerSeat =
      999; // Growth, ₹/user/mo — the real catalog number
  double _seats = 10;
  double _dealValue = 15000; // avg ₹ per closed deal — the buyer's own figure

  @override
  Widget build(BuildContext context) {
    final monthlyCost = (_seats.round()) * _pricePerSeat;
    // Deals needed to break even = cost / avg deal value, rounded UP. Honest framing:
    // "pays for itself if it helps you close N more deals" — never a claimed uplift.
    final dealsToBreakEven = _dealValue <= 0
        ? 0
        : (monthlyCost / _dealValue).ceil();

    return Container(
      padding: const EdgeInsets.all(AppSpacing.xl),
      constraints: const BoxConstraints(maxWidth: 720),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: LandingStyle.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: const [
              Icon(
                Icons.calculate_rounded,
                size: 20,
                color: LandingStyle.glowTeal,
              ),
              SizedBox(width: AppSpacing.sm),
              Text(
                'Will it pay for itself?',
                style: TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          const Text(
            'Slide your own numbers — we only add the Growth per-seat price.',
            style: TextStyle(
              color: LandingStyle.textMuted,
              fontSize: 13,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          _slider(
            label: 'Team size',
            value: '${_seats.round()} users',
            slider: Slider(
              value: _seats,
              min: 1,
              max: 100,
              divisions: 99,
              onChanged: (v) => setState(() => _seats = v),
            ),
          ),
          _slider(
            label: 'Average deal value',
            value: '₹${_fmt(_dealValue.round())}',
            slider: Slider(
              value: _dealValue,
              min: 1000,
              max: 200000,
              divisions: 199,
              onChanged: (v) => setState(() => _dealValue = v),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.xl,
            runSpacing: AppSpacing.md,
            children: [
              _stat(
                'Anvatrix cost',
                '₹${_fmt(monthlyCost)}/mo',
                LandingStyle.textPrimary,
              ),
              _stat(
                'Pays for itself at',
                dealsToBreakEven == 0
                    ? '—'
                    : '$dealsToBreakEven more deal${dealsToBreakEven == 1 ? '' : 's'}/mo',
                LandingStyle.glowTeal,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          const Text(
            'Estimate only. Break-even = monthly cost ÷ your average deal value — no revenue is promised.',
            style: TextStyle(
              color: LandingStyle.textMuted,
              fontSize: 11.5,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _slider({
    required String label,
    required String value,
    required Widget slider,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                label,
                style: const TextStyle(
                  color: LandingStyle.textSecondary,
                  fontSize: 13.5,
                ),
              ),
              Text(
                value,
                style: const TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          slider,
        ],
      ),
    );
  }

  Widget _stat(String label, String value, Color valueColor) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: const TextStyle(color: LandingStyle.textMuted, fontSize: 12),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            color: valueColor,
            fontSize: 22,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}

// Indian-format thousands grouping (1000 → 1,000 · 100000 → 1,00,000).
String _fmt(int n) {
  final s = n.toString();
  if (s.length <= 3) return s;
  final last3 = s.substring(s.length - 3);
  var rest = s.substring(0, s.length - 3);
  final groups = <String>[];
  while (rest.length > 2) {
    groups.insert(0, rest.substring(rest.length - 2));
    rest = rest.substring(0, rest.length - 2);
  }
  if (rest.isNotEmpty) groups.insert(0, rest);
  return '${groups.join(',')},$last3';
}

class _Plan {
  const _Plan({
    required this.name,
    required this.price,
    required this.period,
    required this.tagline,
    required this.cta,
    required this.features,
    this.highlighted = false,
  });
  final String name;
  final String price;
  final String? period;
  final String tagline;
  final String cta;
  final List<String> features;
  final bool highlighted;
}

class _PriceCard extends StatelessWidget {
  const _PriceCard({required this.plan, required this.onCta});
  final _Plan plan;
  final VoidCallback onCta;

  @override
  Widget build(BuildContext context) {
    final hl = plan.highlighted;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        gradient: hl
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  LandingStyle.glowViolet.withValues(alpha: 0.20),
                  LandingStyle.glowTeal.withValues(alpha: 0.10),
                ],
              )
            : null,
        color: hl ? null : Colors.white.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: hl
              ? LandingStyle.glowPurple.withValues(alpha: 0.6)
              : LandingStyle.glassBorder,
          width: hl ? 1.5 : 1,
        ),
        boxShadow: hl
            ? [
                BoxShadow(
                  color: LandingStyle.glowViolet.withValues(alpha: 0.30),
                  blurRadius: 40,
                  offset: const Offset(0, 16),
                ),
              ]
            : const [],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Text(
                plan.name,
                style: const TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (hl) ...[
                const SizedBox(width: AppSpacing.sm),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    gradient: LandingStyle.brandGradient,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: const Text(
                    'Popular',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Text(
                plan.price,
                style: const TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: 30,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.5,
                ),
              ),
              if (plan.period != null) ...[
                const SizedBox(width: 6),
                Text(
                  plan.period!,
                  style: const TextStyle(
                    color: LandingStyle.textMuted,
                    fontSize: 14,
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            plan.tagline,
            style: const TextStyle(
              color: LandingStyle.textSecondary,
              fontSize: 14,
              height: 1.5,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          for (final f in plan.features)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.check_circle_rounded,
                    size: 18,
                    color: LandingStyle.glowTeal,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      f,
                      style: const TextStyle(
                        color: LandingStyle.textSecondary,
                        fontSize: 14,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          const SizedBox(height: AppSpacing.lg),
          hl
              ? BrandButton(label: plan.cta, expand: true, onPressed: onCta)
              : GhostButton(label: plan.cta, expand: true, onPressed: onCta),
        ],
      ),
    );
  }
}
