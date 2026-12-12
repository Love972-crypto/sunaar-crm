# G3 — Design System Foundations

> **Generated — do not hand-edit.** Produced by `node tools/build-design-system-doc.mjs`
> from `tools/foundations.mjs`. Enforced by `node tools/check-contrast.mjs`.
> Code contract: [`design-tokens.json`](design-tokens.json).

**Status:** foundations complete · **39 component families** · 38-glyph icon set · validated chart palette · **Date:** 2026-08-28

## 1. Authority and provenance

Figma file **00 Foundations** (`bIRI07j8SI8A8AOzCxHGfg`) is the visual authority; this
document and `design-tokens.json` are its generated code contract. **Nothing here is
derived from `app/lib/core/theme.dart` or any other legacy visual source** — see
[PROHIBITED-UI-SOURCES.md](PROHIBITED-UI-SOURCES.md).

The foundations are designed against this product's *measured* shape, taken from
[ROUTE-ROLE-STATE-LEDGER.md](ROUTE-ROLE-STATE-LEDGER.md) — which is functional evidence,
not a visual source:

| Measured fact | Design consequence |
|---|---|
| 42 data-operation + 20 content surfaces dominate the app | Neutral-led palette; one accent carries hierarchy so dense tables stay readable |
| Personas span 7 to 45 navigation destinations | The rail and the type scale must hold at both densities |
| Workforce journeys are mobile, one-handed, keyboard-heavy | Mobile band designed at 390 with thumb-reach and keyboard-open as first-class states |
| 8 base states apply to every surface | Status tokens are a first-class family, not an afterthought |
| Long values, codes and translations are routine | Body step is 14/20, and a mono family exists for codes and amounts |

## 2. Colour primitives

Raw ramps. **Never bind a primitive in a design** — bind a semantic token.

| Family | Ramp |
|---|---|
| `neutral` | `0` #FFFFFF · `50` #F7F8FA · `100` #EEF0F4 · `200` #E1E5EB · `300` #CBD2DB · `400` #A5AFBD · `500` #788798 · `600` #5A6577 · `700` #434D5C · `800` #2E3643 · `900` #1C232D · `950` #111720 · `1000` #000000 |
| `accent` | `50` #EDEFFF · `100` #DCE1FF · `200` #BCC6FF · `300` #91A1FE · `400` #667CFE · `425` #4561FE · `500` #3D5AFE · `600` #3149CE · `700` #2639A0 · `800` #1D2B79 · `900` #16205B |
| `success` | `50` #E8F7EE · `100` #C4EAD4 · `300` #57BC80 · `500` #127F47 · `700` #0A5730 |
| `warning` | `50` #FFF6E6 · `100` #F7D79B · `300` #DC9B2B · `500` #8F5A06 · `700` #653F04 |
| `danger` | `50` #FDECEC · `100` #F9CFCF · `300` #E57373 · `400` #CC3E3E · `500` #C02626 · `700` #871A1A |
| `info` | `50` #E8F3FD · `100` #C5E2F9 · `300` #54ABE8 · `500` #0A67AC · `700` #074A7A |

> **`accent` is the hue the product ships (`Q-007` answered, `D-017`).** `accent/500` is
> `#3D5AFE`, the application's own `AppColors.primary`, and the ramp is anchored on it so
> rebuilt and legacy screens do not sit side by side in two different indigos. Changing it
> later re-anchors one primitive family and re-runs one command; every frame is
> variable-bound and follows without being touched.

## 3. Semantic tokens

52 tokens, each aliased to a primitive per mode. Both modes ship together:
a palette that only passes in light is not a passing palette.

| Token | Light | Dark |
|---|---|---|
| `bg/canvas` | `neutral.50` #F7F8FA | `neutral.950` #111720 |
| `bg/surface` | `neutral.0` #FFFFFF | `neutral.900` #1C232D |
| `bg/surface-raised` | `neutral.0` #FFFFFF | `neutral.800` #2E3643 |
| `bg/sunken` | `neutral.100` #EEF0F4 | `neutral.950` #111720 |
| `bg/inverse` | `neutral.900` #1C232D | `neutral.50` #F7F8FA |
| `bg/brand` | `accent.900` #16205B | `accent.900` #16205B |
| `bg/hover` | `neutral.100` #EEF0F4 | `neutral.800` #2E3643 |
| `bg/selected` | `accent.50` #EDEFFF | `accent.900` #16205B |
| `bg/disabled` | `neutral.100` #EEF0F4 | `neutral.800` #2E3643 |
| `text/brand` | `accent.900` #16205B | `accent.200` #BCC6FF |
| `text/primary` | `neutral.900` #1C232D | `neutral.50` #F7F8FA |
| `text/secondary` | `neutral.700` #434D5C | `neutral.300` #CBD2DB |
| `text/tertiary` | `neutral.600` #5A6577 | `neutral.400` #A5AFBD |
| `text/disabled` | `neutral.500` #788798 | `neutral.500` #788798 |
| `text/inverse` | `neutral.0` #FFFFFF | `neutral.950` #111720 |
| `text/link` | `accent.600` #3149CE | `accent.300` #91A1FE |
| `text/on-accent` | `neutral.0` #FFFFFF | `neutral.0` #FFFFFF |
| `border/subtle` | `neutral.200` #E1E5EB | `neutral.800` #2E3643 |
| `border/default` | `neutral.300` #CBD2DB | `neutral.700` #434D5C |
| `border/control` | `neutral.500` #788798 | `neutral.400` #A5AFBD |
| `border/strong` | `neutral.600` #5A6577 | `neutral.300` #CBD2DB |
| `border/focus` | `accent.500` #3D5AFE | `accent.300` #91A1FE |
| `border/focus-offset` | `neutral.0` #FFFFFF | `neutral.950` #111720 |
| `action/primary/bg` | `accent.500` #3D5AFE | `accent.500` #3D5AFE |
| `action/primary/bg-hover` | `accent.600` #3149CE | `accent.425` #4561FE |
| `action/primary/fg` | `neutral.0` #FFFFFF | `neutral.0` #FFFFFF |
| `action/secondary/bg` | `neutral.0` #FFFFFF | `neutral.800` #2E3643 |
| `action/secondary/fg` | `neutral.800` #2E3643 | `neutral.100` #EEF0F4 |
| `action/danger/bg` | `danger.500` #C02626 | `danger.400` #CC3E3E |
| `action/danger/bg-hover` | `danger.700` #871A1A | `danger.500` #C02626 |
| `action/danger/fg` | `neutral.0` #FFFFFF | `neutral.0` #FFFFFF |
| `action/success/bg` | `success.500` #127F47 | `success.500` #127F47 |
| `action/success/fg` | `neutral.0` #FFFFFF | `neutral.0` #FFFFFF |
| `action/primary/border` | `accent.500` #3D5AFE | `neutral.400` #A5AFBD |
| `action/danger/border` | `danger.500` #C02626 | `neutral.400` #A5AFBD |
| `action/success/border` | `success.500` #127F47 | `neutral.400` #A5AFBD |
| `status/success/bg` | `success.50` #E8F7EE | `success.700` #0A5730 |
| `status/success/fg` | `success.500` #127F47 | `success.50` #E8F7EE |
| `status/success/border` | `success.100` #C4EAD4 | `success.500` #127F47 |
| `status/warning/bg` | `warning.50` #FFF6E6 | `warning.700` #653F04 |
| `status/warning/fg` | `warning.500` #8F5A06 | `warning.50` #FFF6E6 |
| `status/warning/border` | `warning.100` #F7D79B | `warning.500` #8F5A06 |
| `status/danger/bg` | `danger.50` #FDECEC | `danger.700` #871A1A |
| `status/danger/fg` | `danger.500` #C02626 | `danger.50` #FDECEC |
| `status/danger/border` | `danger.100` #F9CFCF | `danger.500` #C02626 |
| `status/info/bg` | `info.50` #E8F3FD | `info.700` #074A7A |
| `status/info/fg` | `info.500` #0A67AC | `info.50` #E8F3FD |
| `status/info/border` | `info.100` #C5E2F9 | `info.500` #0A67AC |
| `nav/rest-fg` | `neutral.700` #434D5C | `neutral.300` #CBD2DB |
| `nav/active-fg` | `accent.600` #3149CE | `accent.300` #91A1FE |
| `nav/active-bg` | `accent.50` #EDEFFF | `accent.900` #16205B |
| `nav/zone-fg` | `neutral.600` #5A6577 | `neutral.400` #A5AFBD |

### Two design decisions worth stating

**`border/control` is separate from `border/default`.** A border that *identifies a
control* (an input outline, a checkbox edge) is bound by WCAG 2.2 SC 1.4.11 at 3:1. A
border that merely separates (a card outline, a table rule) is decorative and is not.
Collapsing them into one token forces either inaccessible inputs or unnecessarily heavy
chrome on every dense table. They are two different jobs, so they are two tokens.

**Focus is a two-tone ring.** A single accent ring measured **1.00:1** against
`action/primary/bg` — a keyboard user focusing the primary button would have seen
nothing at all. `border/focus-offset` sits between the control and the accent ring:

In code this is simply:

```
outline: 2px solid {border/focus};
outline-offset: 2px;
```

The 2px gap shows the surface behind the control, which is what breaks the same-hue
collision. `border/focus-offset` exists as a token for surfaces where the gap cannot fall
through to a known background. See §10 for the Figma construction, which is not the obvious one.

**This was found by the automated check, not by review.**

## 4. Contrast evidence

**120 pairs checked across 2 modes — 120 pass, 0 fail.**
Tightest margin: `status/success/fg` on `status/success/bg` (light) at
**4.57:1** against a 4.5:1 target.

Not every threshold is a WCAG requirement, and the document says which is which rather
than implying blanket conformance:

| Class | Threshold | Rule source | Pairs | Passing |
|---|---:|---|---:|---:|
| `body` | 4.50:1 | WCAG 2.2 AA 1.4.3 | 52 | 52 |
| `large` | 3.00:1 | WCAG 2.2 AA 1.4.3 | 0 | 0 |
| `ui` | 3.00:1 | WCAG 2.2 AA 1.4.11 | 52 | 52 |
| `decor` | 1.15:1 | house rule (decorative - not a WCAG requirement) | 14 | 14 |
| `exempt` | 3.00:1 | house rule (WCAG exempts inactive components) | 2 | 2 |

Colour is never the only signal. Every status surface also carries an icon and a text
label (SC 1.4.1 Use of Colour) — a component rule, enforced in the library, that no
contrast ratio can express.

<details>
<summary>Full contrast matrix (120 pairs)</summary>

| Mode | Foreground | Background | Class | Target | Measured | Result |
|---|---|---|---|---:|---:|---|
| light | `text/primary` | `bg/canvas` | body | 4.50:1 | **14.88:1** | pass |
| dark | `text/primary` | `bg/canvas` | body | 4.50:1 | **16.93:1** | pass |
| light | `text/primary` | `bg/surface` | body | 4.50:1 | **15.82:1** | pass |
| dark | `text/primary` | `bg/surface` | body | 4.50:1 | **14.88:1** | pass |
| light | `text/primary` | `bg/surface-raised` | body | 4.50:1 | **15.82:1** | pass |
| dark | `text/primary` | `bg/surface-raised` | body | 4.50:1 | **11.46:1** | pass |
| light | `text/secondary` | `bg/canvas` | body | 4.50:1 | **8.05:1** | pass |
| dark | `text/secondary` | `bg/canvas` | body | 4.50:1 | **11.81:1** | pass |
| light | `text/secondary` | `bg/surface` | body | 4.50:1 | **8.55:1** | pass |
| dark | `text/secondary` | `bg/surface` | body | 4.50:1 | **10.38:1** | pass |
| light | `text/tertiary` | `bg/surface` | body | 4.50:1 | **5.89:1** | pass |
| dark | `text/tertiary` | `bg/surface` | body | 4.50:1 | **7.13:1** | pass |
| light | `text/link` | `bg/surface` | body | 4.50:1 | **7.06:1** | pass |
| dark | `text/link` | `bg/surface` | body | 4.50:1 | **6.58:1** | pass |
| light | `text/inverse` | `bg/inverse` | body | 4.50:1 | **15.82:1** | pass |
| dark | `text/inverse` | `bg/inverse` | body | 4.50:1 | **16.93:1** | pass |
| light | `text/on-accent` | `bg/brand` | body | 4.50:1 | **15.09:1** | pass |
| dark | `text/on-accent` | `bg/brand` | body | 4.50:1 | **15.09:1** | pass |
| light | `text/primary` | `bg/hover` | body | 4.50:1 | **13.86:1** | pass |
| dark | `text/primary` | `bg/hover` | body | 4.50:1 | **11.46:1** | pass |
| light | `text/primary` | `bg/selected` | body | 4.50:1 | **13.85:1** | pass |
| dark | `text/primary` | `bg/selected` | body | 4.50:1 | **14.20:1** | pass |
| light | `text/disabled` | `bg/disabled` | exempt | 3.00:1 | **3.22:1** | pass |
| dark | `text/disabled` | `bg/disabled` | exempt | 3.00:1 | **3.31:1** | pass |
| light | `action/primary/fg` | `action/primary/bg` | body | 4.50:1 | **5.13:1** | pass |
| dark | `action/primary/fg` | `action/primary/bg` | body | 4.50:1 | **5.13:1** | pass |
| light | `action/primary/fg` | `action/primary/bg-hover` | body | 4.50:1 | **7.06:1** | pass |
| dark | `action/primary/fg` | `action/primary/bg-hover` | body | 4.50:1 | **4.78:1** | pass |
| light | `action/danger/fg` | `action/danger/bg-hover` | body | 4.50:1 | **9.58:1** | pass |
| dark | `action/danger/fg` | `action/danger/bg-hover` | body | 4.50:1 | **5.92:1** | pass |
| light | `action/secondary/fg` | `action/secondary/bg` | body | 4.50:1 | **12.17:1** | pass |
| dark | `action/secondary/fg` | `action/secondary/bg` | body | 4.50:1 | **10.67:1** | pass |
| light | `action/danger/fg` | `action/danger/bg` | body | 4.50:1 | **5.92:1** | pass |
| dark | `action/danger/fg` | `action/danger/bg` | body | 4.50:1 | **4.85:1** | pass |
| light | `action/success/fg` | `action/success/bg` | body | 4.50:1 | **5.06:1** | pass |
| dark | `action/success/fg` | `action/success/bg` | body | 4.50:1 | **5.06:1** | pass |
| light | `status/success/fg` | `status/success/bg` | body | 4.50:1 | **4.57:1** | pass |
| dark | `status/success/fg` | `status/success/bg` | body | 4.50:1 | **7.84:1** | pass |
| light | `status/warning/fg` | `status/warning/bg` | body | 4.50:1 | **5.39:1** | pass |
| dark | `status/warning/fg` | `status/warning/bg` | body | 4.50:1 | **8.64:1** | pass |
| light | `status/danger/fg` | `status/danger/bg` | body | 4.50:1 | **5.18:1** | pass |
| dark | `status/danger/fg` | `status/danger/bg` | body | 4.50:1 | **8.38:1** | pass |
| light | `status/info/fg` | `status/info/bg` | body | 4.50:1 | **5.26:1** | pass |
| dark | `status/info/fg` | `status/info/bg` | body | 4.50:1 | **8.23:1** | pass |
| light | `nav/rest-fg` | `bg/surface` | body | 4.50:1 | **8.55:1** | pass |
| dark | `nav/rest-fg` | `bg/surface` | body | 4.50:1 | **10.38:1** | pass |
| light | `nav/active-fg` | `nav/active-bg` | body | 4.50:1 | **6.18:1** | pass |
| dark | `nav/active-fg` | `nav/active-bg` | body | 4.50:1 | **6.27:1** | pass |
| light | `nav/zone-fg` | `bg/surface` | body | 4.50:1 | **5.89:1** | pass |
| dark | `nav/zone-fg` | `bg/surface` | body | 4.50:1 | **7.13:1** | pass |
| light | `text/brand` | `bg/surface` | body | 4.50:1 | **15.09:1** | pass |
| dark | `text/brand` | `bg/surface` | body | 4.50:1 | **9.54:1** | pass |
| light | `text/brand` | `bg/canvas` | body | 4.50:1 | **14.20:1** | pass |
| dark | `text/brand` | `bg/canvas` | body | 4.50:1 | **10.85:1** | pass |
| light | `border/control` | `bg/surface` | ui | 3.00:1 | **3.67:1** | pass |
| dark | `border/control` | `bg/surface` | ui | 3.00:1 | **7.13:1** | pass |
| light | `border/control` | `bg/canvas` | ui | 3.00:1 | **3.46:1** | pass |
| dark | `border/control` | `bg/canvas` | ui | 3.00:1 | **8.11:1** | pass |
| light | `border/strong` | `bg/surface` | ui | 3.00:1 | **5.89:1** | pass |
| dark | `border/strong` | `bg/surface` | ui | 3.00:1 | **10.38:1** | pass |
| light | `border/focus` | `bg/surface` | ui | 3.00:1 | **5.13:1** | pass |
| dark | `border/focus` | `bg/surface` | ui | 3.00:1 | **6.58:1** | pass |
| light | `border/focus` | `bg/canvas` | ui | 3.00:1 | **4.83:1** | pass |
| dark | `border/focus` | `bg/canvas` | ui | 3.00:1 | **7.48:1** | pass |
| light | `border/focus` | `border/focus-offset` | ui | 3.00:1 | **5.13:1** | pass |
| dark | `border/focus` | `border/focus-offset` | ui | 3.00:1 | **7.48:1** | pass |
| light | `action/primary/bg` | `bg/surface` | ui | 3.00:1 | **5.13:1** | pass |
| dark | `action/primary/bg` | `bg/surface` | ui | 3.00:1 | **3.08:1** | pass |
| light | `action/primary/bg` | `bg/canvas` | ui | 3.00:1 | **4.83:1** | pass |
| dark | `action/primary/bg` | `bg/canvas` | ui | 3.00:1 | **3.51:1** | pass |
| light | `action/primary/bg-hover` | `bg/surface` | ui | 3.00:1 | **7.06:1** | pass |
| dark | `action/primary/bg-hover` | `bg/surface` | ui | 3.00:1 | **3.31:1** | pass |
| light | `action/danger/bg` | `bg/surface` | ui | 3.00:1 | **5.92:1** | pass |
| dark | `action/danger/bg` | `bg/surface` | ui | 3.00:1 | **3.26:1** | pass |
| light | `action/danger/bg` | `bg/canvas` | ui | 3.00:1 | **5.57:1** | pass |
| dark | `action/danger/bg` | `bg/canvas` | ui | 3.00:1 | **3.71:1** | pass |
| light | `action/success/bg` | `bg/surface` | ui | 3.00:1 | **5.06:1** | pass |
| dark | `action/success/bg` | `bg/surface` | ui | 3.00:1 | **3.13:1** | pass |
| light | `action/success/bg` | `bg/canvas` | ui | 3.00:1 | **4.76:1** | pass |
| dark | `action/success/bg` | `bg/canvas` | ui | 3.00:1 | **3.56:1** | pass |
| light | `action/primary/border` | `bg/surface` | ui | 3.00:1 | **5.13:1** | pass |
| dark | `action/primary/border` | `bg/surface` | ui | 3.00:1 | **7.13:1** | pass |
| light | `action/primary/border` | `bg/surface-raised` | ui | 3.00:1 | **5.13:1** | pass |
| dark | `action/primary/border` | `bg/surface-raised` | ui | 3.00:1 | **5.49:1** | pass |
| light | `action/primary/border` | `bg/canvas` | ui | 3.00:1 | **4.83:1** | pass |
| dark | `action/primary/border` | `bg/canvas` | ui | 3.00:1 | **8.11:1** | pass |
| light | `action/danger/border` | `bg/surface` | ui | 3.00:1 | **5.92:1** | pass |
| dark | `action/danger/border` | `bg/surface` | ui | 3.00:1 | **7.13:1** | pass |
| light | `action/danger/border` | `bg/surface-raised` | ui | 3.00:1 | **5.92:1** | pass |
| dark | `action/danger/border` | `bg/surface-raised` | ui | 3.00:1 | **5.49:1** | pass |
| light | `action/danger/border` | `bg/canvas` | ui | 3.00:1 | **5.57:1** | pass |
| dark | `action/danger/border` | `bg/canvas` | ui | 3.00:1 | **8.11:1** | pass |
| light | `action/success/border` | `bg/surface` | ui | 3.00:1 | **5.06:1** | pass |
| dark | `action/success/border` | `bg/surface` | ui | 3.00:1 | **7.13:1** | pass |
| light | `action/success/border` | `bg/surface-raised` | ui | 3.00:1 | **5.06:1** | pass |
| dark | `action/success/border` | `bg/surface-raised` | ui | 3.00:1 | **5.49:1** | pass |
| light | `action/success/border` | `bg/canvas` | ui | 3.00:1 | **4.76:1** | pass |
| dark | `action/success/border` | `bg/canvas` | ui | 3.00:1 | **8.11:1** | pass |
| light | `border/focus-offset` | `action/primary/bg` | ui | 3.00:1 | **5.13:1** | pass |
| dark | `border/focus-offset` | `action/primary/bg` | ui | 3.00:1 | **3.51:1** | pass |
| light | `border/focus-offset` | `action/danger/bg` | ui | 3.00:1 | **5.92:1** | pass |
| dark | `border/focus-offset` | `action/danger/bg` | ui | 3.00:1 | **3.71:1** | pass |
| light | `border/focus-offset` | `action/success/bg` | ui | 3.00:1 | **5.06:1** | pass |
| dark | `border/focus-offset` | `action/success/bg` | ui | 3.00:1 | **3.56:1** | pass |
| light | `border/focus-offset` | `bg/inverse` | ui | 3.00:1 | **15.82:1** | pass |
| dark | `border/focus-offset` | `bg/inverse` | ui | 3.00:1 | **16.93:1** | pass |
| light | `border/subtle` | `bg/surface` | decor | 1.15:1 | **1.26:1** | pass |
| dark | `border/subtle` | `bg/surface` | decor | 1.15:1 | **1.30:1** | pass |
| light | `border/default` | `bg/surface` | decor | 1.15:1 | **1.52:1** | pass |
| dark | `border/default` | `bg/surface` | decor | 1.15:1 | **1.85:1** | pass |
| light | `border/default` | `bg/canvas` | decor | 1.15:1 | **1.43:1** | pass |
| dark | `border/default` | `bg/canvas` | decor | 1.15:1 | **2.10:1** | pass |
| light | `status/success/border` | `status/success/bg` | decor | 1.15:1 | **1.18:1** | pass |
| dark | `status/success/border` | `status/success/bg` | decor | 1.15:1 | **1.72:1** | pass |
| light | `status/warning/border` | `status/warning/bg` | decor | 1.15:1 | **1.29:1** | pass |
| dark | `status/warning/border` | `status/warning/bg` | decor | 1.15:1 | **1.60:1** | pass |
| light | `status/danger/border` | `status/danger/bg` | decor | 1.15:1 | **1.24:1** | pass |
| dark | `status/danger/border` | `status/danger/bg` | decor | 1.15:1 | **1.62:1** | pass |
| light | `status/info/border` | `status/info/bg` | decor | 1.15:1 | **1.20:1** | pass |
| dark | `status/info/border` | `status/info/bg` | decor | 1.15:1 | **1.56:1** | pass |

</details>

## 5. Type scale

UI face `Inter`; mono face `Roboto Mono` for codes, IDs and column-aligned amounts.

**The body step is 14/20, not 16.** A 42-surface table product reads better at 14 with
generous line height than at 16 with cramped rows. Long-form prose is not this product's
job.

| Token | Size | Line | Weight | Tracking |
|---|---:|---:|---|---:|
| `display/lg` | 40 | 48 | Bold | -0.5 |
| `display/md` | 32 | 40 | Bold | -0.4 |
| `heading/lg` | 24 | 32 | Semi Bold | -0.2 |
| `heading/md` | 20 | 28 | Semi Bold | -0.1 |
| `heading/sm` | 16 | 24 | Semi Bold | 0 |
| `body/lg` | 16 | 24 | Regular | 0 |
| `body/md` | 14 | 20 | Regular | 0 |
| `body/sm` | 13 | 18 | Regular | 0 |
| `label/md` | 14 | 20 | Medium | 0 |
| `label/sm` | 13 | 16 | Medium | 0.1 |
| `caption` | 12 | 16 | Regular | 0.1 |
| `mono/md` | 13 | 20 | Regular | 0 |

> **Open (`Q-008`):** Devanagari coverage is unverified. The product is used in India and
> the ledger shows free-text names throughout. A UI face without Devanagari will fall back
> mid-string and break the vertical rhythm. Must be settled before the component library
> is published.

## 6. Spacing, radius, elevation

4pt base grid. Spacing: `0`=0 · `25`=2 · `50`=4 · `75`=6 · `100`=8 · `150`=12 · `200`=16 · `250`=20 · `300`=24 · `400`=32 · `500`=40 · `600`=48 · `800`=64 · `1000`=80 · `1200`=96

Radius: `none`=0 · `xs`=4 · `sm`=6 · `md`=8 · `lg`=12 · `xl`=16 · `pill`=999

Elevation is a 5-step shadow budget (0–4). Level 0 is flat; 1 is a resting card; 2 a
raised surface; 3 a popover or sheet; 4 a modal. Nothing in the product uses more.

## 7. Breakpoints

Bands are defined by **available width and content pressure, not device brand**.

| Band | Width range | Design width | Columns | Gutter | Margin |
|---|---|---:|---:|---:|---:|
| **mobile** | 320–599 | 390 | 4 | 16 | 16 |
| **tablet** | 600–1023 | 834 | 8 | 20 | 24 |
| **desktop** | 1024+ | 1280 | 12 | 24 | 32 |

Intermediate reflow is documented per component, not left to chance: a design approved at
one desktop width is not approved.

## 8. Motion

- `duration/instant` — 100ms
- `duration/fast` — 150ms
- `duration/base` — 200ms
- `duration/slow` — 300ms
- `duration/deliberate` — 450ms

Easings: `standard` cubic-bezier(0.2, 0, 0, 1) · `decelerate` cubic-bezier(0, 0, 0, 1) · `accelerate` cubic-bezier(0.3, 0, 1, 1)

**Reduced motion:** All non-essential movement collapses to a 100ms opacity change.

## 9. Figma ↔ code traceability

| Layer | Figma | Code contract |
|---|---|---|
| Primitives | `Primitives` collection, 45 variables | `design-tokens.json` → `primitive` |
| Semantic | `Semantic` collection, 70 variables, Light + Dark modes | → `semantic` (52) and `chart` (18) |
| Scale | `Scale` collection, 22 variables | → `space`, `radius` |
| Type | `Type` collection, 39 variables | → `type` |
| Breakpoint | `Breakpoint` collection, 12 variables | → `breakpoint` |
| Motion | `Motion` collection, 9 variables | → `motion` |
| Overlay | `Overlay` collection, 1 variable, Light + Dark modes | → `overlay` |
| Elevation | **no Figma collection** | → `elevation` (JSON and rendered specimens only) |

**198 Figma variables** in seven collections in file `bIRI07j8SI8A8AOzCxHGfg`,
counted from the file on 29-Aug-2026. The chart palette shares the `Semantic`
collection because Figma resolves modes per collection and it needs the same
Light/Dark pair; `elevation` was never pushed to Figma and exists only here.

No Dart is written yet, deliberately. Building the theme package in `app/lib` is G6
implementation and is barred until G0–G4 are approved (approved-baseline §05 HARD RULE).
`design-tokens.json` is the handoff that G6 consumes.

## 10. Component library

Built in Figma and bound to the semantic tokens above — no raw hex anywhere.

| Component | Variants | Covers | Status |
|---|---:|---|---|
| **Button** | 16 | Variant (Primary · Secondary · Danger · Ghost) × State (Default · Hover · Focus · Disabled) | built |
| **Status chip** | 5 | Tone (Success · Warning · Danger · Info · Neutral), each with a text label | built |
| **Async state block** | 8 | Loading · Skeleton · Empty · Error · Offline · Timeout · Permission denied · Success | built |
| **Text field** | 5 | Default · Focus · Filled · Error · Disabled, with label, help and validation as one unit | built |
| **Checkbox** · **Radio** · **Toggle** | 15 | Rest · Selected · Focus · Error · Disabled, label inside the target | built |
| **Select** | 3 | Closed · Open with option list · Placeholder | built |
| **Date field** | 1 | d MMM yyyy range, typing always possible | built |
| **Upload dropzone** | 1 | Constraints stated before the user picks a file | built |
| **Nav rail item** · **Bottom nav item** | 6 | The shell primitives the G2 zone model needs | built |
| **Data table row** · **header** · **Record card** | 5 | The 42 data-operation surfaces, and what a row becomes on mobile | built |
| **Data table row (metrics)** · **header (metrics)** | 4 | Report tables: all-text, right-aligned numbers, no status column | built |
| **Dialog** · **Toast** · **Menu** · **Bottom sheet** | 11 | The overlay family, including what each becomes below the tablet band | built |
| **Stat tile** · **Section card** · **List item** · **Timeline item** · **Avatar** | 11 | The data-display family | built |
| **Tabs** · **Breadcrumb** · **Pagination** | 3 | In-page navigation | built |
| **Icon set** | 37 | 7 IA zones, high-traffic destinations, common table/form actions | built |
| **Drawer** · **Tooltip** · **Progress** · **Stepper** | 5 | Remaining overlay and feedback primitives | built |
| **Chart — bar** (fluid) · **line** (Width=520/960) · **no-data** | 4 | The 20 reporting surfaces in the Insight zone | built |

The **Permission denied** state is the designed answer to the G2 §7 finding: it names what
was attempted, why the role cannot see it, and the nearest thing the person *can* do —
without revealing that specific data exists.

### Two construction notes that were verified, not assumed

**The focus ring is a padded wrapper, not a shadow.** A pair of zero-blur drop shadows —
the obvious way to draw a two-tone ring — renders *nothing* in Figma. It was built, screenshotted,
found invisible, diagnosed against three alternatives, and rebuilt as: the component is the
ring (transparent, 2px padding, 2px OUTSIDE stroke bound to `border/focus`), with the inner
frame as the control. The 2px gap shows the surface behind, which is exactly
`outline-offset: 2px` and is what keeps focus visible on an accent-coloured control.

**Auto-layout containers must have their fill cleared.** `figma.createAutoLayout()` returns a
frame with a default white fill, which paints an opaque block behind nested content and is
invisible until the dark mode is rendered. Every layout container in the specimens has
`fills = []`.

**`resize()` resets sizing modes — and this one bites silently.** A vertical container resized
after its sizing mode was set locks at that height and its children overflow invisibly. A sweep
across the library found **11 containers** in this state, including five Async state blocks and
all three Stat tiles, each clipping content while looking fine at a glance. The check is cheap
and worth re-running after any bulk edit:

```js
// content height vs declared height, for every VERTICAL fixed container
const content = pad + children.reduce((a, c) => a + c.height, 0) + gaps;
if (content > node.height) node.primaryAxisSizingMode = 'AUTO';
```

**Icon components need `SCALE` constraints.** An icon component is a 24px frame wrapping fixed
24px artwork. Resizing an *instance* to 14, 16 or 18px shrinks the frame but not the artwork,
so the glyph drifts off-centre and clips — which is exactly how the checkbox tick ended up
sitting in the corner of its box. Every icon component's child carries
`constraints: { horizontal: 'SCALE', vertical: 'SCALE' }`. **Caught by the owner in review, not
by the automated checks** — a reminder that geometry defects need eyes, not just contrast maths.

### Blocker — the library cannot live in file 01 yet

Components are bound to variables, and variables live in file **00 Foundations**. File 00 is
**not published as a team library**, and `get_libraries` on file 01 returns no organisation
libraries available to add — so file 01 cannot consume file 00's tokens. Publishing is a
Figma UI action and is not available through the API.

Consequently the pilot components are built on a clearly-named temporary page **in file 00**:
`Components (pilot) — moves to file 01 on library publish`. **Owner action:** publish file 00
as a team library, after which the components move to file 01 and re-point to the published
variables.

Related governance finding: file 01 already has **eight community libraries subscribed**
(Material 3 Design Kit, Simple Design System, iOS/iPadOS, macOS, watchOS, visionOS). None of
them is an approved design source for this product. They should be removed before the library
is published, or a designer will pull a Material 3 component into the system by accident.

## 10b. Chart palette

The Insight zone carries 20 content surfaces, so charts need their own colour family.
**The original foundations had none** — which would have forced every report to reuse
status hues and teach readers a meaning that was not there. Status colours are reserved
for good / warning / serious / critical and never come back as "series 4".

Both modes were **computed, not eyeballed** — each run through the palette validator
against its own surface, and each passing all six checks independently:

| Slot | Light | Dark |
|---|---|---|
| `chart/categorical/1` | #3B5BDB | #6478E4 |
| `chart/categorical/2` | #C46406 | #D4771A |
| `chart/categorical/3` | #0E8FA8 | #1C9DBA |
| `chart/categorical/4` | #5E8A00 | #6F9E0C |
| `chart/categorical/5` | #C9268F | #D244A0 |
| `chart/categorical/6` | #8A5A00 | #A87210 |
| `chart/categorical/7` | #0D9488 | #12A493 |
| `chart/categorical/8` | #7048C8 | #8A66DA |

Sequential (one hue, light→dark, magnitude only) and diverging (two hues with a **neutral
grey** midpoint, never a hue at the middle) are defined alongside them — 18 chart
variables in all.

**Dark is a selected set of steps, not a lightened copy.** The obvious approach — take the
light values and lift them — failed the dark lightness band on every slot. The light values
used unchanged in dark passed the band but produced two contrast warnings. The shipped dark
set was re-stepped until all six checks passed on their own terms.

Rules that ship with the family:

- Never a dual-axis chart. Two measures of different scale become two charts, small multiples, or an indexed series.
- Colour follows the entity, never its rank: a filter that removes a series must not repaint the survivors.
- For 2 or more series a legend is always present; 4 or fewer are also direct-labelled, so identity is never colour-alone.
- Values, labels and legend text wear text tokens - never the series colour.
- Every chart has a table view. It is the accessible equivalent, not an extra.
- 2px surface gap between adjacent or stacked fills; 2px surface ring where marks overlap.

## 11. Verification

```
node tools/check-contrast.mjs --report
node tools/build-design-system-doc.mjs
```

## 12. Open risks

| # | Item | Blocks |
|---|---|---|
| G3-1 | *(closed 28-Aug-2026, `D-017`)* — the accent hue is `#3D5AFE`, the one the product already ships. It clears both dark-mode thresholds at its own value, where the previous placeholder failed the control-boundary check at 2.92:1. | — |
| G3-2 | *(closed 28-Aug-2026, `D-022`)* — measured, not assumed: Inter carries **no** Devanagari. `Noto Sans Devanagari` is named in the contract, listed in every generated style's `fontFamilyFallback`, bundled at 400/500/600/700, and wired into the app's theme so the 18,737 Devanagari codepoints already shipping on the legal pages resolve to it. | — |
| G3-3 | Component library is **34 families** (17 variant sets + 17 standalone). It is pilot-ready but **not published** — see §10. | G3 exit |
| G3-6 | File 00 is not published as a team library, so components cannot live in file 01 and are on a temporary page in file 00. **Owner action required** (§10). | G3 exit |
| G3-10 | *(closed 28-Aug-2026, `D-012`)* — both halves. **The unguarded hop is guarded**: `docs/programme/figma-variables.json` is a literal export of the design file's 198 variables and `node tools/check-figma-variables.mjs` diffs `foundations.mjs` against it, comparing the ALIAS rather than the resolved colour. Its first run found one real divergence (`family/mono`: Figma "Roboto Mono", code "Inter"). **And the empty pages are filled**: `README & Status`, `Typography`, `Spacing & Grid`, `Breakpoints`, `Elevation` and `Motion` now carry specimens, so a designer opening the file sees the system rather than six blank pages. The Elevation and Breakpoints pages lead with what is wrong with them. | — |
| G3-9 | *(closed 28-Aug-2026, `D-014`)* — the library now covers **28 of the 30 states** the ledger declares, and `tools/state-homes.json` records which component expresses each one. Four gaps were filled: **Button / State=Loading** (`saving` + `submitting`, 39 routes — a design with no in-flight button is one that double-submits); **Bulk selection bar** (`bulk-selection`, 42 routes, drawn nowhere before, and it carries the page-vs-all-matching scope that is the actual trap); **Async / No results after filter** and **/ Not found** (50 routes that were all being served by `Empty`, which says the wrong sentence for each); and **/ Related empty** for a section inside a record that plainly exists. `partial` and `stale` went to **Inline notice**. The two without a home are `token-invalid` and `token-expired`, blocked on `Q-003`; the gate reports them on every run. **Enforced**: `check-design-system` stage S7 fails when a declared state has no entry, and when an entry names a state the ledger no longer declares. | — |
| G3-8 | *(closed 28-Aug-2026)* — the bar chart is now fluid (auto-layout throughout, gridlines on STRETCH constraints) and verified at 360 / 520 / 960. The line chart is **width variants**, not fluid: a line segment is a rotated vector and its geometry cannot reflow in Figma. Screens must pick the variant, never stretch the instance. | — |
| G3-7 | File 01 has 8 community libraries subscribed (Material 3, iOS, macOS, watchOS, visionOS, Simple Design System). None is an approved design source; remove before publishing. | G3 exit |
| G3-4 | Icon set not chosen. The ledger has ~45 navigation destinations needing distinct, legible glyphs at rail and bottom-nav sizes. | Component library |
| G3-5 | `Q-001` — no named design-system lead to own published library versions and the deprecation policy. | G3 exit |
