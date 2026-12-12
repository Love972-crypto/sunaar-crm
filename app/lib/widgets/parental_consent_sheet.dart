import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/parental_consent_api.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';

/// Day 143 (DPDP §9) — guardian email-OTP flow for an edu-tech lead. A two-phase modal
/// bottom sheet: enter the guardian's name + email → send a 6-digit code → enter the code →
/// verify. Returns `true` (via Navigator.pop) when consent is verified, else null/false.
class ParentalConsentSheet extends StatefulWidget {
  const ParentalConsentSheet({
    super.key,
    required this.customerId,
    this.initialGuardianName,
    this.initialGuardianEmail,
  });

  final String customerId;
  final String? initialGuardianName;
  final String? initialGuardianEmail;

  /// Opens the sheet; resolves to `true` when the guardian verified consent.
  static Future<bool> show(
    BuildContext context, {
    required String customerId,
    String? guardianName,
    String? guardianEmail,
  }) async {
    final result = await showAppFormDialog<bool>(
      context,
      child: ParentalConsentSheet(
        customerId: customerId,
        initialGuardianName: guardianName,
        initialGuardianEmail: guardianEmail,
      ),
    );
    return result == true;
  }

  @override
  State<ParentalConsentSheet> createState() => _ParentalConsentSheetState();
}

class _ParentalConsentSheetState extends State<ParentalConsentSheet> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _code = TextEditingController();
  bool _codeSent = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _name.text = widget.initialGuardianName ?? '';
    _email.text = widget.initialGuardianEmail ?? '';
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _code.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_busy) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final api = context.read<ParentalConsentApi>();
    setState(() => _busy = true);
    try {
      await api.sendCode(
        widget.customerId,
        guardianName: _name.text,
        guardianEmail: _email.text,
      );
      if (!mounted) return;
      setState(() {
        _codeSent = true;
        _busy = false;
      });
      AppSnack.success(
        context,
        'We emailed a 6-digit code to ${_email.text.trim()}.',
        title: 'Code sent',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final reason = (e.response?.data is Map)
          ? (e.response!.data as Map)['error']
          : null;
      AppSnack.error(
        context,
        reason == 'guardian_email_internal'
            ? 'Enter the parent or guardian\'s own email — a team member\'s address can\'t be used.'
            : _err(e, 'send the code'),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(context, 'Could not send the code. Please try again.');
    }
  }

  Future<void> _verify() async {
    if (_busy) return;
    final code = _code.text.trim();
    if (code.length != 6) {
      AppSnack.warning(context, 'Enter the 6-digit code.');
      return;
    }
    final api = context.read<ParentalConsentApi>();
    final nav = Navigator.of(context);
    setState(() => _busy = true);
    try {
      await api.verify(widget.customerId, code);
      if (!mounted) return;
      // Clear _busy BEFORE popping: if the sheet's route is no longer on the stack, pop() no-ops
      // and the sheet would otherwise stay frozen with a disabled close button + spinner-locked CTA.
      setState(() => _busy = false);
      AppSnack.success(
        context,
        'Parental consent verified.',
        title: 'Verified',
      );
      nav.pop(true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final reason = (e.response?.data is Map)
          ? (e.response!.data as Map)['error']
          : null;
      AppSnack.error(
        context,
        reason == 'otp_invalid'
            ? 'That code is incorrect. Check it and try again.'
            : reason == 'otp_expired'
            ? 'That code expired. Send a fresh one.'
            : _err(e, 'verify the code'),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(context, 'Could not verify the code. Please try again.');
    }
  }

  String _err(DioException e, String action) {
    if (e.type == DioExceptionType.connectionError) {
      return 'Could not reach the server. Check your connection.';
    }
    return 'Could not $action. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SingleChildScrollView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  Icons.family_restroom_outlined,
                  color: AppColors.primary,
                  size: 22,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Verify parental consent',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  onPressed: _busy
                      ? null
                      : () => Navigator.of(context).pop(false),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.xs),
            Text(
              'DPDP §9 requires a parent or guardian to confirm before processing a child\'s data. '
              'We email them a one-time code.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            AppTextField(
              controller: _name,
              label: 'Guardian name',
              hint: 'e.g. Sunita Sharma',
              icon: Icons.person_outline,
              enabled: !_codeSent && !_busy,
              textCapitalization: TextCapitalization.words,
              inputFormatters: [LengthLimitingTextInputFormatter(160)],
              validator: (v) =>
                  (v ?? '').trim().isEmpty ? 'Guardian name is required' : null,
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _email,
              label: 'Guardian email',
              hint: 'guardian@example.com',
              icon: Icons.alternate_email_outlined,
              enabled: !_codeSent && !_busy,
              keyboardType: TextInputType.emailAddress,
              inputFormatters: [LengthLimitingTextInputFormatter(254)],
              validator: (v) {
                final s = (v ?? '').trim();
                if (s.isEmpty) return 'Guardian email is required';
                if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s)) {
                  return 'Enter a valid email';
                }
                return null;
              },
            ),
            if (_codeSent) ...[
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                controller: _code,
                label: 'Verification code',
                hint: '6-digit code',
                icon: Icons.pin_outlined,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                inputFormatters: [
                  FilteringTextInputFormatter.digitsOnly,
                  LengthLimitingTextInputFormatter(6),
                ],
              ),
              const SizedBox(height: AppSpacing.sm),
              AppButton(
                label: 'Change guardian / resend',
                variant: AppButtonVariant.tertiary,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: _busy
                    ? null
                    : () => setState(() => _codeSent = false),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            AppButton(
              label: _codeSent
                  ? (_busy ? 'Verifying...' : 'Verify')
                  : (_busy ? 'Sending...' : 'Send code'),
              icon: _codeSent
                  ? Icons.verified_user_outlined
                  : Icons.send_outlined,
              fullWidth: true,
              loading: _busy,
              onPressed: _codeSent ? _verify : _send,
            ),
          ],
        ),
      ),
    );
  }
}
