import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'landing_nav.dart';
import 'landing_style.dart';
import 'sections/about_section.dart';
import 'sections/cta_section.dart';
import 'sections/features_section.dart';
import 'sections/footer_section.dart';
import 'sections/hero_section.dart';
import 'sections/industries_section.dart';
import 'sections/pricing_section.dart';

/// The public marketing landing page served at `/` (Frontend-blueprint §9/§10).
///
/// A single long scroll view sits over a fixed dark gradient backdrop; the
/// nav floats on top and the section anchor keys power smooth in-page scrolling
/// (Features / Industries / Pricing / About). Login & Sign-up route into the
/// app via go_router.
class LandingPage extends StatefulWidget {
  const LandingPage({super.key});

  @override
  State<LandingPage> createState() => _LandingPageState();
}

class _LandingPageState extends State<LandingPage> {
  final _scroll = ScrollController();
  final _scaffoldKey = GlobalKey<ScaffoldState>();

  // Anchors for smooth in-page navigation.
  final _featuresKey = GlobalKey();
  final _industriesKey = GlobalKey();
  final _pricingKey = GlobalKey();
  final _aboutKey = GlobalKey();

  bool _scrolled = false;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    final scrolled = _scroll.offset > 8;
    if (scrolled != _scrolled && mounted) {
      setState(() => _scrolled = scrolled);
    }
  }

  void _scrollToTop() {
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeInOutCubic,
    );
  }

  void _scrollTo(GlobalKey key) {
    final ctx = key.currentContext;
    if (ctx == null) return;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 600),
      curve: Curves.easeInOutCubic,
      alignment: 0.05,
    );
  }

  @override
  Widget build(BuildContext context) {
    final actions = LandingNavActions(
      onHome: _scrollToTop,
      onFeatures: () => _scrollTo(_featuresKey),
      onIndustries: () => _scrollTo(_industriesKey),
      onPricing: () => _scrollTo(_pricingKey),
      onAbout: () => _scrollTo(_aboutKey),
      onLogin: () => context.go('/login'),
      onSignup: () => context.go('/signup'),
      onPrivacy: () => context.go('/privacy'),
      onTerms: () => context.go('/terms'),
      onSecurity: () => context.go('/security'),
      onDpa: () => context.go('/dpa'),
      onGrievance: () => context.go('/grievance'),
    );

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: LandingStyle.bgBottom,
      endDrawer: LandingDrawer(actions: actions),
      body: DecoratedBox(
        decoration: const BoxDecoration(gradient: LandingStyle.pageGradient),
        child: Stack(
          children: [
            Positioned.fill(
              child: SingleChildScrollView(
                controller: _scroll,
                child: Column(
                  children: [
                    HeroSection(
                      onPrimary: actions.onSignup,
                      onSecondary: actions.onLogin,
                    ),
                    KeyedSubtree(
                      key: _featuresKey,
                      child: const FeaturesSection(),
                    ),
                    KeyedSubtree(
                      key: _industriesKey,
                      child: const IndustriesSection(),
                    ),
                    KeyedSubtree(
                      key: _pricingKey,
                      child: PricingSection(onGetStarted: actions.onSignup),
                    ),
                    KeyedSubtree(key: _aboutKey, child: const AboutSection()),
                    CtaSection(
                      onPrimary: actions.onSignup,
                      onSecondary: actions.onLogin,
                    ),
                    FooterSection(actions: actions),
                  ],
                ),
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LandingNav(
                actions: actions,
                scrolled: _scrolled,
                onMenu: () => _scaffoldKey.currentState?.openEndDrawer(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
