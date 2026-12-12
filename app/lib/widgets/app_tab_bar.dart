import 'package:flutter/material.dart';

import '../core/theme.dart';

/// One tab in [AppTabBar].
///
/// [count] is optional and renders as a small pill after the label. Pass it only when the number is
/// a real, server-truthful figure for what that tab would show — a count that disagrees with the
/// rows behind it is worse than no count.
class AppTab {
  const AppTab({required this.key, required this.label, this.count});

  final String key;
  final String label;
  final int? count;
}

/// The app's ONE tab bar.
///
/// Five pages (Tasks, Call Report, Customer Detail, Sync Health, Employee 360) had each hand-rolled
/// the same `TabBar(isScrollable: true, labelColor: primary, indicatorColor: primary, …)` block,
/// which is exactly the page-local clone the design system forbids. This is that styling, once.
///
/// Behaviour that is deliberate:
///  • **Always scrollable, start-aligned.** The same widget serves 320px and 1440px; on a phone the
///    tabs scroll sideways instead of cramping, which is what §10.1 asks for.
///  • **Counts never change the bar's presence.** A zero count still renders its tab, so the row
///    does not gain and lose tabs as filters change — that is the "UI jumping" §14.2 forbids.
///  • **No page-local sizes.** 14sp labels sit under the authenticated 16sp cap (§2.6).
class AppTabBar extends StatelessWidget {
  const AppTabBar({
    super.key,
    required this.controller,
    required this.tabs,
    this.showCounts = true,
  });

  final TabController controller;
  final List<AppTab> tabs;

  /// When false the count pills are hidden but the labels are unchanged — used while counts are
  /// still loading, so the bar keeps its position instead of resizing when they arrive.
  final bool showCounts;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return TabBar(
      controller: controller,
      isScrollable: true,
      tabAlignment: TabAlignment.start,
      labelColor: AppColors.primary,
      unselectedLabelColor: colors.textSecondary,
      indicatorColor: AppColors.primary,
      indicatorWeight: 2.5,
      dividerColor: colors.border,
      dividerHeight: 1,
      labelStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
      unselectedLabelStyle: const TextStyle(
        fontWeight: FontWeight.w500,
        fontSize: 14,
      ),
      tabs: [
        for (var i = 0; i < tabs.length; i += 1)
          Tab(
            child: _TabLabel(
              tab: tabs[i],
              selected: controller.index == i,
              showCount: showCounts && tabs[i].count != null,
            ),
          ),
      ],
    );
  }
}

class _TabLabel extends StatelessWidget {
  const _TabLabel({
    required this.tab,
    required this.selected,
    required this.showCount,
  });

  final AppTab tab;
  final bool selected;
  final bool showCount;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    if (!showCount) return Text(tab.label);
    // The pill inherits the tab's own selected/unselected ink so it can never look like a separate
    // control the user could press.
    final ink = selected ? AppColors.primary : colors.textSecondary;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: Text(tab.label, overflow: TextOverflow.ellipsis)),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
          decoration: BoxDecoration(
            color: ink.withValues(alpha: selected ? 0.14 : 0.10),
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            '${tab.count}',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: ink,
            ),
          ),
        ),
      ],
    );
  }
}
