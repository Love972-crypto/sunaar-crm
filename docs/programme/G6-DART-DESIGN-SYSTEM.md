# G6 · Dart design system

**Status:** **shipped — tokens and components, consumed by zero screens** · **Date:** 28 August 2026 ·
Package `packages/anvatrix_ds` · Contract `docs/programme/design-tokens.json` ·
Figma `bIRI07j8SI8A8AOzCxHGfg`

This is G6-A. It builds the foundation the 313 designed screens
will be implemented on. **It implements no screen**, because G5 per-wave
sign-off is still outstanding and the hard rule holds: a screen does not enter
implementation until its frames are approved.

## 1. What shipped

| | |
|---|---|
| Package | `packages/anvatrix_ds` — 11 generated Dart files, 6 hand-written, 0 hand-written values |
| Generator | `tools/build-design-tokens-dart.mjs` — JSON → Dart, with `--check` |
| Gates | `tools/check-design-system.mjs` (six stages) and `tools/check-figma-variables.mjs` (Figma parity), both wired into `npm run gates` |
| CI | `.github/workflows/gates.yml` — the repository had none; closes `G6-1` |
| Contract change | `tools/foundations.mjs` gains **`FONT`** and **`COMPONENT`**, both measured from Figma |
| App change | `app/pubspec.yaml` (one dependency) and `app/lib/core/theme.dart` (**two lines**) |
| Screens changed | **none** |

## 2. The chain, and why every hop is now verifiable

```
Figma  →  tools/foundations.mjs  →  design-tokens.json  →  *.g.dart
          (hand-authored)           (generated)            (generated)
```

Each generated hop can be re-run and compared byte-for-byte, so drift is caught
mechanically rather than by review:

- `node tools/build-design-system-doc.mjs --check` — the contract and the G3 doc
  are exactly what `foundations.mjs` produces right now. **Nothing checked this
  before.** Proven to catch a hand-edit: changing one hex in the JSON fails it.
- `node tools/build-design-tokens-dart.mjs --check` — every generated Dart file
  is byte-identical to a fresh emission, and no stray file sits in
  `lib/src/generated/`. A hand-edit is by definition not reproducible from the
  contract, so no lint setting or `// ignore:` comment can suppress this.

**All three hops are now verified.** `docs/programme/figma-variables.json` is a
literal export of the design file's 192 variables, and
`node tools/check-figma-variables.mjs` diffs `foundations.mjs` against it — so
the first hop, which used to be protected only by review, fails a command
instead. It compares the **alias** rather than the resolved colour, because a
token re-pointed at a different primitive that happens to hold the same hex today
would pass a colour comparison and break the moment either ramp moved.

Its first run found one divergence, and it was ours: the design file declares
`family/mono = "Roboto Mono"` and `foundations.mjs` said `Inter`. See `D-012`.

## 3. The one contract change, and the two the panel proposed that were rejected

A design panel proposed three additions to `foundations.mjs` so the Dart layer
would never have to invent a value. Measured against the approved frames, only
one survived.

**`FONT` — accepted.** All 1,818 text nodes on the W4 wave page are **Inter**,
in exactly the four styles `app/pubspec.yaml` declares (Regular 400, Medium 500,
Semi Bold 600, Bold 700). That is derived from the frames, not chosen.
`FONT.mono` is Inter under protest: **no frame in any of the six waves sets a
monospace face**, so `type['mono/md']` names a distinction the designs do not
draw. Tracked as `Q-011`.

**`SHADOW.ink` — rejected.** The panel proposed a shadow ink and a dark-mode
alpha multiplier so elevation could emit a complete `BoxShadow`. But the Figma
Elevation page is **empty**, and there are **zero drop shadows across all six
wave pages**. There is no visual authority for a shadow colour, so inventing one
in `foundations.mjs` would be exactly the prohibited act the rules exist to
prevent. `AnvElevation.levelN.shadows(ink)` therefore **requires** the ink at
the call site. Loud absence beats silent invention. Tracked as `Q-012`.

**`TYPE.role` — rejected.** The panel proposed baking one semantic colour into
each type token (`caption → text/secondary`, and so on). The frames refute it:
colour is chosen per use, not per style. Measured across W4, a single size binds
to many roles —

| size | dominant role | also appears as |
|---:|---|---|
| 11 | `text/tertiary` (100%) | — |
| 12 | `nav/rest-fg` (33%) | `nav/active-fg`, `status/warning/fg`, `action/primary/fg` |
| 13 | `text/primary` (43%) | `text/secondary` ×132, `status/info/fg`, `status/success/fg` |
| 14 | `nav/rest-fg` (31%) | `action/secondary/fg`, `status/danger/fg`, `status/warning/fg` |

The panel's specific mapping was also wrong: it put `caption` on
`text/secondary`, and caption is 12px, whose measured use is nav text. **A type
token does not own a colour.** The real problem it was solving is genuine, and
is solved in the emitter instead — see §4.

## 4. Design decisions worth recording

**The package lives at the repository root, not under `app/`.** Under
`app/packages/` it would inherit the app's package resolution, so
`import 'package:anvatrix_crm/core/theme.dart'` would be a *suppressible info
lint*. At the root it is `uri_does_not_exist` — a compile **error**. Verified by
probe on 28-Aug-2026. This is the whole isolation property, and it is why
`pubspec.yaml` is byte-frozen: adding a dependency on the app would quietly undo
it.

**Wired through a `ThemeExtension`, not a wrapper widget.** Two lines in the
existing `extensions:` list. `main.dart` is untouched. This costs nothing, gives
all 206 existing test files the design system with no harness change, reaches
every route, dialog and root overlay through `Theme.of`, and — because
`ThemeExtension.lerp` runs — tweens with the theme cross-fade instead of
snapping at the midpoint the way a scope installed in `builder:` would.

**Every `TextStyle` is `inherit: false`, and carries a colour anyway.**
Inheriting merges the ambient legacy `DefaultTextStyle` into a token the contract
fully specifies. Turning inheritance off fixes that but leaves a null colour,
which paints black — fine on the light canvas, wrong in dark. So each style
carries `text/primary` as a **default**, and both the generated file header and
the README say loudly that status, nav and action text must pass their own.
This is an **emitter** decision, recorded in one place; it is not a contract
change, because §3 shows the contract has no such property to change.

**Radius is named by value.** `AnvRadius.r8`, never `AnvRadius.md`. Legacy
`AppRadius` has `sm/md/lg = 8/12/16`; the contract has `6/8/12`. Every shared
t-shirt name carries a different number, so a find-and-replace migration would
compile, pass every test, and tighten every corner in the product by one step.
Value-naming makes that rename **unrepresentable**.

**`context.anv` throws in release, not just in debug.** A fallback would return
light-mode colours in a dark app — the precise defect the package exists to
remove. With the extension registered on every theme the app builds, the only
unscoped context is a test that pumped a bare theme, and the error message says
so and names the fix.

**The primitives are generated but not exported.** A primitive has no mode, so a
screen built on one is wrong in exactly one of the two themes. They exist so the
contract is fully represented in Dart; the gate fails any `AnvPrimitives`
reference from `app/lib`.

## 5. Verification

Every claim below was executed, not asserted.

| Check | Result |
|---|---|
| Baseline before any change | 1,922 tests passing, goldens green |
| `packages/anvatrix_ds` → `flutter analyze` | **No issues found** |
| `packages/anvatrix_ds` → `flutter test` | **21/21 pass** — every generated value compared against the JSON it came from, with counts derived from the parsed contract and no hand-typed totals |
| The compile wall | A probe file importing `package:anvatrix_crm/core/theme.dart` produces `error … uri_does_not_exist` and `undefined_identifier`. Not a lint. |
| `app` → `flutter test` | **1,930 pass, exit 0** — the baseline 1,922 plus exactly the 8 new seam tests. No existing test changed outcome. |
| Goldens | `app/test/failures/` deleted before the run and **still absent after it** — all 27 committed goldens matched. This is the zero-visual-regression proof. |
| `app/pubspec.lock` | One added block, mirroring `anvatrix_bg_bridge`. No transitive version moved. |
| `npm run gates` | All **six** green: ui-sources, ia-coverage, contrast (**100/100**), wave-briefs, figma-variables, design-system |

**The gate was tested adversarially rather than trusted.** Each of these was
introduced deliberately and the gate caught it, then the tree was restored:

- a hand-edit to a generated file → `[S2]`
- `dev_dependencies: anvatrix_crm: path: ../../app` on the package → `[S0]`
- an unlisted `app/lib` file importing the package → `[S5]`

Its first run also failed on **its own documentation** — `radius.g.dart` has to
name `AppRadius` to explain why it is not named like it. A scanner that cannot
tell code from prose flags its own comments, and a gate that cries wolf gets
switched off, so it now strips comments before scanning for symbol use while
still seeing them for the `// ignore:` ban.

## 6. Remaining, and what G6-B must do

| Item | Note |
|---|---|
| **Adoption has begun — one screen** | *(28-Aug-2026, `D-027`)* `/embed/:token` is the first screen built from the contract: `tools/design-adoption.json` lists two files. It was chosen because it is 53 lines, sits outside the shell, and no signed-in user can reach it — and because it was the worst screen in the product, with five raw hexes, one layout at every width and a forced white background that denied it dark mode. The other **330** screens still need per-wave G5 sign-off before their files may be listed. |
| **Component sub-themes** | *(done — see §8)* `COMPONENT` is measured out of the Figma component set and `AnvComponentThemes` is generated from it. Applied through `AnvTheme` to **one subtree**, never globally, so no legacy screen is restyled. |
| **The width vocabularies disagree — now over two ranges, not three** | *(narrowed 28-Aug-2026, `D-016`)* The **1440** off-by-one is **closed**: the contract no longer has a band edge there at all, and 1440 is now the width desktop CONTENT stops growing at, which is what the app already meant by it. **481–599** and **901–1023** remain open under `Q-010` — aligning them moves pixels and would invalidate the golden matrix's 900/901 pair, which straddles the *legacy* boundary. |
| **The app rescales text** | *(closed 28-Aug-2026, `D-018`)* The host still multiplies by `(width/400).clamp(0.88, 1.0)` for legacy screens — removing it globally **is** a visual regression on ~300 screens. Inside an `AnvTheme` subtree the nudge is now dropped and the contract's sizes paint literally, while the user's own accessibility preference passes through untouched. |
| **The first hop is still unguarded** | *(closed 28-Aug-2026, `D-012`)* `docs/programme/figma-variables.json` is committed as the root of trust and `tools/check-figma-variables.mjs` diffs `foundations.mjs` against it on every `npm run gates`, comparing the **alias** rather than the resolved colour. |
| **`Q-007` brand hue** | *(closed 28-Aug-2026, `D-017`)* `accent/500` is `#3D5AFE`, the hue the product already ships, so rebuilt and legacy screens do not sit side by side in two different indigos. Design-system goldens are no longer blocked on it. |

## 7. Risks

| # | Item | Blocks |
|---|---|---|
| G6-1 | ~~The gates are voluntary: this repository has **no CI**.~~ **CLOSED 28-Aug-2026.** `.github/workflows/gates.yml` runs `npm run gates`, then `flutter analyze` and `flutter test` for both the package and the app, on every push, uploading golden diffs on failure. | — |
| G6-2 | Adoption is blocked behind more than sign-off: **109 of 120 files in `app/lib/widgets`** reach `core/theme.dart`, so a page adopting the design system inherits legacy values through its shared widgets. Leaf widgets must migrate before pages, which may mean re-ordering the wave documents. | first adoption wave |
| G6-3 | `LandingStyle` (11 files, a hardcoded dark marketing palette) and `HrmsClayScope` are two further parallel visual vocabularies. With Anv there are now four in one binary. Each needs a "legacy, retires at wave N" label or it becomes permanent by default. | G8 |


## 8. Component sub-themes

The token layer alone does not stop a screen inheriting legacy geometry. The
app's `ThemeData` bakes `AppColors.primary`, `AppRadius.md` and `AppSpacing.lg`
into eight Material sub-themes, so a `FilledButton` dropped into an adopted
screen picks up whichever theme is ambient — **no import, no symbol, nothing a
scanner can see**. And the two disagree on every dimension:

| | contract (measured) | legacy |
|---|---:|---:|
| Button height | 40 | 48 |
| Button radius | 8 | 12 (`AppRadius.md`) |
| Button label | 14 / Medium | 15 / w600 |
| Field height | 40 | ~56 (`AppSpacing.lg` padding) |
| Field radius | 8 | 12 |

### Measured, not designed here

`COMPONENT` in `foundations.mjs` was read out of the component set in
`bIRI07j8SI8A8AOzCxHGfg` with the Plugin API — geometry *and* the semantic
variable each fill, stroke and label is bound to, per variant and per state.
Nothing in that block is a choice made in JavaScript. Eleven components are
covered: button (4 variants × 4 states), field (5 states), card, dialog, toast,
menu, tooltip, chip, checkbox, toggle, divider.

### Applied to a subtree, never globally

Swapping these into the app's root `ThemeData` would restyle all 313 legacy
screens in one move. Instead `AnvTheme` wraps **one** subtree:

```dart
AnvTheme(child: MyAdoptedScreen())
```

Inside it, plain Material widgets paint with contract geometry. Outside it,
nothing changes. Adoption is per screen, and reverting is deleting one widget.
`AnvTheme` reads the brightness through `context.anv` rather than naming a mode,
so a screen nested under a dark theme gets dark components without asking.

### One thing the tests made explicit

A `FilledButton` inside `AnvTheme` renders **48px tall, not 40** — and that is
correct. The contract's 40 is the *visual* box, which is what the Figma frame
measures and what the fill paints; Flutter then expands the hit area to
Material's 48dp minimum via the default `materialTapTargetSize: padded`, which
is what satisfies SC 2.5.8. Both numbers are right and they are not the same
number.

The test asserts both, with a note, because the obvious "fix" for the 8px gap is
`MaterialTapTargetSize.shrinkWrap` — which would shrink the touch target below
the accessibility minimum to make a design measurement match. That trade should
be visible, not silenced.

### Verification

| Check | Result |
|---|---|
| `packages/anvatrix_ds` → `flutter analyze` | **No issues found** |
| `packages/anvatrix_ds` → `flutter test` | **28/28** — geometry compared against the contract, the scoped theme proven to apply inside and *not* outside, disabled states resolving to the contract tokens, dark following ambient brightness |
| `app` → `flutter test` | **1,930 pass** — unchanged, because no `app/lib` file uses `AnvTheme` |
| Goldens | unmoved |
| `npm run gates` | all five green |
