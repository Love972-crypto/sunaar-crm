# anvatrix_ds

The Anvatrix design system, as Dart.

Every value in this package is generated from
`docs/programme/design-tokens.json`, which is generated from
`tools/foundations.mjs`, which is the code contract for the approved Figma
foundations in file `bIRI07j8SI8A8AOzCxHGfg`. **Nothing here is authored by
hand.** The hand-written files under `lib/src/` contain no literal and compose
no token.

## Using it

Colours vary by mode, so they come from the context. Everything else is
mode-invariant and is a plain `const`.

```dart
import 'package:anvatrix_ds/anvatrix_ds.dart';

Container(
  padding: const EdgeInsets.all(AnvSpace.s200),      // 16
  decoration: BoxDecoration(
    color: context.anv.colors.bgSurface,
    borderRadius: BorderRadius.circular(AnvRadius.r12),
    border: Border.all(color: context.anv.colors.borderSubtle),
  ),
  child: Text(
    'Present today',
    style: AnvType.bodyMd.copyWith(color: context.anv.colors.textPrimary),
  ),
)
```

In a test:

```dart
import 'package:anvatrix_ds/testing.dart';

await tester.pumpWidget(AnvPreview(brightness: Brightness.dark, child: MyWidget()));
```

## Four things that will surprise you, and why they are that way

**Radius is named by value — `AnvRadius.r8`, not `AnvRadius.md`.** The legacy
scale has `AppRadius.sm = 8`, `md = 12`, `lg = 16`; the contract has `sm = 6`,
`md = 8`, `lg = 12`. Every shared name carries a *different number*, so a
find-and-replace migration from `AppRadius.md` to `AnvRadius.md` would tighten
every corner by one step with no compiler, lint or test signal. There is
deliberately no `AnvRadius.md` to rename to. The contract name is in each doc
comment.

**Type styles carry a colour, but type does not own colour.** Every style is
`inherit: false`, because an inheriting style merges whatever `DefaultTextStyle`
is ambient — in this app, the legacy theme — into a token the contract fully
specifies. `inherit: false` with a *null* colour paints black, which is silently
wrong in dark mode, so each style carries `text/primary` as a **default**.
Measured across the 1,818 text nodes of the W4 wave, one size binds to many
roles: size 13 alone appears as `text/primary`, `text/secondary`,
`status/info/fg` and `status/success/fg`. **Always pass a colour** for status,
navigation and action text.

**Elevation takes its ink as an argument.** `AnvElevation.level2.shadows(ink)`.
The Figma Elevation page is empty and zero frames across all six waves cast a
drop shadow, so the contract has no authority for a shadow colour and this
package will not invent one. Loud absence, not silent invention.

**`context.anv` throws if the theme carries no bundle — in release too.** The
bundle is attached to every `ThemeData` the app builds, so the only way to reach
an unscoped context is a test that pumped a bare theme. A release fallback would
hand back light-mode colours in a dark app, which is the exact defect this
package exists to remove.

## What this package cannot do

It lives at the **repository root**, not under `app/`, and depends on `flutter`
only. `package:anvatrix_crm/...` therefore does not resolve here: a legacy-theme
import inside this package is `uri_does_not_exist` — a compile **error**, not an
info-level lint an ignore comment could silence. Verified 28-Aug-2026.

`pubspec.yaml` is byte-frozen by `tools/check-design-system.mjs` for that
reason: adding a dependency on the app would quietly undo the wall.

## Changing a value

You cannot change one here. Edit `tools/foundations.mjs`, then:

```bash
npm run build:design-system   # regenerates the JSON, the G3 doc and this package
npm run gates                 # verifies every hop of the chain
```

`node tools/build-design-tokens-dart.mjs --check` compares every generated file
against a fresh in-memory emission. A hand-edit is by definition not
reproducible from the contract, so it fails — and no lint setting or ignore
comment can suppress that.

## Adoption

No `app/lib` file may import this package unless it is listed in
`tools/design-adoption.json`. G6 ships with an **empty** `entries` list and one
`seam` entry — `app/lib/core/theme.dart`, which registers the bundle on the
theme. Zero screens consume a token, which is what makes "no visual change" a
verified fact rather than a claim.

Adopt a file only once its Figma frame is approved for implementation. G5
per-wave sign-off is still outstanding.
