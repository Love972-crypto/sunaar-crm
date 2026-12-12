import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../../core/theme.dart';
import '../landing_nav.dart';
import '../landing_style.dart';
import '../landing_widgets.dart';

/// The site footer: brand block, link columns, socials and a legal strip.
class FooterSection extends StatelessWidget {
  const FooterSection({super.key, required this.actions});

  final LandingNavActions actions;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);

    final brand = SizedBox(
      width: isMobile ? double.infinity : 300,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          LandingLogo(onTap: actions.onHome),
          const SizedBox(height: AppSpacing.md),
          const Text(
            'The AI CRM + HRMS built for how India sells.',
            style: TextStyle(
              color: LandingStyle.textSecondary,
              fontSize: 14,
              height: 1.5,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          const Row(
            children: [
              _Social(FontAwesomeIcons.linkedinIn, 'LinkedIn'),
              SizedBox(width: AppSpacing.sm),
              _Social(FontAwesomeIcons.xTwitter, 'X'),
              SizedBox(width: AppSpacing.sm),
              _Social(FontAwesomeIcons.instagram, 'Instagram'),
              SizedBox(width: AppSpacing.sm),
              _Social(FontAwesomeIcons.whatsapp, 'WhatsApp'),
            ],
          ),
        ],
      ),
    );

    final columns = [
      _FooterColumn('Product', [
        _Link('Features', actions.onFeatures),
        _Link('Industries', actions.onIndustries),
        _Link('Pricing', actions.onPricing),
      ]),
      _FooterColumn('Company', [
        _Link('About', actions.onAbout),
        _Link('Login', actions.onLogin),
        _Link('Sign up', actions.onSignup),
      ]),
      _FooterColumn('Legal', [
        _Link('Privacy', actions.onPrivacy),
        _Link('Terms', actions.onTerms),
        _Link('Security', actions.onSecurity),
        _Link('DPA', actions.onDpa),
        _Link('Grievance', actions.onGrievance),
      ]),
    ];

    return Container(
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: Color(0x14FFFFFF))),
      ),
      child: SectionShell(
        vertical: 64,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isMobile) ...[
              brand,
              const SizedBox(height: AppSpacing.xxl),
              Wrap(
                spacing: AppSpacing.xxl,
                runSpacing: AppSpacing.xl,
                children: columns,
              ),
            ] else
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  brand,
                  const Spacer(),
                  ...[
                    for (var i = 0; i < columns.length; i++) ...[
                      if (i > 0) const SizedBox(width: 64),
                      columns[i],
                    ],
                  ],
                ],
              ),
            const SizedBox(height: AppSpacing.xxl),
            Divider(color: LandingStyle.glassBorder, height: 1),
            const SizedBox(height: AppSpacing.lg),
            Flex(
              direction: isMobile ? Axis.vertical : Axis.horizontal,
              crossAxisAlignment: isMobile
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                const Text(
                  '© 2026 Anvatrix. All rights reserved.',
                  style: TextStyle(
                    color: LandingStyle.textMuted,
                    fontSize: 12.5,
                  ),
                ),
                if (isMobile)
                  const SizedBox(height: AppSpacing.sm)
                else
                  const Spacer(),
                const Text(
                  'Made in India 🇮🇳',
                  style: TextStyle(
                    color: LandingStyle.textMuted,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Link {
  const _Link(this.label, this.onTap);
  final String label;
  final VoidCallback? onTap;
}

class _FooterColumn extends StatelessWidget {
  const _FooterColumn(this.title, this.links);
  final String title;
  final List<_Link> links;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          style: const TextStyle(
            color: LandingStyle.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        for (final link in links)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: InkWell(
              onTap: link.onTap,
              child: Text(
                link.label,
                style: const TextStyle(
                  color: LandingStyle.textSecondary,
                  fontSize: 14,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Social extends StatelessWidget {
  const _Social(this.icon, this.label);
  final FaIconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label,
      child: Container(
        width: 38,
        height: 38,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.05),
          shape: BoxShape.circle,
          border: Border.all(color: LandingStyle.glassBorder),
        ),
        // Social links are wired up once profiles exist.
        child: FaIcon(icon, size: 15, color: LandingStyle.textSecondary),
      ),
    );
  }
}
