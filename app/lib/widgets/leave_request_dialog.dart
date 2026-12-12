import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../models/leave_balance.dart';
import '../services/leave_api.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';
import 'app_text_field.dart';
import 'brand_date_range_picker.dart';
import 'leave_balance_chip.dart';

/// Compact centered dialog to apply for leave. Host it via
/// `showAppFormDialog(context, child: LeaveRequestDialog(balances: …))`. Pops with the
/// [LeaveSubmitResult] on success (`null` on cancel) so the caller can refresh.
///
/// [balances] is the type source (GET /balance is the only per-employee leave-type endpoint) —
/// the CALLER passes it ALREADY filtered to non-gender-restricted types (ML/PtL stay hidden until
/// a gender-capture field ships). Dates are FUTURE-facing (firstDate today, +365 cap). The live
/// count is an honest UPPER BOUND ("up to N days") — the server subtracts weekly-offs + holidays
/// on submit and returns the authoritative total.
class LeaveRequestDialog extends StatefulWidget {
  const LeaveRequestDialog({super.key, required this.balances});

  final List<LeaveBalance> balances;

  @override
  State<LeaveRequestDialog> createState() => _LeaveRequestDialogState();
}

class _LeaveRequestDialogState extends State<LeaveRequestDialog> {
  String? _typeId;
  DateTimeRange? _range;
  bool _isHalfDay = false;
  String _session = 'AM';
  final _reason = TextEditingController();
  bool _submitting = false;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  LeaveBalance? get _selected {
    if (_typeId == null) return null;
    for (final b in widget.balances) {
      if (b.leaveTypeId == _typeId) return b;
    }
    return null;
  }

  bool get _singleDate => _range != null && _range!.start == _range!.end;

  /// Calendar-span upper bound (actual working days ≤ this — so the number never jumps UP).
  double get _estimatedDays {
    if (_range == null) return 0;
    if (_isHalfDay) return 0.5;
    return _range!.end.difference(_range!.start).inDays + 1;
  }

  static String _fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _days(double n) {
    final s = n == n.roundToDouble()
        ? n.toStringAsFixed(0)
        : n.toStringAsFixed(1);
    return '$s ${n == 1 ? 'day' : 'days'}';
  }

  String _balanceLabel(LeaveBalance b) {
    // Special states (unpaid / earned / monthly-not-yet) delegate to the ONE rule set
    // (LeaveBalanceChip.labelFor) so wording can never drift between the chip and this
    // dropdown; only the plain balance stays verbose here ("12 days left" — the dropdown
    // has the width the compact chip doesn't).
    if (!b.isPaid) return 'unpaid · ${LeaveBalanceChip.labelFor(b)}';
    if ((b.isEarned || b.isMonthly) && b.available <= 0) {
      return LeaveBalanceChip.labelFor(b);
    }
    return '${_days(b.available)} left';
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final r = await showBrandDateRange(
      context,
      initial: _range,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (r != null) {
      setState(() {
        _range = r;
        _error = null;
        if (r.start != r.end) {
          _isHalfDay = false; // half-day needs a single date
        }
      });
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (_typeId == null) {
      setState(() => _error = 'Pick a leave type.');
      return;
    }
    if (_range == null) {
      setState(() => _error = 'Pick the leave dates.');
      return;
    }
    final from = _fmt(_range!.start);
    final to = _isHalfDay ? from : _fmt(_range!.end);

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final res = await context.read<LeaveApi>().submitRequest(
        leaveTypeId: _typeId!,
        fromDate: from,
        toDate: to,
        isHalfDay: _isHalfDay,
        halfDaySession: _isHalfDay ? _session : null,
        reason: _reason.text,
      );
      if (!mounted) return;
      Navigator.of(context).pop(res);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _friendlyError(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Could not submit. Please try again.';
      });
    }
  }

  String _friendlyError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    String? f(String k) => data is Map ? data[k]?.toString() : null;
    switch (code) {
      case 'insufficient_balance':
        return 'Not enough balance — you have ${f('available') ?? '0'}, this needs ${f('requested') ?? ''}.';
      case 'leave_overlap':
        return 'You already have a leave or request for those dates.';
      case 'leave_spans_fy_boundary':
        return 'Leave cannot cross the financial year. Please file two requests — one before, one after.';
      case 'min_service_not_met':
        return 'You need ${f('required_months') ?? 'more'} months of service for this leave type.';
      case 'no_working_days':
        return 'Those dates are all weekly-offs or holidays — pick a working day.';
      case 'gender_unknown':
      case 'gender_mismatch':
        return 'This leave type is not available for your profile.';
      default:
        return e.type == DioExceptionType.connectionError
            ? 'No connection — check your network and try again.'
            : 'Could not submit. Please try again.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final sel = _selected;
    final est = _estimatedDays;
    // Unpaid types never warn: there is no balance to exceed (the server skips the gate too).
    final over = sel != null && sel.isPaid && est > sel.available;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconSurface = clayEnabled
        ? Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.12),
            clay.porcelain,
          )
        : AppColors.primary.withValues(alpha: 0.12);
    final iconInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: iconSurface)
        : AppColors.primary;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: iconSurface,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  Icons.event_available_rounded,
                  color: iconInk,
                  size: 21,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Apply for leave',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded),
                color: colors.textSecondary,
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (widget.balances.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
              child: Text(
                'No leave types are available for you yet. Contact your admin.',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            )
          else ...[
            AppSearchableSelect<String>(
              value: _typeId ?? '',
              label: 'Leave type',
              icon: Icons.event_note_rounded,
              items: widget.balances
                  .map(
                    (b) => AppSearchableItem(
                      b.leaveTypeId,
                      '${b.name} · ${_balanceLabel(b)}',
                    ),
                  )
                  .toList(),
              onChanged: (v) => setState(() {
                _typeId = v;
                _error = null;
              }),
            ),
            const SizedBox(height: AppSpacing.md),
            _dateField(),
            if (_singleDate) ...[
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Switch(
                    value: _isHalfDay,
                    activeTrackColor: AppColors.primary,
                    onChanged: (v) => setState(() => _isHalfDay = v),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'Half day',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (_isHalfDay) ...[
                    _sessionChip('AM'),
                    const SizedBox(width: 6),
                    _sessionChip('PM'),
                  ],
                ],
              ),
            ],
            if (_range != null) ...[
              const SizedBox(height: AppSpacing.sm),
              Row(
                children: [
                  Icon(
                    Icons.calendar_today_rounded,
                    size: 14,
                    color: over ? AppColors.warning : colors.hintText,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _isHalfDay
                          ? 'Half day (0.5 day)'
                          : 'Up to ${_days(est)} — weekly-offs & holidays are excluded on submit',
                      style: TextStyle(
                        color: over ? AppColors.warning : colors.hintText,
                        fontSize: 11.5,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              if (over)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 20),
                  child: Text(
                    'More than your ${_days(sel.available)} balance — the final count is checked on submit.',
                    style: const TextStyle(
                      color: AppColors.warning,
                      fontSize: 11,
                      height: 1.3,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _reason,
              label: 'Reason (optional)',
              hint: 'e.g. Family function',
              icon: Icons.notes_rounded,
              maxLines: 2,
              textCapitalization: TextCapitalization.sentences,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.sm),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.error.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(
                  color: AppColors.error.withValues(alpha: 0.2),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: AppColors.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _error!,
                      style: const TextStyle(
                        color: AppColors.error,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Submit',
                  icon: Icons.send_rounded,
                  loading: _submitting,
                  keepLabelOnMobile: true,
                  onPressed: (_submitting || widget.balances.isEmpty)
                      ? null
                      : _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sessionChip(String s) {
    final colors = context.colors;
    final on = _session == s;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final selectedSurface = clayEnabled
        ? Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.14),
            clay.porcelain,
          )
        : AppColors.primary.withValues(alpha: 0.14);
    final selectedInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: selectedSurface)
        : AppColors.primary;
    return InkWell(
      onTap: () => setState(() => _session = s),
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: on ? selectedSurface : colors.fieldFill,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: on ? AppColors.primary : colors.softBorder),
        ),
        child: Text(
          s,
          style: TextStyle(
            color: on ? selectedInk : colors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w800,
          ),
        ),
      ),
    );
  }

  Widget _dateField() {
    final colors = context.colors;
    final has = _range != null;
    final dateInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: colors.fieldFill,
          )
        : AppColors.primary;
    final label = has
        ? (_singleDate
              ? _fmt(_range!.start)
              : '${_fmt(_range!.start)}  →  ${_fmt(_range!.end)}')
        : 'Tap to pick dates';
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: _submitting ? null : _pickRange,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: colors.fieldFill,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: colors.softBorder),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Dates',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 3),
              Row(
                children: [
                  Icon(
                    Icons.date_range_rounded,
                    size: 16,
                    color: has ? dateInk : colors.fieldIconIdle,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: has ? colors.textPrimary : colors.hintText,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w600,
                      ),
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
