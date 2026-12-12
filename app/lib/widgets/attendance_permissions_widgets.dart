import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../models/attendance_permission.dart';
import 'app_chip.dart';
import 'app_table_styles.dart';
import 'attendance_ui.dart';
import 'employee_label.dart';
import 'empty_state.dart';

// NOTE (V2 Slice A / L8): the misleading "Auto punch-out" toggle is GONE — the honest
// missing-punch-out close is global and never per-user, so the flag controlled nothing.
enum AttendancePermissionField {
  mobileAttendance,
  geofencing,
  biometricRegistered,
}

typedef AttendancePermissionToggle =
    Future<void> Function(
      AttendancePermissionRow row,
      AttendancePermissionField field,
      bool next,
    );

typedef AttendancePermissionExpandedChanged = void Function(String? userId);

String attendancePermissionMethodLabel(String method) => switch (method) {
  'mobile' => 'Mobile',
  'biometric' => 'Biometric',
  'web' => 'Web',
  'kiosk' => 'Kiosk',
  _ => method.isEmpty ? '-' : method,
};

class AttendancePermissionsNoBranchState extends StatelessWidget {
  const AttendancePermissionsNoBranchState({super.key, required this.message});

  final String? message;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: EmptyState(
        icon: Icons.location_off_rounded,
        title: 'No branch assigned',
        message: message,
      ),
    );
  }
}

class AttendancePermissionsEmptyState extends StatelessWidget {
  const AttendancePermissionsEmptyState({
    super.key,
    required this.searchActive,
    this.onClearSearch,
  });

  final bool searchActive;
  final VoidCallback? onClearSearch;

  @override
  Widget build(BuildContext context) {
    return AttendanceCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: EmptyState(
          embedded: true,
          title: searchActive
              ? 'No matching employees'
              : 'No employees in scope',
          message: searchActive
              ? 'Try a different employee name, code, or branch.'
              : 'No active employees fall in the selected branch.',
          actionLabel: searchActive ? 'Clear search' : null,
          onAction: searchActive ? onClearSearch : null,
        ),
      ),
    );
  }
}

class AttendancePermissionsMobileList extends StatelessWidget {
  const AttendancePermissionsMobileList({
    super.key,
    required this.rows,
    required this.saving,
    required this.expandedUserId,
    required this.onExpandedChanged,
    required this.onToggle,
  });

  final List<AttendancePermissionRow> rows;
  final Set<String> saving;
  final String? expandedUserId;
  final AttendancePermissionExpandedChanged onExpandedChanged;
  final AttendancePermissionToggle onToggle;

  @override
  Widget build(BuildContext context) {
    return AttendanceCard(
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: 1, color: context.colors.divider),
            AttendancePermissionMobileRow(
              row: rows[i],
              expanded: expandedUserId == rows[i].userId,
              busy: saving.contains(rows[i].userId),
              onExpandedChanged: onExpandedChanged,
              onToggle: onToggle,
            ),
          ],
        ],
      ),
    );
  }
}

class AttendancePermissionMobileRow extends StatelessWidget {
  const AttendancePermissionMobileRow({
    super.key,
    required this.row,
    required this.expanded,
    required this.busy,
    required this.onExpandedChanged,
    required this.onToggle,
  });

  final AttendancePermissionRow row;
  final bool expanded;
  final bool busy;
  final AttendancePermissionExpandedChanged onExpandedChanged;
  final AttendancePermissionToggle onToggle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => onExpandedChanged(expanded ? null : row.userId),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          if (row.empCode.trim().isNotEmpty) ...[
                            EmployeeCodeChip(row.empCode, dense: true),
                            const SizedBox(width: AppSpacing.sm),
                          ],
                          Flexible(
                            child: Text(
                              row.name.isEmpty ? '-' : row.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ],
                      ),
                      if (row.branchName.trim().isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          row.branchName.trim(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textTertiary,
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                      const SizedBox(height: 4),
                      _PermissionSummaryLine(row),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                AttendanceBiometricChip(row: row, dense: true),
                const SizedBox(width: AppSpacing.xs),
                Icon(
                  expanded
                      ? Icons.expand_less_rounded
                      : Icons.expand_more_rounded,
                  color: colors.textTertiary,
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            child: Column(
              children: [
                _PermissionSwitchRow(
                  row: row,
                  field: AttendancePermissionField.mobileAttendance,
                  value: row.mobileAttendance,
                  title: 'Mobile attendance',
                  subtitle: 'Allow punching in/out from the mobile app.',
                  busy: busy,
                  onToggle: onToggle,
                ),
                _PermissionSwitchRow(
                  row: row,
                  field: AttendancePermissionField.geofencing,
                  value: row.geofencing,
                  title: 'Geofencing',
                  subtitle: 'Require being inside the branch radius to punch.',
                  busy: busy,
                  onToggle: onToggle,
                ),
                _PermissionSwitchRow(
                  row: row,
                  field: AttendancePermissionField.biometricRegistered,
                  value: row.biometricRegistered,
                  title: 'Biometric registered',
                  subtitle:
                      'Coming soon. Device enrollment will sync automatically.',
                  busy: busy,
                  enabled: false,
                  onToggle: onToggle,
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _PermissionSummaryLine extends StatelessWidget {
  const _PermissionSummaryLine(this.row);

  final AttendancePermissionRow row;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      'Mobile ${row.mobileAttendance ? 'on' : 'off'}',
      'Geofence ${row.geofencing ? 'on' : 'off'}',
    ];
    return Text(
      parts.join('  -  '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    );
  }
}

class _PermissionSwitchRow extends StatelessWidget {
  const _PermissionSwitchRow({
    required this.row,
    required this.field,
    required this.value,
    required this.title,
    required this.subtitle,
    required this.busy,
    required this.onToggle,
    this.enabled = true,
  });

  final AttendancePermissionRow row;
  final AttendancePermissionField field;
  final bool value;
  final String title;
  final String subtitle;
  final bool busy;
  final AttendancePermissionToggle onToggle;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return AttendanceSwitchRow(
      value: value,
      title: title,
      subtitle: subtitle,
      onChanged: !enabled || busy ? null : (v) => onToggle(row, field, v),
    );
  }
}

class AttendanceBiometricChip extends StatelessWidget {
  const AttendanceBiometricChip({
    super.key,
    required this.row,
    this.dense = false,
  });

  final AttendancePermissionRow row;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    return AppChip(
      label: row.biometricRegistered ? 'Biometric' : 'No biometric',
      icon: row.biometricRegistered
          ? Icons.fingerprint_rounded
          : Icons.do_not_disturb_on_outlined,
      variant: row.biometricRegistered
          ? AppChipVariant.success
          : AppChipVariant.neutral,
      dense: dense,
    );
  }
}

class AttendancePermissionsDesktopMatrix extends StatefulWidget {
  const AttendancePermissionsDesktopMatrix({
    super.key,
    required this.rows,
    required this.hasMore,
    required this.onNearEnd,
    required this.saving,
    required this.onToggle,
  });

  final List<AttendancePermissionRow> rows;
  final bool hasMore;
  final VoidCallback onNearEnd;
  final Set<String> saving;
  final AttendancePermissionToggle onToggle;

  @override
  State<AttendancePermissionsDesktopMatrix> createState() =>
      _AttendancePermissionsDesktopMatrixState();
}

class _AttendancePermissionsDesktopMatrixState
    extends State<AttendancePermissionsDesktopMatrix> {
  final ScrollController _vName = ScrollController();
  final ScrollController _vGrid = ScrollController();
  final ScrollController _hCols = ScrollController();
  bool _syncing = false;

  static const double _empCodeColWidth = 112;
  static const double _empNameColWidth = 180;
  static const double _branchColWidth = 150;
  static const double _switchColWidth = 150;
  static const double _bioColWidth = 150;
  static const double _methodColWidth = 130;
  // Canonical registry geometry (Organisation overview contract): 54px solid
  // brand header, roomy uniform 74px rows.
  static const double _rowHeight = 74;
  static const double _headerHeight = 54;
  static const double _maxBodyHeight = 600;

  static const List<(AttendancePermissionField?, String)> _columns = [
    (AttendancePermissionField.mobileAttendance, 'Mobile'),
    (AttendancePermissionField.geofencing, 'Geofence'),
    (AttendancePermissionField.biometricRegistered, 'Biometric'),
    (null, 'Method'),
  ];

  @override
  void initState() {
    super.initState();
    _vName.addListener(() => _mirror(_vName, _vGrid));
    _vGrid.addListener(() => _mirror(_vGrid, _vName));
    _vName.addListener(() => _maybeLoadMore(_vName));
    _vGrid.addListener(() => _maybeLoadMore(_vGrid));
  }

  void _mirror(ScrollController from, ScrollController to) {
    if (_syncing) return;
    if (!to.hasClients || !from.hasClients) return;
    if (to.offset == from.offset) return;
    _syncing = true;
    to.jumpTo(
      from.offset.clamp(
        to.position.minScrollExtent,
        to.position.maxScrollExtent,
      ),
    );
    _syncing = false;
  }

  void _maybeLoadMore(ScrollController controller) {
    if (!widget.hasMore) return;
    if (!controller.hasClients) return;
    if (controller.position.extentAfter > 400) return;
    widget.onNearEnd();
  }

  @override
  void dispose() {
    _vName.dispose();
    _vGrid.dispose();
    _hCols.dispose();
    super.dispose();
  }

  double get _baseGridWidth =>
      _switchColWidth * 2 + _bioColWidth + _methodColWidth;
  double get _identityWidth =>
      _empCodeColWidth + _empNameColWidth + _branchColWidth;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final bodyHeight = (widget.rows.length * _rowHeight).clamp(
      0.0,
      _maxBodyHeight,
    );
    return AttendanceCard(
      child: SizedBox(
        height: _headerHeight + bodyHeight,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: _identityWidth,
              child: Column(
                children: [
                  _identityHeader(),
                  Expanded(
                    child: ListView.builder(
                      controller: _vName,
                      physics: const ClampingScrollPhysics(),
                      itemCount: widget.rows.length,
                      itemBuilder: (context, i) =>
                          _identityRow(widget.rows[i], i),
                    ),
                  ),
                ],
              ),
            ),
            VerticalDivider(width: 1, color: colors.divider),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final gridWidth = math.max(
                    _baseGridWidth,
                    constraints.maxWidth,
                  );
                  final columnWidths = _columnWidths(gridWidth);
                  return SingleChildScrollView(
                    controller: _hCols,
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      key: const ValueKey(
                        'attendance-permissions-control-grid',
                      ),
                      width: gridWidth,
                      child: Column(
                        children: [
                          _gridHeader(columnWidths),
                          Expanded(
                            child: ListView.builder(
                              controller: _vGrid,
                              physics: const ClampingScrollPhysics(),
                              itemCount: widget.rows.length,
                              itemBuilder: (context, i) =>
                                  _gridRow(widget.rows[i], i, columnWidths),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<double> _columnWidths(double gridWidth) {
    final scale = gridWidth / _baseGridWidth;
    return [
      _switchColWidth * scale,
      _switchColWidth * scale,
      _bioColWidth * scale,
      _methodColWidth * scale,
    ];
  }

  Widget _identityHeader() => Row(
    children: [
      _identityHeaderCell('Emp code', _empCodeColWidth),
      _identityHeaderCell('Emp name', _empNameColWidth),
      _identityHeaderCell('Branch name', _branchColWidth),
    ],
  );

  Widget _identityHeaderCell(String label, double width) {
    final colors = context.colors;
    return SizedBox(
      width: width,
      child: Container(
        height: _headerHeight,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        decoration: BoxDecoration(
          color: AppTableColors.header(colors),
          border: Border(bottom: BorderSide(color: colors.softBorder)),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            label.toUpperCase(),
            maxLines: 1,
            overflow: TextOverflow.clip,
            style: const TextStyle(
              color: AppTableColors.headerInk,
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0,
            ),
          ),
        ),
      ),
    );
  }

  Widget _identityRow(AttendancePermissionRow row, int index) {
    final colors = context.colors;
    return Container(
      height: _rowHeight,
      decoration: BoxDecoration(
        color: AppTableColors.row(colors, index),
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: _empCodeColWidth,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: Align(
                alignment: Alignment.centerLeft,
                child: row.empCode.trim().isEmpty
                    ? _dash(colors)
                    : EmployeeCodeChip(row.empCode, dense: true),
              ),
            ),
          ),
          _identityTextCell(
            row.name.isEmpty ? '-' : row.name,
            width: _empNameColWidth,
            strong: true,
          ),
          _identityTextCell(
            row.branchName.trim().isEmpty ? '-' : row.branchName.trim(),
            width: _branchColWidth,
          ),
        ],
      ),
    );
  }

  Widget _identityTextCell(
    String value, {
    required double width,
    bool strong = false,
  }) {
    final colors = context.colors;
    return SizedBox(
      width: width,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: value == '-'
                  ? colors.textTertiary
                  : strong
                  ? colors.textPrimary
                  : colors.textSecondary,
              fontSize: strong ? 13 : 12.5,
              fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
              letterSpacing: 0,
            ),
          ),
        ),
      ),
    );
  }

  Widget _dash(AppPalette colors) => Text(
    '-',
    maxLines: 1,
    style: TextStyle(
      color: colors.textTertiary,
      fontSize: 12.5,
      fontWeight: FontWeight.w700,
    ),
  );

  Widget _gridHeader(List<double> columnWidths) {
    final colors = context.colors;
    return Container(
      height: _headerHeight,
      decoration: BoxDecoration(
        color: AppTableColors.header(colors),
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < _columns.length; i++)
            SizedBox(
              width: columnWidths[i],
              child: Center(
                child: Text(
                  _columns[i].$2.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: AppTableColors.headerInk,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _gridRow(
    AttendancePermissionRow row,
    int index,
    List<double> columnWidths,
  ) {
    final colors = context.colors;
    final busy = widget.saving.contains(row.userId);
    return Container(
      height: _rowHeight,
      decoration: BoxDecoration(
        color: AppTableColors.row(colors, index),
        border: Border(bottom: BorderSide(color: colors.divider)),
      ),
      child: Row(
        children: [
          _switchCell(
            row,
            AttendancePermissionField.mobileAttendance,
            row.mobileAttendance,
            busy,
            width: columnWidths[0],
          ),
          _switchCell(
            row,
            AttendancePermissionField.geofencing,
            row.geofencing,
            busy,
            width: columnWidths[1],
          ),
          _switchCell(
            row,
            AttendancePermissionField.biometricRegistered,
            row.biometricRegistered,
            busy,
            width: columnWidths[2],
          ),
          SizedBox(
            width: columnWidths[3],
            child: Center(
              child: AppChip(
                label: attendancePermissionMethodLabel(row.attendanceMethod),
                variant: AppChipVariant.neutral,
                dense: true,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _switchCell(
    AttendancePermissionRow row,
    AttendancePermissionField field,
    bool value,
    bool busy, {
    double width = _switchColWidth,
  }) {
    final comingSoon = field == AttendancePermissionField.biometricRegistered;
    final control = Switch(
      value: value,
      activeThumbColor: AppColors.primary,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      onChanged: busy || comingSoon
          ? null
          : (v) => widget.onToggle(row, field, v),
    );
    return SizedBox(
      width: width,
      child: Center(
        child: comingSoon
            ? Tooltip(message: 'Biometric coming soon', child: control)
            : control,
      ),
    );
  }
}
