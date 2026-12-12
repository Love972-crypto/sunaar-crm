import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// Shared row-wise settings surface for compact admin/config pages.
///
/// Pages provide the data, controls, and callbacks; this widget family owns the
/// consistent row shell, responsive stacking, borders, and spacing.
class SettingsListSection extends StatelessWidget {
  const SettingsListSection({
    super.key,
    required this.title,
    required this.icon,
    required this.children,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final IconData icon;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: clayEnabled
          ? clay.raisedDecoration()
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Row(
              children: [
                _SettingsIconTile(icon: icon),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            subtitle!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                              height: 1.25,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, thickness: 1, color: colors.softBorder),
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0)
              Divider(height: 1, thickness: 1, color: colors.softBorder),
            children[i],
          ],
        ],
      ),
    );
  }
}

class SettingsListInfoRow extends StatelessWidget {
  const SettingsListInfoRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.accent = AppColors.primary,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return _SettingsListRowFrame(
      icon: icon,
      title: title,
      subtitle: subtitle,
      accent: accent,
    );
  }
}

class SettingsListSwitchRow extends StatelessWidget {
  const SettingsListSwitchRow({
    super.key,
    required this.value,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.enabled,
    required this.onChanged,
  });

  final bool value;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool enabled;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: enabled ? () => onChanged(!value) : null,
        child: _SettingsListRowFrame(
          icon: icon,
          title: title,
          subtitle: subtitle,
          accent: value ? AppColors.primary : context.colors.fieldIconIdle,
          trailing: Switch(
            value: value,
            activeThumbColor: AppColors.primary,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onChanged: enabled ? onChanged : null,
          ),
        ),
      ),
    );
  }
}

class SettingsListFieldRow extends StatelessWidget {
  const SettingsListFieldRow({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.field,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget field;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final stack = constraints.maxWidth < 680;
        final text = _SettingsRowText(title: title, subtitle: subtitle);
        final iconTile = _SettingsIconTile(icon: icon);
        if (stack) {
          return Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    iconTile,
                    const SizedBox(width: AppSpacing.md),
                    Expanded(child: text),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                field,
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              iconTile,
              const SizedBox(width: AppSpacing.md),
              Expanded(child: text),
              const SizedBox(width: AppSpacing.lg),
              SizedBox(width: 260, child: field),
            ],
          ),
        );
      },
    );
  }
}

class SettingsListActionRow extends StatelessWidget {
  const SettingsListActionRow({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 680;
        return Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: compact
              ? child
              : Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(width: 260, child: child),
                ),
        );
      },
    );
  }
}

class _SettingsListRowFrame extends StatelessWidget {
  const _SettingsListRowFrame({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.trailing,
    this.accent = AppColors.primary,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget? trailing;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _SettingsIconTile(icon: icon, accent: accent),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: _SettingsRowText(title: title, subtitle: subtitle),
          ),
          if (trailing != null) ...[
            const SizedBox(width: AppSpacing.lg),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _SettingsRowText extends StatelessWidget {
  const _SettingsRowText({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 14,
            fontWeight: FontWeight.w800,
            letterSpacing: 0,
          ),
        ),
        const SizedBox(height: 3),
        Text(
          subtitle,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 12.5,
            height: 1.35,
          ),
        ),
      ],
    );
  }
}

class _SettingsIconTile extends StatelessWidget {
  const _SettingsIconTile({
    required this.icon,
    this.accent = AppColors.primary,
  });

  final IconData icon;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final clayEnabled = context.isHrmsClay;
    final iconInk = clayEnabled
        ? context.hrmsClay.semanticInk(
            accent,
            background: context.hrmsClay.semanticSurface(accent),
          )
        : accent;
    return Container(
      width: 36,
      height: 36,
      alignment: Alignment.center,
      decoration: clayEnabled
          ? context.hrmsClay.raisedDecoration(
              accent: accent,
              compact: true,
              radius: AppRadius.md,
            )
          : BoxDecoration(
              color: accent.withValues(
                alpha: context.colors.isDark ? 0.22 : 0.10,
              ),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: accent.withValues(alpha: 0.16)),
            ),
      child: Icon(icon, size: 19, color: iconInk),
    );
  }
}
