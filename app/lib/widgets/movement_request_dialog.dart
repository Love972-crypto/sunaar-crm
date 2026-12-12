import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/responsive.dart';
import '../core/theme.dart';
import '../services/movement_api.dart';
import 'app_button.dart';
import 'app_text_field.dart';
import 'movement_ui.dart';

/// Guided request form. Labels answer the three questions a field employee
/// actually has: why am I going, where am I going, and when will I return?
class MovementRequestDialog extends StatefulWidget {
  const MovementRequestDialog({super.key});

  @override
  State<MovementRequestDialog> createState() => _MovementRequestDialogState();
}

class _MovementRequestDialogState extends State<MovementRequestDialog> {
  final _formKey = GlobalKey<FormState>();
  final _purpose = TextEditingController();
  final _destination = TextEditingController();

  DateTime? _plannedStart;
  DateTime? _plannedEnd;
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _purpose.dispose();
    _destination.dispose();
    super.dispose();
  }

  String? _purposeValidator(String? raw) {
    final value = (raw ?? '').trim();
    if (value.isEmpty) return 'Tell your manager why this trip is needed.';
    if (value.length < 3) return 'Use at least 3 characters.';
    if (value.length > 1000) return 'Keep the purpose under 1,000 characters.';
    return null;
  }

  String? _destinationValidator(String? raw) {
    if ((raw ?? '').trim().length > 500) {
      return 'Keep the destination under 500 characters.';
    }
    return null;
  }

  String? _windowError() {
    if (_plannedEnd != null && _plannedStart == null) {
      return 'Set the planned departure before the expected return.';
    }
    if (_plannedStart != null &&
        _plannedEnd != null &&
        !_plannedEnd!.isAfter(_plannedStart!)) {
      return 'Expected return must be after planned departure.';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final valid = _formKey.currentState?.validate() ?? false;
    final windowError = _windowError();
    if (!valid || windowError != null) {
      setState(() => _error = windowError);
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final result = await context.read<MovementApi>().submitRequest(
        purpose: _purpose.text,
        plannedDestination: _destination.text,
        plannedStartAt: _plannedStart?.toUtc().toIso8601String(),
        plannedEndAt: _plannedEnd?.toUtc().toIso8601String(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } on DioException catch (error) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _friendlyError(error);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Could not send the request. Check your connection and retry.';
      });
    }
  }

  String _friendlyError(DioException error) {
    final data = error.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'no_branch_assigned':
        return 'No branch is assigned to your profile. Ask an admin to assign one first.';
      case 'pending_request_exists':
        return 'You already have a request waiting for approval. Cancel it or wait for a decision.';
      case 'owner_cannot_request_movement':
        return 'The owner account is not tracked.';
      case 'invalid_body':
        return 'Check the purpose and planned time, then try again.';
      default:
        return error.type == DioExceptionType.connectionError
            ? 'No connection. Check your network and try again.'
            : 'Could not send the request. Please try again.';
    }
  }

  Widget _header(BuildContext context, AppPalette colors) {
    return Row(
      children: [
        Container(
          width: 42,
          height: 42,
          alignment: Alignment.center,
          decoration: movementClayDecoration(
            context,
            accent: AppColors.accentBlue,
            radius: AppRadius.md,
            active: true,
          ),
          child: const Icon(
            Icons.add_location_alt_outlined,
            color: AppColors.accentBlue,
            size: 21,
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Request a field trip',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: context.sectionTitleSize,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Your manager approves this before tracking can start.',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        IconButton(
          tooltip: 'Close',
          onPressed: _submitting
              ? null
              : () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.close_rounded),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final inset = context.isCompact ? AppSpacing.lg : AppSpacing.xl;
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: const ValueKey<String>('movement-request-header'),
            padding: EdgeInsets.fromLTRB(inset, inset, inset, AppSpacing.sm),
            child: _header(context, colors),
          ),
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                inset,
                AppSpacing.lg,
                inset,
                inset + MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AppTextField(
                    controller: _purpose,
                    label: 'Work purpose *',
                    hint: 'Example: Install equipment at ABC Hospital',
                    helper:
                        'State the task or customer clearly so your manager can decide without calling you.',
                    helperBelowField: true,
                    icon: Icons.assignment_outlined,
                    maxLines: 2,
                    alignLabelWithHint: true,
                    textCapitalization: TextCapitalization.sentences,
                    validator: _purposeValidator,
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    controller: _destination,
                    label: 'Destination or area',
                    hint: 'Example: ABC Hospital, MG Road, Bengaluru',
                    helper:
                        'Optional when the exact location is not fixed yet. Add a client/site/area when known.',
                    helperBelowField: true,
                    icon: Icons.place_outlined,
                    textCapitalization: TextCapitalization.words,
                    validator: _destinationValidator,
                    textInputAction: TextInputAction.done,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  MovementDateTimeField(
                    label: 'Planned departure',
                    helper: 'Optional. When do you expect to leave the branch?',
                    value: _plannedStart,
                    onChanged: (value) => setState(() {
                      _plannedStart = value;
                      _error = _windowError();
                    }),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  MovementDateTimeField(
                    label: 'Expected return',
                    helper:
                        'Optional. Helps the approver understand the trip window.',
                    value: _plannedEnd,
                    onChanged: (value) => setState(() {
                      _plannedEnd = value;
                      _error = _windowError();
                    }),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: AppSpacing.md),
                    Container(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      decoration: BoxDecoration(
                        color: AppColors.error.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: AppColors.error.withValues(alpha: 0.24),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(
                            Icons.error_outline_rounded,
                            color: AppColors.error,
                            size: 18,
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(
                              _error!,
                              style: const TextStyle(
                                color: AppColors.errorInk,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.lg),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final cancel = AppButton(
                        label: 'Cancel',
                        variant: AppButtonVariant.tertiary,
                        fullWidth: true,
                        keepLabelOnMobile: true,
                        onPressed: _submitting
                            ? null
                            : () => Navigator.of(context).maybePop(),
                      );
                      final submit = AppButton(
                        label: 'Send for approval',
                        icon: Icons.send_rounded,
                        fullWidth: true,
                        loading: _submitting,
                        keepLabelOnMobile: true,
                        onPressed: _submitting ? null : _submit,
                      );
                      if (constraints.maxWidth < 380) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            submit,
                            const SizedBox(height: AppSpacing.sm),
                            cancel,
                          ],
                        );
                      }
                      return Row(
                        children: [
                          Expanded(child: cancel),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(child: submit),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
