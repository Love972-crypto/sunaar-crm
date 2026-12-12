import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/india_states.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/signup_wizard_data.dart';
import '../services/auth_api.dart';
import '../state/app_state.dart';
import '../widgets/app_button.dart';
import '../widgets/anv_form.dart';
import '../widgets/app_text_field.dart';
import '../widgets/brand_loading_view.dart';
import '../widgets/form_section.dart';
import '../widgets/step_indicator.dart';
import 'landing/landing_style.dart';
import 'landing/landing_widgets.dart';

/// Self-serve signup wizard (apptask Day 36 + 39, Sprint 8). Five steps:
///   0 Company · 1 Contact (+ email OTP) · 2 Industry · 3 Plan · 4 Finish
/// Steps 0-1 are validated forms; Step 2 picks the industry template (Real Estate
/// + Loan DSA active; Edu-tech + Jewellery seeded-only "Coming soon"), Step 3 the plan (Free / Starter
/// 7-day card-free trial), Step 4 reviews + consents + calls `POST /auth/provision`
/// to atomically create the tenant and auto-login.
class SignupWizardPage extends StatefulWidget {
  const SignupWizardPage({
    super.key,
    this.debugInitialStep,
    this.debugInitialData,
  });

  /// TEST-ONLY: jump straight to a step (0-4) so Steps 2-4 can be render-tested
  /// without driving Steps 0-1 + the OTP dialog. Mirrors
  /// `ImportWizardPage.debugInitialRun`. Null in production → starts at Step 0.
  final int? debugInitialStep;

  /// TEST-ONLY: pre-seed the cross-step form data so the Step-4 summary has values.
  final SignupWizardData? debugInitialData;

  @override
  State<SignupWizardPage> createState() => _SignupWizardPageState();
}

class _SignupWizardPageState extends State<SignupWizardPage> {
  static const _stepLabels = [
    'Company',
    'Contact',
    'Industry',
    'Plan',
    'Finish',
  ];

  late int _step;
  late final SignupWizardData _data;

  // Step-2 industry picker — cards aren't Form-validated, so track "tried to
  // continue without a pick" to show the inline error.
  bool _industryTouched = false;

  // Step-4 (Finish) state — DPDP §10.3 NON-bundled consent (Day 44): two mandatory
  // gates + a separate, default-off marketing opt-in (never pre-ticked / bundled).
  bool _termsAccepted = false; // mandatory: Terms of Service + Privacy Policy
  bool _dataAuthorityConfirmed =
      false; // mandatory: authority to share the data
  bool _marketingOptin = false; // optional marketing emails
  bool _provisioning = false; // single-flight guard around _provision()
  String? _provisionError; // inline error banner on the Finish step

  bool get _canProvision => _termsAccepted && _dataAuthorityConfirmed;

  // Tappable Terms/Privacy links in the consent rows. Declared as fields +
  // disposed (never created inline in build, which would leak a recognizer).
  late final TapGestureRecognizer _termsTap;
  late final TapGestureRecognizer _privacyTap;

  // One Form key per step → validation is per-step, not global.
  final _formKeys = List.generate(5, (_) => GlobalKey<FormState>());

  // Controllers live at the page level (created once, disposed once) so going
  // Back then Forward never loses what the user typed.
  final _company = TextEditingController();
  final _gstin = TextEditingController();
  final _city = TextEditingController();
  final _grievanceName =
      TextEditingController(); // DPDP §13.3 grievance officer (Day 142)
  final _grievanceEmail = TextEditingController();
  final _name = TextEditingController();
  final _mobile = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();

  // Step-1 select touched flags (AppSearchableSelect can't be Form-validated).
  bool _stateTouched = false;
  bool _bandTouched = false;

  // Email-OTP state.
  bool _otpVerified = false;
  String _verifiedEmail = '';
  bool _sendingOtp = false;

  @override
  void initState() {
    super.initState();
    _step = widget.debugInitialStep ?? 0;
    _data = widget.debugInitialData ?? SignupWizardData();
    // PUSH (not go) so the half-filled wizard stays in the stack — the legal
    // page's back-aware bar pops straight back with consent state intact.
    _termsTap = TapGestureRecognizer()..onTap = () => context.push('/terms');
    _privacyTap = TapGestureRecognizer()
      ..onTap = () => context.push('/privacy');
  }

  @override
  void dispose() {
    for (final c in [
      _company,
      _gstin,
      _city,
      _grievanceName,
      _grievanceEmail,
      _name,
      _mobile,
      _email,
      _password,
    ]) {
      c.dispose();
    }
    _termsTap.dispose();
    _privacyTap.dispose();
    super.dispose();
  }

  bool get _hasData =>
      _company.text.trim().isNotEmpty ||
      _name.text.trim().isNotEmpty ||
      _email.text.trim().isNotEmpty ||
      _step > 0;

  // ── navigation ────────────────────────────────────────────────────────────
  void _onBack() {
    if (_provisioning)
      return; // never navigate away while a workspace is being created
    if (_step > 0) {
      setState(() => _step -= 1);
    } else {
      _confirmExit();
    }
  }

  Future<void> _confirmExit() async {
    if (_hasData) {
      final discard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: context.anv.colors.bgSurface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: context.anv.colors.borderSubtle),
          ),
          title: Text(
            'Leave signup?',
            style: TextStyle(
              color: context.anv.colors.textPrimary,
              fontWeight: FontWeight.w800,
              fontSize: 18,
            ),
          ),
          content: Text(
            'Your details will be lost.',
            style: TextStyle(color: context.anv.colors.textSecondary),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Keep going'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Leave'),
            ),
          ],
        ),
      );
      if (discard != true) return;
    }
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop();
    } else {
      context.go('/login');
    }
  }

  void _next() {
    switch (_step) {
      case 0:
        if (!(_formKeys[0].currentState?.validate() ?? false)) return;
        if (_data.stateCode == null) {
          setState(() => _stateTouched = true);
          return;
        }
        if (_data.employeeBand == null) {
          setState(() => _bandTouched = true);
          return;
        }
        _data.companyName = _company.text.trim();
        _data.gstin = _gstin.text.trim();
        _data.city = _city.text.trim();
        _data.grievanceOfficerName = _grievanceName.text.trim();
        _data.grievanceOfficerEmail = _grievanceEmail.text.trim();
        setState(() => _step = 1);
        break;
      case 1:
        if (!(_formKeys[1].currentState?.validate() ?? false)) return;
        if (!_otpVerified) {
          AppSnack.warning(context, 'Verify your email to continue.');
          return;
        }
        _data.adminName = _name.text.trim();
        _data.adminMobile = _mobile.text.trim();
        _data.adminEmail = _email.text.trim();
        _data.password = _password.text;
        setState(() => _step = 2);
        break;
      case 2:
        if (_data.industryKey == null) {
          setState(() => _industryTouched = true);
          return;
        }
        setState(() => _step = 3);
        break;
      case 3:
        // planKey always has a value (Free by default) → just advance.
        setState(() => _step = 4);
        break;
      case 4:
        _provision();
        break;
    }
  }

  String get _nextLabel {
    if (_step == 4) return 'Create workspace';
    return 'Continue';
  }

  // ── email OTP ───────────────────────────────────────────────────────────────
  Future<void> _sendOtp() async {
    final email = _email.text.trim();
    if (!_isEmail(email)) {
      AppSnack.warning(context, 'Enter a valid email first.');
      return;
    }
    setState(() => _sendingOtp = true);
    try {
      await context.read<AuthApi>().otpSend(
        email: email,
        name: _name.text.trim(),
      );
      if (!mounted) return;
      setState(() => _sendingOtp = false);
      await _openOtpDialog(email);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _sendingOtp = false);
      AppSnack.error(context, _otpError(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _sendingOtp = false);
      AppSnack.error(context, 'Could not send the code. Please try again.');
    }
  }

  Future<void> _openOtpDialog(String email) async {
    final authApi = context.read<AuthApi>();
    final codeCtl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        bool busy = false;
        String? error;
        return StatefulBuilder(
          builder: (ctx, setLocal) {
            Future<void> verify() async {
              final code = codeCtl.text.trim();
              if (code.length != 6) {
                setLocal(() => error = 'Enter the 6-digit code.');
                return;
              }
              final nav = Navigator.of(ctx);
              setLocal(() {
                busy = true;
                error = null;
              });
              try {
                final verified = await authApi.otpVerify(
                  email: email,
                  code: code,
                );
                if (verified) {
                  nav.pop(true);
                } else {
                  setLocal(() {
                    busy = false;
                    error = 'That code is not valid.';
                  });
                }
              } on DioException catch (e) {
                setLocal(() {
                  busy = false;
                  error = _otpError(e);
                });
              } catch (_) {
                setLocal(() {
                  busy = false;
                  error = 'Could not verify. Please try again.';
                });
              }
            }

            return AlertDialog(
              backgroundColor: context.anv.colors.bgSurface,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20),
                side: BorderSide(color: context.anv.colors.borderSubtle),
              ),
              title: Text(
                'Enter verification code',
                style: TextStyle(
                  color: context.anv.colors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 18,
                ),
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'We emailed a 6-digit code to $email.',
                    style: TextStyle(
                      color: context.anv.colors.textSecondary,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  AnvField(
                    controller: codeCtl,
                    label: '6-digit code',
                    keyboardType: TextInputType.number,
                    autofocus: true,
                    inputFormatters: [
                      FilteringTextInputFormatter.digitsOnly,
                      LengthLimitingTextInputFormatter(6),
                    ],
                    onSubmitted: (_) => verify(),
                  ),
                  if (error != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      error!,
                      style: TextStyle(
                        color: context.anv.colors.statusDangerFg,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: busy ? null : () => Navigator.pop(ctx, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: busy ? null : verify,
                  child: busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        )
                      : const Text('Verify'),
                ),
              ],
            );
          },
        );
      },
    );
    codeCtl.dispose();
    if (ok == true && mounted) {
      setState(() {
        _otpVerified = true;
        _verifiedEmail = email;
      });
      AppSnack.success(context, 'Email verified.');
    }
  }

  String _otpError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'otp_invalid':
        final left = data is Map
            ? (data['attempts_left'] as num?)?.toInt()
            : null;
        return left != null && left > 0
            ? 'Wrong code. $left ${left == 1 ? 'try' : 'tries'} left.'
            : 'Wrong code.';
      case 'otp_expired':
        return 'Code expired or not found. Send a new one.';
      case 'otp_too_many_attempts':
        return 'Too many tries. Send a fresh code.';
      case 'otp_too_soon':
        return 'Please wait a few seconds before resending.';
      case 'otp_rate_limited':
        return 'Too many requests. Try again in a little while.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the server. Is it running?';
    }
    return 'Something went wrong. Please try again.';
  }

  // ── validators ────────────────────────────────────────────────────────────
  bool _isEmail(String s) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s);

  String? _companyV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Company name is required';
    if (!RegExp(r'[\p{L}0-9]', unicode: true).hasMatch(s))
      return 'Enter a valid name';
    return null;
  }

  String? _gstinV(String? v) {
    final s = (v ?? '').trim().toUpperCase();
    if (s.isEmpty) return null; // optional
    if (!RegExp(
      r'^[0-9]{2}[A-Z]{5}[0-9]{4}[A-Z][0-9A-Z]Z[0-9A-Z]$',
    ).hasMatch(s)) {
      return 'That GSTIN doesn\'t look valid (15 chars)';
    }
    return null;
  }

  String? _cityV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'City is required';
    if (!RegExp(r'[\p{L}]', unicode: true).hasMatch(s))
      return 'Enter a valid city';
    return null;
  }

  String? _grievanceNameV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Grievance Officer name is required';
    if (!RegExp(r'[\p{L}]', unicode: true).hasMatch(s))
      return 'Enter a valid name';
    return null;
  }

  String? _grievanceEmailV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Grievance Officer email is required';
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s))
      return 'Enter a valid email';
    return null;
  }

  String? _nameV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Your name is required';
    if (!RegExp(r'[\p{L}]', unicode: true).hasMatch(s))
      return 'Enter a valid name';
    return null;
  }

  String? _mobileV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Mobile number is required';
    if (!RegExp(r'^[6-9]\d{9}$').hasMatch(s))
      return 'Enter a valid 10-digit mobile';
    return null;
  }

  String? _emailV(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return 'Email is required';
    if (!_isEmail(s)) return 'Enter a valid email';
    return null;
  }

  String? _passwordV(String? v) {
    final s = v ?? '';
    if (s.isEmpty) return 'Password is required';
    if (s.length < 8) return 'At least 8 characters';
    return null;
  }

  // ── build ─────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _onBack();
      },
      // The wizard was a dark landing-styled screen — page gradient, ambient
      // brand orbs, glass fills. The frames replace all of it with the
      // contract's flat card treatment, which is why the decorative layer goes
      // rather than being re-tinted (D-036).
      child: AnvTheme(
        child: Builder(
          builder: (BuildContext context) {
            final AnvColors c = context.anv.colors;
            return Scaffold(
              backgroundColor: c.bgCanvas,
              body: DecoratedBox(
                decoration: BoxDecoration(color: c.bgCanvas),
                child: Stack(
                  children: [
                    SafeArea(
                      child: Column(
                        children: [
                          _topBar(),
                          Expanded(
                            child: Center(
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 640,
                                ),
                                child: Column(
                                  children: [
                                    StepIndicator(
                                      step: _step,
                                      labels: _stepLabels,
                                    ),
                                    Expanded(
                                      child: SingleChildScrollView(
                                        padding: const EdgeInsets.fromLTRB(
                                          AppSpacing.xl,
                                          AppSpacing.sm,
                                          AppSpacing.xl,
                                          AppSpacing.xl,
                                        ),
                                        child: _stepBody(),
                                      ),
                                    ),
                                    _bottomBar(),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  // Dark top bar: a back / close affordance + title, with the brand mark trailing.
  Widget _topBar() => Padding(
    padding: EdgeInsets.symmetric(
      horizontal: AppSpacing.lg,
      vertical: AppSpacing.sm,
    ),
    child: Row(
      children: [
        IconButton(
          tooltip: _step == 0 ? 'Close' : 'Back',
          icon: Icon(
            _step == 0 ? Icons.close_rounded : Icons.arrow_back,
            color: context.anv.colors.textSecondary,
          ),
          onPressed: _provisioning ? null : _onBack,
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            'Create your workspace',
            overflow: TextOverflow.ellipsis,
            style: AnvType.headingSm.copyWith(
              color: context.anv.colors.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        const LandingLogo(compact: true),
      ],
    ),
  );

  Widget _stepBody() {
    switch (_step) {
      case 0:
        return _anim(_companyStep());
      case 1:
        return _anim(_contactStep());
      case 2:
        return _anim(_industryStep());
      case 3:
        return _anim(_planStep());
      default:
        return _anim(_finishStep());
    }
  }

  // Key on _step so the entrance (fade + slide) REPLAYS on each step change — without
  // the key, flutter_animate reuses the controller and only Step 0 ever animates. The
  // key changes only between steps, so in-step setState (a pick, consent, the loader
  // swap) never re-triggers it.
  Widget _anim(Widget child) => child
      .animate(key: ValueKey(_step))
      .fadeIn(duration: AppDuration.entrance)
      .slideY(
        begin: 0.05,
        end: 0,
        duration: AppDuration.entrance,
        curve: AppCurve.standard,
      );

  Widget _companyStep() {
    return Form(
      key: _formKeys[0],
      child: AnvSection(
        // Approved W1 copy (Create workspace · step 1 of 5). The subtitle is the
        // part worth having: it says which of these can be changed later and
        // which are set once, which the shorter line never told anyone.
        title: 'Tell us about your company',
        subtitle:
            'This becomes your workspace. Name, city, state and the '
            'Grievance Officer can be changed later; GSTIN and company size '
            'are set once, here.',
        children: [
          AnvField(
            controller: _company,
            label: 'Company name *',
            hint: 'e.g. Acme Realty',
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            autofocus: true,
            inputFormatters: [
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L}0-9 .,&'()-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
            validator: _companyV,
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _gstin,
            label: 'GSTIN (optional)',
            hint: '15-character GSTIN',
            helper: 'Leave blank if not registered',
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9]')),
              LengthLimitingTextInputFormatter(15),
              TextInputFormatter.withFunction(
                (_, n) => n.copyWith(text: n.text.toUpperCase()),
              ),
            ],
            validator: _gstinV,
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _city,
            label: 'City *',
            hint: 'e.g. Bengaluru',
            textCapitalization: TextCapitalization.words,
            inputFormatters: [
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(100),
            ],
            validator: _cityV,
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvSelect<String?>(
            value: _data.stateCode,
            label: 'State *',
            items: [
              for (final s in kIndiaStates) AnvSelectItem(s.code, s.name),
            ],
            onChanged: (v) => setState(() {
              _data.stateCode = v;
              _stateTouched = true;
            }),
          ),
          if (_stateTouched && _data.stateCode == null)
            _fieldError('Select your state'),
          const SizedBox(height: AnvSpace.s200),
          AnvSelect<String?>(
            value: _data.employeeBand,
            label: 'Employees *',
            items: [for (final b in kEmployeeBands) AnvSelectItem(b, b)],
            onChanged: (v) => setState(() {
              _data.employeeBand = v;
              _bandTouched = true;
            }),
          ),
          if (_bandTouched && _data.employeeBand == null)
            _fieldError('Select company size'),
          const SizedBox(height: AnvSpace.s200),
          // Day 142 (DPDP §13.3) — every Data Fiduciary must name a Grievance Officer whose
          // contact is published in its privacy policy. Mandatory at signup.
          AnvField(
            controller: _grievanceName,
            label: 'Grievance Officer name *',
            hint: 'e.g. Priya Sharma',
            helper: 'Required by DPDP — published in your privacy policy',
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            inputFormatters: [
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(160),
            ],
            validator: _grievanceNameV,
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _grievanceEmail,
            label: 'Grievance Officer email *',
            hint: 'grievance@company.com',
            keyboardType: TextInputType.emailAddress,
            inputFormatters: [LengthLimitingTextInputFormatter(254)],
            validator: _grievanceEmailV,
          ),
        ],
      ),
    );
  }

  Widget _contactStep() {
    return Form(
      key: _formKeys[1],
      child: AnvSection(
        title: 'Your details',
        subtitle: 'This becomes your owner (super-admin) account',
        children: [
          AnvField(
            controller: _name,
            label: 'Full name *',
            hint: 'e.g. Asha Rao',
            textCapitalization: TextCapitalization.words,
            textInputAction: TextInputAction.next,
            inputFormatters: [
              FilteringTextInputFormatter.allow(
                RegExp(r"[\p{L} .'-]", unicode: true),
              ),
              LengthLimitingTextInputFormatter(120),
            ],
            validator: _nameV,
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _mobile,
            label: 'Mobile number *',
            hint: '10-digit mobile',
            keyboardType: TextInputType.phone,
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(10),
            ],
            validator: _mobileV,
          ),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _email,
            label: 'Email *',
            hint: 'you@company.com',
            // Approved W1 copy (Create workspace · step 2 of 5). The step cannot be
            // passed unverified — _next() blocks on it — so the field says so up
            // front instead of only warning after the attempt.
            helper: 'Verify this address before you can continue',
            keyboardType: TextInputType.emailAddress,
            inputFormatters: [
              FilteringTextInputFormatter.deny(RegExp(r'\s')),
              LengthLimitingTextInputFormatter(254),
            ],
            onChanged: (v) {
              // Editing the email invalidates a prior verification.
              if (_otpVerified && v.trim() != _verifiedEmail) {
                setState(() => _otpVerified = false);
              }
            },
            validator: _emailV,
          ),
          const SizedBox(height: AnvSpace.s100),
          _emailVerifyRow(),
          const SizedBox(height: AnvSpace.s200),
          AnvField(
            controller: _password,
            label: 'Password *',
            hint: 'At least 8 characters',
            obscureText: true,
            inputFormatters: [LengthLimitingTextInputFormatter(72)],
            validator: _passwordV,
          ),
        ],
      ),
    );
  }

  Widget _emailVerifyRow() {
    if (_otpVerified) {
      return Row(
        children: [
          Icon(
            Icons.check_circle,
            color: context.anv.colors.statusSuccessFg,
            size: 18,
          ),
          const SizedBox(width: AnvSpace.s100),
          Text(
            'Email verified',
            style: TextStyle(
              color: context.anv.colors.statusSuccessFg,
              fontWeight: FontWeight.w600,
              fontSize: 13,
            ),
          ),
        ],
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: AppButton(
        label: 'Send verification code',
        variant: AppButtonVariant.secondary,
        loading: _sendingOtp,
        keepLabelOnMobile: true,
        onPressed: _sendingOtp ? null : _sendOtp,
      ),
    );
  }

  // ── Step 2 · industry ───────────────────────────────────────────────────────
  Widget _industryStep() {
    return AnvSection(
      title: 'Choose your industry',
      subtitle: 'We\'ll set up a ready-made pipeline + sample leads to match',
      children: [
        _industryCard(
          industryKey: 'real_estate',
          icon: Icons.apartment_rounded,
          title: 'Real Estate',
          desc: 'Property enquiries, site visits, bookings.',
        ),
        const SizedBox(height: AppSpacing.md),
        _industryCard(
          industryKey: 'loan_dsa',
          icon: Icons.account_balance_rounded,
          title: 'Loan DSA',
          desc: 'Loan applications, sanctions, disbursals.',
        ),
        const SizedBox(height: AppSpacing.md),
        _industryCard(
          industryKey: 'edutech',
          icon: Icons.school_rounded,
          title: 'Edu-tech',
          desc: 'Admissions & student enquiries.',
        ),
        const SizedBox(height: AppSpacing.md),
        _industryCard(
          industryKey: 'jewellery',
          icon: Icons.diamond_rounded,
          title: 'Jewellery',
          desc: 'Showroom enquiries, purchases, repeat buyers.',
        ),
        if (_industryTouched && _data.industryKey == null)
          _fieldError('Select an industry to continue'),
      ],
    );
  }

  Widget _industryCard({
    required String industryKey,
    required IconData icon,
    required String title,
    required String desc,
    bool comingSoon = false,
  }) {
    final selected = _data.industryKey == industryKey;
    return _selectableCard(
      selected: selected,
      disabled: comingSoon,
      onTap: comingSoon
          ? null
          : () => setState(() {
              _data.industryKey = industryKey;
              _industryTouched = true;
            }),
      child: Row(
        children: [
          _cardIcon(icon, disabled: comingSoon),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        style: TextStyle(
                          color: comingSoon
                              ? context.anv.colors.textTertiary
                              : context.anv.colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (comingSoon) ...[
                      const SizedBox(width: AppSpacing.sm),
                      _comingSoonBadge(),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  desc,
                  style: TextStyle(
                    color: context.anv.colors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ],
            ),
          ),
          if (!comingSoon)
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              color: selected
                  ? context.anv.colors.actionPrimaryBg
                  : context.anv.colors.textTertiary,
              size: 22,
            ),
        ],
      ),
    );
  }

  Widget _comingSoonBadge() => Container(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm, vertical: 2),
    decoration: BoxDecoration(
      color: AppColors.tertiary.withValues(alpha: 0.18),
      borderRadius: BorderRadius.circular(AppRadius.pill),
    ),
    child: const Text(
      'Coming soon',
      style: TextStyle(
        color: AppColors.tertiary,
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
      ),
    ),
  );

  // ── Step 3 · plan ─────────────────────────────────────────────────────────────
  Widget _planStep() {
    return AnvSection(
      title: 'Pick a plan',
      subtitle: 'Start free — upgrade anytime from inside the app',
      children: [
        _planCard(
          planKey: 'free',
          name: 'Free',
          price: '₹0',
          period: '/mo',
          highlight: 'Best to get started',
          features: const ['3 users', '500 leads', 'Visual pipeline'],
        ),
        const SizedBox(height: AppSpacing.md),
        _planCard(
          planKey: 'starter',
          name: 'Starter',
          price: '₹799',
          period: '/mo',
          highlight: '7-day free trial · no card',
          features: const ['10 users', '2,000 leads', 'WhatsApp + tasks'],
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          'No credit card needed. The Starter trial runs 7 days — on day 8 keep Free or upgrade.',
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 12,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  Widget _planCard({
    required String planKey,
    required String name,
    required String price,
    required String period,
    required String highlight,
    required List<String> features,
  }) {
    final selected = _data.planKey == planKey;
    return _selectableCard(
      selected: selected,
      onTap: () => setState(() => _data.planKey = planKey),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                selected
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
                color: selected
                    ? context.anv.colors.actionPrimaryBg
                    : context.anv.colors.textTertiary,
                size: 22,
              ),
              const SizedBox(width: AppSpacing.md),
              Text(
                name,
                style: TextStyle(
                  color: context.anv.colors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const Spacer(),
              Text(
                price,
                style: TextStyle(
                  color: context.anv.colors.textPrimary,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                period,
                style: TextStyle(
                  color: context.anv.colors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: EdgeInsets.only(left: 34),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.sm,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: context.anv.colors.actionPrimaryBg.withValues(
                      alpha: 0.16,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    highlight,
                    style: TextStyle(
                      color: context.anv.colors.actionPrimaryBg,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  features.join('  ·  '),
                  style: TextStyle(
                    color: context.anv.colors.textSecondary,
                    fontSize: 13,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── Step 4 · finish (review + consent + provision) ──────────────────────────────
  Widget _finishStep() {
    if (_provisioning) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: BrandLoadingView(message: 'Setting up your workspace…'),
      );
    }
    return AnvSection(
      title: 'Review & create',
      subtitle:
          'Confirm the details, agree to the terms, then create your workspace',
      children: [
        _summaryRow(Icons.business_outlined, 'Company', _companySummary()),
        _summaryRow(
          Icons.person_outline,
          'Owner',
          '${_data.adminName} · ${_data.adminEmail}',
        ),
        _summaryRow(
          Icons.category_outlined,
          'Industry',
          _industryLabel(_data.industryKey),
        ),
        _summaryRow(
          Icons.workspace_premium_outlined,
          'Plan',
          _planLabel(_data.planKey),
        ),
        if (_provisionError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _errorBanner(_provisionError!),
        ],
        const SizedBox(height: AppSpacing.sm),
        Divider(height: 1, color: context.anv.colors.borderSubtle),
        const SizedBox(height: AppSpacing.md),
        _consentRow(),
      ],
    );
  }

  Widget _summaryRow(IconData icon, String label, String value) => Padding(
    padding: EdgeInsets.only(bottom: AppSpacing.md),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: context.anv.colors.textTertiary),
        const SizedBox(width: AppSpacing.md),
        SizedBox(
          width: 70,
          child: Text(
            label,
            style: TextStyle(
              color: context.anv.colors.textSecondary,
              fontSize: 13,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              color: context.anv.colors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  // These were `static const`, which cannot read a theme. They resolve per call
  // now, which is what lets the consent copy follow light and dark.
  TextStyle _consentTextStyle(BuildContext context) =>
      AnvType.bodySm.copyWith(color: context.anv.colors.textSecondary);
  TextStyle _linkStyle(BuildContext context) => AnvType.bodySm.copyWith(
    color: context.anv.colors.textLink,
    fontWeight: FontWeight.w600,
  );

  // DPDP §10.3 non-bundled consent: two MANDATORY gates + a separate, default-off
  // marketing opt-in. "Create workspace" enables only when both gates are ticked.
  Widget _consentRow() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _checkRow(
          value: _termsAccepted,
          onChanged: (v) => setState(() => _termsAccepted = v),
          labelTapToggles: false, // the link recognizers own taps on this row
          checkboxKey: const Key('consent_terms'),
          label: Text.rich(
            TextSpan(
              style: _consentTextStyle(context),
              children: [
                const TextSpan(text: 'I agree to Anvatrix\'s '),
                TextSpan(
                  text: 'Terms of Service',
                  style: _linkStyle(context),
                  recognizer: _termsTap,
                ),
                const TextSpan(text: ' and '),
                TextSpan(
                  text: 'Privacy Policy',
                  style: _linkStyle(context),
                  recognizer: _privacyTap,
                ),
                const TextSpan(text: '.'),
              ],
            ),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        _checkRow(
          value: _dataAuthorityConfirmed,
          onChanged: (v) => setState(() => _dataAuthorityConfirmed = v),
          checkboxKey: const Key('consent_authority'),
          label: Text(
            'I confirm I have the authority to share the data I add to Anvatrix.',
            style: _consentTextStyle(context),
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        _checkRow(
          value: _marketingOptin,
          onChanged: (v) => setState(() => _marketingOptin = v),
          checkboxKey: const Key('consent_marketing'),
          label: Text(
            'Send me product updates and occasional marketing emails. (Optional)',
            style: _consentTextStyle(context),
          ),
        ),
        if (!_canProvision) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Accept the Terms and confirm your authority to create your workspace.',
            style: AnvType.caption.copyWith(
              color: context.anv.colors.textSecondary,
            ),
          ),
        ],
      ],
    );
  }

  /// One consent line: a real Checkbox + label. [labelTapToggles] is off when the
  /// label hosts its own tap targets (the Terms/Privacy links), so taps there
  /// navigate instead of fighting the row's toggle.
  Widget _checkRow({
    required bool value,
    required ValueChanged<bool> onChanged,
    required Widget label,
    bool labelTapToggles = true,
    Key? checkboxKey,
  }) {
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 24,
          height: 24,
          child: Checkbox(
            key: checkboxKey,
            value: value,
            onChanged: (v) => onChanged(v ?? false),
            activeColor: context.anv.colors.actionPrimaryBg,
            checkColor: Colors.white,
            side: BorderSide(
              color: context.anv.colors.textTertiary,
              width: 1.6,
            ),
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            visualDensity: VisualDensity.compact,
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Padding(padding: const EdgeInsets.only(top: 2), child: label),
        ),
      ],
    );
    if (!labelTapToggles) return row;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => onChanged(!value),
      child: row,
    );
  }

  Widget _errorBanner(String msg) => Container(
    padding: EdgeInsets.all(AppSpacing.md),
    decoration: BoxDecoration(
      color: context.anv.colors.statusDangerFg.withValues(alpha: 0.12),
      borderRadius: BorderRadius.circular(AppRadius.md),
      border: Border.all(
        color: context.anv.colors.statusDangerFg.withValues(alpha: 0.45),
      ),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.error_outline,
          color: context.anv.colors.statusDangerFg,
          size: 18,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            msg,
            style: TextStyle(
              color: context.anv.colors.statusDangerFg,
              fontSize: 12.5,
            ),
          ),
        ),
      ],
    ),
  );

  // ── shared selectable card (industry + plan) ────────────────────────────────────
  Widget _selectableCard({
    required Widget child,
    required bool selected,
    required VoidCallback? onTap,
    bool disabled = false,
  }) {
    final border = Border.all(
      color: selected
          ? context.anv.colors.actionPrimaryBg
          : context.anv.colors.borderSubtle,
      width: selected ? 1.5 : 1,
    );
    final radius = BorderRadius.circular(AppRadius.lg);
    final fill = disabled
        ? Colors.white.withValues(alpha: 0.02)
        : (selected
              ? context.anv.colors.actionPrimaryBg.withValues(alpha: 0.10)
              : context.anv.colors.bgSurface);

    // Disabled (Edu-tech): a flat dimmed card, no ink.
    if (onTap == null) {
      return Opacity(
        opacity: disabled ? 0.65 : 1,
        child: Container(
          decoration: BoxDecoration(
            color: fill,
            borderRadius: radius,
            border: border,
          ),
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: child,
        ),
      );
    }
    // Tappable: fill + ink on the Material (clipped to the radius so the ripple is
    // ROUND, never a square behind the card), border drawn on a transparent overlay.
    return Material(
      color: fill,
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        borderRadius: radius,
        child: Container(
          decoration: BoxDecoration(borderRadius: radius, border: border),
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: child,
        ),
      ),
    );
  }

  Widget _cardIcon(IconData icon, {bool disabled = false}) {
    final c = disabled
        ? context.anv.colors.textTertiary
        : context.anv.colors.actionPrimaryBg;
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      child: Icon(icon, size: 20, color: c),
    );
  }

  // ── summary helpers ─────────────────────────────────────────────────────────────
  String _companySummary() {
    final loc = [
      _data.city,
      _stateName(_data.stateCode),
    ].where((s) => s.trim().isNotEmpty).join(', ');
    return loc.isEmpty ? _data.companyName : '${_data.companyName} ($loc)';
  }

  String _stateName(String? code) {
    if (code == null) return '';
    for (final s in kIndiaStates) {
      if (s.code == code) return s.name;
    }
    return '';
  }

  String _industryLabel(String? key) => switch (key) {
    'real_estate' => 'Real Estate',
    'loan_dsa' => 'Loan DSA',
    'edutech' => 'Edu-tech',
    'jewellery' => 'Jewellery',
    _ => '—',
  };

  String _planLabel(String? key) => switch (key) {
    'starter' => 'Starter — 7-day free trial',
    _ => 'Free',
  };

  // ── provisioning (the create-workspace call) ────────────────────────────────────
  Future<void> _provision() async {
    if (_provisioning || !_canProvision) return; // single-flight + consent gate
    // Capture context-bound objects BEFORE the await (no use_build_context_synchronously).
    final authApi = context.read<AuthApi>();
    final appState = context.read<AppState>();
    final router = GoRouter.of(context);
    setState(() {
      _provisioning = true;
      _provisionError = null;
    });
    try {
      final session = await authApi.provision(
        company: _data.companyName,
        name: _data.adminName,
        mobile: _data.adminMobile,
        email: _data.adminEmail,
        password: _data.password,
        industryKey: _data.industryKey!,
        planKey: _data.planKey,
        city: _data.city,
        stateCode: _data.stateCode,
        gstin: _data.gstin,
        employeeBand: _data.employeeBand,
        grievanceOfficerName: _data.grievanceOfficerName,
        grievanceOfficerEmail: _data.grievanceOfficerEmail,
        termsAccepted: _termsAccepted,
        dataAuthorityConfirmed: _dataAuthorityConfirmed,
        marketingOptin: _marketingOptin,
      );
      if (!mounted) return;
      // Sign the new owner in, then send them into the first-run onboarding tour (the
      // router guard bypasses '/signup/wizard', so setSession won't eject us mid-flight).
      // The tour self-gates on tour_completed, so a returning user never sees it again.
      appState.setSession(
        user: session.user,
        accessToken: session.accessToken,
        refreshToken: session.refreshToken,
      );
      router.go('/app/onboarding');
    } on DioException catch (e) {
      if (!mounted) return;
      _onProvisionError(e);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _provisioning = false;
        _provisionError = 'Something went wrong. Please try again.';
      });
    }
  }

  void _onProvisionError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    // Email problems → bounce to Step 1 (Contact) so they can fix the email.
    if (code == 'email_already_registered') {
      setState(() {
        _provisioning = false;
        _provisionError = null;
        _step = 1;
      });
      AppSnack.error(
        context,
        'This email already has a workspace — sign in instead.',
      );
      return;
    }
    if (code == 'email_not_verified') {
      setState(() {
        _provisioning = false;
        _provisionError = null;
        _step = 1;
        _otpVerified = false;
      });
      AppSnack.warning(context, 'Please verify your email again.');
      return;
    }
    // Everything else → stay on Finish, show an inline banner (Create workspace retries).
    setState(() {
      _provisioning = false;
      _provisionError = _provisionMsg(code, e);
    });
  }

  String _provisionMsg(String? code, DioException e) {
    switch (code) {
      case 'invalid_body':
        return 'Some details look invalid. Go back and check your entries.';
      case 'too_many_requests':
        return 'Too many signups from this network. Please try again later.';
      case 'plan_not_seeded':
      case 'template_not_seeded':
        return 'Setup is temporarily unavailable. Please try again shortly.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the server. Is it running?';
    }
    return 'Could not create your workspace. Please try again.';
  }

  Widget _fieldError(String msg) => Padding(
    padding: EdgeInsets.only(top: 6, left: 4),
    child: Text(
      msg,
      style: TextStyle(color: context.anv.colors.statusDangerFg, fontSize: 12),
    ),
  );

  Widget _bottomBar() {
    // While provisioning, the Finish body shows the branded loader — hide the bar so
    // there's no half-disabled control to fight with (Back is blocked anyway).
    if (_provisioning) return const SizedBox.shrink();
    final isFinish = _step == 4;
    return Container(
      padding: EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: context.anv.colors.bgSurface.withValues(alpha: 0.55),
        border: Border(top: BorderSide(color: context.anv.colors.borderSubtle)),
      ),
      child: Row(
        children: [
          if (_step > 0) ...[
            TextButton(onPressed: _onBack, child: const Text('Back')),
            const SizedBox(width: AppSpacing.md),
          ],
          // Expanded + right-Align: the primary keeps its natural width and stays
          // right-aligned on a wide screen, but can NEVER overflow the bar on a phone
          // (the long "Create workspace" label ellipsizes only as a last resort).
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                // On Finish, "Create workspace" stays disabled until the Terms/Privacy
                // box is ticked (the checkbox sits directly above it).
                onPressed: isFinish
                    ? (_canProvision ? _provision : null)
                    : _next,
                icon: Icon(
                  isFinish ? Icons.check_rounded : Icons.arrow_forward,
                ),
                label: Text(_nextLabel),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
