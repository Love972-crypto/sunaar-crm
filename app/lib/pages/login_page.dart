import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:anvatrix_ds/anvatrix_ds.dart';

import '../core/home_route.dart';
import 'auth/anv_auth_shell.dart';
import 'auth/forgot_password_dialog.dart';
import '../services/auth_api.dart';
import '../services/fcm_service.dart';
import '../services/sso_api.dart';
import '../state/app_state.dart';

/// The sign-in screen, built from the design contract (`D-030`).
///
/// It used to be styled from `LandingStyle` — `glowPurple`, `BrandButton`, the
/// dark premium landing look. It now takes every colour and size from the
/// contract, which is a deliberate and visible change to the most-seen screen in
/// the product.
///
/// **Behaviour is unchanged.** Same call (`POST /auth/login`), same session
/// handling, same deep-link quarantine, same error strings, same SSO and
/// forgot-password routes. Only the presentation moved — except that failures
/// now appear inline on the card instead of in a snackbar, which is what the
/// frames specify.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  bool _obscurePassword = true;
  bool _submitting = false;

  /// The last failure, shown on the card. The frames put it there rather than
  /// in a snackbar: it stays next to the fields it is about, it survives the
  /// next frame, and a screen reader can reach it.
  String? _error;

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  // Day 181 — SSO: ask for the workspace ID, then hand the browser to the IdP (SP-initiated). The IdP
  // returns to /sso/callback with a one-time code that the SPA exchanges for tokens.
  Future<void> _ssoLogin() async {
    final ctl = TextEditingController();
    final slug = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign in with SSO'),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Workspace ID',
            hintText: 'e.g. acme',
          ),
          onSubmitted: (v) => Navigator.of(ctx).pop(v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(ctl.text.trim()),
            child: const Text('Continue'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (slug == null || slug.isEmpty || !mounted) return;
    final ok = await launchUrl(
      Uri.parse(SsoApi.loginUrl(slug)),
      webOnlyWindowName: '_self',
    );
    if (!ok && mounted) setState(() => _error = 'Could not start SSO sign-in.');
  }

  Future<void> _onSignInPressed() async {
    if (_submitting) return;
    final email = _emailController.text.trim();
    final password = _passwordController.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() => _error = 'Please enter your email and password.');
      return;
    }

    // Capture providers BEFORE the await so we don't touch context after it.
    final authApi = context.read<AuthApi>();
    final appState = context.read<AppState>();
    final fcm = context.read<FcmService>();
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final session = await authApi.login(email: email, password: password);
      appState.setSession(
        user: session.user,
        accessToken: session.accessToken,
        refreshToken: session.refreshToken,
      );
      // Register this device for push now that we hold a bearer token. Fire-and-
      // forget — it must never block or fail the navigation into the app.
      unawaited(fcm.registerAfterLogin());
      if (!mounted) return;
      // Login always opens the role home first: Punch In for every employee,
      // Organisation for the owner. A pre-login notification must not bypass
      // that predictable first screen; clear its one-shot navigation intent.
      appState.consumePendingDeepLink();
      context.go(
        homeRouteFor(
          isCrmUser: appState.currentUser?.isCrmUser ?? false,
          role: appState.currentUser?.role ?? '',
          hrHidden: appState.ownerHrHidden,
        ),
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _loginError(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Something went wrong. Please try again.';
      });
    }
  }

  /// Open the password-reset dialog, pre-filled with whatever email is typed.
  void _onForgotPassword() {
    ForgotPasswordDialog.show(
      context,
      authApi: context.read<AuthApi>(),
      initialEmail: _emailController.text.trim(),
    );
  }

  /// Turn a failed login into a friendly, specific message.
  String _loginError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final status = e.response?.statusCode;
    if (status == 401 || code == 'invalid_credentials') {
      // Approved W1 copy (Sign in · INVALID CREDENTIALS). The G7 parity harness
      // already asserts this exact string; only the mapping said it differently.
      return 'Email or password is incorrect.';
    }
    if (status == 403 || code == 'email_not_verified') {
      return 'Your email isn\'t verified yet. Please verify it first.';
    }
    if (status == 429 || code == 'too_many_requests') {
      return 'Too many attempts. Please wait a little and try again.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Sign-in failed. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    // AnvTheme scopes the contract to this screen. Nothing outside /login moves.
    return AnvTheme(child: Builder(builder: _buildContent));
  }

  Widget _buildContent(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Scaffold(
      backgroundColor: c.bgCanvas,
      body: SafeArea(
        child: AnvAuthShell(
          panelTitle: 'Attendance, leads and payroll in one place.',
          panelSubtitle:
              'Punch in from the field, approve from your desk, and '
              'close payroll from the same record.',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const AnvAuthBrand(),
              const SizedBox(height: AnvSpace.s300),
              const AnvAuthHeading(
                title: 'Sign in',
                subtitle: 'Use the work email your administrator registered.',
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: AnvSpace.s200),
                AnvAuthError(message: _error!),
              ],
              const SizedBox(height: AnvSpace.s250),
              AnvAuthField(
                controller: _emailController,
                label: 'Email',
                hint: 'you@company.com',
                enabled: !_submitting,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autofillHints: const <String>[AutofillHints.email],
              ),
              const SizedBox(height: AnvSpace.s200),
              AnvAuthField(
                controller: _passwordController,
                label: 'Password',
                // 8, because `z.string().min(8)` is what the backend enforces.
                // The frame said ten until D-029.
                helper: 'At least 8 characters.',
                obscureText: _obscurePassword,
                enabled: !_submitting,
                textInputAction: TextInputAction.done,
                autofillHints: const <String>[AutofillHints.password],
                onSubmitted: (_) => _onSignInPressed(),
                suffix: IconButton(
                  tooltip: _obscurePassword ? 'Show' : 'Hide',
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                    color: c.textTertiary,
                    size: 20,
                  ),
                  onPressed: () =>
                      setState(() => _obscurePassword = !_obscurePassword),
                ),
              ),
              const SizedBox(height: AnvSpace.s100),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: _submitting ? null : _onForgotPassword,
                  child: Text(
                    'Forgot password?',
                    style: AnvType.labelSm.copyWith(color: c.textLink),
                  ),
                ),
              ),
              const SizedBox(height: AnvSpace.s150),
              FilledButton(
                onPressed: _submitting ? null : _onSignInPressed,
                child: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.5),
                      )
                    : const Text('Sign in'),
              ),
              const SizedBox(height: AnvSpace.s200),
              const AnvAuthDivider(),
              const SizedBox(height: AnvSpace.s200),
              OutlinedButton(
                onPressed: _submitting ? null : _ssoLogin,
                // `41:43` draws this label on ONE line inside a 336 button, and
                // at 14/Medium it is ~250 there. The shipped Inter renders it
                // wider, so it lands right on the 304 of inner width and wraps
                // — and a wrapped `Text` aligns its lines to the START, which
                // is why the button read as broken beside the centred "Sign in"
                // above it. A `ButtonStyle` cannot carry `textAlign`, so it
                // belongs on the label (`D-398`).
                child: const Text(
                  'Continue with your company account',
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: AnvSpace.s250),
              Text(
                'By signing in you accept the Terms and the Privacy Policy.',
                style: AnvType.caption.copyWith(color: c.textTertiary),
              ),
              const SizedBox(height: AnvSpace.s150),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Text(
                    'New to Anvatrix?',
                    style: AnvType.bodySm.copyWith(color: c.textSecondary),
                  ),
                  TextButton(
                    onPressed: _submitting ? null : () => context.go('/signup'),
                    child: Text(
                      'Sign up',
                      style: AnvType.labelSm.copyWith(color: c.textLink),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
