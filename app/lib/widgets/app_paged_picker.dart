import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';

import '../core/responsive.dart';
import '../core/theme.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';
import 'paged_list_view.dart';

typedef AppPagedPickerFetcher<T> =
    Future<PagedResult<T>> Function(
      String search,
      int page,
      int limit,
      CancelToken cancelToken,
    );

typedef AppPagedPickerErrorReporter =
    void Function(Object error, StackTrace stackTrace, Duration elapsed);

/// Opens a compact, server-paged searchable picker.
///
/// The picker never downloads a complete organisation catalogue up front. It
/// requests exactly [pageSize] rows, cancels superseded searches, appends the
/// next page near the end of the list, and keeps an explicit close action
/// available in loading, empty, error, and success states.
Future<T?> showAppPagedPicker<T>(
  BuildContext context, {
  required String title,
  required String searchLabel,
  required String searchHint,
  required AppPagedPickerFetcher<T> fetch,
  required Object Function(T item) itemKey,
  required String Function(T item) titleFor,
  String? Function(T item)? subtitleFor,
  bool Function(T item)? isEnabled,
  String disabledHint = 'Already selected',
  String emptyTitle = 'No records available',
  String emptyMessage = 'No records are available in your current scope.',
  String noResultsTitle = 'No matching records',
  String noResultsMessage = 'Try a different search.',
  IconData leadingIcon = Icons.search_rounded,
  int pageSize = 50,
  AppPagedPickerErrorReporter? onError,
  String debugId = 'app-paged-picker',
}) => showAppFormDialog<T>(
  context,
  child: AppPagedPicker<T>(
    title: title,
    searchLabel: searchLabel,
    searchHint: searchHint,
    fetch: fetch,
    itemKey: itemKey,
    titleFor: titleFor,
    subtitleFor: subtitleFor,
    isEnabled: isEnabled,
    disabledHint: disabledHint,
    emptyTitle: emptyTitle,
    emptyMessage: emptyMessage,
    noResultsTitle: noResultsTitle,
    noResultsMessage: noResultsMessage,
    leadingIcon: leadingIcon,
    pageSize: pageSize,
    onError: onError,
    debugId: debugId,
  ),
);

class AppPagedPicker<T> extends StatefulWidget {
  const AppPagedPicker({
    super.key,
    required this.title,
    required this.searchLabel,
    required this.searchHint,
    required this.fetch,
    required this.itemKey,
    required this.titleFor,
    this.subtitleFor,
    this.isEnabled,
    this.disabledHint = 'Already selected',
    this.emptyTitle = 'No records available',
    this.emptyMessage = 'No records are available in your current scope.',
    this.noResultsTitle = 'No matching records',
    this.noResultsMessage = 'Try a different search.',
    this.leadingIcon = Icons.search_rounded,
    this.pageSize = 50,
    this.onError,
    this.debugId = 'app-paged-picker',
  }) : assert(pageSize > 0);

  final String title;
  final String searchLabel;
  final String searchHint;
  final AppPagedPickerFetcher<T> fetch;
  final Object Function(T item) itemKey;
  final String Function(T item) titleFor;
  final String? Function(T item)? subtitleFor;
  final bool Function(T item)? isEnabled;
  final String disabledHint;
  final String emptyTitle;
  final String emptyMessage;
  final String noResultsTitle;
  final String noResultsMessage;
  final IconData leadingIcon;
  final int pageSize;
  final AppPagedPickerErrorReporter? onError;
  final String debugId;

  @override
  State<AppPagedPicker<T>> createState() => _AppPagedPickerState<T>();
}

class _AppPagedPickerState<T> extends State<AppPagedPicker<T>> {
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  final List<T> _items = [];
  Timer? _debounce;
  CancelToken? _cancelToken;
  Object? _error;
  int _page = 1;
  int _total = 0;
  int _requestSequence = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;

  bool get _hasMore => _items.length < _total;
  bool get _hasSearch => _searchController.text.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load(reset: true);
    });
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _cancelToken?.cancel('picker_disposed');
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String _) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) _load(reset: true);
    });
  }

  void _onScroll() {
    if (!_scrollController.hasClients || !_hasMore) return;
    if (_scrollController.position.extentAfter <= 320 &&
        !_loading &&
        !_loadingMore &&
        !_loadMoreFailed &&
        _error == null) {
      _load();
    }
  }

  Future<void> _load({bool reset = false}) async {
    if (!reset && (_loading || _loadingMore || !_hasMore)) return;
    final requestId = ++_requestSequence;
    _cancelToken?.cancel('picker_request_superseded');
    final token = CancelToken();
    _cancelToken = token;
    final stopwatch = Stopwatch()..start();
    if (reset) {
      setState(() {
        _loading = true;
        _loadingMore = false;
        _loadMoreFailed = false;
        _error = null;
        _page = 1;
        _total = 0;
        _items.clear();
      });
    } else {
      setState(() {
        _loadingMore = true;
        _loadMoreFailed = false;
      });
    }
    try {
      final targetPage = reset ? 1 : _page + 1;
      final result = await widget.fetch(
        _searchController.text.trim(),
        targetPage,
        widget.pageSize,
        token,
      );
      if (!mounted || requestId != _requestSequence || token.isCancelled) {
        return;
      }
      setState(() {
        final seen = <Object>{for (final item in _items) widget.itemKey(item)};
        var added = 0;
        for (final item in result.items) {
          if (seen.add(widget.itemKey(item))) {
            _items.add(item);
            added++;
          }
        }
        _page = targetPage;
        _total = math.max(result.total, _items.length);
        if (result.items.isEmpty || (!reset && added == 0)) {
          _total = _items.length;
        }
        _loading = false;
        _loadingMore = false;
        _loadMoreFailed = false;
        _error = null;
      });
    } on DioException catch (error, stackTrace) {
      if (CancelToken.isCancel(error)) return;
      _handleFailure(error, stackTrace, reset, stopwatch.elapsed);
    } catch (error, stackTrace) {
      _handleFailure(error, stackTrace, reset, stopwatch.elapsed);
    } finally {
      stopwatch.stop();
      if (identical(_cancelToken, token)) _cancelToken = null;
    }
  }

  void _handleFailure(
    Object error,
    StackTrace stackTrace,
    bool reset,
    Duration elapsed,
  ) {
    widget.onError?.call(error, stackTrace, elapsed);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadingMore = false;
      if (reset && _items.isEmpty) {
        _error = error;
      } else {
        _loadMoreFailed = true;
      }
    });
  }

  void _close() => Navigator.of(context, rootNavigator: true).pop();

  void _select(T item) {
    if (widget.isEnabled?.call(item) == false) return;
    Navigator.of(context, rootNavigator: true).pop(item);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final height = math.min(constraints.maxHeight, 600.0);
        return SizedBox(
          height: height,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textPrimary,
                          fontSize: context.sectionTitleSize,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      key: ValueKey('${widget.debugId}-close'),
                      tooltip: 'Close',
                      onPressed: _close,
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
                child: AppTextField(
                  key: ValueKey('${widget.debugId}-search'),
                  controller: _searchController,
                  label: widget.searchLabel,
                  hint: widget.searchHint,
                  icon: Icons.search_rounded,
                  textInputAction: TextInputAction.search,
                  onChanged: _onSearchChanged,
                  onSubmitted: (_) {
                    _debounce?.cancel();
                    _load(reset: true);
                  },
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Expanded(child: _body()),
            ],
          ),
        );
      },
    );
  }

  Widget _body() {
    if (_loading && _items.isEmpty) {
      return const BrandLoadingView();
    }
    if (_error != null && _items.isEmpty) {
      return EmptyState(
        embedded: true,
        icon: Icons.cloud_off_outlined,
        title: 'Records could not load',
        message: 'Check your connection and retry.',
        actionLabel: 'Retry',
        onAction: () => _load(reset: true),
      );
    }
    if (_items.isEmpty) {
      return EmptyState(
        embedded: true,
        title: _hasSearch ? widget.noResultsTitle : widget.emptyTitle,
        message: _hasSearch ? widget.noResultsMessage : widget.emptyMessage,
      );
    }
    return Scrollbar(
      controller: _scrollController,
      child: ListView.separated(
        key: ValueKey('${widget.debugId}-list'),
        controller: _scrollController,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          0,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        itemCount: _items.length + (_hasMore || _loadMoreFailed ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.sm),
        itemBuilder: (context, index) {
          if (index >= _items.length) return _footer();
          return _row(_items[index]);
        },
      ),
    );
  }

  Widget _row(T item) {
    final enabled = widget.isEnabled?.call(item) ?? true;
    final subtitle = widget.subtitleFor?.call(item)?.trim();
    return Semantics(
      button: true,
      enabled: enabled,
      label: widget.titleFor(item),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: enabled ? () => _select(item) : null,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Ink(
            decoration: BoxDecoration(
              color: enabled
                  ? context.colors.surface
                  : context.colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.colors.border),
            ),
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              children: [
                Icon(
                  widget.leadingIcon,
                  color: enabled
                      ? AppColors.primary
                      : context.colors.textTertiary,
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.titleFor(item),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: enabled
                              ? context.colors.textPrimary
                              : context.colors.textSecondary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (subtitle != null && subtitle.isNotEmpty) ...[
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.colors.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                if (enabled)
                  const Icon(Icons.chevron_right_rounded)
                else
                  Tooltip(
                    message: widget.disabledHint,
                    child: Icon(
                      Icons.check_circle_outline_rounded,
                      color: context.colors.textTertiary,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _footer() {
    if (_loadMoreFailed) {
      return Center(
        child: TextButton.icon(
          onPressed: () => _load(),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Retry'),
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.all(AppSpacing.md),
      child: Center(child: BrandLoadingView(size: 28)),
    );
  }
}
