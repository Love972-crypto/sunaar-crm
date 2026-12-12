import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../landing_style.dart';

/// "About" — the brand story on the left, a glass "why us" value panel on the
/// right (stacks on mobile).
class AboutSection extends StatelessWidget {
  const AboutSection({super.key});

  static const _values = <_Value>[
    _Value(
      icon: Icons.flag_rounded,
      title: 'Made for India',
      body: 'WhatsApp-first, priced in INR, GST-ready out of the box.',
    ),
    _Value(
      icon: Icons.shield_rounded,
      title: 'Multi-tenant & secure',
      body: 'Your data stays isolated and encrypted — always.',
    ),
    _Value(
      icon: Icons.trending_up_rounded,
      title: 'Grows with you',
      body: 'From 1 user to 500, it is the same calm workspace.',
    ),
    _Value(
      icon: Icons.handshake_rounded,
      title: 'Honest pricing',
      body: 'Transparent plans, no lock-in, no surprises.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return SectionShell(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 900;
          final story = Reveal(child: _Story(wide: wide));
          const panel = Reveal(delayMs: 120, child: _ValuePanel());

          if (!wide) {
            return Column(
              children: const [
                Reveal(child: _Story(wide: false)),
                SizedBox(height: AppSpacing.xxl),
                Reveal(delayMs: 120, child: _ValuePanel()),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 6, child: story),
              const SizedBox(width: AppSpacing.xxl),
              const Expanded(flex: 5, child: panel),
            ],
          );
        },
      ),
    );
  }
}

class _Story extends StatelessWidget {
  const _Story({required this.wide});
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final titleSize = wide ? 40.0 : 30.0;
    final titleStyle = TextStyle(
      fontSize: titleSize,
      height: 1.15,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.8,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const EyebrowChip('About Anvatrix', icon: Icons.favorite_rounded),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Built in India,',
          style: titleStyle.copyWith(color: LandingStyle.textPrimary),
        ),
        GradientText("for India's businesses.", style: titleStyle),
        const SizedBox(height: AppSpacing.lg),
        const Text(
          'Anvatrix began with a simple frustration — CRMs built abroad never '
          'quite fit how Indian teams sell. Long forms, no WhatsApp, pricing '
          'in dollars. So we built our own: fast, affordable, and shaped '
          'around real estate, lending, education and retail businesses here.',
          style: TextStyle(
            color: LandingStyle.textSecondary,
            fontSize: 16,
            height: 1.65,
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        const Text(
          'One mission: give every growing Indian business the tools the big '
          'players take for granted.',
          style: TextStyle(
            color: LandingStyle.textPrimary,
            fontSize: 16,
            height: 1.6,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _ValuePanel extends StatelessWidget {
  const _ValuePanel();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.06),
            Colors.white.withValues(alpha: 0.02),
          ],
        ),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: LandingStyle.glassBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < AboutSection._values.length; i++) ...[
            if (i > 0)
              Divider(height: AppSpacing.xl, color: LandingStyle.glassBorder),
            _ValueRow(AboutSection._values[i]),
          ],
        ],
      ),
    );
  }
}

class _Value {
  const _Value({required this.icon, required this.title, required this.body});
  final IconData icon;
  final String title;
  final String body;
}

class _ValueRow extends StatelessWidget {
  const _ValueRow(this.data);
  final _Value data;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 44,
          height: 44,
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
          child: Icon(data.icon, color: LandingStyle.textPrimary, size: 21),
        ),
        const SizedBox(width: AppSpacing.lg),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                data.title,
                style: const TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: 15.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                data.body,
                style: const TextStyle(
                  color: LandingStyle.textSecondary,
                  fontSize: 13.5,
                  height: 1.45,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
