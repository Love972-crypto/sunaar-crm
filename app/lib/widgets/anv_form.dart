import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Adopted form primitives — the start of the **component-adoption track**
/// (`D-035`).
///
/// ## Why these exist rather than adopting `AppTextField` in place
///
/// `app_button.dart` is imported by **87** files, `app_searchable_select.dart`
/// by 64, `app_text_field.dart` by 34. Adopting those in place would restyle the
/// whole product in one commit — unreviewable against 340 frames, and
/// impossible to roll back per screen. So the contract gets its own primitives
/// and screens migrate to them **one at a time**, exactly as
/// `/embed/:token` and `/login` did.
///
/// The APIs deliberately mirror the legacy widgets, so a migration is mostly a
/// rename rather than a rewrite.
///
/// Buttons are NOT here on purpose: inside an `AnvTheme` subtree a plain
/// `FilledButton` / `OutlinedButton` / `TextButton` already takes contract
/// geometry from `AnvComponentThemes`, so a twin would be a wrapper around
/// nothing.

/// A labelled text field with a helper line and an error state.
class AnvField extends StatelessWidget {
  const AnvField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.helper,
    this.errorText,
    this.obscureText = false,
    this.suffix,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.autofillHints,
    this.inputFormatters,
    this.maxLength,
    this.maxLines = 1,
    this.enabled = true,
    this.readOnly = false,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
    this.validator,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final String? helper;
  final String? errorText;
  final bool obscureText;
  final Widget? suffix;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final List<String>? autofillHints;
  final List<TextInputFormatter>? inputFormatters;
  final int? maxLength;
  final int maxLines;
  final bool enabled;
  final bool readOnly;
  final bool autofocus;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// Kept because the screens this replaces gate their steps on
  /// `Form.validate()`. A plain `TextField` would have silently removed that —
  /// the wizard has nine validators and would have let a step pass empty.
  final String? Function(String?)? validator;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final bool bad = errorText != null && errorText!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: AnvType.labelSm.copyWith(color: c.textSecondary)),
        const SizedBox(height: AnvSpace.s50),
        TextFormField(
          controller: controller,
          validator: validator,
          obscureText: obscureText,
          enabled: enabled,
          readOnly: readOnly,
          autofocus: autofocus,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          textCapitalization: textCapitalization,
          autofillHints: autofillHints,
          inputFormatters: inputFormatters,
          maxLength: maxLength,
          maxLines: maxLines,
          onChanged: onChanged,
          onFieldSubmitted: onSubmitted,
          style: AnvType.bodyMd.copyWith(color: c.textPrimary),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: AnvType.bodyMd.copyWith(color: c.textTertiary),
            suffixIcon: suffix,
            // The counter is noise on a field whose limit is a data rule rather
            // than a writing constraint; the helper says it where it matters.
            counterText: '',
            filled: true,
            fillColor: enabled ? c.bgSurface : c.bgDisabled,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AnvSpace.s150,
              vertical: AnvSpace.s150,
            ),
            // Helper and error share the slot: an error REPLACES the helper
            // rather than stacking under it, which is what the frames show.
            helperText: helper,
            helperStyle: AnvType.caption.copyWith(color: c.textTertiary),
            helperMaxLines: 3,
            errorText: bad ? errorText : null,
            errorStyle: AnvType.caption.copyWith(color: c.statusDangerFg),
            errorMaxLines: 3,
            enabledBorder: anvInputBorder(
              bad ? c.statusDangerFg : c.borderControl,
            ),
            focusedBorder: anvInputBorder(
              bad ? c.statusDangerFg : c.borderFocus,
              2,
            ),
            disabledBorder: anvInputBorder(c.borderDefault),
            errorBorder: anvInputBorder(c.statusDangerFg),
            focusedErrorBorder: anvInputBorder(c.statusDangerFg, 2),
            border: anvInputBorder(c.borderControl),
          ),
        ),
      ],
    );
  }
}

OutlineInputBorder anvInputBorder(Color colour, [double width = 1]) =>
    OutlineInputBorder(
      borderRadius: BorderRadius.circular(AnvRadius.r8),
      borderSide: BorderSide(color: colour, width: width),
    );

/// One option in an [AnvSelect].
class AnvSelectItem<T> {
  const AnvSelectItem(this.value, this.label);
  final T value;
  final String label;
}

/// A labelled dropdown.
///
/// The legacy `AppSearchableSelect` opens a searchable sheet. This is the plain
/// dropdown, which is right for the short, closed lists it replaces first
/// (Indian states, employee bands). A searchable variant belongs here when a
/// screen needs one — not before.
class AnvSelect<T> extends StatelessWidget {
  const AnvSelect({
    super.key,
    required this.value,
    required this.label,
    required this.items,
    required this.onChanged,
    this.hint,
    this.helper,
    this.errorText,
    this.enabled = true,
  });

  final T? value;
  final String label;
  final List<AnvSelectItem<T>> items;
  final ValueChanged<T?> onChanged;
  final String? hint;
  final String? helper;
  final String? errorText;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final bool bad = errorText != null && errorText!.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(label, style: AnvType.labelSm.copyWith(color: c.textSecondary)),
        const SizedBox(height: AnvSpace.s50),
        DropdownButtonFormField<T>(
          initialValue: value,
          isExpanded: true,
          onChanged: enabled ? onChanged : null,
          style: AnvType.bodyMd.copyWith(color: c.textPrimary),
          dropdownColor: c.bgSurfaceRaised,
          icon: Icon(Icons.expand_more_rounded, color: c.textTertiary),
          hint: hint == null
              ? null
              : Text(
                  hint!,
                  style: AnvType.bodyMd.copyWith(color: c.textTertiary),
                ),
          items: <DropdownMenuItem<T>>[
            for (final AnvSelectItem<T> i in items)
              DropdownMenuItem<T>(
                value: i.value,
                child: Text(
                  i.label,
                  overflow: TextOverflow.ellipsis,
                  style: AnvType.bodyMd.copyWith(color: c.textPrimary),
                ),
              ),
          ],
          decoration: InputDecoration(
            filled: true,
            fillColor: enabled ? c.bgSurface : c.bgDisabled,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AnvSpace.s150,
              vertical: AnvSpace.s150,
            ),
            enabledBorder: anvInputBorder(
              bad ? c.statusDangerFg : c.borderControl,
            ),
            focusedBorder: anvInputBorder(
              bad ? c.statusDangerFg : c.borderFocus,
              2,
            ),
            disabledBorder: anvInputBorder(c.borderDefault),
            border: anvInputBorder(c.borderControl),
          ),
        ),
        if (helper != null || bad) ...<Widget>[
          const SizedBox(height: AnvSpace.s50),
          Text(
            bad ? errorText! : helper!,
            style: AnvType.caption.copyWith(
              color: bad ? c.statusDangerFg : c.textTertiary,
            ),
          ),
        ],
      ],
    );
  }
}

/// A titled group of fields on a card.
class AnvSection extends StatelessWidget {
  const AnvSection({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.trailing,
  });

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(AnvSpace.s300),
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border.all(color: c.borderSubtle),
        borderRadius: BorderRadius.circular(AnvRadius.r16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  title,
                  style: AnvType.headingSm.copyWith(color: c.textPrimary),
                ),
              ),
              ?trailing,
            ],
          ),
          if (subtitle != null) ...<Widget>[
            const SizedBox(height: AnvSpace.s50),
            Text(
              subtitle!,
              style: AnvType.bodySm.copyWith(color: c.textSecondary),
            ),
          ],
          const SizedBox(height: AnvSpace.s250),
          ...children,
        ],
      ),
    );
  }
}

/// The Active toggle an edit form carries.
///
/// **Undrawn, and recorded as such.** There is no *Sheet — Edit department* or
/// *Edit designation* family — only Add is drawn in all five bands — so this row
/// has no frame to measure. The contract declares a `toggle` (44×28, radius 999)
/// but `AnvComponentThemes.apply` registers no `switchTheme`, so the control
/// below is Material's, not the contract's. This is the shipped behaviour kept
/// intact behind an adopted layout, and a standing call on the missing
/// component — not a design decision.
///
/// The typography IS measured: it reuses the sheet's own heading pair
/// (`289:14891` / `289:14892`, `label/md` Semi Bold over `body/sm`), because the
/// row sits in that column and a second, invented scale would fight it.
class AnvStatusRow extends StatelessWidget {
  const AnvStatusRow({
    super.key,
    required this.value,
    required this.subtitle,
    required this.onChanged,
    this.title = 'Active',
  });

  final bool value;
  final String title;
  final String subtitle;

  /// **Nullable**, which disables the switch. The default branch anchors the
  /// workspace and cannot be deactivated — the backend 409s the attempt — so a
  /// row that could always be toggled would offer an action the server refuses
  /// (`D-384`).
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                title,
                style: AnvType.labelMd.copyWith(
                  color: c.textPrimary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AnvSpace.s25),
              Text(
                subtitle,
                style: AnvType.bodySm.copyWith(color: c.textSecondary),
              ),
            ],
          ),
        ),
        const SizedBox(width: AnvSpace.s150),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}
