import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/auth_api.dart';
import '../landing/landing_style.dart';
import '../landing/landing_widgets.dart';
import 'auth_shell.dart';

/// Compact, centred "forgot password" dialog shown over the (dark) login screen.
///
/// Reuses the auth-shell components ([AuthField], [AuthHeading], [BrandButton])
/// so it is visually identical to the Login / Sign-up cards. It POSTs to
/// `/auth/forgot-password`, which always succeeds (anti-enumeration), then shows
/// a generic "check your email" confirmation — it never reveals whether the
/// address has an account.
class ForgotPasswordDialog extends StatefulWidget {
  const ForgotPasswordDialog({
    super.key,
    required this.authApi,
    this.initialEmail = '',
  });

  final AuthApi authApi;

  /// Pre-fills the email field (usually whatever was typed on the login form).
  final String initialEmail;

  /// Open the dialog over [context], pre-filled with [initialEmail].
  static Future<void> show(
    BuildContext context, {
    required AuthApi authApi,
    String initialEmail = '',
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.62),
      builder: (_) =>
          ForgotPasswordDialog(authApi: authApi, initialEmail: initialEmail),
    );
  }

  @override
  State<ForgotPasswordDialog> createState() => _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends State<ForgotPasswordDialog> {
  late final TextEditingController _emailController = TextEditingController(
    text: widget.initialEmail,
  );
  bool _submitting = false;
  bool _sent = false;

  // Lightweight client-side gate; the backend's zod schema is authoritative.
  static final RegExp _emailRe = RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$');

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final email = _emailController.text.trim();
    if (!_emailRe.hasMatch(email)) {
      AppSnack.warning(context, 'Please enter a valid email address.');
      return;
    }
    setState(() => _submitting = true);
    try {
      await widget.authApi.forgotPassword(email: email);
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _sent = true;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      final status = e.response?.statusCode;
      if (status == 429) {
        AppSnack.warning(
          context,
          'Too many requests. Please wait a moment and try again.',
        );
      } else if (status == 400) {
        AppSnack.error(context, 'That doesn\'t look like a valid email.');
      } else {
        AppSnack.error(
          context,
          'Could not send the reset link. Is the server reachable?',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, 'Something went wrong. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.all(AppSpacing.lg),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.xl),
          decoration: BoxDecoration(
            color:
                LandingStyle.surface, // opaque dark card over the dim barrier
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: LandingStyle.glassBorder),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.4),
                blurRadius: 40,
                offset: const Offset(0, 20),
              ),
            ],
          ),
          child: _sent ? _sentView() : _formView(),
        ),
      ),
    );
  }

  Widget _formView() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const AuthHeading(
          title: 'Reset your password',
          subtitle:
              'Enter your account email and we\'ll send you a secure link to set a new password.',
        ),
        const SizedBox(height: AppSpacing.xl),
        AuthField(
          controller: _emailController,
          label: 'Email',
          hint: 'you@company.com',
          icon: Icons.mail_outline,
          keyboardType: TextInputType.emailAddress,
          textInputAction: TextInputAction.done,
          autofillHints: const [AutofillHints.email],
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: AppSpacing.lg),
        _submitting
            ? const SizedBox(
                height: 52,
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      valueColor: AlwaysStoppedAnimation<Color>(
                        LandingStyle.glowPurple,
                      ),
                    ),
                  ),
                ),
              )
            : BrandButton(
                label: 'Send reset link',
                large: true,
                expand: true,
                icon: Icons.send_rounded,
                onPressed: _submit,
              ),
        const SizedBox(height: AppSpacing.sm),
        Center(
          child: TextButton(
            onPressed: _submitting ? null : () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(
              foregroundColor: LandingStyle.textSecondary,
            ),
            child: const Text('Cancel'),
          ),
        ),
      ],
    );
  }

  Widget _sentView() {
    final email = _emailController.text.trim();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Container(
            width: 56,
            height: 56,
            decoration: const BoxDecoration(
              gradient: LandingStyle.brandGradient,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.mark_email_read_rounded,
              color: Colors.white,
              size: 28,
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        const Text(
          'Check your email',
          textAlign: TextAlign.center,
          style: TextStyle(
            color: LandingStyle.textPrimary,
            fontSize: 22,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'If an account exists for $email, a secure password-reset link is on its '
          'way. Check your spam folder if you don\'t see it shortly.',
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: LandingStyle.textSecondary,
            fontSize: 14.5,
            height: 1.5,
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        BrandButton(
          label: 'Done',
          large: true,
          expand: true,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}
