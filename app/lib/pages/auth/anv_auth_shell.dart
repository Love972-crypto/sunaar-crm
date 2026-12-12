import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

import '../../widgets/brand_logo.dart';

/// The adopted auth surface: shell, heading, field and inline error.
///
/// **Why this exists beside `auth_shell.dart` rather than replacing it.**
/// `AuthShell`/`AuthField`/`AuthHeading` are shared by `signup_page.dart`,
/// `forgot_password_dialog.dart` and `landing_widgets.dart`. Adopting them in
/// place would restyle three screens that no sign-off covers. So `/login` takes
/// these, and the legacy widgets keep serving the rest until their own waves
/// adopt them — at which point they move here and the old file goes.
///
/// The same seam was used for `/embed/:token` (`D-027`).
///
/// Drawn as W1; see `docs/programme/G5-W1-ENTRY-AND-CORE.md`. The frames were
/// corrected against the code first (`D-029`) — they had specified a password
/// rule the product does not enforce and an account lock that does not exist.

/// The two-panel auth page.
///
/// The brand panel appears only from the **desktop** band up. The frames draw
/// it at 1280 and drop it at 834 and 390, so the split is the contract's
/// desktop minimum, not a number picked here.
class AnvAuthShell extends StatelessWidget {
  const AnvAuthShell({
    super.key,
    required this.child,
    required this.panelTitle,
    required this.panelSubtitle,
  });

  final Widget child;
  final String panelTitle;
  final String panelSubtitle;

  static const double _cardWidth = 400;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final AnvBand band = anvBandFor(MediaQuery.sizeOf(context).width);
    final bool split = band.name == 'desktop';

    final Widget card = Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _cardWidth),
        child: Container(
          margin: EdgeInsets.all(band.margin),
          // `41:15` pads **32 horizontally and 40 vertically**, not a uniform
          // 32 (`D-398`).
          padding: const EdgeInsets.symmetric(
            horizontal: AnvSpace.s400,
            vertical: AnvSpace.s500,
          ),
          decoration: BoxDecoration(
            color: c.bgSurface,
            border: Border.all(color: c.borderSubtle),
            borderRadius: BorderRadius.circular(AnvRadius.r16),
          ),
          child: child,
        ),
      ),
    );

    if (!split) {
      return ColoredBox(
        color: c.bgCanvas,
        child: SingleChildScrollView(child: card),
      );
    }

    return ColoredBox(
      color: c.bgCanvas,
      child: Row(
        // STRETCH, not centre: the brand panel is a full-height 520x900 band in
        // `41:11`, and a centred child would paint its colour only as tall as
        // its text.
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          // `41:11` IS A BRAND-COLOURED PANEL. It fills `bg/brand` and sets both
          // of its texts to `text/on-accent`; it is not the canvas with dark
          // type on it. `D-030` adopted the panel's geometry and left its fill
          // behind, so the first screen every user sees rendered as a blank
          // white half — the owner's words were "din raat ka farak" (`D-398`).
          //
          // The frame pads 64 horizontally and 120 top and bottom inside a
          // fixed 900; the column is centred here instead, which is the same
          // result on a 900 window and the right one on any other height.
          Expanded(
            flex: 520,
            child: ColoredBox(
              color: c.bgBrand,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AnvSpace.s800,
                  vertical: AnvSpace.s400,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      panelTitle,
                      style: AnvType.displayMd.copyWith(color: c.textOnAccent),
                    ),
                    const SizedBox(height: AnvSpace.s150),
                    Text(
                      panelSubtitle,
                      style: AnvType.bodyLg.copyWith(color: c.textOnAccent),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Expanded(flex: 760, child: SingleChildScrollView(child: card)),
        ],
      ),
    );
  }
}

/// The wordmark row at the top of the card.
class AnvAuthBrand extends StatelessWidget {
  const AnvAuthBrand({super.key});

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        // `41:17` is named **"brand mark slot"** — a 32x32 r8 placeholder for
        // the real mark, not a design decision that the logo is a blue square.
        // `D-030` adopted the slot's fill literally and the product lost its
        // logo on the sign-in card; the owner asked where it had gone
        // (`D-398`). `BrandLogo` is the single source of truth for this tile
        // and its own doc says it exists "so it can never drift back to a
        // placeholder" — which is exactly what happened.
        const BrandLogo(size: 32, radius: AnvRadius.r8),
        const SizedBox(width: AnvSpace.s100),
        Text(
          'Anvatrix',
          // `41:18` — 20px on `text/brand`, not 16 on `text/primary`.
          style: AnvType.headingMd.copyWith(color: c.textBrand),
        ),
      ],
    );
  }
}

class AnvAuthHeading extends StatelessWidget {
  const AnvAuthHeading({
    super.key,
    required this.title,
    required this.subtitle,
  });

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title, style: AnvType.headingLg.copyWith(color: c.textPrimary)),
        const SizedBox(height: AnvSpace.s50),
        Text(subtitle, style: AnvType.bodyMd.copyWith(color: c.textSecondary)),
      ],
    );
  }
}

/// A labelled field with a helper line and an error state.
///
/// The helper slot is where the frames put the password rule. It says
/// "At least 8 characters." because that is what
/// `backend/src/routes/auth.js` enforces — the frame said ten until `D-029`.
class AnvAuthField extends StatelessWidget {
  const AnvAuthField({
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
    this.autofillHints,
    this.onSubmitted,
    this.enabled = true,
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
  final List<String>? autofillHints;
  final ValueChanged<String>? onSubmitted;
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
        TextField(
          controller: controller,
          obscureText: obscureText,
          enabled: enabled,
          keyboardType: keyboardType,
          textInputAction: textInputAction,
          autofillHints: autofillHints,
          onSubmitted: onSubmitted,
          style: AnvType.bodyMd.copyWith(color: c.textPrimary),
          decoration: InputDecoration(
            hintText: hint,
            hintStyle: AnvType.bodyMd.copyWith(color: c.textTertiary),
            suffixIcon: suffix,
            filled: true,
            fillColor: c.bgSurface,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: AnvSpace.s150,
              vertical: AnvSpace.s150,
            ),
            enabledBorder: _border(bad ? c.statusDangerFg : c.borderControl, c),
            focusedBorder: _border(
              bad ? c.statusDangerFg : c.borderFocus,
              c,
              2,
            ),
            disabledBorder: _border(c.borderDefault, c),
            border: _border(c.borderControl, c),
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

  OutlineInputBorder _border(Color colour, AnvColors c, [double w = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(AnvRadius.r8),
        borderSide: BorderSide(color: colour, width: w),
      );
}

/// The inline failure banner.
///
/// The frames put the sign-in failure ON the card, not in a snackbar. It stays
/// put next to the fields it is about, it survives the next frame, and a screen
/// reader can reach it — none of which a transient snackbar does on the one
/// screen where the message is the whole point.
class AnvAuthError extends StatelessWidget {
  const AnvAuthError({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AnvSpace.s150),
        decoration: BoxDecoration(
          color: c.statusDangerBg,
          border: Border.all(color: c.statusDangerBorder),
          borderRadius: BorderRadius.circular(AnvRadius.r8),
        ),
        child: Text(
          message,
          style: AnvType.bodySm.copyWith(color: c.statusDangerFg),
        ),
      ),
    );
  }
}

/// The `or` rule between the two sign-in routes.
class AnvAuthDivider extends StatelessWidget {
  const AnvAuthDivider({super.key});

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Widget rule = Expanded(
      child: Container(height: 1, color: c.borderSubtle),
    );
    return Row(
      children: <Widget>[
        rule,
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: AnvSpace.s150),
          child: Text(
            'or',
            style: AnvType.caption.copyWith(color: c.textTertiary),
          ),
        ),
        rule,
      ],
    );
  }
}
