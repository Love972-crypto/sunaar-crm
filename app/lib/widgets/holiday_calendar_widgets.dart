import 'package:flutter/material.dart';

import '../core/attendance_status.dart';
import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../models/branch.dart';
import '../services/holiday_api.dart';
import 'app_button.dart';
import 'app_navigation_visual.dart';
import 'app_chip.dart';
import 'app_searchable_select.dart';
import 'attendance_ui.dart';
import 'empty_state.dart';
import 'page_header.dart';
import 'stat_grid.dart';

typedef HolidayBranchLabelResolver = String Function(String? branchId);
typedef HolidayCallback = void Function(Holiday holiday);

enum HolidayScopeTab { company, branch }

const _holidayMonths = [
  'January',
  'February',
  'March',
  'April',
  'May',
  'June',
  'July',
  'August',
  'September',
  'October',
  'November',
  'December',
];

const _holidayMonthShort = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

const _holidayWeekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

DateTime? _parseHolidayYmd(String ymd) {
  final p = ymd.split('-');
  if (p.length != 3) return null;
  final y = int.tryParse(p[0]);
  final m = int.tryParse(p[1]);
  final d = int.tryParse(p[2]);
  if (y == null || m == null || d == null) return null;
  return DateTime(y, m, d);
}

String _formatHolidayDate(String ymd) {
  final p = ymd.split('-');
  if (p.length != 3) return ymd;
  final m = int.tryParse(p[1]) ?? 0;
  final mon = (m >= 1 && m <= 12) ? _holidayMonthShort[m - 1] : '';
  return '${int.tryParse(p[2]) ?? p[2]} $mon ${p[0]}';
}

String _holidayTypeLabel(String type) => switch (type) {
  'restricted' => 'Restricted',
  'optional' => 'Optional',
  _ => 'Gazetted',
};

class HolidayPageHeader extends StatelessWidget {
  const HolidayPageHeader({
    super.key,
    required this.yearControl,
    required this.compactYearControl,
    required this.showAddAction,
    required this.onAdd,
  });

  final Widget yearControl;
  final Widget compactYearControl;
  final bool showAddAction;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final title = AppPageVisualTitle(
      child: Text(
        'Holiday calendar',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final addButton = showAddAction
        ? AppButton(
            label: 'Add holiday',
            icon: Icons.add_rounded,
            forceIconOnly: context.isCompact,
            onPressed: onAdd,
          )
        : null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactHeader = context.isCompact || constraints.maxWidth < 620;
        final useCompactYear = context.isCompact || constraints.maxWidth < 980;
        final actions = <Widget>[
          if (useCompactYear)
            compactYearControl
          else
            SizedBox(width: 168, child: yearControl),
          ?addButton,
        ];

        if (compactHeader) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: title),
              const SizedBox(width: AppSpacing.sm),
              Wrap(
                alignment: WrapAlignment.end,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: actions,
              ),
            ],
          );
        }

        return PageHeaderRow(
          title: title,
          showPageVisual: false,
          actionsMaxWidthFactor: 0.48,
          actions: actions,
        );
      },
    );
  }
}

class HolidayAddFab extends StatelessWidget {
  const HolidayAddFab({
    super.key,
    required this.onPressed,
    this.heroTag = 'holiday-add-fab',
  });

  final VoidCallback onPressed;
  final String heroTag;

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton(
      heroTag: heroTag,
      tooltip: 'Add holiday',
      backgroundColor: AppColors.primary,
      foregroundColor: AppColors.onPrimary,
      onPressed: onPressed,
      child: const Icon(Icons.add_rounded),
    );
  }
}

class HolidayPageScaffold extends StatelessWidget {
  const HolidayPageScaffold({
    super.key,
    required this.children,
    this.onRefresh,
  });

  final List<Widget> children;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    final list = LayoutBuilder(
      builder: (context, constraints) {
        final horizontalPadding = constraints.maxWidth < 600
            ? AppSpacing.md
            : AppSpacing.xl;
        return ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.fromLTRB(
            horizontalPadding,
            AppSpacing.lg,
            horizontalPadding,
            AppSpacing.xxl,
          ),
          children: [
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: kAttendanceMaxWidth,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ],
        );
      },
    );
    if (onRefresh == null) return list;
    return RefreshIndicator(onRefresh: onRefresh!, child: list);
  }
}

class HolidayBranchPicker extends StatelessWidget {
  const HolidayBranchPicker({
    super.key,
    required this.branches,
    required this.selectedBranchId,
    required this.allBranchesValue,
    required this.onChanged,
  });

  final List<Branch> branches;
  final String? selectedBranchId;
  final String allBranchesValue;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    return AppSearchableSelect<String?>(
      key: const ValueKey('holiday-branch-picker'),
      value: selectedBranchId,
      label: 'Branch',
      showLabel: false,
      minTriggerHeight: 46,
      compactIconBoxed: false,
      icon: Icons.apartment_outlined,
      searchHint: 'Search branch...',
      items: [
        if (selectedBranchId == null)
          AppSearchableItem<String?>(
            null,
            branches.isEmpty ? 'No active branches' : 'Select a branch',
            icon: Icons.apartment_outlined,
          ),
        if (branches.isNotEmpty)
          AppSearchableItem<String?>(
            allBranchesValue,
            'All branches',
            icon: Icons.domain_outlined,
          ),
        for (final b in branches)
          AppSearchableItem<String?>(
            b.id,
            b.name,
            icon: Icons.apartment_outlined,
            key: ValueKey('holiday-branch-option-${b.id}'),
          ),
      ],
      onChanged: onChanged,
    );
  }
}

class HolidayStatsStrip extends StatelessWidget {
  const HolidayStatsStrip({
    super.key,
    required this.total,
    required this.paid,
    required this.companyWide,
  });

  final int total;
  final int paid;
  final int companyWide;

  @override
  Widget build(BuildContext context) {
    return StatGrid(
      spacing: AppSpacing.sm,
      mobileCols: 3,
      tabletCols: 3,
      desktopCols: 3,
      children: [
        AttendanceStatCard(
          key: const ValueKey('holiday-stat-total'),
          label: 'Total',
          value: '$total',
          color: AppColors.primary,
          icon: Icons.event_available_outlined,
        ),
        AttendanceStatCard(
          key: const ValueKey('holiday-stat-paid'),
          label: 'Paid',
          value: '$paid',
          color: AppColors.success,
          icon: Icons.payments_outlined,
        ),
        AttendanceStatCard(
          key: const ValueKey('holiday-stat-company-wide'),
          label: 'Company-wide',
          value: '$companyWide',
          color: AppColors.secondary,
          icon: Icons.domain_outlined,
        ),
      ],
    );
  }
}

class HolidayScopeTabs extends StatelessWidget {
  const HolidayScopeTabs({
    super.key,
    required this.value,
    required this.companyCount,
    required this.branchCount,
    required this.onChanged,
  });

  final HolidayScopeTab value;
  final int companyCount;
  final int branchCount;
  final ValueChanged<HolidayScopeTab> onChanged;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: context.colors.border)),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            _tab(
              context,
              tab: HolidayScopeTab.company,
              label: 'Company',
              count: companyCount,
            ),
            _tab(
              context,
              tab: HolidayScopeTab.branch,
              label: 'Branch',
              count: branchCount,
            ),
          ],
        ),
      ),
    );
  }

  Widget _tab(
    BuildContext context, {
    required HolidayScopeTab tab,
    required String label,
    required int count,
  }) {
    final selected = value == tab;
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final selectedInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.bodyMiddle)
        : AppColors.primary;
    final countFill = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.10);
    final countInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: countFill)
        : selectedInk;
    final foreground = selected ? selectedInk : colors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      child: InkWell(
        key: ValueKey('holiday-scope-${tab.name}'),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        onTap: selected ? null : () => onChanged(tab),
        child: Container(
          height: 44,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: BoxDecoration(
            border: Border(
              bottom: BorderSide(
                color: selected ? selectedInk : Colors.transparent,
                width: 2.5,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                style: TextStyle(
                  color: foreground,
                  fontSize: 14,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  letterSpacing: 0,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Container(
                constraints: const BoxConstraints(minWidth: 22),
                height: 22,
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 7),
                decoration: BoxDecoration(
                  color: selected ? countFill : colors.surfaceMuted,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: selected
                        ? (clayEnabled
                              ? clay.semanticBorder(AppColors.primary)
                              : AppColors.primary.withValues(alpha: 0.24))
                        : colors.softBorder,
                  ),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    color: selected ? countInk : foreground,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class HolidayScopeSwipeBody extends StatefulWidget {
  const HolidayScopeSwipeBody({
    super.key,
    required this.value,
    required this.slideDirection,
    required this.onSwipeDirection,
    required this.child,
  });

  final HolidayScopeTab value;
  final int slideDirection;
  final ValueChanged<int> onSwipeDirection;
  final Widget child;

  @override
  State<HolidayScopeSwipeBody> createState() => _HolidayScopeSwipeBodyState();
}

class _HolidayScopeSwipeBodyState extends State<HolidayScopeSwipeBody> {
  static const double _minSwipeVelocity = 250;
  static const double _minSwipeDistance = 72;

  double _dragDistance = 0;
  bool _swipeHandled = false;

  void _resetDrag() {
    _dragDistance = 0;
    _swipeHandled = false;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    if (_swipeHandled) return;
    _dragDistance += details.primaryDelta ?? 0;
    if (_dragDistance.abs() < _minSwipeDistance) return;
    _swipeHandled = true;
    widget.onSwipeDirection(_dragDistance < 0 ? 1 : -1);
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_swipeHandled) {
      _resetDrag();
      return;
    }
    final velocity = details.primaryVelocity ?? 0;
    if (velocity.abs() >= _minSwipeVelocity) {
      widget.onSwipeDirection(velocity < 0 ? 1 : -1);
    }
    _resetDrag();
  }

  void _handleDragCancel() {
    _resetDrag();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const ValueKey('holiday-scope-swipe-area'),
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _handleDragUpdate,
      onHorizontalDragEnd: _handleDragEnd,
      onHorizontalDragCancel: _handleDragCancel,
      child: AnimatedSwitcher(
        duration: AppDuration.menuOpen,
        reverseDuration: AppDuration.press,
        switchInCurve: AppCurve.standard,
        switchOutCurve: AppCurve.exit,
        transitionBuilder: (child, animation) {
          final offset = Tween<Offset>(
            begin: Offset(widget.slideDirection.sign * 0.04, 0),
            end: Offset.zero,
          ).animate(animation);
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(position: offset, child: child),
          );
        },
        child: KeyedSubtree(
          key: ValueKey('holiday-scope-content-${widget.value.name}'),
          child: widget.child,
        ),
      ),
    );
  }
}

class HolidayControlPanel extends StatelessWidget {
  const HolidayControlPanel({
    super.key,
    required this.branchControl,
    required this.year,
    required this.isCurrentYear,
    required this.total,
    required this.paid,
    required this.companyWide,
    required this.onPreviousYear,
    required this.onNextYear,
  });

  final Widget branchControl;
  final int year;
  final bool isCurrentYear;
  final int total;
  final int paid;
  final int companyWide;
  final VoidCallback? onPreviousYear;
  final VoidCallback? onNextYear;

  @override
  Widget build(BuildContext context) {
    final yearControl = HolidayYearNavigator(
      year: year,
      isCurrentYear: isCurrentYear,
      onPrevious: onPreviousYear,
      onNext: onNextYear,
    );
    final stats = HolidayStatsStrip(
      total: total,
      paid: paid,
      companyWide: companyWide,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 760;
        if (context.isCompact || narrow) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              stats,
              const SizedBox(height: AppSpacing.sm),
              branchControl,
              const SizedBox(height: AppSpacing.sm),
              yearControl,
            ],
          );
        }

        final branchWidth = (constraints.maxWidth * 0.46)
            .clamp(480.0, 540.0)
            .toDouble();
        const yearWidth = 168.0;
        const controlGap = AppSpacing.md;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(width: constraints.maxWidth, child: stats),
            const SizedBox(height: AppSpacing.sm),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: branchWidth, child: branchControl),
                const SizedBox(width: controlGap),
                SizedBox(width: yearWidth, child: yearControl),
              ],
            ),
          ],
        );
      },
    );
  }
}

class HolidayYearNavigator extends StatelessWidget {
  const HolidayYearNavigator({
    super.key,
    required this.year,
    required this.isCurrentYear,
    required this.onPrevious,
    required this.onNext,
  });

  final int year;
  final bool isCurrentYear;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('holiday-year-navigator'),
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              compact: true,
              radius: AppRadius.md,
            )
          : BoxDecoration(
              color: context.colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.colors.softBorder),
            ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          HolidayYearNavButton(
            tooltip: 'Previous year',
            icon: Icons.chevron_left_rounded,
            onPressed: onPrevious,
          ),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.calendar_month_outlined,
                  size: 16,
                  color: context.colors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Text(
                  '$year',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0,
                  ),
                ),
              ],
            ),
          ),
          HolidayYearNavButton(
            tooltip: 'Next year',
            icon: Icons.chevron_right_rounded,
            onPressed: onNext,
          ),
        ],
      ),
    );
  }
}

class HolidayYearIconButton extends StatelessWidget {
  const HolidayYearIconButton({
    super.key,
    required this.year,
    required this.isCurrentYear,
    required this.onPrevious,
    required this.onNext,
  });

  final int year;
  final bool isCurrentYear;
  final VoidCallback? onPrevious;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    return AppButton(
      label: 'Change year $year',
      icon: Icons.calendar_month_outlined,
      variant: AppButtonVariant.secondary,
      forceIconOnly: true,
      onPressed: () => _openYearSheet(context),
    );
  }

  void _openYearSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final sheetClayEnabled = sheetContext.isHrmsClay;
        final sheetClay = sheetContext.hrmsClay;
        final sheetInk = sheetClayEnabled
            ? sheetClay.semanticInk(
                AppColors.primary,
                background: sheetClay.porcelain,
              )
            : AppColors.primary;

        VoidCallback? wrap(VoidCallback? callback) {
          if (callback == null) return null;
          return () {
            Navigator.of(sheetContext).pop();
            callback();
          };
        }

        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            AppSpacing.sm,
            AppSpacing.md,
            AppSpacing.lg,
          ),
          child: Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: sheetContext.isHrmsClay
                ? sheetContext.hrmsClay.raisedDecoration()
                : BoxDecoration(
                    color: context.colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                    border: Border.all(color: context.colors.softBorder),
                    boxShadow: context.colors.isDark ? null : AppShadow.md,
                  ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.calendar_month_outlined,
                      size: 20,
                      color: sheetInk,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        'Holiday year',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                HolidayYearNavigator(
                  year: year,
                  isCurrentYear: isCurrentYear,
                  onPrevious: wrap(onPrevious),
                  onNext: wrap(onNext),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class HolidayYearNavButton extends StatelessWidget {
  const HolidayYearNavButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final foreground = clayEnabled
        ? clay.semanticInk(
            AppColors.primary,
            background: clay.semanticSurface(AppColors.primary),
          )
        : AppColors.primary;
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 32,
        height: 32,
        child: DecoratedBox(
          decoration: clayEnabled
              ? clay.raisedDecoration(
                  accent: AppColors.primary,
                  compact: true,
                  radius: AppRadius.sm,
                )
              : const BoxDecoration(),
          child: IconButton(
            onPressed: onPressed,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints.tightFor(width: 32, height: 32),
            iconSize: 20,
            icon: Icon(icon),
            style: IconButton.styleFrom(
              backgroundColor: Colors.transparent,
              disabledBackgroundColor: Colors.transparent,
              foregroundColor: foreground,
              disabledForegroundColor: context.colors.hintText,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HolidayScopeCard extends StatelessWidget {
  const HolidayScopeCard({
    super.key,
    required this.label,
    required this.value,
    this.icon = Icons.apartment_outlined,
  });

  final String label;
  final String value;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.lilac)
        : AppColors.primary;
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      decoration: clayEnabled
          ? clay.raisedDecoration(
              tone: HrmsClayTone.lilac,
              compact: true,
              radius: AppRadius.md,
            )
          : BoxDecoration(
              color: context.colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.colors.softBorder),
            ),
      child: Row(
        children: [
          Icon(icon, color: iconInk, size: 20),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class HolidayEmptyPanel extends StatelessWidget {
  const HolidayEmptyPanel({
    super.key,
    this.icon,
    required this.title,
    required this.message,
    this.minHeight = 220,
  });

  /// Leave null for genuine no-data so the shared Lottie animation plays;
  /// pass an icon only for semantic (error/permission/prompt) states.
  final IconData? icon;
  final String title;
  final String message;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration()
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: context.colors.softBorder),
              boxShadow: context.colors.isDark ? null : AppShadow.sm,
            ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: EmptyState(
            embedded: true,
            icon: icon,
            title: title,
            message: message,
          ),
        ),
      ),
    );
  }
}

class HolidayEmptyYearPanel extends StatelessWidget {
  const HolidayEmptyYearPanel({
    super.key,
    required this.year,
    required this.branchLabel,
  });

  final int year;
  final String branchLabel;

  @override
  Widget build(BuildContext context) {
    return HolidayEmptyPanel(
      title: 'No holidays for $year',
      message:
          'Add gazetted, company, optional, and restricted holidays for $branchLabel.',
      minHeight: 260,
    );
  }
}

class HolidaySectionHeader extends StatelessWidget {
  const HolidaySectionHeader({
    super.key,
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 16,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class HolidayYearCalendar extends StatelessWidget {
  const HolidayYearCalendar({
    super.key,
    required this.year,
    required this.holidays,
    required this.canEdit,
    required this.onEdit,
  });

  final int year;
  final List<Holiday> holidays;
  final bool canEdit;
  final HolidayCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final byDate = <String, Holiday>{};
    for (final h in holidays) {
      byDate.putIfAbsent(h.date, () => h);
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final cols = w >= 1120 ? 3 : (w >= 700 ? 2 : 1);
        final spacing = AppSpacing.md;
        final tileWidth = (w - spacing * (cols - 1)) / cols;
        return Wrap(
          spacing: spacing,
          runSpacing: AppSpacing.lg,
          children: [
            for (var month = 1; month <= 12; month++)
              SizedBox(
                width: tileWidth,
                child: _HolidayMonthCard(
                  year: year,
                  month: month,
                  holidaysByDate: byDate,
                  canEdit: canEdit,
                  onEdit: onEdit,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _HolidayMonthCard extends StatelessWidget {
  const _HolidayMonthCard({
    required this.year,
    required this.month,
    required this.holidaysByDate,
    required this.canEdit,
    required this.onEdit,
  });

  final int year;
  final int month;
  final Map<String, Holiday> holidaysByDate;
  final bool canEdit;
  final HolidayCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final daysInMonth = DateTime(year, month + 1, 0).day;
    final leading = (DateTime(year, month, 1).weekday - 1) % 7;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final monthHasHoliday = holidaysByDate.keys.any((k) {
      final d = _parseHolidayYmd(k);
      return d != null && d.year == year && d.month == month;
    });
    final accent = _monthAccent(month, hasHoliday: monthHasHoliday);
    final holidayColor = AttendanceStatusStyle.of('holiday').color;

    final cells = <Widget>[
      for (var i = 0; i < 42; i++)
        Builder(
          builder: (context) {
            final day = i - leading + 1;
            if (day < 1 || day > daysInMonth) {
              return const SizedBox.shrink();
            }
            final date = DateTime(year, month, day);
            final key =
                '$year-${month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';
            return _HolidayDayCell(
              day: day,
              holiday: holidaysByDate[key],
              isToday: date == today,
              canEdit: canEdit,
              onEdit: onEdit,
            );
          },
        ),
    ];

    return Container(
      key: ValueKey('holiday-month-card-$month'),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: accent, compact: true)
          : BoxDecoration(
              color: context.colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: monthHasHoliday
                    ? accent.withValues(
                        alpha: context.colors.isDark ? 0.34 : 0.28,
                      )
                    : context.colors.border,
              ),
              boxShadow: context.colors.isDark
                  ? null
                  : [
                      BoxShadow(
                        color: accent.withValues(
                          alpha: monthHasHoliday ? 0.12 : 0.07,
                        ),
                        blurRadius: 24,
                        offset: const Offset(0, 10),
                        spreadRadius: -12,
                      ),
                    ],
            ),
      // Clip only the month contents to the rounded silhouette. Keeping the
      // clip inside the decorated container lets its outer Clay shadow paint.
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.lg),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      accent,
                      Color.lerp(accent, AppColors.accentBlue, 0.45) ?? accent,
                    ],
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                AppSpacing.md,
                AppSpacing.md,
                0,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _holidayMonths[month - 1],
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 0,
                      ),
                    ),
                  ),
                  if (monthHasHoliday)
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        color: holidayColor,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: holidayColor.withValues(alpha: 0.34),
                            blurRadius: 8,
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: Row(
                children: [
                  for (final weekday in _holidayWeekdays)
                    Expanded(
                      child: Center(
                        child: Text(
                          weekday.substring(0, 1),
                          style: TextStyle(
                            color: context.colors.textSecondary,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: GridView.count(
                crossAxisCount: 7,
                childAspectRatio: 1.85,
                crossAxisSpacing: 4,
                mainAxisSpacing: 4,
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                children: cells,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _monthAccent(int month, {required bool hasHoliday}) {
    if (hasHoliday) return AttendanceStatusStyle.of('holiday').color;
    switch ((month - 1) ~/ 3) {
      case 0:
        return AppColors.primary;
      case 1:
        return AppColors.secondary;
      case 2:
        return AppColors.tertiary;
      default:
        return AppColors.accentViolet;
    }
  }
}

class _HolidayDayCell extends StatelessWidget {
  const _HolidayDayCell({
    required this.day,
    required this.holiday,
    required this.isToday,
    required this.canEdit,
    required this.onEdit,
  });

  final int day;
  final Holiday? holiday;
  final bool isToday;
  final bool canEdit;
  final HolidayCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final color = holiday != null
        ? AttendanceStatusStyle.of('holiday').color
        : null;
    final tappable = holiday != null && canEdit;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        onTap: tappable ? () => onEdit(holiday!) : null,
        child: AnimatedContainer(
          duration: AppDuration.hover,
          curve: AppCurve.standard,
          decoration: BoxDecoration(
            gradient: color == null
                ? null
                : context.colors.isDark
                ? LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      color.withValues(alpha: 0.22),
                      color.withValues(alpha: 0.10),
                    ],
                  )
                : LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      Colors.white.withValues(alpha: 0.90),
                      color.withValues(alpha: 0.20),
                    ],
                  ),
            color: color == null ? Colors.transparent : null,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(
              color: isToday
                  ? AppColors.primary
                  : color?.withValues(alpha: 0.44) ?? Colors.transparent,
              width: isToday ? 1.3 : 1,
            ),
            boxShadow: color == null
                ? null
                : [
                    BoxShadow(
                      color: color.withValues(alpha: 0.18),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                      spreadRadius: -5,
                    ),
                  ],
          ),
          child: Center(
            child: Text(
              '$day',
              style: TextStyle(
                color: color ?? context.colors.textPrimary,
                fontSize: 11,
                fontWeight: holiday != null || isToday
                    ? FontWeight.w900
                    : FontWeight.w500,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class HolidayCalendarLegend extends StatelessWidget {
  const HolidayCalendarLegend({super.key, required this.canEdit});

  final bool canEdit;

  @override
  Widget build(BuildContext context) {
    final holidayColor = AttendanceStatusStyle.of('holiday').color;
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.sm,
      alignment: WrapAlignment.center,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(
                color: holidayColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 5),
            Text(
              'Holiday',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        if (canEdit)
          Text(
            'Tap a tinted day to edit',
            style: TextStyle(
              color: context.colors.hintText,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
      ],
    );
  }
}

class HolidayListPanel extends StatelessWidget {
  const HolidayListPanel({
    super.key,
    required this.title,
    required this.holidays,
    required this.canManage,
    required this.showOwningBranch,
    required this.branchLabel,
    required this.onEdit,
    required this.onDelete,
  });

  final String title;
  final List<Holiday> holidays;
  final bool canManage;
  final bool showOwningBranch;
  final HolidayBranchLabelResolver branchLabel;
  final HolidayCallback onEdit;
  final HolidayCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final sorted = [...holidays]..sort((a, b) => a.date.compareTo(b.date));
    final rows = <Widget>[];
    int? lastMonth;
    for (final h in sorted) {
      final d = _parseHolidayYmd(h.date);
      final month = d?.month;
      if (month != null && month != lastMonth) {
        lastMonth = month;
        rows.add(
          Padding(
            padding: EdgeInsets.only(
              top: rows.isEmpty ? 0 : AppSpacing.md,
              bottom: AppSpacing.sm,
              left: 2,
            ),
            child: Text(
              _holidayMonths[month - 1],
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.3,
              ),
            ),
          ),
        );
      }
      rows.add(
        HolidayListRow(
          holiday: h,
          showActions: canManage,
          showOwningBranch: showOwningBranch,
          branchLabel: branchLabel,
          onEdit: onEdit,
          onDelete: onDelete,
        ),
      );
      rows.add(const SizedBox(height: AppSpacing.sm));
    }

    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration()
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: context.colors.softBorder),
              boxShadow: context.colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$title - ${holidays.length}',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
              letterSpacing: 0,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          ...rows,
        ],
      ),
    );
  }
}

class HolidayListRow extends StatelessWidget {
  const HolidayListRow({
    super.key,
    required this.holiday,
    required this.showActions,
    required this.showOwningBranch,
    required this.branchLabel,
    required this.onEdit,
    required this.onDelete,
  });

  final Holiday holiday;
  final bool showActions;
  final bool showOwningBranch;
  final HolidayBranchLabelResolver branchLabel;
  final HolidayCallback onEdit;
  final HolidayCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final holidayColor = AttendanceStatusStyle.of('holiday').color;
    final scopeLabel = holiday.isCompanyWide
        ? 'Company-wide'
        : (showOwningBranch ? branchLabel(holiday.branchId) : 'Branch');

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.softBorder),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: holidayColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(
              Icons.celebration_rounded,
              size: 20,
              color: holidayColor,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  holiday.name.isEmpty ? '-' : holiday.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 3),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      _formatHolidayDate(holiday.date),
                      style: TextStyle(
                        color: context.colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    AppChip(
                      label: _holidayTypeLabel(holiday.type),
                      variant: AppChipVariant.neutral,
                      dense: true,
                    ),
                    AppChip(
                      label: scopeLabel,
                      variant: holiday.isCompanyWide
                          ? AppChipVariant.info
                          : AppChipVariant.success,
                      icon: holiday.isCompanyWide
                          ? Icons.domain_outlined
                          : Icons.apartment_outlined,
                      dense: true,
                    ),
                    if (!holiday.isPaid)
                      const AppChip(
                        label: 'Unpaid',
                        variant: AppChipVariant.warning,
                        icon: Icons.payments_outlined,
                        dense: true,
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (showActions) ...[
            const SizedBox(width: AppSpacing.sm),
            IconButton(
              tooltip: 'Edit',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.edit_outlined, size: 19),
              color: context.colors.textSecondary,
              onPressed: () => onEdit(holiday),
            ),
            IconButton(
              tooltip: 'Delete',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.delete_outline_rounded, size: 19),
              color: AppColors.error,
              onPressed: () => onDelete(holiday),
            ),
          ],
        ],
      ),
    );
  }
}
