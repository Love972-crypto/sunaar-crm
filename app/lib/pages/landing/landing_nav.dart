import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

import '../../core/theme.dart';
import 'landing_style.dart';
import 'landing_widgets.dart';

/// Groups the navigation callbacks so the bar and the mobile drawer can share
/// one set of handlers.
class LandingNavActions {
  const LandingNavActions({
    required this.onHome,
    required this.onFeatures,
    required this.onIndustries,
    required this.onPricing,
    required this.onAbout,
    required this.onLogin,
    required this.onSignup,
    required this.onPrivacy,
    required this.onTerms,
    required this.onSecurity,
    required this.onDpa,
    required this.onGrievance,
  });

  final VoidCallback onHome;
  final VoidCallback onFeatures;
  final VoidCallback onIndustries;
  final VoidCallback onPricing;
  final VoidCallback onAbout;
  final VoidCallback onLogin;
  final VoidCallback onSignup;
  final VoidCallback onPrivacy;
  final VoidCallback onTerms;
  final VoidCallback onSecurity;
  final VoidCallback onDpa;
  final VoidCallback onGrievance;
}

/// The sticky top navigation bar. Transparent over the hero, then fades in a
/// blurred glass background once the page is scrolled.
class LandingNav extends StatelessWidget {
  const LandingNav({
    super.key,
    required this.actions,
    required this.scrolled,
    required this.onMenu,
  });

  final LandingNavActions actions;
  final bool scrolled;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);

    final bar = AnimatedContainer(
      duration: const Duration(milliseconds: 250),
      height: 72,
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? AppSpacing.xl : AppSpacing.xxl,
      ),
      decoration: BoxDecoration(
        color: LandingStyle.bgTop.withValues(alpha: scrolled ? 0.72 : 0.0),
        border: Border(
          bottom: BorderSide(
            color: scrolled ? LandingStyle.glassBorder : Colors.transparent,
          ),
        ),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: LandingStyle.maxContentWidth,
          ),
          child: Row(
            children: [
              LandingLogo(onTap: actions.onHome),
              const Spacer(),
              if (!isMobile) ...[
                _NavLink('Features', actions.onFeatures),
                _NavLink('Industries', actions.onIndustries),
                _NavLink('Pricing', actions.onPricing),
                _NavLink('About', actions.onAbout),
                const SizedBox(width: AppSpacing.lg),
                _LoginLink(onTap: actions.onLogin),
                const SizedBox(width: AppSpacing.md),
                BrandButton(label: 'Sign up', onPressed: actions.onSignup),
              ] else ...[
                BrandButton(label: 'Sign up', onPressed: actions.onSignup),
                const SizedBox(width: AppSpacing.xs),
                IconButton(
                  onPressed: onMenu,
                  icon: const Icon(
                    Icons.menu_rounded,
                    color: LandingStyle.textPrimary,
                  ),
                  tooltip: 'Menu',
                ),
              ],
            ],
          ),
        ),
      ),
    );

    // Only pay for the (mildly expensive) blur once there is a background.
    if (!scrolled) return bar;
    return ClipRect(
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: bar,
      ),
    );
  }
}

class _NavLink extends StatelessWidget {
  const _NavLink(this.label, this.onTap);
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(
        foregroundColor: LandingStyle.textSecondary,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      ),
      child: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
      ),
    );
  }
}

class _LoginLink extends StatelessWidget {
  const _LoginLink({required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TextButton(
      onPressed: onTap,
      style: TextButton.styleFrom(foregroundColor: LandingStyle.textPrimary),
      child: const Text(
        'Login',
        style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14.5),
      ),
    );
  }
}

/// The slide-in menu shown on mobile when the hamburger is tapped.
class LandingDrawer extends StatelessWidget {
  const LandingDrawer({super.key, required this.actions});

  final LandingNavActions actions;

  @override
  Widget build(BuildContext context) {
    // Each tap closes the drawer first, then runs the action.
    void run(VoidCallback action) {
      Navigator.of(context).pop();
      action();
    }

    return Drawer(
      backgroundColor: LandingStyle.bgMid,
      shape: const RoundedRectangleBorder(),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  LandingLogo(onTap: () => run(actions.onHome)),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(
                      Icons.close_rounded,
                      color: LandingStyle.textSecondary,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              _DrawerItem('Features', () => run(actions.onFeatures)),
              _DrawerItem('Industries', () => run(actions.onIndustries)),
              _DrawerItem('Pricing', () => run(actions.onPricing)),
              _DrawerItem('About', () => run(actions.onAbout)),
              const Spacer(),
              GhostButton(
                label: 'Login',
                expand: true,
                onPressed: () => run(actions.onLogin),
              ),
              const SizedBox(height: AppSpacing.md),
              BrandButton(
                label: 'Sign up free',
                expand: true,
                onPressed: () => run(actions.onSignup),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DrawerItem extends StatelessWidget {
  const _DrawerItem(this.label, this.onTap);
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        label,
        style: const TextStyle(
          color: LandingStyle.textPrimary,
          fontWeight: FontWeight.w600,
          fontSize: 17,
        ),
      ),
      trailing: const Icon(
        Icons.chevron_right_rounded,
        color: LandingStyle.textMuted,
      ),
      onTap: onTap,
    );
  }
}
