import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../pages/landing/landing_style.dart';
import 'field_label.dart';

/// A premium text field with depth: a soft resting shadow that lifts into an
/// indigo focus glow, an animated prefix-icon tint, and the brand focus border.
/// Drop-in replacement for a themed [TextFormField] across the light app.
///
/// [dark] restyles it for the dark "premium glow" auth surface (signup wizard) —
/// glass fill, glowPurple focus, light text — while keeping the underlying
/// [TextFormField] + validator path intact. Default `false` keeps the light look.
class AppTextField extends StatefulWidget {
  const AppTextField({
    super.key,
    required this.controller,
    required this.label,
    this.icon,
    this.hint,
    this.helper,
    this.helperBelowField = false,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.obscureText = false,
    this.minLines,
    this.maxLines = 1,
    this.alignLabelWithHint = false,
    this.suffixIcon,
    this.onSubmitted,
    this.onChanged,
    this.validator,
    this.errorText,
    this.autofillHints,
    this.inputFormatters,
    this.autofocus = false,
    this.enabled = true,
    this.readOnly = false,
    this.onTap,
    this.dark = false,
  });

  final TextEditingController controller;
  final String label;
  final IconData? icon;
  final String? hint;
  final String? helper;

  /// Compatibility flag retained for existing callers. Persistent descriptive
  /// copy is no longer painted below authenticated fields; [helper] is folded
  /// into the in-field hint instead. Validation errors still render below the
  /// control because they are actionable, transient feedback.
  final bool helperBelowField;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final bool obscureText;
  final int? minLines;
  final int maxLines;

  /// Top-aligns the label/hint for multi-line fields (so it doesn't sit
  /// vertically-centred in a tall box). No effect on single-line fields.
  final bool alignLabelWithHint;
  final Widget? suffixIcon;
  final ValueChanged<String>? onSubmitted;
  final ValueChanged<String>? onChanged;
  final String? Function(String?)? validator;

  /// Direct, actionable validation feedback for callers that do not own a
  /// surrounding [Form] (for example compact dialogs and bottom sheets).
  /// Descriptive guidance still belongs in [hint] or [helper].
  final String? errorText;
  final Iterable<String>? autofillHints;
  final List<TextInputFormatter>? inputFormatters;
  final bool autofocus;
  final bool enabled;
  final bool readOnly;
  final VoidCallback? onTap;
  final bool dark;

  @override
  State<AppTextField> createState() => _AppTextFieldState();
}

class _AppTextFieldState extends State<AppTextField> {
  final FocusNode _node = FocusNode();
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _node.addListener(() {
      if (_node.hasFocus != _focused) {
        setState(() => _focused = _node.hasFocus);
      }
    });
  }

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  // Dark-surface outline borders (only applied when widget.dark).
  static OutlineInputBorder _darkBorder(Color c, [double w = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: BorderSide(color: c, width: w),
      );

  @override
  Widget build(BuildContext context) {
    final dark = widget.dark;
    final colors = context.colors;
    final clayEnabled = !dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayFocusInk = clay.semanticInk(
      AppColors.primary,
      background: clay.recessed,
    );
    final iconColor = dark
        ? (_focused ? LandingStyle.glowPurple : LandingStyle.textMuted)
        : (_focused
              ? (clayEnabled ? clayFocusInk : AppColors.primary)
              : colors.fieldIconIdle);
    final fill = dark
        ? LandingStyle.glassFill
        : (clayEnabled ? clay.recessed : colors.fieldFill);
    final helper = widget.helper?.trim();
    final effectiveHint = helper != null && helper.isNotEmpty
        ? helper
        : widget.hint;
    final field = AnimatedContainer(
      duration: AppDuration.fieldFocus,
      curve: AppCurve.standard,
      decoration: clayEnabled
          ? clay.recessedDecoration(
              focused: _focused,
              focusColor: clayFocusInk,
              drawBorder: false,
            )
          : BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(AppRadius.md),
              boxShadow: dark
                  ? null
                  : (_focused ? AppShadow.fieldFocus : _restShadow),
            ),
      child: TextFormField(
        controller: widget.controller,
        focusNode: _node,
        autofocus: widget.autofocus,
        enabled: widget.enabled,
        readOnly: widget.readOnly,
        onTap: widget.onTap,
        keyboardType: widget.keyboardType,
        textInputAction: widget.textInputAction,
        textCapitalization: widget.textCapitalization,
        obscureText: widget.obscureText,
        minLines: widget.obscureText ? 1 : widget.minLines,
        maxLines: widget.obscureText ? 1 : widget.maxLines,
        onFieldSubmitted: widget.onSubmitted,
        onChanged: widget.onChanged,
        validator: widget.validator,
        autofillHints: widget.autofillHints,
        inputFormatters: widget.inputFormatters,
        cursorColor: dark
            ? LandingStyle.glowPurple
            : (clayEnabled ? clayFocusInk : null),
        style: TextStyle(
          color: dark ? LandingStyle.textPrimary : colors.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
        decoration: InputDecoration(
          // [FieldLabel] owns the persistent label above this control; the
          // in-field copy is guidance only and never notches the perimeter.
          alignLabelWithHint: widget.alignLabelWithHint,
          // Match the searchable-select padding so text + dropdowns line up edge-to-edge.
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 18,
            vertical: AppSpacing.lg,
          ),
          hintText: effectiveHint,
          hintStyle: TextStyle(
            color: dark ? LandingStyle.textMuted : colors.hintText,
          ),
          helperText: null,
          errorText: widget.errorText,
          errorStyle: dark
              ? const TextStyle(color: LandingStyle.dangerText)
              : null,
          filled: true,
          fillColor: fill,
          prefixIcon: widget.icon == null
              ? null
              : Icon(widget.icon, size: 20, color: iconColor),
          suffixIcon: widget.suffixIcon,
          // Dark surface needs explicit borders; light relies on the app theme.
          enabledBorder: dark
              ? _darkBorder(LandingStyle.glassBorder)
              : (clayEnabled ? _darkBorder(clay.border) : null),
          focusedBorder: dark
              ? _darkBorder(
                  LandingStyle.glowPurple.withValues(alpha: 0.85),
                  1.5,
                )
              : (clayEnabled ? _darkBorder(clayFocusInk, 1.5) : null),
          errorBorder: dark ? _darkBorder(LandingStyle.dangerBorder) : null,
          focusedErrorBorder: dark
              ? _darkBorder(LandingStyle.dangerText, 1.5)
              : null,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        FieldLabel(widget.label, dark: dark),
        field,
      ],
    );
  }

  static const _restShadow = [
    BoxShadow(color: Color(0x08101828), blurRadius: 10, offset: Offset(0, 3)),
  ];
}
