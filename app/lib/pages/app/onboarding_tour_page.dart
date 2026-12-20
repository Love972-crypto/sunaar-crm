import 'dart:async';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/theme.dart';
import '../../services/onboarding_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/brand_logo.dart';
import '../../widgets/form_section.dart';
import '../../widgets/step_indicator.dart';
import 'app_shell.dart';

/// First-run welcome tour (apptask Day 40 T1 · §7.22.6; Day 66 T1 repurpose). A
/// standalone full-screen flow (mirrors SignupWizardPage's shell — NOT AppShell-
/// wrapped, NOT an overlay) with 4 light steps: Welcome → Invite team → Add leads →
/// You're all set (a real CTA — add a logo / mark attendance — not a placeholder).
///
/// Reached ONCE, from the signup wizard's post-provision `go('/app/onboarding')`.
/// On mount it self-gates: if the tenant already completed the tour it bounces
/// straight to /app (so a returning user can never be re-shown it — there is NO
/// router redirect for this, which a synchronous guard couldn't do anyway).
/// Skipping / finishing / leaving all mark `tour_completed` and go to /app.
class OnboardingTourPage extends StatefulWidget {
  const OnboardingTourPage({super.key, this.debugInitialStep});

  /// TEST-ONLY: jump straight to a step (0-3) AND skip the on-mount gate fetch, so
  /// each step can be render-tested directly. Null in production → gate then Step 0.
  final int? debugInitialStep;

  @override
  State<OnboardingTourPage> createState() => _OnboardingTourPageState();
}

class _OnboardingTourPageState extends State<OnboardingTourPage> {
  static const _stepLabels = ['Welcome', 'Team', 'Leads', 'All set'];
  static const _lastStep = 3;

  late int _step;
  bool _loading = true; // true while the on-mount gate fetch is in flight
  bool _exiting = false; // single-flight guard around the finish/skip nav

  @override
  void initState() {
    super.initState();
    if (widget.debugInitialStep != null) {
      _step = widget.debugInitialStep!;
      _loading = false; // tests render a step directly, no gate fetch
    } else {
      _step = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadGate());
    }
  }

  // Self-gate: if the tour is already done, leave immediately (no flash — the body
  // shows a centered loader until this resolves). Best-effort: any fetch error just
  // shows the tour from Step 0, never an error wall on a brand-new user's first screen.
  Future<void> _loadGate() async {
    final router = GoRouter.of(context);
    final api = context.read<OnboardingApi>();
    bool completed = false;
    try {
      // Bounded so a hung request can't leave a brand-new user stuck on the loader — on
      // timeout we just show the tour from Step 0 (best-effort, exactly like any fetch error).
      completed = (await api.getProgress().timeout(
        const Duration(seconds: 8),
      )).tourCompleted;
    } catch (_) {
      /* best-effort — fall through to Step 0 */
    }
    if (!mounted) return;
    if (completed) {
      router.go('/app');
      return;
    }
    setState(() => _loading = false);
    unawaited(_safeMark(api, 'welcome_seen'));
  }

  // Best-effort progress write — the tour must NEVER break on a failed mark.
  static Future<void> _safeMark(OnboardingApi api, String step) async {
    try {
      await api.markStep(step);
    } catch (_) {
      /* ignore — progress is a nicety, not a gate */
    }
  }

  void _mark(String step) =>
      unawaited(_safeMark(context.read<OnboardingApi>(), step));

  void _onBack() {
    if (_step > 0) {
      setState(() => _step -= 1);
    } else {
      unawaited(_finishAndExit()); // back on the first step = leave the tour
    }
  }

  void _onPrimary() {
    if (_step < _lastStep) {
      final next = _step + 1;
      setState(() => _step = next);
      // Reached the final ("All set") step. `wa_template` is the LOCKED backend
      // progress column for "saw step 4" (db/schema.sql) — kept despite the copy
      // change so the onboarding-progress enum + drip sweeper stay byte-stable.
      if (next == _lastStep) _mark('wa_template');
    } else {
      unawaited(_finishAndExit());
    }
  }

  // Mark the tour complete (so it never re-shows) then go to the app. Used by the
  // final CTA, the Skip action, and back-on-Step-0. Errors are swallowed by _safeMark
  // so navigation always proceeds.
  Future<void> _finishAndExit() async {
    if (_exiting) return;
    _exiting = true;
    final router = GoRouter.of(context);
    final api = context.read<OnboardingApi>();
    await _safeMark(api, 'tour_completed');
    if (!mounted) return;
    router.go('/app');
  }

  @override
  Widget build(BuildContext context) {
    final firstName = (context.watch<AppState>().currentUser?.name ?? '')
        .trim()
        .split(' ')
        .first;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      // AnvTheme wraps the CONTENT, not the shell: `AppShell` is shared by every
      // authenticated route and no sign-off covers it yet (D-034).
      child: AppShell(
        activeNav:
            (context.watch<AppState>().currentUser?.role ?? '') == 'super_admin'
            ? (context.watch<AppState>().ownerHrHidden
                  ? 'dashboard'
                  : 'org-overview')
            : 'attendance',
        title: 'Get started',
        showBack: true,
        onBack: _onBack,
        actions: [
          if (_step < _lastStep)
            IconButton(
              tooltip: 'Skip tour',
              onPressed: () => unawaited(_finishAndExit()),
              icon: const Icon(Icons.skip_next_rounded),
            ),
        ],
        child: AnvTheme(
          child: _loading
              ? const Center(
                  child: BrandLoadingView(message: 'Getting things ready…'),
                )
              : Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      children: [
                        StepIndicator(step: _step, labels: _stepLabels),
                        Expanded(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(
                              AppSpacing.xl,
                              AppSpacing.sm,
                              AppSpacing.xl,
                              AppSpacing.xl,
                            ),
                            child: _anim(_stepBody(firstName)),
                          ),
                        ),
                        _bottomBar(),
                      ],
                    ),
                  ),
                ),
        ),
      ),
    );
  }

  // Replay the entrance per step (key on _step), exactly like SignupWizardPage._anim.
  Widget _anim(Widget child) => child
      .animate(key: ValueKey(_step))
      .fadeIn(duration: AppDuration.entrance)
      .slideY(
        begin: 0.05,
        end: 0,
        duration: AppDuration.entrance,
        curve: AppCurve.standard,
      );

  Widget _stepBody(String firstName) {
    switch (_step) {
      case 0:
        return _welcomeStep(firstName);
      case 1:
        return _inviteStep();
      case 2:
        return _leadsStep();
      default:
        return _allSetStep();
    }
  }

  Widget _welcomeStep(String firstName) => FormSection(
    title: firstName.isEmpty ? 'Welcome to Anvatrix' : 'Namaste, $firstName!',
    // Approved W1 copy (First run · step 1 of 4). It drops the "30-second"
    // duration claim nothing measures, and "two quick things" is the true
    // count: of the four steps only Invite and Add leads ask anything.
    subtitle:
        "Your workspace is ready and empty. Two quick things and you're set.",
    icon: Icons.celebration_outlined,
    children: [
      const Center(child: BrandLogo(size: 48)),
      const SizedBox(height: AppSpacing.lg),
      Text(
        'No sample leads or auto-created teams were added. Start with your real '
        'team and leads when you are ready.',
        style: AnvType.bodyMd.copyWith(color: context.anv.colors.textSecondary),
      ),
    ],
  );

  Widget _inviteStep() => FormSection(
    title: 'Invite your team',
    // Approved W1 copy (First run · step 2 of 4).
    subtitle: 'Bring the people who will use this with you.',
    icon: Icons.group_add_outlined,
    children: [
      Text(
        'Optional — you can invite people anytime from Users. Skip this for now if '
        'it\'s just you.',
        style: AnvType.bodySm.copyWith(color: context.anv.colors.textSecondary),
      ),
      const SizedBox(height: AppSpacing.lg),
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton(
          label: 'Invite a teammate',
          variant: AppButtonVariant.secondary,
          icon: Icons.person_add_alt_1_outlined,
          keepLabelOnMobile: true,
          onPressed: () {
            _mark('invite_team');
            context.push('/app/users/new');
          },
        ),
      ),
    ],
  );

  Widget _leadsStep() => FormSection(
    title: 'Add your first leads',
    subtitle: 'Start with one lead, or bring your existing list in from Excel.',
    icon: Icons.person_pin_circle_outlined,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton(
          label: 'Add a lead',
          icon: Icons.add,
          keepLabelOnMobile: true,
          onPressed: () {
            _mark('import_leads');
            context.push('/app/leads/new');
          },
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton(
          label: 'Import from Excel',
          variant: AppButtonVariant.secondary,
          icon: Icons.upload_file_outlined,
          keepLabelOnMobile: true,
          onPressed: () {
            _mark('import_leads');
            context.push('/app/import');
          },
        ),
      ),
    ],
  );

  // Final step (Day 66 T1) — was a dead "WhatsApp coming soon" placeholder; now an
  // actionable wrap-up. Mirrors _leadsStep's deep-link pattern exactly: a primary +
  // a secondary AppButton, both left-aligned and label-kept on mobile, each pushing a
  // real LIVE route (so the new tenant can do something TODAY and return to the tour).
  // The WhatsApp line survives only as a single muted caption chip — flagged, not over-promised.
  Widget _allSetStep() => FormSection(
    title: 'You\'re all set 🎉',
    subtitle: 'Your CRM is live. Two quick wins before you dive in.',
    icon: Icons.task_alt_outlined,
    children: [
      Text(
        'Make it yours: add your company logo so every screen feels like home — '
        'or jump straight into the day.',
        style: AnvType.bodySm.copyWith(color: context.anv.colors.textSecondary),
      ),
      const SizedBox(height: AppSpacing.lg),
      Align(
        alignment: Alignment.centerLeft,
        child: AppButton(
          label: 'Add your logo',
          icon: Icons.image_outlined,
          keepLabelOnMobile: true,
          onPressed: () => context.push('/app/settings'),
        ),
      ),
      // Hidden when the owner chose to hide the HR section (the Org overview is
      // then not part of their app; the link would only bounce to the dashboard).
      if (!context.watch<AppState>().ownerHrHidden) ...[
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            // The tour's audience IS the freshly-signed-up super_admin (the owner).
            // The Org overview now owns today's login view.
            label: 'See today logins',
            variant: AppButtonVariant.secondary,
            icon: Icons.access_time_outlined,
            keepLabelOnMobile: true,
            onPressed: () => context.push('/app/org'),
          ),
        ),
      ],
      const SizedBox(height: AppSpacing.lg),
      // One-line muted "on the way" caption — keeps the WhatsApp promise honest
      // (flagged, not the whole step). Same primary-tinted chip the old step used.
      Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: context.anv.colors.bgSelected,
          borderRadius: BorderRadius.circular(AnvRadius.r8),
        ),
        child: Row(
          children: [
            Icon(
              Icons.chat_outlined,
              color: context.anv.colors.actionPrimaryBg,
              size: 18,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                'WhatsApp messaging is on the way.',
                style: AnvType.caption.copyWith(
                  color: context.anv.colors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _bottomBar() {
    final isLast = _step == _lastStep;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.anv.colors.bgSurface,
        border: Border(top: BorderSide(color: context.anv.colors.borderSubtle)),
      ),
      child: Row(
        children: [
          if (_step > 0) ...[
            AppButton(
              label: 'Back',
              variant: AppButtonVariant.tertiary,
              keepLabelOnMobile: true,
              onPressed: _onBack,
            ),
            const SizedBox(width: AppSpacing.md),
          ],
          // Expanded + right-Align so the primary keeps its natural width on a wide
          // screen yet can never overflow the bar on a phone (mirrors the wizard).
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: AppButton(
                label: isLast ? 'Go to my CRM' : 'Next',
                icon: isLast ? Icons.check_rounded : Icons.arrow_forward,
                keepLabelOnMobile: true,
                onPressed: _onPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
