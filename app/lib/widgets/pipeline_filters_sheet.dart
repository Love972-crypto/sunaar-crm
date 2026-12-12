import 'package:flutter/material.dart';
import 'package:popover/popover.dart';

import '../core/date_format.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../models/pipeline_filters.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';
import 'brand_date_range_picker.dart';

/// Open the pipeline filters from [anchorContext]: an anchored POPOVER under the
/// Filters button on wide chrome (>900px), or a bottom sheet throughout the
/// compact bottom-nav range. Calls
/// [onApply] with the chosen filters. (Day-19 T3 — replaces the desktop-awkward
/// bottom sheet that opened detached at screen-bottom.)
Future<void> showPipelineFilters(
  BuildContext anchorContext, {
  required PipelineFilters initial,
  required ValueChanged<PipelineFilters> onApply,
}) async {
  final wide = !anchorContext.isCompact;
  if (wide) {
    await showPopover(
      context: anchorContext,
      direction: PopoverDirection.bottom,
      width: 340,
      backgroundColor: anchorContext.colors.surface,
      barrierColor: const Color(0x0D000000),
      radius: AppRadius.lg,
      arrowHeight: 10,
      arrowWidth: 20,
      shadow: AppShadow.lg,
      bodyBuilder: (ctx) =>
          PipelineFiltersPanel(initial: initial, onApply: onApply),
    );
  } else {
    await showModalBottomSheet<void>(
      context: anchorContext,
      isScrollControlled: true,
      backgroundColor: anchorContext.colors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => SingleChildScrollView(
        child: PipelineFiltersPanel(
          initial: initial,
          onApply: onApply,
          showHandle: true,
        ),
      ),
    );
  }
}

/// The filters form — shared by the desktop popover and the mobile bottom sheet.
class PipelineFiltersPanel extends StatefulWidget {
  const PipelineFiltersPanel({
    super.key,
    required this.initial,
    required this.onApply,
    this.showHandle = false,
  });

  final PipelineFilters initial;
  final ValueChanged<PipelineFilters> onApply;
  final bool showHandle;

  @override
  State<PipelineFiltersPanel> createState() => _PipelineFiltersPanelState();
}

class _PipelineFiltersPanelState extends State<PipelineFiltersPanel> {
  static const _sources = [
    'manual',
    'website',
    'whatsapp',
    'referral',
    'facebook',
    'google',
    'walk_in',
  ];

  late bool _me;
  late DateRangeMode _mode;
  DateTime? _from;
  DateTime? _to;
  String? _source;

  @override
  void initState() {
    super.initState();
    _me = widget.initial.assignedToMe;
    _mode = widget.initial.dateMode;
    _from = widget.initial.customFrom;
    _to = widget.initial.customTo;
    _source = widget.initial.source;
  }

  void _apply() {
    widget.onApply(
      PipelineFilters(
        assignedToMe: _me,
        dateMode: _mode,
        customFrom: _from,
        customTo: _to,
        source: _source,
      ),
    );
    Navigator.of(context).maybePop();
  }

  Future<void> _pickCustom() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    // Our own COMPACT, CENTERED, brand-themed range picker (not Material's
    // full-screen one). Reusable component — see brand_date_range_picker.dart.
    final picked = await showBrandDateRange(
      context,
      firstDate: DateTime(now.year - 5),
      lastDate: today,
      initial: (_from != null && _to != null)
          ? DateTimeRange(start: _from!, end: _to!)
          : null,
    );
    if (picked != null) {
      setState(() {
        _mode = DateRangeMode.custom;
        _from = picked.start;
        _to = picked.end;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        MediaQuery.viewInsetsOf(context).bottom + AppSpacing.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showHandle)
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: AppSpacing.md),
                decoration: BoxDecoration(
                  color: colors.border,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          Text(
            'Filters',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _label('ASSIGNED TO'),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              _seg('Anyone', !_me, () => setState(() => _me = false)),
              const SizedBox(width: AppSpacing.sm),
              _seg('Me', _me, () => setState(() => _me = true)),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _label('DATE ADDED'),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              _dateChip('Any time', DateRangeMode.any),
              _dateChip('Last 7 days', DateRangeMode.last7),
              _dateChip('Last 30 days', DateRangeMode.last30),
              _dateChip('Last 90 days', DateRangeMode.last90),
              _customChip(),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _label('SOURCE'),
          const SizedBox(height: AppSpacing.sm),
          AppSearchableSelect<String>(
            value: _source ?? '',
            label: 'Source',
            icon: Icons.input_outlined,
            items: [
              const AppSearchableItem('', 'Any source'),
              for (final s in _sources)
                AppSearchableItem(s, _cap(s.replaceAll('_', ' '))),
            ],
            onChanged: (v) =>
                setState(() => _source = (v == null || v.isEmpty) ? null : v),
            // In-field × resets to "Any source" — shown only when a source is set.
            onClear: (_source != null && _source!.isNotEmpty)
                ? () => setState(() => _source = null)
                : null,
          ),
          const SizedBox(height: AppSpacing.xl),
          AppButton(
            label: 'Apply filters',
            icon: Icons.check_rounded,
            fullWidth: true,
            onPressed: _apply,
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Text(
    t,
    style: TextStyle(
      color: context.colors.hintText,
      fontWeight: FontWeight.w700,
      fontSize: 11,
      letterSpacing: 0.6,
    ),
  );

  Widget _seg(String label, bool selected, VoidCallback onTap) {
    final colors = context.colors;
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: AnimatedContainer(
          duration: AppDuration.hover,
          curve: AppCurve.standard,
          padding: const EdgeInsets.symmetric(vertical: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected
                ? AppColors.primary.withValues(alpha: 0.12)
                : colors.surfaceMuted,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: selected ? AppColors.primary : colors.border,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: selected ? AppColors.primary : colors.textSecondary,
              fontWeight: FontWeight.w600,
              fontSize: 13.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _dateChip(String label, DateRangeMode mode) {
    final selected = _mode == mode;
    return _Pill(
      label: label,
      selected: selected,
      onTap: () => setState(() {
        _mode = mode;
        _from = null;
        _to = null;
      }),
    );
  }

  Widget _customChip() {
    final selected = _mode == DateRangeMode.custom;
    final hasRange = _from != null && _to != null;
    final label = (selected && hasRange)
        ? '${formatDate(_from)} - ${formatDate(_to)}'
        : 'Custom…';
    return _Pill(
      label: label,
      selected: selected,
      icon: Icons.calendar_today_rounded,
      onTap: _pickCustom,
    );
  }

  static String _cap(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}

/// A selectable pill used by the date filter (matches the brand chip styling).
class _Pill extends StatelessWidget {
  const _Pill({
    required this.label,
    required this.selected,
    required this.onTap,
    this.icon,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final color = selected ? AppColors.primary : colors.textSecondary;
    return Material(
      color: selected
          ? AppColors.primary.withValues(alpha: 0.12)
          : colors.surfaceMuted,
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(
              color: selected
                  ? AppColors.primary.withValues(alpha: 0.45)
                  : colors.border,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 5),
              ],
              Text(
                label,
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
