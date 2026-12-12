import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../landing_style.dart';
import '../landing_widgets.dart';

/// "Why Anvatrix" — a responsive grid of capability cards.
class FeaturesSection extends StatelessWidget {
  const FeaturesSection({super.key});

  static const _features = <_Feature>[
    _Feature(
      icon: Icons.auto_awesome,
      title: 'AI lead scoring',
      body:
          'Anvatrix ranks every lead by intent, so your team always calls '
          'the hottest one first.',
    ),
    _Feature(
      icon: Icons.view_kanban_rounded,
      title: 'Visual pipeline',
      body:
          'Drag deals across stages, set follow-ups, and never let an '
          'opportunity go cold.',
    ),
    _Feature(
      icon: Icons.badge_rounded,
      title: 'Built-in HRMS',
      body:
          'Attendance, leaves and payroll for your team — right beside '
          'your CRM.',
    ),
    _Feature(
      icon: Icons.forum_rounded,
      title: 'WhatsApp & calls',
      body:
          'Reach leads where they are. Every call and message is logged '
          'automatically.',
    ),
    _Feature(
      icon: Icons.bolt_rounded,
      title: 'Smart automations',
      body:
          'Auto-assign leads, send reminders and trigger follow-ups on '
          'autopilot.',
    ),
    _Feature(
      icon: Icons.insights_rounded,
      title: 'Reports & insights',
      body:
          'Real-time dashboards and AI summaries that tell you exactly '
          "what's working.",
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return SectionShell(
      child: Column(
        children: [
          const Reveal(
            child: SectionHeading(
              eyebrow: 'Why Anvatrix',
              title: 'Everything you need to',
              titleAccent: 'sell smarter.',
              subtitle:
                  'One workspace for your leads, your deals and your team — '
                  'powered by AI, tuned for Indian businesses.',
              eyebrowIcon: Icons.bolt_rounded,
            ),
          ),
          const SizedBox(height: AppSpacing.xxl),
          LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final cols = w >= 980 ? 3 : (w >= 620 ? 2 : 1);
              const spacing = AppSpacing.lg;
              final itemW = (w - spacing * (cols - 1)) / cols;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (var i = 0; i < _features.length; i++)
                    SizedBox(
                      width: itemW,
                      child: Reveal(
                        delayMs: (i % cols) * 90,
                        child: _FeatureCard(_features[i]),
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

class _Feature {
  const _Feature({required this.icon, required this.title, required this.body});
  final IconData icon;
  final String title;
  final String body;
}

class _FeatureCard extends StatefulWidget {
  const _FeatureCard(this.data);
  final _Feature data;

  @override
  State<_FeatureCard> createState() => _FeatureCardState();
}

class _FeatureCardState extends State<_FeatureCard> {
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
                ? LandingStyle.glowPurple.withValues(alpha: 0.5)
                : LandingStyle.glassBorder,
          ),
          boxShadow: _hover
              ? [
                  BoxShadow(
                    color: LandingStyle.glowViolet.withValues(alpha: 0.25),
                    blurRadius: 30,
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
              width: 48,
              height: 48,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    LandingStyle.glowViolet.withValues(alpha: 0.28),
                    LandingStyle.glowTeal.withValues(alpha: 0.18),
                  ],
                ),
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: LandingStyle.glassBorder),
              ),
              child: Icon(
                widget.data.icon,
                color: LandingStyle.textPrimary,
                size: 24,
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
                fontSize: 14.5,
                height: 1.55,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
