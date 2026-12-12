import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../core/theme.dart';
import 'auth/auth_shell.dart';
import 'landing/landing_style.dart';
import 'landing/landing_widgets.dart';

/// The sign-up screen, styled to match the dark, premium landing page. The real
/// registration flow is wired up on Day 14; for now the form is themed and the
/// CTA shows a placeholder so the marketing → app routing all works.
class SignupPage extends StatefulWidget {
  const SignupPage({super.key});

  @override
  State<SignupPage> createState() => _SignupPageState();
}

class _SignupPageState extends State<SignupPage> {
  final _nameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;

  // Tappable Terms/Privacy links in the front-door disclosure. PUSH so this page
  // stays in the stack and the legal page's back-aware bar returns here.
  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  @override
  void initState() {
    super.initState();
    _termsTap = TapGestureRecognizer()..onTap = () => context.push('/terms');
    _privacyTap = TapGestureRecognizer()
      ..onTap = () => context.push('/privacy');
  }

  @override
  void dispose() {
    _nameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  void _onSignUpPressed() {
    // Self-serve signup now runs through the multi-step wizard (Day 36).
    context.go('/signup/wizard');
  }

  @override
  Widget build(BuildContext context) {
    return AuthShell(
      onHome: () => context.go('/'),
      panelEyebrow: 'Start free',
      panelTitle: 'Sell smarter. Manage your team.',
      panelSubtitle:
          'Set up your Anvatrix workspace in minutes — no credit card '
          'required.',
      panelBullets: const [
        'Free to get started',
        'For real estate, edu-tech, loans & jewellery',
        'Multi-tenant & secure by design',
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          const AuthHeading(
            title: 'Create your account',
            subtitle: 'Start your free Anvatrix workspace',
          ),
          const SizedBox(height: AppSpacing.xl),
          AuthField(
            controller: _nameController,
            label: 'Full name',
            hint: 'Your name',
            icon: Icons.person_outline,
            textInputAction: TextInputAction.next,
            textCapitalization: TextCapitalization.words,
            autofillHints: const [AutofillHints.name],
          ),
          const SizedBox(height: AppSpacing.lg),
          AuthField(
            controller: _emailController,
            label: 'Work email',
            hint: 'you@company.com',
            icon: Icons.mail_outline,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            autofillHints: const [AutofillHints.email],
          ),
          const SizedBox(height: AppSpacing.lg),
          AuthField(
            controller: _passwordController,
            label: 'Password',
            icon: Icons.lock_outline,
            obscureText: _obscurePassword,
            textInputAction: TextInputAction.done,
            autofillHints: const [AutofillHints.newPassword],
            onSubmitted: (_) => _onSignUpPressed(),
            suffixIcon: IconButton(
              tooltip: _obscurePassword ? 'Show' : 'Hide',
              icon: Icon(
                _obscurePassword
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
              ),
              onPressed: () =>
                  setState(() => _obscurePassword = !_obscurePassword),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          BrandButton(
            label: 'Create account',
            large: true,
            expand: true,
            onPressed: _onSignUpPressed,
          ),
          const SizedBox(height: AppSpacing.md),
          Text.rich(
            TextSpan(
              style: const TextStyle(
                color: LandingStyle.textMuted,
                fontSize: 12.5,
                height: 1.4,
              ),
              children: [
                const TextSpan(text: 'By continuing, you agree to our '),
                TextSpan(
                  text: 'Terms of Service',
                  style: const TextStyle(
                    color: LandingStyle.glowPurple,
                    fontWeight: FontWeight.w600,
                  ),
                  recognizer: _termsTap,
                ),
                const TextSpan(text: ' and '),
                TextSpan(
                  text: 'Privacy Policy',
                  style: const TextStyle(
                    color: LandingStyle.glowPurple,
                    fontWeight: FontWeight.w600,
                  ),
                  recognizer: _privacyTap,
                ),
                const TextSpan(text: '.'),
              ],
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Text(
                'Already have an account?',
                style: TextStyle(color: LandingStyle.textSecondary),
              ),
              TextButton(
                onPressed: () => context.go('/login'),
                style: TextButton.styleFrom(
                  foregroundColor: LandingStyle.glowPurple,
                ),
                child: const Text('Login'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
