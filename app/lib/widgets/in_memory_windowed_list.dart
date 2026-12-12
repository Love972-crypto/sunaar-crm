import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'app_button.dart';

/// Imperative reset handle for a bounded, already-loaded compact registry.
///
/// Use this after refreshes and mutations even when the resulting records are
/// value-equal to the previous snapshot. Search/filter changes should also be
/// represented by the widget's [refreshKey].
class InMemoryWindowController extends ChangeNotifier {
  void reset() => notifyListeners();
}

typedef InMemoryWindowBuilder<T> =
    Widget Function(
      BuildContext context,
      List<T> visibleItems,
      bool hasMore,
      VoidCallback loadMore,
    );

/// Keeps an intentionally bounded, already-loaded registry from mounting every
/// compact card at once. The first 50 records are revealed by default, then the
/// shared Load more action reveals the next window.
///
/// This is the in-memory counterpart to [PagedListView]: it never fetches or
/// invents server pages and therefore must only be used when the complete set is
/// already loaded by the page's normal API/device read.
class InMemoryWindow<T> extends StatefulWidget {
  const InMemoryWindow({
    super.key,
    required this.items,
    required this.builder,
    this.refreshKey,
    this.controller,
    this.pageSize = 50,
  }) : assert(pageSize > 0);

  final List<T> items;
  final InMemoryWindowBuilder<T> builder;
  final Object? refreshKey;
  final InMemoryWindowController? controller;
  final int pageSize;

  @override
  State<InMemoryWindow<T>> createState() => _InMemoryWindowState<T>();
}

class _InMemoryWindowState<T> extends State<InMemoryWindow<T>> {
  late int _visibleCount;

  @override
  void initState() {
    super.initState();
    _visibleCount = widget.pageSize;
    widget.controller?.addListener(_reset);
  }

  @override
  void didUpdateWidget(covariant InMemoryWindow<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?.removeListener(_reset);
      widget.controller?.addListener(_reset);
    }
    if (oldWidget.refreshKey != widget.refreshKey ||
        oldWidget.pageSize != widget.pageSize) {
      _reset();
    }
  }

  @override
  void dispose() {
    widget.controller?.removeListener(_reset);
    super.dispose();
  }

  void _reset() {
    if (!mounted) return;
    setState(() => _visibleCount = widget.pageSize);
  }

  void _loadMore() {
    if (_visibleCount >= widget.items.length) return;
    setState(() {
      _visibleCount = math.min(
        _visibleCount + widget.pageSize,
        widget.items.length,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final count = math.min(_visibleCount, widget.items.length);
    final visible = widget.items.take(count).toList(growable: false);
    return widget.builder(
      context,
      visible,
      count < widget.items.length,
      _loadMore,
    );
  }
}

/// Standard compact list host for [InMemoryWindow].
class InMemoryWindowedListView<T> extends StatelessWidget {
  const InMemoryWindowedListView({
    super.key,
    required this.items,
    required this.itemBuilder,
    this.refreshKey,
    this.controller,
    this.pageSize = 50,
    this.padding,
    this.separatorHeight = AppSpacing.md,
    this.header,
    this.onRefresh,
  });

  final List<T> items;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final Object? refreshKey;
  final InMemoryWindowController? controller;
  final int pageSize;
  final EdgeInsetsGeometry? padding;
  final double separatorHeight;
  final Widget? header;
  final Future<void> Function()? onRefresh;

  @override
  Widget build(BuildContext context) {
    return InMemoryWindow<T>(
      items: items,
      refreshKey: refreshKey,
      controller: controller,
      pageSize: pageSize,
      builder: (context, visible, hasMore, loadMore) {
        final headerOffset = header == null ? 0 : 1;
        final footerCount = hasMore ? 1 : 0;
        final list = ListView.separated(
          key: const ValueKey('in-memory-window-list-view'),
          physics: const AlwaysScrollableScrollPhysics(),
          padding:
              padding ??
              const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                0,
                AppSpacing.lg,
                AppSpacing.xxl,
              ),
          itemCount: headerOffset + visible.length + footerCount,
          separatorBuilder: (_, _) => SizedBox(height: separatorHeight),
          itemBuilder: (context, index) {
            if (header != null && index == 0) return header!;
            final itemIndex = index - headerOffset;
            if (itemIndex >= visible.length) {
              return InMemoryWindowLoadMore(onPressed: loadMore);
            }
            return itemBuilder(context, visible[itemIndex], itemIndex);
          },
        );
        final refresh = onRefresh;
        return refresh == null
            ? list
            : RefreshIndicator(
                onRefresh: () async {
                  controller?.reset();
                  await refresh();
                },
                child: list,
              );
      },
    );
  }
}

/// Sliver variant used by pages that already own one [CustomScrollView].
class InMemoryWindowedSliverList<T> extends StatelessWidget {
  const InMemoryWindowedSliverList({
    super.key,
    required this.items,
    required this.itemBuilder,
    this.refreshKey,
    this.controller,
    this.pageSize = 50,
    this.separatorHeight = AppSpacing.md,
    this.padding = const EdgeInsets.only(bottom: AppSpacing.xxl),
  });

  final List<T> items;
  final Widget Function(BuildContext context, T item, int index) itemBuilder;
  final Object? refreshKey;
  final InMemoryWindowController? controller;
  final int pageSize;
  final double separatorHeight;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return InMemoryWindow<T>(
      items: items,
      refreshKey: refreshKey,
      controller: controller,
      pageSize: pageSize,
      builder: (context, visible, hasMore, loadMore) {
        final itemSlots = visible.isEmpty ? 0 : visible.length * 2 - 1;
        final childCount = itemSlots + (hasMore ? 2 : 0);
        return SliverPadding(
          key: const ValueKey('in-memory-window-sliver-list'),
          padding: padding,
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate((context, index) {
              if (index < itemSlots) {
                if (index.isOdd) return SizedBox(height: separatorHeight);
                final itemIndex = index ~/ 2;
                return itemBuilder(context, visible[itemIndex], itemIndex);
              }
              if (index == itemSlots) {
                return SizedBox(height: separatorHeight);
              }
              return InMemoryWindowLoadMore(onPressed: loadMore);
            }, childCount: childCount),
          ),
        );
      },
    );
  }
}

class InMemoryWindowLoadMore extends StatelessWidget {
  const InMemoryWindowLoadMore({super.key, required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Center(
        child: AppButton(
          key: const ValueKey('in-memory-window-load-more'),
          label: 'Load more',
          icon: Icons.expand_more_rounded,
          variant: AppButtonVariant.secondary,
          keepLabelOnMobile: true,
          onPressed: onPressed,
        ),
      ),
    );
  }
}
