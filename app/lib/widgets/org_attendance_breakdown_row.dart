import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../models/hr_overview.dart';
import 'attendance_ui.dart';

/// Reusable two-column Organisation overview breakdown below Today logins.
///
/// Desktop renders two equal-height, internally scrolling panels: shift-wise
/// and branch-wise. Compact widths hide this secondary breakdown so the
/// employee login list remains the primary mobile surface.
class OrgAttendanceBreakdownRow extends StatefulWidget {
  const OrgAttendanceBreakdownRow({
    super.key,
    required this.shifts,
    required this.branches,
  });

  final List<ShiftToday> shifts;
  final List<BranchToday> branches;

  @override
  State<OrgAttendanceBreakdownRow> createState() =>
      _OrgAttendanceBreakdownRowState();
}

class _OrgAttendanceBreakdownRowState extends State<OrgAttendanceBreakdownRow> {
  static const double _titleReserve = 50;
  static const double _gridHeaderHeight = 42;
  static const double _gridRowHeight = 48;

  final ScrollController _shiftScroll = ScrollController();
  final ScrollController _branchScroll = ScrollController();

  @override
  void dispose() {
    _shiftScroll.dispose();
    _branchScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shiftItems = widget.shifts
        .map(
          (shift) => _BreakdownItem(
            name: shift.name.trim().isEmpty ? 'No shift' : shift.name,
            total: shift.headcount,
            punchIn: shift.present,
            notYetIn: shift.liveNotYet,
            late: shift.late,
          ),
        )
        .toList();
    final branchItems = widget.branches
        .map(
          (branch) => _BreakdownItem(
            name: branch.name.trim().isEmpty ? 'No branch' : branch.name,
            total: branch.headcount,
            punchIn: branch.present,
            notYetIn: branch.liveNotYet,
            late: branch.late,
          ),
        )
        .toList();

    return LayoutBuilder(
      builder: (context, constraints) {
        if (context.isCompact) return const SizedBox.shrink();
        final height = _desktopPanelHeight();
        final shiftPanel = _panel(
          title: 'Shift wise',
          icon: Icons.schedule_rounded,
          nameHeader: 'Shift name',
          items: shiftItems,
          emptyLabel: 'No shift data',
          controller: _shiftScroll,
          height: height,
        );
        final branchPanel = _panel(
          title: 'Branch wise',
          icon: Icons.account_tree_outlined,
          nameHeader: 'Branch name',
          items: branchItems,
          emptyLabel: 'No branch data',
          controller: _branchScroll,
          height: height,
        );

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: shiftPanel),
            const SizedBox(width: AppSpacing.md),
            Expanded(child: branchPanel),
          ],
        );
      },
    );
  }

  double _desktopPanelHeight() {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final tableHeight = (screenHeight - 180).clamp(600.0, 700.0);
    return (tableHeight / 2).toDouble();
  }

  Widget _panel({
    required String title,
    required IconData icon,
    required String nameHeader,
    required List<_BreakdownItem> items,
    required String emptyLabel,
    required ScrollController controller,
    required double height,
  }) {
    final bodyHeight = math.max(200.0, height - _titleReserve);
    return SizedBox(
      height: height,
      child: AttendanceCard(
        title: title,
        trailing: Icon(icon, size: 18, color: context.colors.textTertiary),
        child: SizedBox(
          height: bodyHeight,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _gridHeader(nameHeader),
              Expanded(
                child: items.isEmpty
                    ? _empty(emptyLabel)
                    : Scrollbar(
                        controller: controller,
                        thumbVisibility: items.length > 4,
                        child: ListView.builder(
                          controller: controller,
                          primary: false,
                          padding: EdgeInsets.zero,
                          itemCount: items.length,
                          itemBuilder: (context, index) =>
                              _gridRow(items[index], index),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _gridHeader(String nameHeader) {
    final colors = context.colors;
    return Container(
      height: _gridHeaderHeight,
      decoration: BoxDecoration(
        color: colors.surfaceMuted.withValues(
          alpha: colors.isDark ? 0.34 : 0.50,
        ),
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: Row(
        children: [
          _cell(_heading(nameHeader), flex: 5, first: true),
          _cell(_heading('Total emp'), flex: 2, align: Alignment.center),
          _cell(_heading('Punch in'), flex: 2, align: Alignment.center),
          _cell(_heading('Not yet in'), flex: 2, align: Alignment.center),
          _cell(_heading('Late'), flex: 2, align: Alignment.center, last: true),
        ],
      ),
    );
  }

  Widget _gridRow(_BreakdownItem item, int index) {
    final colors = context.colors;
    final fill = index.isOdd
        ? colors.surfaceElevated.withValues(alpha: colors.isDark ? 0.34 : 0.54)
        : colors.surface;
    final rowSurface = context.isHrmsClay
        ? Color.alphaBlend(fill, context.hrmsClay.porcelain)
        : fill;
    return Container(
      height: _gridRowHeight,
      decoration: BoxDecoration(
        color: fill,
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: Row(
        children: [
          _cell(_value(item.name, strong: true), flex: 5, first: true),
          _cell(
            _count(item.total, AppColors.primary, background: rowSurface),
            flex: 2,
            align: Alignment.center,
          ),
          _cell(
            _count(item.punchIn, AppColors.success, background: rowSurface),
            flex: 2,
            align: Alignment.center,
          ),
          _cell(
            _count(item.notYetIn, AppColors.warning, background: rowSurface),
            flex: 2,
            align: Alignment.center,
          ),
          _cell(
            _count(
              item.late,
              item.late > 0 ? AppColors.warning : colors.textTertiary,
              background: rowSurface,
            ),
            flex: 2,
            align: Alignment.center,
            last: true,
          ),
        ],
      ),
    );
  }

  Widget _cell(
    Widget child, {
    required int flex,
    Alignment align = Alignment.centerLeft,
    bool first = false,
    bool last = false,
  }) {
    return Expanded(
      flex: flex,
      child: Padding(
        padding: EdgeInsets.only(
          left: first ? AppSpacing.md : AppSpacing.sm,
          right: last ? AppSpacing.md : AppSpacing.sm,
        ),
        child: Align(alignment: align, child: child),
      ),
    );
  }

  Widget _heading(String label) {
    final colors = context.colors;
    return Text(
      label.toUpperCase(),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.textTertiary,
        fontSize: 10.5,
        fontWeight: FontWeight.w800,
        letterSpacing: 0,
      ),
    );
  }

  Widget _value(String value, {bool strong = false}) {
    final colors = context.colors;
    final label = value.trim().isEmpty ? '-' : value;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: label == '-' ? colors.textTertiary : colors.textPrimary,
        fontSize: 12.5,
        fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
        letterSpacing: 0,
      ),
    );
    if (label.length < 20) return text;
    return Tooltip(message: label, child: text);
  }

  Widget _count(int value, Color accent, {required Color background}) {
    final colors = context.colors;
    final countSurface = Color.alphaBlend(
      accent.withValues(alpha: colors.isDark ? 0.18 : 0.10),
      background,
    );
    final countInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(accent, background: countSurface)
        : colors.isDark
        ? Color.lerp(accent, Colors.white, 0.55)!
        : accent;
    return Container(
      constraints: const BoxConstraints(minWidth: 34),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: colors.isDark ? 0.18 : 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: accent.withValues(alpha: colors.isDark ? 0.34 : 0.22),
        ),
      ),
      child: Text(
        '$value',
        textAlign: TextAlign.center,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: countInk,
          fontSize: 12,
          fontWeight: FontWeight.w800,
          letterSpacing: 0,
        ),
      ),
    );
  }

  Widget _empty(String label) {
    final colors = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.insights_rounded, size: 18, color: colors.textTertiary),
            const SizedBox(width: AppSpacing.sm),
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BreakdownItem {
  const _BreakdownItem({
    required this.name,
    required this.total,
    required this.punchIn,
    required this.notYetIn,
    required this.late,
  });

  final String name;
  final int total;
  final int punchIn;
  final int notYetIn;
  final int late;
}
