import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/inr_format.dart';
import '../core/save_bytes.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/calling_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'attendance_ui.dart';
import 'brand_date_range_picker.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';

// ============================================================================
// Calling report (23-Dec-2026, owner request) — owner / admin, a tab of Team performance.
//
// For the chosen days: how many customers bought and how many of them got a thank-you call;
// how many had a birthday / anniversary and how many were wished; how many have a kitty
// instalment pending this month and how many were rung — each with the people who did it.
// "Called" and "spoke" come from the callers' own phone call logs. Downloads as a CSV, one line
// per call.
// ============================================================================

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime _parseDay(String s) => DateTime(
  int.parse(s.substring(0, 4)),
  int.parse(s.substring(5, 7)),
  int.parse(s.substring(8, 10)),
);

/// What "listed" means for each kind — the head line of its card.
@visibleForTesting
String callingReportHeadline(CallingReportKind k) => switch (k.kind) {
  'thank_you' =>
    '${k.listed} customer${k.listed == 1 ? '' : 's'} bought · ${k.called} called · ${k.spoke} spoke',
  'birthday' =>
    '${k.listed} birthday${k.listed == 1 ? '' : 's'} · ${k.called} called · ${k.spoke} wished',
  'anniversary' =>
    '${k.listed} anniversar${k.listed == 1 ? 'y' : 'ies'} · ${k.called} called · ${k.spoke} wished',
  _ =>
    '${k.listed} with an instalment pending · ${k.called} called · ${k.spoke} spoke',
};

class CallingReportView extends StatefulWidget {
  const CallingReportView({super.key, this.api});

  /// Test seam: an injected [CallingApi] (else resolved from the provider tree).
  final CallingApi? api;

  @override
  State<CallingReportView> createState() => _CallingReportViewState();
}

class _CallingReportViewState extends State<CallingReportView> {
  CallingApi get _api => widget.api ?? context.read<CallingApi>();

  CallingReport? _data;
  String? _from;
  String? _to;
  bool _loading = true;
  bool _exporting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool keepPainted = false}) async {
    if (!keepPainted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final d = await _api.report(from: _from, to: _to);
      if (!mounted) return;
      setState(() {
        _data = d;
        _from = d.from;
        _to = d.to;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the calling report. Please try again.';
      });
    }
  }

  Future<void> _pickDates() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final range = await showBrandDateRange(
      context,
      title: 'Calling report — days',
      initial: _from != null && _to != null
          ? DateTimeRange(start: _parseDay(_from!), end: _parseDay(_to!))
          : null,
      firstDate: DateTime(today.year - 2),
      lastDate: today,
    );
    if (range == null || !mounted) return;
    setState(() {
      _from = _ymd(range.start);
      _to = _ymd(range.end);
    });
    _load(keepPainted: true);
  }

  Future<void> _export() async {
    final d = _data;
    if (d == null || _exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await _api.reportCsv(from: d.from, to: d.to);
      await saveBytes(
        name: 'calling-report-${d.from}-to-${d.to}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Calling report downloaded.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download the calling report.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading && _data == null) return const BrandLoadingView();
    if (_error != null && _data == null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the calling report',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    final colors = context.colors;
    final nothing = d.kinds.every((k) => k.listed == 0);
    return RefreshIndicator(
      onRefresh: () => _load(keepPainted: true),
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              AppButton(
                key: const ValueKey('calling-report-dates'),
                label: d.from == d.to
                    ? formatDate(d.from)
                    : '${formatDate(d.from)} – ${formatDate(d.to)}',
                icon: Icons.date_range_outlined,
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                onPressed: _pickDates,
              ),
              AppButton(
                key: const ValueKey('calling-report-export'),
                label: _exporting ? 'Preparing...' : 'Download CSV',
                icon: Icons.download_rounded,
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                loading: _exporting,
                onPressed: _exporting || nothing ? null : _export,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (nothing)
            const EmptyState(
              key: ValueKey('calling-report-empty'),
              icon: Icons.phone_in_talk_outlined,
              title: 'No calling on these days',
              message:
                  'Thank-you, birthday and kitty calls are listed here once the showroom '
                  'billing is connected.',
              embedded: true,
            )
          else
            for (final k in d.kinds) ...[
              _kind(k),
              const SizedBox(height: AppSpacing.md),
            ],
          Text(
            'Thank-you and birthday calls are counted on the day they were due. Kitty is the whole '
            'month of the last day shown. “Called” and “spoke” come from the callers\' phone call logs.',
            style: TextStyle(color: colors.textTertiary, fontSize: 12),
          ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
    );
  }

  Widget _kind(CallingReportKind k) {
    final colors = context.colors;
    final small = TextStyle(color: colors.textTertiary, fontSize: 12);
    final left = k.pending;
    return AttendanceCard(
      key: ValueKey('calling-report-${k.kind}'),
      title: kCallingKindLabels[k.kind] ?? k.kind,
      trailing: left == 0
          ? (k.listed == 0
                ? null
                : const AppChip(
                    label: 'All called',
                    variant: AppChipVariant.success,
                    dense: true,
                  ))
          : AppChip(
              label: '$left not called',
              variant: AppChipVariant.warning,
              dense: true,
            ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              callingReportHeadline(k),
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (k.amount > 0 || k.talkSeconds > 0 || k.unassigned > 0) ...[
              const SizedBox(height: 2),
              Text(
                [
                  if (k.kind == 'thank_you' && k.amount > 0)
                    'purchases ₹${inr(k.amount)}',
                  if (k.kind == 'kitty' && k.amount > 0)
                    'pending ₹${inr(k.amount)}',
                  if (k.talkSeconds > 0)
                    'talk ${formatDurationHms(k.talkSeconds)}',
                  if (k.unassigned > 0) '${k.unassigned} not given to anybody',
                ].join(' · '),
                style: small,
              ),
            ],
            for (final p in k.people) ...[
              const SizedBox(height: AppSpacing.sm),
              Divider(height: 1, thickness: 1, color: colors.softBorder),
              const SizedBox(height: AppSpacing.sm),
              Text(
                p.name,
                key: ValueKey('calling-report-${k.kind}-${p.userId}'),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                'given ${p.listed} · called ${p.called} · spoke ${p.spoke} · '
                'left ${p.pending}'
                '${p.talkSeconds > 0 ? ' · talk ${formatDurationHms(p.talkSeconds)}' : ''}',
                style: small,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
