import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../landing/landing_nav.dart';
import '../landing/landing_style.dart';
import '../landing/landing_widgets.dart';
import '../landing/sections/footer_section.dart';

/// One block of legal copy: a [heading], optional [paragraphs] and an optional
/// [bullets] list rendered beneath them.
class LegalBlock {
  const LegalBlock(
    this.heading, {
    this.paragraphs = const [],
    this.bullets = const [],
  });

  final String heading;
  final List<String> paragraphs;
  final List<String> bullets;
}

/// Shared dark shell for the public legal pages (Privacy / Terms / Security).
///
/// Mirrors the landing look — dark gradient backdrop, a slim top bar, a centred
/// readable column and the standard site footer so visitors can cross-navigate
/// between the legal pages or head back into the marketing site.
class LegalScaffold extends StatefulWidget {
  const LegalScaffold({
    super.key,
    required this.title,
    required this.lastUpdated,
    required this.intro,
    required this.blocks,
    this.contactEmail,
    this.titleHi,
    this.lastUpdatedHi,
    this.introHi,
    this.blocksHi,
  });

  final String title;
  final String lastUpdated;
  final String intro;
  final List<LegalBlock> blocks;

  /// Optional — when set, a tappable "Email <address>" button is rendered after
  /// the blocks (used by the Grievance page so the officer's address resolves).
  final String? contactEmail;

  /// Optional Hindi (हिंदी) copy. When [titleHi], [introHi] and [blocksHi] are
  /// all supplied, an "English / हिंदी" toggle appears and switches the rendered
  /// text — DPDP §10.11 wants the policy available in Hindi too. Scoped to the
  /// legal pages: no app-wide localization, no new dependency.
  final String? titleHi;
  final String? lastUpdatedHi;
  final String? introHi;
  final List<LegalBlock>? blocksHi;

  bool get hasHindi => titleHi != null && introHi != null && blocksHi != null;

  @override
  State<LegalScaffold> createState() => _LegalScaffoldState();
}

class _LegalScaffoldState extends State<LegalScaffold> {
  bool _hindi = false;

  @override
  Widget build(BuildContext context) {
    // From a legal page the marketing nav items simply route home; the
    // login / signup / legal links route to their real destinations.
    final actions = LandingNavActions(
      onHome: () => context.go('/'),
      onFeatures: () => context.go('/'),
      onIndustries: () => context.go('/'),
      onPricing: () => context.go('/'),
      onAbout: () => context.go('/'),
      onLogin: () => context.go('/login'),
      onSignup: () => context.go('/signup'),
      onPrivacy: () => context.go('/privacy'),
      onTerms: () => context.go('/terms'),
      onSecurity: () => context.go('/security'),
      onDpa: () => context.go('/dpa'),
      onGrievance: () => context.go('/grievance'),
    );

    final isMobile = Breakpoints.isMobile(context);

    // Render Hindi only when the page supplied a full Hindi set AND the toggle
    // is on; otherwise everything falls back to English.
    final hi = _hindi && widget.hasHindi;
    final title = hi ? widget.titleHi! : widget.title;
    final lastUpdated = hi
        ? (widget.lastUpdatedHi ?? widget.lastUpdated)
        : widget.lastUpdated;
    final intro = hi ? widget.introHi! : widget.intro;
    final blocks = hi ? widget.blocksHi! : widget.blocks;

    // Authenticated /app/legal/* aliases inherit AppShell's Clay scope and
    // render only the legal body. Public URLs retain the marketing chrome.
    if (context.isHrmsClay) {
      return _embeddedBody(
        context,
        hi: hi,
        lastUpdated: lastUpdated,
        intro: intro,
        blocks: blocks,
      );
    }

    return Scaffold(
      backgroundColor: LandingStyle.bgBottom,
      body: DecoratedBox(
        decoration: const BoxDecoration(gradient: LandingStyle.pageGradient),
        child: SafeArea(
          child: SingleChildScrollView(
            child: Column(
              children: [
                _TopBar(isMobile: isMobile),
                SectionShell(
                  vertical: 40,
                  maxWidth: 760,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          EyebrowChip(hi ? 'कानूनी' : 'Legal'),
                          const Spacer(),
                          if (widget.hasHindi)
                            _LangToggle(
                              hindi: _hindi,
                              onChanged: (v) => setState(() => _hindi = v),
                            ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Text(
                        title,
                        style: TextStyle(
                          color: LandingStyle.textPrimary,
                          fontSize: isMobile ? 30 : 38,
                          height: 1.1,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.8,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        '${hi ? 'अंतिम अपडेट' : 'Last updated'}: $lastUpdated',
                        style: const TextStyle(
                          color: LandingStyle.textMuted,
                          fontSize: 13,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      Text(intro, style: _bodyStyle),
                      const SizedBox(height: AppSpacing.xl),
                      for (final block in blocks) _Block(block),
                      if (widget.contactEmail != null)
                        _ContactButton(
                          email: widget.contactEmail!,
                          label: hi
                              ? 'ईमेल करें — ${widget.contactEmail!}'
                              : 'Email ${widget.contactEmail!}',
                        ),
                    ],
                  ).animate().fadeIn(duration: 450.ms),
                ),
                FooterSection(actions: actions),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _embeddedBody(
    BuildContext context, {
    required bool hi,
    required String lastUpdated,
    required String intro,
    required List<LegalBlock> blocks,
  }) {
    return Scrollbar(
      child: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          context.responsive(mobile: AppSpacing.lg, tablet: AppSpacing.xl),
          AppSpacing.md,
          context.responsive(mobile: AppSpacing.lg, tablet: AppSpacing.xl),
          AppSpacing.xxl,
        ),
        children: [
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: DecoratedBox(
                decoration: context.hrmsClay.raisedDecoration(),
                child: Padding(
                  padding: EdgeInsets.all(
                    context.responsive(
                      mobile: AppSpacing.lg,
                      tablet: AppSpacing.xl,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Text(
                            hi ? 'कानूनी' : 'Legal',
                            style: TextStyle(
                              color: context.colors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.5,
                            ),
                          ),
                          const Spacer(),
                          if (widget.hasHindi)
                            _LangToggle(
                              hindi: _hindi,
                              embedded: true,
                              onChanged: (value) =>
                                  setState(() => _hindi = value),
                            ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(
                        '${hi ? 'अंतिम अपडेट' : 'Last updated'}: $lastUpdated',
                        style: TextStyle(
                          color: context.colors.textTertiary,
                          fontSize: 12.5,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.md),
                      Text(intro, style: _embeddedBodyStyle(context)),
                      const SizedBox(height: AppSpacing.xl),
                      for (final block in blocks) _Block(block, embedded: true),
                      if (widget.contactEmail != null)
                        _ContactButton(
                          email: widget.contactEmail!,
                          embedded: true,
                          label: hi
                              ? 'ईमेल करें — ${widget.contactEmail!}'
                              : 'Email ${widget.contactEmail!}',
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Compact "English / हिंदी" pill toggle shown on the legal pages when a Hindi
/// translation is supplied.
class _LangToggle extends StatelessWidget {
  const _LangToggle({
    required this.hindi,
    required this.onChanged,
    this.embedded = false,
  });

  final bool hindi;
  final ValueChanged<bool> onChanged;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: embedded ? context.hrmsClay.recessed : LandingStyle.glassFill,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: embedded ? context.hrmsClay.border : LandingStyle.glassBorder,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _seg(context, 'English', !hindi, () => onChanged(false)),
          _seg(context, 'हिंदी', hindi, () => onChanged(true)),
        ],
      ),
    );
  }

  Widget _seg(
    BuildContext context,
    String label,
    bool active,
    VoidCallback onTap,
  ) {
    final activeInk = embedded
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: AppColors.primary,
          )
        : Colors.white;
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? (embedded ? AppColors.primary : LandingStyle.glowPurple)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.pill),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: active
                ? activeInk
                : (embedded
                      ? context.colors.textSecondary
                      : LandingStyle.textSecondary),
            fontSize: 13,
            fontWeight: active ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      ),
    );
  }
}

const TextStyle _bodyStyle = TextStyle(
  color: LandingStyle.textSecondary,
  fontSize: 15,
  height: 1.7,
);

TextStyle _embeddedBodyStyle(BuildContext context) =>
    TextStyle(color: context.colors.textSecondary, fontSize: 14, height: 1.55);

class _TopBar extends StatelessWidget {
  const _TopBar({required this.isMobile});
  final bool isMobile;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? AppSpacing.xl : AppSpacing.xxl,
        vertical: AppSpacing.md,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: LandingStyle.maxContentWidth,
          ),
          child: Row(
            children: [
              LandingLogo(onTap: () => context.go('/')),
              const Spacer(),
              TextButton.icon(
                // Pop when there's somewhere to return to (e.g. opened from the
                // signup screens' Terms/Privacy links or the in-app legal card
                // via push) — else head to the marketing home. The old
                // unconditional go('/') ejected logged-in users.
                onPressed: () =>
                    context.canPop() ? context.pop() : context.go('/'),
                icon: const Icon(Icons.arrow_back_rounded, size: 18),
                label: const Text('Back'),
                style: TextButton.styleFrom(
                  foregroundColor: LandingStyle.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Block extends StatelessWidget {
  const _Block(this.block, {this.embedded = false});
  final LegalBlock block;
  final bool embedded;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            block.heading,
            style: TextStyle(
              color: embedded
                  ? context.colors.textPrimary
                  : LandingStyle.textPrimary,
              fontSize: embedded ? context.sectionTitleSize : 19,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          for (final paragraph in block.paragraphs) ...[
            Text(
              paragraph,
              style: embedded ? _embeddedBodyStyle(context) : _bodyStyle,
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          for (final bullet in block.bullets)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    margin: const EdgeInsets.only(top: 8, right: AppSpacing.md),
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: embedded
                          ? context.hrmsClay.semanticInk(
                              AppColors.primary,
                              background: context.hrmsClay.porcelain,
                            )
                          : LandingStyle.glowPurple,
                      shape: BoxShape.circle,
                    ),
                  ),
                  Expanded(
                    child: Text(
                      bullet,
                      style: embedded
                          ? _embeddedBodyStyle(context)
                          : _bodyStyle,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// A tappable mailto button used by [LegalScaffold.contactEmail]. Defensive:
/// guarded by canLaunchUrl + try/catch so a device without a mail client (or web
/// without a handler) never throws — the address is also shown above as text.
class _ContactButton extends StatelessWidget {
  const _ContactButton({
    required this.email,
    this.label,
    this.embedded = false,
  });
  final String email;
  final String? label;
  final bool embedded;

  Future<void> _launch() async {
    final uri = Uri(scheme: 'mailto', path: email);
    try {
      if (await canLaunchUrl(uri)) await launchUrl(uri);
    } catch (_) {
      // no mail client — non-fatal; the address is visible as text above
    }
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _launch,
        icon: const Icon(Icons.mail_outline_rounded, size: 18),
        label: Text(label ?? 'Email $email'),
        style: OutlinedButton.styleFrom(
          foregroundColor: embedded
              ? context.colors.textPrimary
              : LandingStyle.textPrimary,
          side: BorderSide(
            color: embedded
                ? context.hrmsClay.border
                : LandingStyle.glassBorder,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
        ),
      ),
    );
  }
}
