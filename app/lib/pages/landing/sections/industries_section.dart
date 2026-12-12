import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../landing_style.dart';
import '../landing_widgets.dart';

/// "Built for your business" — the four launch verticals, each with a tailored
/// one-liner and example workflows.
class IndustriesSection extends StatelessWidget {
  const IndustriesSection({super.key});

  static const _industries = <_Industry>[
    _Industry(
      icon: Icons.location_city_rounded,
      title: 'Real Estate',
      body: 'Track every enquiry from first call to final sale.',
      tags: ['Site visits', 'Bookings', 'Channel partners'],
    ),
    _Industry(
      icon: Icons.school_rounded,
      title: 'Edu-Tech',
      body: 'Follow up with every student until they enrol.',
      tags: ['Admissions', 'Counsellors', 'Batches'],
    ),
    _Industry(
      icon: Icons.account_balance_rounded,
      title: 'Loan / DSA',
      body: 'Move files from lead to disbursal, faster.',
      tags: ['Applications', 'Documents', 'Disbursal'],
    ),
    _Industry(
      icon: Icons.diamond_rounded,
      title: 'Jewellery',
      body: 'Track every showroom visit, purchase and repeat buyer.',
      tags: ['Showroom pipeline', 'Repeat buyers', 'Customer book'],
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return SectionShell(
      child: Column(
        children: [
          const Reveal(
            child: SectionHeading(
              eyebrow: 'Built for your business',
              title: 'One CRM,',
              titleAccent: 'tuned to your industry.',
              subtitle:
                  'Anvatrix ships with ready-made pipelines, fields and '
                  'templates for the way each industry actually works.',
              eyebrowIcon: Icons.workspaces_rounded,
            ),
          ),
          const SizedBox(height: AppSpacing.xxl),
          LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final cols = w >= 980 ? 4 : (w >= 560 ? 2 : 1);
              const spacing = AppSpacing.lg;
              final itemW = (w - spacing * (cols - 1)) / cols;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (var i = 0; i < _industries.length; i++)
                    SizedBox(
                      width: itemW,
                      child: Reveal(
                        delayMs: (i % cols) * 90,
                        child: _IndustryCard(_industries[i]),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _Industry {
  const _Industry({
    required this.icon,
    required this.title,
    required this.body,
    required this.tags,
  });
  final IconData icon;
  final String title;
  final String body;
  final List<String> tags;
}

class _IndustryCard extends StatefulWidget {
  const _IndustryCard(this.data);
  final _Industry data;

  @override
  State<_IndustryCard> createState() => _IndustryCardState();
}

class _IndustryCardState extends State<_IndustryCard> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(0, _hover ? -6 : 0, 0),
        padding: const EdgeInsets.all(AppSpacing.xl),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: _hover ? 0.06 : 0.035),
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(
            color: _hover
                ? LandingStyle.glowTeal.withValues(alpha: 0.5)
                : LandingStyle.glassBorder,
          ),
          boxShadow: _hover
              ? [
                  BoxShadow(
                    color: LandingStyle.glowTeal.withValues(alpha: 0.20),
                    blurRadius: 28,
                    offset: const Offset(0, 12),
                  ),
                ]
              : const [],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 46,
              height: 46,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    LandingStyle.glowTeal.withValues(alpha: 0.26),
                    LandingStyle.glowViolet.withValues(alpha: 0.18),
                  ],
                ),
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: LandingStyle.glassBorder),
              ),
              child: Icon(
                widget.data.icon,
                color: LandingStyle.textPrimary,
                size: 23,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              widget.data.title,
              style: const TextStyle(
                color: LandingStyle.textPrimary,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              widget.data.body,
              style: const TextStyle(
                color: LandingStyle.textSecondary,
                fontSize: 14,
                height: 1.5,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [for (final t in widget.data.tags) _Tag(t)],
            ),
          ],
        ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: LandingStyle.glassBorder),
      ),
      child: Text(
        label,
        style: const TextStyle(
          color: LandingStyle.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }
}
