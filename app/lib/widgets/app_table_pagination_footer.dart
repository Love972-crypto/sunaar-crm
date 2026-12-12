import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Shared large-screen table footer pagination.
///
/// Keep this inside the table shell, immediately after the rows. Compact/mobile
/// list modes should use card/list load-more patterns instead of this footer.
class AppTablePaginationFooter extends StatelessWidget {
  const AppTablePaginationFooter({
    super.key,
    required this.page,
    required this.pageCount,
    required this.totalRecords,
    required this.onPageChanged,
  });

  final int page;
  final int pageCount;
  final int totalRecords;
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final safePageCount = pageCount < 1 ? 1 : pageCount;
    final currentPage = page < 1
        ? 1
        : page > safePageCount
        ? safePageCount
        : page;
    final firstDisabled = currentPage <= 1;
    final lastDisabled = currentPage >= safePageCount;

    final totalText = Text(
      'Total pages: $safePageCount | Records: $totalRecords',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
    );

    final controls = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _pagerButton(
          context,
          tooltip: 'First page',
          icon: Icons.first_page_rounded,
          disabled: firstDisabled,
          onTap: () => onPageChanged(1),
        ),
        _pagerButton(
          context,
          tooltip: 'Previous page',
          icon: Icons.chevron_left_rounded,
          disabled: firstDisabled,
          onTap: () => onPageChanged(currentPage - 1),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
          child: Text(
            'Page $currentPage',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0,
            ),
          ),
        ),
        _pagerButton(
          context,
          tooltip: 'Next page',
          icon: Icons.chevron_right_rounded,
          disabled: lastDisabled,
          onTap: () => onPageChanged(currentPage + 1),
        ),
        _pagerButton(
          context,
          tooltip: 'Last page',
          icon: Icons.last_page_rounded,
          disabled: lastDisabled,
          onTap: () => onPageChanged(safePageCount),
        ),
      ],
    );

    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.softBorder)),
      ),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth < 560) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                totalText,
                const SizedBox(height: AppSpacing.xs),
                Align(alignment: Alignment.centerRight, child: controls),
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: totalText),
              const SizedBox(width: AppSpacing.md),
              controls,
            ],
          );
        },
      ),
    );
  }

  Widget _pagerButton(
    BuildContext context, {
    required String tooltip,
    required IconData icon,
    required bool disabled,
    required VoidCallback onTap,
  }) {
    final colors = context.colors;
    return IconButton(
      tooltip: tooltip,
      icon: Icon(icon, size: 20),
      color: colors.textPrimary,
      disabledColor: colors.textTertiary,
      onPressed: disabled ? null : onTap,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
    );
  }
}
