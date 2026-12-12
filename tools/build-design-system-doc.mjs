#!/usr/bin/env node
// Emits the G3 design-system deliverables from tools/foundations.mjs:
//   docs/programme/G3-DESIGN-SYSTEM.md   the reviewable specification
//   docs/programme/design-tokens.json    the machine-readable token contract
//
// The JSON is the code counterpart's input. It is deliberately NOT Dart: writing
// app/lib theme code is G6 implementation and is barred until G0-G4 are approved.
//
//   node tools/build-design-system-doc.mjs

import { writeFileSync, readFileSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';
import {
  PRIMITIVES,
  FONT,
  COMPONENT, SEMANTIC, CONTRACT, THRESHOLD, RULE_SOURCE, CHART,
  SPACE, RADIUS, TYPE, BREAKPOINTS, ELEVATION, ELEVATION_INK, OVERLAY, MOTION,
  resolve as resolvePrimitive, contrast,
} from './foundations.mjs';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');

// --- Figma variable counts -------------------------------------------------
// Derived, never written twice. A hardcoded literal here previously disagreed
// with the value the same run computed one section above (44 vs 45).
//
// VERIFIED against file bIRI07j8SI8A8AOzCxHGfg on 29-Aug-2026: SEVEN collections,
// 193 variables. Two things differ from the JSON grouping and are annotated in
// the table rather than smoothed over:
//   * the chart palette lives INSIDE the Semantic collection (45 + 18 = 63),
//     because it needs the same Light/Dark modes and Figma resolves modes per
//     collection;
//   * `elevation` has NO Figma collection at all - it ships in
//     design-tokens.json and as rendered specimens only.
// Type and Breakpoint expand into more Figma variables than their JSON group
// has keys, because one token becomes several primitives:
//   Type       = 12 styles x (size, line, weight) + 2 families = 38
//   Breakpoint = 4 bands x (min, design, columns, gutter)      = 16
const N_PRIMITIVE = Object.values(PRIMITIVES).reduce((a, g) => a + Object.keys(g).length, 0);
const N_SEMANTIC = Object.keys(SEMANTIC).length;
const N_CHART = Object.keys(CHART.categorical).length + Object.keys(CHART.sequential).length
  + Object.keys(CHART.diverging).length;
const N_SEMANTIC_COLLECTION = N_SEMANTIC + N_CHART;
const N_SCALE = Object.keys(SPACE).length + Object.keys(RADIUS).length;
// size + line + track per style, plus one `family/*` variable per declared face.
// The `+ 2` this used to hardcode became wrong the moment a third face was named
// (`family/ui-devanagari`, D-022), and the doc then reported 191 of 192 variables.
const N_TYPE_FIGMA = Object.keys(TYPE).length * 3 + Object.keys(FONT).length;
const N_BREAKPOINT_FIGMA = Object.keys(BREAKPOINTS).length * 4;
const N_MOTION_FIGMA = Object.keys(MOTION).filter((k) => k.startsWith('duration')).length
  + Object.keys(MOTION.easing).length + 1;
const N_OVERLAY_FIGMA = 1; // overlay/scrim - ink plus a per-mode alpha (D-042)
const N_TOTAL = N_PRIMITIVE + N_SEMANTIC_COLLECTION + N_SCALE + N_TYPE_FIGMA
  + N_BREAKPOINT_FIGMA + N_MOTION_FIGMA + N_OVERLAY_FIGMA;
// Spelled out rather than hardcoded: the word 'six' outlived the sixth collection once.
const N_COLLECTIONS = 7;
const COLLECTION_WORD = ['zero','one','two','three','four','five','six','seven','eight'][N_COLLECTIONS];

const NL = String.fromCharCode(10);
const MODES = ['light', 'dark'];

/* ------------------------------------------------------------ token contract */

const tokens = {
  $schema: 'https://design-tokens.org/community-group/format/',
  $description:
    'Anvatrix AI CRM design tokens, G3. Figma is the visual authority; this file is the ' +
    'generated code contract. Regenerate with node tools/build-design-system-doc.mjs. ' +
    'Do not hand-edit and do not seed it from any legacy theme.',
  primitive: Object.fromEntries(
    Object.entries(PRIMITIVES).map(([family, ramp]) => [
      family,
      Object.fromEntries(Object.entries(ramp).map(([step, v]) => [step, { $type: 'color', $value: v }])),
    ]),
  ),
  semantic: Object.fromEntries(
    Object.entries(SEMANTIC).map(([name, [l, d]]) => [
      name,
      { $type: 'color', $value: { light: resolvePrimitive(l), dark: resolvePrimitive(d) }, $ref: { light: l, dark: d } },
    ]),
  ),
  space: Object.fromEntries(Object.entries(SPACE).map(([k, v]) => [k, { $type: 'dimension', $value: v }])),
  radius: Object.fromEntries(Object.entries(RADIUS).map(([k, v]) => [k, { $type: 'dimension', $value: v }])),
  type: Object.fromEntries(Object.entries(TYPE).map(([k, v]) => [k, { $type: 'typography', $value: v }])),
  font: Object.fromEntries(Object.entries(FONT).map(([k, v]) => [k, { $type: 'fontFamily', $value: v }])),
  component: COMPONENT,
  chart: CHART,
  breakpoint: BREAKPOINTS,
  elevation: ELEVATION,
  elevationInk: ELEVATION_INK,
  overlay: OVERLAY,
  motion: MOTION,
};
// --check emits in memory and compares, so a hand-edited contract or a stale
// regeneration fails instead of being silently overwritten on the next run.
const CHECK = process.argv.includes('--check');
const emitted = [];
const put = (rel, body) => {
  const abs = join(root, rel);
  if (!CHECK) { writeFileSync(abs, body); return; }
  const current = existsSync(abs) ? readFileSync(abs, 'utf8') : null;
  if (current !== body) emitted.push(rel);
};

put('docs/programme/design-tokens.json', JSON.stringify(tokens, null, 1) + NL);

/* -------------------------------------------------------------- contrast table */

const results = [];
for (const [fg, bg, size] of CONTRACT) {
  for (let m = 0; m < MODES.length; m++) {
    const fgHex = resolvePrimitive(SEMANTIC[fg][m]);
    const bgHex = resolvePrimitive(SEMANTIC[bg][m]);
    const ratio = contrast(fgHex, bgHex);
    results.push({ mode: MODES[m], fg, bg, size, fgHex, bgHex, ratio, need: THRESHOLD[size], pass: ratio >= THRESHOLD[size] });
  }
}
const fails = results.filter((r) => !r.pass);
const tightest = results.reduce((a, b) => (b.ratio / b.need < a.ratio / a.need ? b : a));
const byRule = Object.keys(THRESHOLD).map((k) => {
  const rows = results.filter((r) => r.size === k);
  return '| `' + k + '` | ' + THRESHOLD[k].toFixed(2) + ':1 | ' + RULE_SOURCE[k] + ' | ' + rows.length + ' | ' + rows.filter((r) => r.pass).length + ' |';
}).join(NL);

const contrastRows = results
  .map((r) => '| ' + r.mode + ' | `' + r.fg + '` | `' + r.bg + '` | ' + r.size + ' | ' + r.need.toFixed(2) + ':1 | **' + r.ratio.toFixed(2) + ':1** | ' + (r.pass ? 'pass' : 'FAIL') + ' |')
  .join(NL);

/* ------------------------------------------------------------------ document */

const rampRow = (family, ramp) =>
  '| `' + family + '` | ' + Object.entries(ramp).map(([s, v]) => '`' + s + '` ' + v).join(' · ') + ' |';

const semRows = Object.entries(SEMANTIC)
  .map(([n, [l, d]]) => '| `' + n + '` | `' + l + '` ' + resolvePrimitive(l) + ' | `' + d + '` ' + resolvePrimitive(d) + ' |')
  .join(NL);

const typeRows = Object.entries(TYPE)
  .map(([n, t]) => '| `' + n + '` | ' + t.size + ' | ' + t.line + ' | ' + t.weight + ' | ' + t.track + ' |')
  .join(NL);

const bpRows = Object.entries(BREAKPOINTS)
  .map(([n, b]) => '| **' + n + '** | ' + b.min + (b.max ? '–' + b.max : '+') + ' | ' + b.design + ' | ' + b.columns + ' | ' + b.gutter + ' | ' + b.margin + ' |')
  .join(NL);

const md = `# G3 — Design System Foundations

> **Generated — do not hand-edit.** Produced by \`node tools/build-design-system-doc.mjs\`
> from \`tools/foundations.mjs\`. Enforced by \`node tools/check-contrast.mjs\`.
> Code contract: [\`design-tokens.json\`](design-tokens.json).

**Status:** foundations complete · **39 component families** · 38-glyph icon set · validated chart palette · **Date:** 2026-08-28

## 1. Authority and provenance

Figma file **00 Foundations** (\`bIRI07j8SI8A8AOzCxHGfg\`) is the visual authority; this
document and \`design-tokens.json\` are its generated code contract. **Nothing here is
derived from \`app/lib/core/theme.dart\` or any other legacy visual source** — see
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
${Object.entries(PRIMITIVES).map(([f, r]) => rampRow(f, r)).join(NL)}

> **\`accent\` is the hue the product ships (\`Q-007\` answered, \`D-017\`).** \`accent/500\` is
> \`#3D5AFE\`, the application's own \`AppColors.primary\`, and the ramp is anchored on it so
> rebuilt and legacy screens do not sit side by side in two different indigos. Changing it
> later re-anchors one primitive family and re-runs one command; every frame is
> variable-bound and follows without being touched.

## 3. Semantic tokens

${Object.keys(SEMANTIC).length} tokens, each aliased to a primitive per mode. Both modes ship together:
a palette that only passes in light is not a passing palette.

| Token | Light | Dark |
|---|---|---|
${semRows}

### Two design decisions worth stating

**\`border/control\` is separate from \`border/default\`.** A border that *identifies a
control* (an input outline, a checkbox edge) is bound by WCAG 2.2 SC 1.4.11 at 3:1. A
border that merely separates (a card outline, a table rule) is decorative and is not.
Collapsing them into one token forces either inaccessible inputs or unnecessarily heavy
chrome on every dense table. They are two different jobs, so they are two tokens.

**Focus is a two-tone ring.** A single accent ring measured **1.00:1** against
\`action/primary/bg\` — a keyboard user focusing the primary button would have seen
nothing at all. \`border/focus-offset\` sits between the control and the accent ring:

In code this is simply:

\`\`\`
outline: 2px solid {border/focus};
outline-offset: 2px;
\`\`\`

The 2px gap shows the surface behind the control, which is what breaks the same-hue
collision. \`border/focus-offset\` exists as a token for surfaces where the gap cannot fall
through to a known background. See §10 for the Figma construction, which is not the obvious one.

**This was found by the automated check, not by review.**

## 4. Contrast evidence

**${results.length} pairs checked across ${MODES.length} modes — ${results.length - fails.length} pass, ${fails.length} fail.**
Tightest margin: \`${tightest.fg}\` on \`${tightest.bg}\` (${tightest.mode}) at
**${tightest.ratio.toFixed(2)}:1** against a ${tightest.need}:1 target.

Not every threshold is a WCAG requirement, and the document says which is which rather
than implying blanket conformance:

| Class | Threshold | Rule source | Pairs | Passing |
|---|---:|---|---:|---:|
${byRule}

Colour is never the only signal. Every status surface also carries an icon and a text
label (SC 1.4.1 Use of Colour) — a component rule, enforced in the library, that no
contrast ratio can express.

<details>
<summary>Full contrast matrix (${results.length} pairs)</summary>

| Mode | Foreground | Background | Class | Target | Measured | Result |
|---|---|---|---|---:|---:|---|
${contrastRows}

</details>

## 5. Type scale

UI face \`Inter\`; mono face \`Roboto Mono\` for codes, IDs and column-aligned amounts.

**The body step is 14/20, not 16.** A 42-surface table product reads better at 14 with
generous line height than at 16 with cramped rows. Long-form prose is not this product's
job.

| Token | Size | Line | Weight | Tracking |
|---|---:|---:|---|---:|
${typeRows}

> **Open (\`Q-008\`):** Devanagari coverage is unverified. The product is used in India and
> the ledger shows free-text names throughout. A UI face without Devanagari will fall back
> mid-string and break the vertical rhythm. Must be settled before the component library
> is published.

## 6. Spacing, radius, elevation

4pt base grid. Spacing: ${Object.entries(SPACE).map(([k, v]) => '\`' + k + '\`=' + v).join(' · ')}

Radius: ${Object.entries(RADIUS).map(([k, v]) => '\`' + k + '\`=' + v).join(' · ')}

Elevation is a 5-step shadow budget (0–4). Level 0 is flat; 1 is a resting card; 2 a
raised surface; 3 a popover or sheet; 4 a modal. Nothing in the product uses more.

## 7. Breakpoints

Bands are defined by **available width and content pressure, not device brand**.

| Band | Width range | Design width | Columns | Gutter | Margin |
|---|---|---:|---:|---:|---:|
${bpRows}

Intermediate reflow is documented per component, not left to chance: a design approved at
one desktop width is not approved.

## 8. Motion

${Object.entries(MOTION).filter(([k]) => k.startsWith('duration')).map(([k, v]) => '- \`' + k + '\` — ' + v + 'ms').join(NL)}

Easings: ${Object.entries(MOTION.easing).map(([k, v]) => '\`' + k + '\` ' + v).join(' · ')}

**Reduced motion:** ${MOTION.reducedMotion}

## 9. Figma ↔ code traceability

| Layer | Figma | Code contract |
|---|---|---|
| Primitives | \`Primitives\` collection, ${N_PRIMITIVE} variables | \`design-tokens.json\` → \`primitive\` |
| Semantic | \`Semantic\` collection, ${N_SEMANTIC_COLLECTION} variables, Light + Dark modes | → \`semantic\` (${N_SEMANTIC}) and \`chart\` (${N_CHART}) |
| Scale | \`Scale\` collection, ${N_SCALE} variables | → \`space\`, \`radius\` |
| Type | \`Type\` collection, ${N_TYPE_FIGMA} variables | → \`type\` |
| Breakpoint | \`Breakpoint\` collection, ${N_BREAKPOINT_FIGMA} variables | → \`breakpoint\` |
| Motion | \`Motion\` collection, ${N_MOTION_FIGMA} variables | → \`motion\` |
| Overlay | \`Overlay\` collection, ${N_OVERLAY_FIGMA} variable, Light + Dark modes | → \`overlay\` |
| Elevation | **no Figma collection** | → \`elevation\` (JSON and rendered specimens only) |

**${N_TOTAL} Figma variables** in ${COLLECTION_WORD} collections in file \`bIRI07j8SI8A8AOzCxHGfg\`,
counted from the file on 29-Aug-2026. The chart palette shares the \`Semantic\`
collection because Figma resolves modes per collection and it needs the same
Light/Dark pair; \`elevation\` was never pushed to Figma and exists only here.

No Dart is written yet, deliberately. Building the theme package in \`app/lib\` is G6
implementation and is barred until G0–G4 are approved (approved-baseline §05 HARD RULE).
\`design-tokens.json\` is the handoff that G6 consumes.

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
ring (transparent, 2px padding, 2px OUTSIDE stroke bound to \`border/focus\`), with the inner
frame as the control. The 2px gap shows the surface behind, which is exactly
\`outline-offset: 2px\` and is what keeps focus visible on an accent-coloured control.

**Auto-layout containers must have their fill cleared.** \`figma.createAutoLayout()\` returns a
frame with a default white fill, which paints an opaque block behind nested content and is
invisible until the dark mode is rendered. Every layout container in the specimens has
\`fills = []\`.

**\`resize()\` resets sizing modes — and this one bites silently.** A vertical container resized
after its sizing mode was set locks at that height and its children overflow invisibly. A sweep
across the library found **11 containers** in this state, including five Async state blocks and
all three Stat tiles, each clipping content while looking fine at a glance. The check is cheap
and worth re-running after any bulk edit:

\`\`\`js
// content height vs declared height, for every VERTICAL fixed container
const content = pad + children.reduce((a, c) => a + c.height, 0) + gaps;
if (content > node.height) node.primaryAxisSizingMode = 'AUTO';
\`\`\`

**Icon components need \`SCALE\` constraints.** An icon component is a 24px frame wrapping fixed
24px artwork. Resizing an *instance* to 14, 16 or 18px shrinks the frame but not the artwork,
so the glyph drifts off-centre and clips — which is exactly how the checkbox tick ended up
sitting in the corner of its box. Every icon component's child carries
\`constraints: { horizontal: 'SCALE', vertical: 'SCALE' }\`. **Caught by the owner in review, not
by the automated checks** — a reminder that geometry defects need eyes, not just contrast maths.

### Blocker — the library cannot live in file 01 yet

Components are bound to variables, and variables live in file **00 Foundations**. File 00 is
**not published as a team library**, and \`get_libraries\` on file 01 returns no organisation
libraries available to add — so file 01 cannot consume file 00's tokens. Publishing is a
Figma UI action and is not available through the API.

Consequently the pilot components are built on a clearly-named temporary page **in file 00**:
\`Components (pilot) — moves to file 01 on library publish\`. **Owner action:** publish file 00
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
${Object.entries(CHART.categorical).map(([k, [l, d]]) => '| `chart/categorical/' + k + '` | ' + l + ' | ' + d + ' |').join(NL)}

Sequential (one hue, light→dark, magnitude only) and diverging (two hues with a **neutral
grey** midpoint, never a hue at the middle) are defined alongside them — 18 chart
variables in all.

**Dark is a selected set of steps, not a lightened copy.** The obvious approach — take the
light values and lift them — failed the dark lightness band on every slot. The light values
used unchanged in dark passed the band but produced two contrast warnings. The shipped dark
set was re-stepped until all six checks passed on their own terms.

Rules that ship with the family:

${CHART.rules.map((r) => '- ' + r).join(NL)}

## 11. Verification

\`\`\`
node tools/check-contrast.mjs --report
node tools/build-design-system-doc.mjs
\`\`\`

## 12. Open risks

| # | Item | Blocks |
|---|---|---|
| G3-1 | *(closed 28-Aug-2026, \`D-017\`)* — the accent hue is \`#3D5AFE\`, the one the product already ships. It clears both dark-mode thresholds at its own value, where the previous placeholder failed the control-boundary check at 2.92:1. | — |
| G3-2 | *(closed 28-Aug-2026, \`D-022\`)* — measured, not assumed: Inter carries **no** Devanagari. \`Noto Sans Devanagari\` is named in the contract, listed in every generated style's \`fontFamilyFallback\`, bundled at 400/500/600/700, and wired into the app's theme so the 18,737 Devanagari codepoints already shipping on the legal pages resolve to it. | — |
| G3-3 | Component library is **34 families** (17 variant sets + 17 standalone). It is pilot-ready but **not published** — see §10. | G3 exit |
| G3-6 | File 00 is not published as a team library, so components cannot live in file 01 and are on a temporary page in file 00. **Owner action required** (§10). | G3 exit |
| G3-10 | *(closed 28-Aug-2026, \`D-012\`)* — both halves. **The unguarded hop is guarded**: \`docs/programme/figma-variables.json\` is a literal export of the design file's ${N_TOTAL} variables and \`node tools/check-figma-variables.mjs\` diffs \`foundations.mjs\` against it, comparing the ALIAS rather than the resolved colour. Its first run found one real divergence (\`family/mono\`: Figma "Roboto Mono", code "Inter"). **And the empty pages are filled**: \`README & Status\`, \`Typography\`, \`Spacing & Grid\`, \`Breakpoints\`, \`Elevation\` and \`Motion\` now carry specimens, so a designer opening the file sees the system rather than six blank pages. The Elevation and Breakpoints pages lead with what is wrong with them. | — |
| G3-9 | *(closed 28-Aug-2026, \`D-014\`)* — the library now covers **28 of the 30 states** the ledger declares, and \`tools/state-homes.json\` records which component expresses each one. Four gaps were filled: **Button / State=Loading** (\`saving\` + \`submitting\`, 39 routes — a design with no in-flight button is one that double-submits); **Bulk selection bar** (\`bulk-selection\`, 42 routes, drawn nowhere before, and it carries the page-vs-all-matching scope that is the actual trap); **Async / No results after filter** and **/ Not found** (50 routes that were all being served by \`Empty\`, which says the wrong sentence for each); and **/ Related empty** for a section inside a record that plainly exists. \`partial\` and \`stale\` went to **Inline notice**. The two without a home are \`token-invalid\` and \`token-expired\`, blocked on \`Q-003\`; the gate reports them on every run. **Enforced**: \`check-design-system\` stage S7 fails when a declared state has no entry, and when an entry names a state the ledger no longer declares. | — |
| G3-8 | *(closed 28-Aug-2026)* — the bar chart is now fluid (auto-layout throughout, gridlines on STRETCH constraints) and verified at 360 / 520 / 960. The line chart is **width variants**, not fluid: a line segment is a rotated vector and its geometry cannot reflow in Figma. Screens must pick the variant, never stretch the instance. | — |
| G3-7 | File 01 has 8 community libraries subscribed (Material 3, iOS, macOS, watchOS, visionOS, Simple Design System). None is an approved design source; remove before publishing. | G3 exit |
| G3-4 | Icon set not chosen. The ledger has ~45 navigation destinations needing distinct, legible glyphs at rail and bottom-nav sizes. | Component library |
| G3-5 | \`Q-001\` — no named design-system lead to own published library versions and the deprecation policy. | G3 exit |
`;

put('docs/programme/G3-DESIGN-SYSTEM.md', md);

if (CHECK && emitted.length) {
  console.error('[design-system] FAIL — these are out of date or hand-edited:');
  for (const f of emitted) console.error('  - ' + f);
  console.error('\nRegenerate with: node tools/build-design-system-doc.mjs');
  process.exit(1);
}
console.log('[design-system] ' + md.split(NL).length + ' lines; ' + results.length + ' contrast pairs, ' + fails.length + ' failing');
console.log('[design-system] tokens: ' + Object.keys(SEMANTIC).length + ' semantic, ' +
  Object.values(PRIMITIVES).reduce((a, r) => a + Object.keys(r).length, 0) + ' primitive');
