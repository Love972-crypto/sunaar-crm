import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/leave_type.dart';
import '../../services/leave_type_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/leave_assignment_sheet.dart';
import '../../widgets/leave_type_catalog.dart';
import '../../widgets/leave_type_form_dialog.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

/// The page-level header inset — carries `context.workforceHeaderPadding`
/// (the shared W4/W5 body contract, banded by `anvBandFor` at 600/1024).
/// Tests read the gutter through this key.
const Key leaveTypesHeaderKey = ValueKey<String>('leave-types-header');

/// The scrolling policy list under that header — `context.workforceBodyPadding`
/// (the header already spent the top pad, so this inset starts at 0 on top).
const Key leaveTypesBodyKey = ValueKey<String>('leave-types-body');

/// HR Config → Leave Types — the company's current leave policy.
/// Active policies own the default surface; archived templates/history stay in
/// one collapsed disclosure. Archive preserves every request/payroll record;
/// permanent delete is server-authorized only for a genuinely unused type.
class LeaveTypesPage extends StatefulWidget {
  const LeaveTypesPage({super.key});

  @override
  State<LeaveTypesPage> createState() => _LeaveTypesPageState();
}

class _LeaveTypesPageState extends State<LeaveTypesPage> {
  List<LeaveType> _activeItems = const [];
  List<LeaveType> _archivedItems = const [];
  bool _showArchived = false;
  bool _loading = true;
  bool _archivedLoading = true;
  bool _hasActiveSnapshot = false;
  bool _hasArchivedSnapshot = false;
  String? _error;
  String? _activeRefreshError;
  String? _archivedLoadError;
  bool _didInit = false;
  int _reqSeq = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInit) {
      _didInit = true;
      _fetch();
    }
  }

  Future<void> _fetch() async {
    final reqId = ++_reqSeq;
    setState(() {
      _loading = true;
      _archivedLoading = true;
      _error = null;
      _activeRefreshError = null;
      _archivedLoadError = null;
    });
    final api = context.read<LeaveTypeApi>();
    await Future.wait([
      _loadList(api, active: true).then((active) {
        if (!mounted || reqId != _reqSeq) return;
        final keptStaleActive = active.data == null && _hasActiveSnapshot;
        setState(() {
          _loading = false;
          if (active.data != null) {
            _activeItems = active.data!;
            _hasActiveSnapshot = true;
            _activeRefreshError = null;
            _error = null;
          } else if (_hasActiveSnapshot) {
            _activeRefreshError = _loadError(active.error);
            _error = null;
          } else {
            _activeRefreshError = null;
            _error = _loadError(active.error);
          }
        });
        if (keptStaleActive) {
          AppSnack.warning(
            context,
            'Showing the last loaded policies. Retry when the connection is ready.',
          );
        }
      }),
      _loadList(api, active: false).then((archived) {
        if (!mounted || reqId != _reqSeq) return;
        setState(() {
          _archivedLoading = false;
          if (archived.data != null) {
            _archivedItems = archived.data!;
            _hasArchivedSnapshot = true;
            _archivedLoadError = null;
          } else {
            _archivedLoadError = _hasArchivedSnapshot
                ? 'Archived policies could not refresh.'
                : 'Archived policies are temporarily unavailable.';
          }
        });
      }),
    ]);
  }

  Future<_LeaveTypeListLoad> _loadList(
    LeaveTypeApi api, {
    required bool active,
  }) async {
    try {
      return _LeaveTypeListLoad.success(await api.list(active: active));
    } catch (error) {
      return _LeaveTypeListLoad.failure(error);
    }
  }

  String _loadError(Object? error) => error is DioException
      ? _errMsg(error)
      : 'Could not load leave types. Please try again.';

  String _errMsg(DioException error) {
    final code = error.response?.data is Map
        ? error.response!.data['error']?.toString()
        : null;
    if (code == 'leave_policy_not_migrated') {
      return 'Leave setup is temporarily unavailable. Ask support to finish the leave-policy update.';
    }
    if (error.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to leave-type settings.';
    }
    if (error.type == DioExceptionType.connectionError ||
        error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Please try again.';
    }
    return 'Could not load leave types. Please try again.';
  }

  Future<void> _openAdd() async {
    final message = await showAddLeaveTypeDialog(context);
    if (message != null && mounted) {
      AppSnack.success(context, message);
      await _fetch();
    }
  }

  Future<void> _openEdit(LeaveType type) async {
    final message = await showEditLeaveTypeDialog(context, type);
    if (message != null && mounted) {
      AppSnack.success(context, message);
      await _fetch();
    }
  }

  Future<void> _openAssignments(LeaveType type) async {
    final changed = await showLeaveAssignmentSheet(context, leaveType: type);
    if (changed == true && mounted) await _fetch();
  }

  Future<void> _archive(LeaveType type) async {
    final pendingNote = type.pendingCount > 0
        ? ' Its ${type.pendingCount} pending request${type.pendingCount == 1 ? '' : 's'} can still be decided.'
        : '';
    final result = await showAppConfirm(
      context,
      title: 'Archive “${type.name}”?',
      message:
          'Employees can no longer apply for it and it is removed from active balance choices. '
          'Past leave stays on record.$pendingNote You can restore it anytime.',
      confirmLabel: 'Archive',
      cancelLabel: 'Cancel',
      danger: true,
      icon: Icons.archive_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.runLoading(
        () => context.read<LeaveTypeApi>().deactivate(type.id),
      );
      if (!mounted) return;
      AppSnack.success(context, '“${type.name}” archived.');
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not archive this leave type. Please try again.',
      );
    }
  }

  Future<void> _restore(LeaveType type) async {
    try {
      await context.runLoading(
        () => context.read<LeaveTypeApi>().reactivate(type.id),
      );
      if (!mounted) return;
      AppSnack.success(context, '“${type.name}” restored.');
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not restore this leave type. Please try again.',
      );
    }
  }

  Future<void> _deletePermanently(LeaveType type) async {
    final result = await showAppConfirm(
      context,
      title: 'Delete “${type.name}” permanently?',
      message:
          'This permanently removes the unused leave type. '
          'It cannot be restored.',
      confirmLabel: 'Delete permanently',
      cancelLabel: 'Cancel',
      danger: true,
      icon: Icons.delete_forever_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.runLoading(
        () => context.read<LeaveTypeApi>().deletePermanently(type.id),
      );
      if (!mounted) return;
      AppSnack.success(context, '“${type.name}” permanently deleted.');
      await _fetch();
    } on DioException catch (error) {
      if (!mounted) return;
      final code = error.response?.data is Map
          ? error.response!.data['error']?.toString()
          : null;
      final message = switch (code) {
        'leave_type_has_history' =>
          'This type now has linked leave history, so it was kept safely.',
        'leave_type_must_be_archived' =>
          'Archive this leave type before deleting it permanently.',
        'system_leave_type' =>
          'This system policy is required by payroll and cannot be deleted.',
        'leave_delete_safety_not_ready' =>
          'Deletion is temporarily unavailable while leave data is being verified.',
        _ => 'Could not delete this leave type. Please try again.',
      };
      AppSnack.error(context, message);
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not delete this leave type. Please try again.',
      );
      await _fetch();
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = const {
      'super_admin',
      'admin',
    }.contains(context.watch<AppState>().currentUser?.role);
    return AppShell(
      activeNav: 'leave-types',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(canWrite),
          Expanded(child: _body(canWrite)),
        ],
      ),
    );
  }

  // Page gutter: the shared W4/W5 body contract — `workforceHeaderPadding`
  // here, `workforceBodyPadding` on the list below, so the header and the
  // policy cards sit on ONE inset (28/24/28/16 from 600 up, 16/16/16/12 on a
  // phone). The old header inset was `context.pageHeaderPadding`, which bands
  // on `useMobileNav` (900) — wrong on both sides of the contract's 600 and
  // 1024 edges. Figma Leave types Desktop `99:837` / DARK `103:2959`, Tablet
  // `101:2577`, Mobile `102:2630` / DARK `103:3781`.
  Widget _header(bool canWrite) => Padding(
    key: leaveTypesHeaderKey,
    padding: context.workforceHeaderPadding,
    child: PageHeaderRow(
      title: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Text(
              'Leave Types',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: context.pageTitleSize,
                fontWeight: FontWeight.w800,
                color: context.colors.textPrimary,
              ),
            ),
          ),
          if (_error == null && _hasActiveSnapshot) ...[
            const SizedBox(width: AppSpacing.md),
            AppChip(
              label: '${_activeItems.length} active',
              variant: AppChipVariant.info,
              dense: true,
            ),
          ],
        ],
      ),
      actions: [
        if (canWrite)
          AppButton(
            label: 'Add leave type',
            icon: Icons.add,
            forceIconOnly: context.isCompact,
            onPressed: _openAdd,
          ),
      ],
    ),
  );

  Widget _body(bool canWrite) {
    if (_loading && !_hasActiveSnapshot) {
      return const BrandLoadingView();
    }
    if (_error != null) return _errorState(_error!);
    if (_activeItems.isEmpty &&
        _archivedItems.isEmpty &&
        _activeRefreshError == null &&
        _archivedLoadError == null &&
        !_archivedLoading) {
      return Center(
        child: EmptyState(
          title: 'No leave types yet',
          message: 'Add only the leave policies your company actually uses.',
          actionLabel: canWrite ? 'Add your first leave type' : null,
          onAction: canWrite ? _openAdd : null,
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        key: leaveTypesBodyKey,
        physics: const AlwaysScrollableScrollPhysics(),
        // The header above already spent the top pad and the gap below itself,
        // so the list starts flush under it.
        padding: context.workforceBodyPadding,
        children: [
          if (_activeRefreshError != null) ...[
            AppButton(
              label: 'Could not refresh policies · Retry',
              icon: Icons.refresh_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: _fetch,
            ),
            const SizedBox(height: AppSpacing.lg),
          ],
          if (_activeItems.isEmpty)
            EmptyState(
              title: 'No active leave types',
              message:
                  'Create a policy for your company, or open Archived to restore one.',
              actionLabel: canWrite ? 'Add leave type' : null,
              onAction: canWrite ? _openAdd : null,
              embedded: true,
            )
          else
            for (var index = 0; index < _activeItems.length; index++) ...[
              _catalogCard(_activeItems[index], index, canWrite),
              if (index != _activeItems.length - 1)
                const SizedBox(height: AppSpacing.md),
            ],
          if (_archivedItems.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            LeaveTypeArchiveDisclosure(
              count: _archivedItems.length,
              expanded: _showArchived,
              onToggle: () => setState(() => _showArchived = !_showArchived),
              children: [
                for (var index = 0; index < _archivedItems.length; index++)
                  _catalogCard(_archivedItems[index], index, canWrite),
              ],
            ),
          ],
          if (_archivedLoading && _archivedItems.isEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Loading archived policies',
              icon: Icons.archive_outlined,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              loading: true,
              keepLabelOnMobile: true,
              onPressed: null,
            ),
          ],
          if (_archivedLoadError != null) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: '${_archivedLoadError!} Retry',
              icon: Icons.refresh_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: _fetch,
            ),
          ],
        ],
      ),
    );
  }

  Widget _catalogCard(LeaveType type, int index, bool canWrite) {
    final card = LeaveTypeCatalogCard(
      type: type,
      canWrite: canWrite,
      onEdit: canWrite && !_isSystemType(type) ? () => _openEdit(type) : null,
      onManageAssignments: canWrite ? () => _openAssignments(type) : null,
      onArchive: canWrite && type.isActive ? () => _archive(type) : null,
      onRestore: canWrite && !type.isActive ? () => _restore(type) : null,
      onDelete: canWrite && type.canDelete && !_isSystemType(type)
          ? () => _deletePermanently(type)
          : null,
    );
    final media = MediaQuery.maybeOf(context);
    if (media?.disableAnimations == true ||
        media?.accessibleNavigation == true) {
      return card;
    }
    return card
        .animate()
        .fadeIn(
          duration: AppDuration.entrance,
          delay: (index.clamp(0, 8) * 70).ms,
        )
        .slideY(
          begin: 0.08,
          end: 0,
          duration: AppDuration.entrance,
          delay: (index.clamp(0, 8) * 70).ms,
          curve: AppCurve.standard,
        );
  }

  bool _isSystemType(LeaveType type) => type.key.toUpperCase() == 'COMP_OFF';

  Widget _errorState(String message) => ListView(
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

class _LeaveTypeListLoad {
  const _LeaveTypeListLoad._({this.data, this.error});

  factory _LeaveTypeListLoad.success(List<LeaveType> data) =>
      _LeaveTypeListLoad._(data: data);

  factory _LeaveTypeListLoad.failure(Object error) =>
      _LeaveTypeListLoad._(error: error);

  final List<LeaveType>? data;
  final Object? error;
}
