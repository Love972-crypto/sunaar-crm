import 'package:dio/dio.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../services/branch_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/anv_chip.dart';
import '../../widgets/anv_detail_card.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/branch_map.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// Branch detail (apptask Day-26 T5) — branch info, its geofence on the map, and
/// the employees assigned to it. Edit / Deactivate from here. Returns `true` to the
/// list on any change (live auto-reflect). Data: `GET /v1/branches/:id`.
class BranchDetailPage extends StatefulWidget {
  const BranchDetailPage({
    super.key,
    required this.id,
    this.inSheet = false,
    this.onChanged,
  });
  final String id;

  /// True when hosted in a side-sheet (close-X instead of back).
  final bool inSheet;

  /// Fired the instant an in-sheet edit / deactivate succeeds, so the opener (the
  /// branch list) refreshes immediately — robust to closing via scrim / ESC / back.
  final VoidCallback? onChanged;

  @override
  State<BranchDetailPage> createState() => _BranchDetailPageState();
}

class _BranchDetailPageState extends State<BranchDetailPage> {
  BranchDetail? _detail;
  bool _loading = true;
  String? _error;
  bool _changed = false; // tell the list to refresh on back

  // Canonical RFC-4122 8-4-4-4-12 (a loose [0-9a-f-]{36} lets junk reach PG as a
  // ::uuid cast → 22P02 → a noisy 500 instead of a clean "invalid link").
  static final RegExp _uuidRe = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
  }

  Future<void> _fetch() async {
    if (!_uuidRe.hasMatch(widget.id)) {
      setState(() {
        _loading = false;
        _error = 'This branch link looks invalid.';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await context.read<BranchApi>().get(widget.id);
      if (!mounted) return;
      setState(() {
        _detail = d;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this branch. Please try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? e.response!.data['error']?.toString()
        : null;
    if (e.response?.statusCode == 404 || code == 'not_found') {
      return 'This branch no longer exists.';
    }
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to branch management.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load this branch. Please try again.';
  }

  Future<void> _edit() async {
    final b = _detail?.branch;
    if (b == null) return;
    final changed = await openEditBranchSheet(context, b);
    if (changed == true && mounted) {
      _changed = true;
      widget.onChanged?.call(); // refresh the opener now, not on close
      _fetch();
    }
  }

  Future<void> _deactivate() async {
    final result = await showAppConfirm(
      context,
      title: 'Deactivate branch?',
      message:
          'It will be hidden from the active list. You can re-activate it '
          'anytime from Edit. Nothing is deleted.',
      confirmLabel: 'Deactivate',
      cancelLabel: 'Cancel',
      danger: true,
      icon: Icons.block_outlined,
    );
    if (!result.confirmed || !mounted) return;

    final api = context.read<BranchApi>();
    try {
      await context.runLoading(() => api.deactivate(widget.id));
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (code == 'branch_has_users') {
        final n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        AppSnack.warning(
          context,
          'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another branch first.',
          title: 'Branch in use',
        );
      } else if (code == 'forbidden') {
        AppSnack.error(
          context,
          'You don\'t have permission to manage branches.',
        );
      } else {
        AppSnack.error(context, 'Could not deactivate the branch.');
      }
      return;
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not deactivate the branch.');
      return;
    }
    if (!mounted) return;
    _changed = true;
    widget.onChanged?.call();
    AppSnack.success(context, 'Branch deactivated.', title: 'Done');
    final nav = Navigator.of(context);
    if (nav.canPop()) {
      nav.pop(true);
    } else {
      context.go('/app/branches');
    }
  }

  // Re-activate a deactivated branch. Non-destructive → no confirmation dialog (mirrors
  // the user-detail reactivation). Stays on the page so the now-active state is visible.
  Future<void> _reactivate() async {
    final api = context.read<BranchApi>();
    try {
      await context.runLoading(() => api.reactivate(widget.id));
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? e.response!.data['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'forbidden'
            ? 'You don\'t have permission to manage branches.'
            : 'Could not re-activate the branch.',
      );
      return;
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not re-activate the branch.');
      return;
    }
    if (!mounted) return;
    _changed = true;
    widget.onChanged?.call();
    AppSnack.success(context, 'Branch re-activated.', title: 'Done');
    _fetch();
  }

  @override
  Widget build(BuildContext context) {
    final branch = _detail?.branch;
    // Edit / Deactivate only for the write tier (admin/super_admin). A manager
    // can VIEW but the backend 403s their writes — don't offer a dead-end action.
    final canWrite = const {
      'super_admin',
      'admin',
    }.contains(context.watch<AppState>().currentUser?.role);

    // Build the "More" menu entries first so we can SKIP the button entirely when
    // there's no action to offer (an empty PopupMenuButton is a dead 3-dot button).
    // A DEFAULT branch can't be deactivated (it anchors the tenant), so an active
    // default has no menu actions — only Edit (always shown) remains.
    final moreEntries = <PopupMenuEntry<String>>[];
    if (branch != null) {
      if (!branch.isActive) {
        moreEntries.add(
          const PopupMenuItem<String>(
            value: 'reactivate',
            child: Row(
              children: [
                Icon(Icons.refresh_rounded, size: 18, color: AppColors.success),
                SizedBox(width: AppSpacing.sm),
                Text(
                  'Re-activate',
                  style: TextStyle(color: AppColors.successInk),
                ),
              ],
            ),
          ),
        );
      } else if (!branch.isDefault) {
        moreEntries.add(
          const PopupMenuItem<String>(
            value: 'deactivate',
            child: Row(
              children: [
                Icon(Icons.block_outlined, size: 18, color: AppColors.error),
                SizedBox(width: AppSpacing.sm),
                Text('Deactivate', style: TextStyle(color: AppColors.errorInk)),
              ],
            ),
          ),
        );
      }
    }

    final actions = <Widget>[
      if (branch != null && canWrite) ...[
        IconButton(
          tooltip: 'Edit',
          icon: const Icon(Icons.edit_outlined),
          onPressed: _edit,
        ),
        if (moreEntries.isNotEmpty)
          PopupMenuButton<String>(
            tooltip: 'More',
            position: PopupMenuPosition.under,
            onSelected: (v) {
              if (v == 'deactivate') _deactivate();
              if (v == 'reactivate') _reactivate();
            },
            itemBuilder: (_) => moreEntries,
          ),
      ],
    ];

    // In a side-sheet this page renders inside the narrow drawer, so it keeps its
    // own compact Scaffold + close-X chrome. As a full route it gets the shared
    // AppShell (sidebar + topbar + standard backdrop).
    if (widget.inSheet) {
      return AppSideSheetScaffold(
        title: branch?.name ?? 'Branch',
        onClose: () {
          final nav = Navigator.of(context);
          if (nav.canPop()) {
            nav.pop(_changed);
          } else {
            context.go('/app/branches');
          }
        },
        actions: actions,
        body: _buildBody(context),
      );
    }

    final bool titleInBar =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';
    return AppShell(
      activeNav: 'branches',
            // 532:2993 / 600:21130 / 600:20861 put the 24px title in the BODY on
            // desktop and tablet, and 4070:9445 / 4072:9486 / 4076:10159 put a 16px
            // one in the Top bar on mobile, where the body title is hidden. Every
            // band draws it EXACTLY ONCE. AppShell always renders its own title, so
            // the shell's is passed only where the frame puts it there — and a side
            // sheet always has its own bar, so the body never repeats it (`D-386`).
      title: titleInBar ? (branch?.name ?? 'Branch') : null,
      showBack: true,
      actions: actions,
      child: Builder(builder: _buildBody),
    );
  }

  Widget _buildBody(BuildContext context) => _loading
      ? const BrandLoadingView()
      : _error != null
      ? _errorState(_error!)
      : _content(context, _detail!);

  Widget _content(BuildContext context, BranchDetail d) {
    final Branch b = d.branch;
    final AnvColors c = context.anv.colors;
    // 532:3047 lays the two cards side by side at gap 24; 4070:9559 stacks them
    // at gap 12. The flip is the contract's mobile edge, which is also where the
    // page title moves into the app bar — 4070:9444 carries "Indiranagar" at 16
    // while 532:2993 carries it at 24 in the body.
    final bool compact =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

    final List<Widget> cards = <Widget>[_infoCard(b), _geofenceCard(context, b)];

    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        padding: EdgeInsets.symmetric(
          // 532:2877 pads 24/28 on desktop and 4070:9449 pads 14/16 on mobile.
          // 28 has no step in the scale, so it is the frame's own number.
          horizontal: compact ? AnvSpace.s200 : 28,
          vertical: compact ? 14 : AnvSpace.s300,
        ),
        children: <Widget>[
          if (!compact) ...<Widget>[
            Text(
              b.name,
              // 532:2993 paints this `text/tertiary`, which `D-381` records as a
              // defect in an approved frame: it is the largest text on the page
              // and the palette's most muted token. The screen uses
              // `text/primary`, as the Branches LIST title 600:20068 does, until
              // the owner rules on the frame.
              style: AnvType.headingLg.copyWith(color: c.textPrimary),
            ),
            const SizedBox(height: AnvComponentGeometry.detailCardGap),
          ],
          if (compact)
            for (int i = 0; i < cards.length; i++) ...<Widget>[
              if (i > 0)
                const SizedBox(height: AnvComponentGeometry.detailCardGap),
              cards[i],
            ]
          else
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (int i = 0; i < cards.length; i++) ...<Widget>[
                    if (i > 0)
                      const SizedBox(
                        width: AnvComponentGeometry.detailCardSectionsGap,
                      ),
                    Expanded(child: cards[i]),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// `600:21288`. The helper sentences are the frame's own copy — they say what
  /// a field MEANS, which the shipped card never did.
  Widget _infoCard(Branch b) {
    final String address = <String>[
      if ((b.address ?? '').trim().isNotEmpty) b.address!.trim(),
      <String>[
        if ((b.city ?? '').trim().isNotEmpty) b.city!.trim(),
        if ((b.state ?? '').trim().isNotEmpty) b.state!.trim(),
        if ((b.pincode ?? '').trim().isNotEmpty) b.pincode!.trim(),
      ].join(', '),
    ].where((String x) => x.trim().isNotEmpty).join('\n');

    return AnvDetailCard(
      title: 'Branch info',
      // The frames draw NEITHER the status nor the default flag anywhere on
      // this screen. Both are information the record carries — and the Branches
      // list draws both as chips — so dropping them would lose more than it
      // tidied. They sit in the title slot the card already has (`D-382`).
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (b.isDefault) ...<Widget>[
            const AnvChip(label: 'Default', tone: AnvChipTone.info),
            const SizedBox(width: AnvComponentGeometry.detailCardLabelGap * 4),
          ],
          AnvChip(
            label: b.isActive ? 'Active' : 'Inactive',
            tone: b.isActive ? AnvChipTone.success : AnvChipTone.neutral,
          ),
        ],
      ),
      rows: <Widget>[
        AnvDetailRow(
          label: 'Branch code',
          helper: 'Cannot be changed once people are assigned.',
          value: Text(_value(b.code)),
        ),
        AnvDetailRow(label: 'Address', value: Text(address.isEmpty ? '\u2014' : address)),
        AnvDetailRow(
          label: 'Manager',
          helper: 'Approves attendance and leave for this branch.',
          value: Text(_value(b.managerName)),
        ),
        AnvDetailRow(
          label: 'People',
          helper: 'Deactivating is blocked while anyone is assigned.',
          value: Text('${b.employeeCount}'),
        ),
      ],
    );
  }

  /// `600:21313`. Latitude and Longitude are SEPARATE rows in the frame; the
  /// shipped card combined them into one "Coordinates" line, and Timezone sat in
  /// the info card instead of here.
  ///
  /// THE MAP IS NOT IN ANY FRAME. A search of all three bands for a map, pin or
  /// tall rectangle returns nothing, and the shipped card has carried a
  /// `BranchMap` since Day 47. A map is a capability, and the repository is the
  /// authority on those, so it stays — as the card's first row, with the rule
  /// the card already draws separating it from the fields (`D-382`).
  Widget _geofenceCard(BuildContext context, Branch b) {
    return AnvDetailCard(
      title: 'Location & geofence',
      rows: <Widget>[
        BranchMap(
          latitude: b.latitude,
          longitude: b.longitude,
          radiusM: b.geofenceRadiusM,
          height: 200,
        ),
        // The frame's fixture always HAS a location, so the empty case is
        // undrawn. Four rows of em dashes would say nothing about what to do,
        // and the shipped sentence does \u2014 so it survives (`D-382`).
        if (!b.hasLocation)
          Text(
            'No location set yet. Tap Edit to drop a pin and set the '
            'attendance geofence.',
            style: AnvType.bodySm.copyWith(
              color: context.anv.colors.textSecondary,
            ),
          )
        else ...<Widget>[
          AnvDetailRow(
            label: 'Latitude',
            helper: 'Used to check a punch against the geofence.',
            value: Text(b.latitude!.toStringAsFixed(6)),
          ),
          AnvDetailRow(
            label: 'Longitude',
            value: Text(b.longitude!.toStringAsFixed(6)),
          ),
          AnvDetailRow(
            label: 'Geofence radius',
            helper: 'A punch outside this radius is flagged, not rejected.',
            value: Text('${b.geofenceRadiusM} m'),
          ),
        ],
        AnvDetailRow(label: 'Timezone', value: Text(b.timezone)),
      ],
    );
  }

  String _value(String? v) {
    final String t = (v ?? '').trim();
    return t.isEmpty ? '\u2014' : t;
  }

  Widget _errorState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: AppSpacing.xxl),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: _fetch,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }

}
