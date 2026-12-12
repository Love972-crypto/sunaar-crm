import 'dart:async';

import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_search_field.dart';
import 'app_side_sheet.dart';
import 'asset_ui.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';

Future<bool?> showAssetLabelSheet(BuildContext context) =>
    showAppSideSheet<bool>(context, child: const AssetLabelSheet());

/// Server-paged serialized-asset picker used by the Register label action.
///
/// Selection is retained while the user searches or loads later pages. The
/// generated QR payload is still produced by the server and contains only the
/// opaque asset UUID; this picker never derives or embeds label data locally.
class AssetLabelSheet extends StatefulWidget {
  const AssetLabelSheet({super.key});

  @override
  State<AssetLabelSheet> createState() => _AssetLabelSheetState();
}

class _AssetLabelSheetState extends State<AssetLabelSheet> {
  final _search = TextEditingController();
  final _scroll = ScrollController();
  final _selected = <String, AssetRecord>{};
  Timer? _debounce;
  List<AssetRecord> _records = const [];
  int _page = 1;
  int _total = 0;
  int _requestSequence = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _saving = false;
  String? _error;

  bool get _hasMore => _records.length < _total;

  @override
  void initState() {
    super.initState();
    _search.addListener(_onSearchChanged);
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load(reset: true));
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search
      ..removeListener(_onSearchChanged)
      ..dispose();
    _scroll
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load(reset: true);
    });
  }

  void _onScroll() {
    if (!_hasMore || _loading || _loadingMore || !_scroll.hasClients) return;
    if (_scroll.position.extentAfter < 320) _load(reset: false);
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (!_hasMore || _loadingMore)) return;
    final requestId = ++_requestSequence;
    final nextPage = reset ? 1 : _page + 1;
    setState(() {
      _error = null;
      if (reset) {
        _loading = true;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final result = await context.read<AssetApi>().listAssets(
        search: _search.text.trim(),
        trackingMode: AssetTrackingMode.serialized.api,
        page: nextPage,
        limit: 50,
      );
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _records = reset ? result.data : [..._records, ...result.data];
        _page = nextPage;
        _total = result.total;
        _loading = false;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = 'Could not load serialized assets. Please retry.';
      });
    }
  }

  void _toggle(AssetRecord record, bool selected) {
    if (selected && _selected.length >= 200) {
      AppSnack.error(context, 'Select up to 200 labels per PDF.');
      return;
    }
    setState(() {
      if (selected) {
        _selected[record.id] = record;
      } else {
        _selected.remove(record.id);
      }
    });
  }

  Future<void> _download() async {
    if (_selected.isEmpty || _saving) return;
    setState(() => _saving = true);
    try {
      final bytes = await context.read<AssetApi>().labelsPdf(
        _selected.keys.toList(growable: false),
      );
      await saveBytes(
        name: 'Anvatrix-Asset-Labels',
        bytes: bytes,
        ext: 'pdf',
        mime: 'application/pdf',
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        '${_selected.length} asset label${_selected.length == 1 ? '' : 's'} downloaded.',
      );
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not generate labels. Please retry.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Print QR labels',
      onClose: () => Navigator.of(context).maybePop(),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                onPressed: _saving
                    ? null
                    : () => Navigator.of(context).maybePop(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: _selected.isEmpty
                    ? 'Select assets'
                    : 'Download (${_selected.length})',
                icon: Icons.picture_as_pdf_outlined,
                loading: _saving,
                keepLabelOnMobile: true,
                onPressed: _selected.isEmpty || _saving ? null : _download,
              ),
            ),
          ],
        ),
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.lg,
              AppSpacing.md,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppSearchField(
                  controller: _search,
                  hintText: 'Search asset code, type or branch',
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Only serialized assets are eligible. Selection is retained while you search (maximum 200 per PDF).',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (_loading && _records.isEmpty) return const BrandLoadingView();
    if (_error != null && _records.isEmpty) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Serialized assets could not load',
          message: _error!,
          actionLabel: 'Retry',
          onAction: () => _load(reset: true),
        ),
      );
    }
    if (_records.isEmpty) {
      return EmptyState(
        title: _search.text.trim().isEmpty
            ? 'No serialized assets yet'
            : 'No matching serialized assets',
        message: _search.text.trim().isEmpty
            ? 'Create serialized records before generating QR labels.'
            : 'Try a different asset code, type or branch.',
      );
    }
    return RefreshIndicator(
      onRefresh: () => _load(reset: true),
      child: ListView.separated(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.xxl,
        ),
        itemCount: _records.length + (_hasMore || _loadingMore ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
        itemBuilder: (context, index) {
          if (index == _records.length) {
            return const Padding(
              padding: EdgeInsets.all(AppSpacing.md),
              child: Center(child: CircularProgressIndicator()),
            );
          }
          return _AssetLabelChoice(
            record: _records[index],
            selected: _selected.containsKey(_records[index].id),
            onChanged: (value) => _toggle(_records[index], value),
          );
        },
      ),
    );
  }
}

class _AssetLabelChoice extends StatelessWidget {
  const _AssetLabelChoice({
    required this.record,
    required this.selected,
    required this.onChanged,
  });

  final AssetRecord record;
  final bool selected;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.colors.surface,
      shape: RoundedRectangleBorder(
        side: BorderSide(
          color: selected ? AppColors.primary : context.colors.border,
        ),
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      clipBehavior: Clip.antiAlias,
      child: CheckboxListTile(
        value: selected,
        onChanged: (value) => onChanged(value == true),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.xs,
        ),
        title: Text(
          record.assetCode,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: context.colors.textPrimary,
            fontWeight: FontWeight.w800,
          ),
        ),
        subtitle: Text(
          [record.assetTypeName, record.branchName]
              .whereType<String>()
              .where((value) => value.trim().isNotEmpty)
              .join(' · '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        secondary: AppChip(
          label: assetStatusLabel(record.operationalStatus),
          variant: assetStatusVariant(record.operationalStatus),
          dense: true,
        ),
      ),
    );
  }
}
