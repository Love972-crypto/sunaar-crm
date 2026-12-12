// G3 foundations - the single source for the design-system primitives and the
// semantic tokens built on them.
//
// Designed from first principles for THIS product's measured shape (see
// docs/programme/ROUTE-ROLE-STATE-LEDGER.md): 42 data-operation surfaces and 20
// content surfaces dominate, so the system is neutral-led with one accent doing the
// work of hierarchy; 7 personas span 7 to 45 navigation destinations, so density has
// to hold at both ends; mobile workforce journeys are one-handed and keyboard-heavy.
//
// NOT derived from app/lib/core/theme.dart or any legacy visual source
// (docs/programme/PROHIBITED-UI-SOURCES.md).
//
// Every foreground/background pair this file declares is contrast-checked by
// tools/check-contrast.mjs against the WCAG 2.2 AA target in approved-baseline S10.

export const PRIMITIVES = {
  // Neutral ramp, very slightly cool. The workhorse: dense tables, rails, borders.
  neutral: {
    0: '#FFFFFF',
    50: '#F7F8FA',
    100: '#EEF0F4',
    200: '#E1E5EB',
    300: '#CBD2DB',
    400: '#A5AFBD',
    500: '#788798',
    600: '#5A6577',
    700: '#434D5C',
    800: '#2E3643',
    900: '#1C232D',
    950: '#111720',
    1000: '#000000',
  },
  // Accent. PLACEHOLDER pending the brand decision (Q-007) - the ramp shape and every
  // contrast relationship stay valid when the hue is replaced.
  accent: {
    50: '#EDEFFF',
    100: '#DCE1FF',
    200: '#BCC6FF',
    300: '#91A1FE',
    400: '#667CFE',
    // 425 is the DARK hover step, and the only survivor of a pair. On the dark
    // surface white text needs the fill DARK (>=4.5:1) while a fill-only
    // boundary needs it LIGHT (>=3:1); those pull apart and leave a window
    // ~1.07:1 wide. `accent/450` existed to sit in that window and was DELETED
    // in `D-017`: re-anchoring the ramp on the shipping hue #3D5AFE let dark
    // rest and light rest share `accent/500`, leaving 450 with no consumer.
    //
    // The window is no longer load-bearing either. `D-026` moved SC 1.4.11 onto
    // the control BOUNDARY (`action/*/border`), which satisfies it independently
    // of the fill — so a dark hover only has to stay legible under white text,
    // not also carry the boundary.
    425: '#4561FE',
    500: '#3D5AFE',
    600: '#3149CE',
    700: '#2639A0',
    800: '#1D2B79',
    900: '#16205B',
  },
  success: { 50: '#E8F7EE', 100: '#C4EAD4', 300: '#57BC80', 500: '#127F47', 700: '#0A5730' },
  warning: { 50: '#FFF6E6', 100: '#F7D79B', 300: '#DC9B2B', 500: '#8F5A06', 700: '#653F04' },
  // 400 is dark-mode only — the same reasoning as accent/425 above.
  danger: { 50: '#FDECEC', 100: '#F9CFCF', 300: '#E57373', 400: '#CC3E3E', 500: '#C02626', 700: '#871A1A' },
  info: { 50: '#E8F3FD', 100: '#C5E2F9', 300: '#54ABE8', 500: '#0A67AC', 700: '#074A7A' },
};

/** Semantic tokens. Each value is [lightPrimitive, darkPrimitive]. */
export const SEMANTIC = {
  'bg/canvas': ['neutral.50', 'neutral.950'],
  'bg/surface': ['neutral.0', 'neutral.900'],
  'bg/surface-raised': ['neutral.0', 'neutral.800'],
  'bg/sunken': ['neutral.100', 'neutral.950'],
  // bg/inverse is the OPPOSITE of the current surface - correct for a tooltip, wrong for
  // a brand panel, which must stay the same colour in both modes. Using inverse for the
  // sign-in panel flipped it to light in dark mode and inverted the whole composition.
  'bg/inverse': ['neutral.900', 'neutral.50'],
  'bg/brand': ['accent.900', 'accent.900'],
  'bg/hover': ['neutral.100', 'neutral.800'],
  'bg/selected': ['accent.50', 'accent.900'],
  'bg/disabled': ['neutral.100', 'neutral.800'],

  // The wordmark and any brand-coloured LABEL. Distinct from bg/brand, which is a
  // background and is deliberately the same value in both modes: a text node bound to
  // bg/brand stayed accent/900 in dark mode and sat at 1.05:1 on the dark rail (D-061).
  'text/brand': ['accent.900', 'accent.200'],

  'text/primary': ['neutral.900', 'neutral.50'],
  'text/secondary': ['neutral.700', 'neutral.300'],
  'text/tertiary': ['neutral.600', 'neutral.400'],
  'text/disabled': ['neutral.500', 'neutral.500'],
  'text/inverse': ['neutral.0', 'neutral.950'],
  'text/link': ['accent.600', 'accent.300'],
  'text/on-accent': ['neutral.0', 'neutral.0'],

  // border/subtle and border/default are DECORATIVE separation (card outlines, table
  // rules). border/control is the one that identifies an interactive control - an input
  // outline, a checkbox edge - and is therefore bound by WCAG 2.2 SC 1.4.11 at 3:1.
  'border/subtle': ['neutral.200', 'neutral.800'],
  'border/default': ['neutral.300', 'neutral.700'],
  'border/control': ['neutral.500', 'neutral.400'],
  'border/strong': ['neutral.600', 'neutral.300'],
  // Focus is a TWO-TONE ring, not a single colour. A one-tone accent ring vanishes on
  // an accent-coloured control (measured: 1.00:1 on action/primary/bg). The offset ring
  // sits between the control and the accent ring, so focus is visible on ANY background.
  //   outline: 2px focus/ring, offset 2px, over a 2px focus/offset halo.
  'border/focus': ['accent.500', 'accent.300'],
  'border/focus-offset': ['neutral.0', 'neutral.950'],

  'action/primary/bg': ['accent.500', 'accent.500'],
  'action/primary/bg-hover': ['accent.600', 'accent.425'],
  'action/primary/fg': ['neutral.0', 'neutral.0'],
  'action/secondary/bg': ['neutral.0', 'neutral.800'],
  'action/secondary/fg': ['neutral.800', 'neutral.100'],
  'action/danger/bg': ['danger.500', 'danger.400'],
  'action/danger/bg-hover': ['danger.700', 'danger.500'],
  'action/danger/fg': ['neutral.0', 'neutral.0'],
  /* The one AFFIRMATIVE filled control. `status/success/*` is a chip - a tinted
   * background carrying dark green text - and cannot fill a button that prints
   * white. The forcing case is the punch circle (`punch_in_out_page.dart:1264`),
   * a 152px solid whose accent is `success` for PUNCH IN and `error` for PUNCH
   * OUT; the danger half already had a token and the success half did not, so
   * every green control in the file was drawing the primary blue instead.
   * Held at one value across modes, like `action/primary/bg`: the green that
   * keeps white legible is already dark enough to clear a dark surface, so the
   * mode split danger needs (see below) does not arise. */
  'action/success/bg': ['success.500', 'success.500'],
  'action/success/fg': ['neutral.0', 'neutral.0'],

  /* The control BOUNDARY, which is what actually carries SC 1.4.11 for a filled
   * button. The FILL cannot: #3D5AFE on dark `bg/surface-raised` #2E3643 is
   * 2.37:1 against a 3:1 requirement, and no fill satisfies both that and white
   * text at 4.5:1 - the window is ~1.07:1 wide. `D-013` and `D-017` both said
   * the durable fix was a bordered dark button; the D-026 audit produced the
   * forcing case, because `destructive-confirm` is a DIALOG and a dialog sits on
   * exactly that raised surface.
   *
   * Light equals the fill, so the border is invisible and moves no pixel there. */
  'action/primary/border': ['accent.500', 'neutral.400'],
  'action/danger/border': ['danger.500', 'neutral.400'],
  'action/success/border': ['success.500', 'neutral.400'],

  'status/success/bg': ['success.50', 'success.700'],
  'status/success/fg': ['success.500', 'success.50'],
  'status/success/border': ['success.100', 'success.500'],
  'status/warning/bg': ['warning.50', 'warning.700'],
  'status/warning/fg': ['warning.500', 'warning.50'],
  'status/warning/border': ['warning.100', 'warning.500'],
  'status/danger/bg': ['danger.50', 'danger.700'],
  'status/danger/fg': ['danger.500', 'danger.50'],
  'status/danger/border': ['danger.100', 'danger.500'],
  'status/info/bg': ['info.50', 'info.700'],
  'status/info/fg': ['info.500', 'info.50'],
  'status/info/border': ['info.100', 'info.500'],

  'nav/rest-fg': ['neutral.700', 'neutral.300'],
  'nav/active-fg': ['accent.600', 'accent.300'],
  'nav/active-bg': ['accent.50', 'accent.900'],
  'nav/zone-fg': ['neutral.600', 'neutral.400'],
};

/**
 * Categorical data palette for charts. SEPARATE from the status palette by design:
 * status colours are reserved for good/warning/serious/critical and must never come
 * back as "series 4". Without this family, every report in the Insight zone would have
 * reused status hues and taught users a meaning that was not there.
 *
 * Assigned in FIXED ORDER, never cycled. A ninth series folds into "Other", small
 * multiples, or a composite encoding - it is never a generated hue.
 *
 * Both modes were produced by running the palette validator, not by eye:
 *   node scripts/validate_palette.js "<hex,...>" --mode light|dark
 * Light and dark each pass all six checks independently. Dark is a SELECTED set of
 * steps, not an automatic lightening of the light set (which failed the band check).
 */
export const CHART = {
  categorical: {
    1: ['#3B5BDB', '#6478E4'],
    2: ['#C46406', '#D4771A'],
    3: ['#0E8FA8', '#1C9DBA'],
    4: ['#5E8A00', '#6F9E0C'],
    5: ['#C9268F', '#D244A0'],
    6: ['#8A5A00', '#A87210'],
    7: ['#0D9488', '#12A493'],
    8: ['#7048C8', '#8A66DA'],
  },
  // Sequential = ONE hue, light -> dark. Magnitude only.
  sequential: {
    1: ['#E3E9FF', '#1E2A5A'],
    2: ['#B9C6FB', '#2E3F8F'],
    3: ['#8A9CF2', '#4457C4'],
    4: ['#5B6FE0', '#6478E4'],
    5: ['#3348B4', '#93A4F0'],
  },
  // Diverging = two hues + a NEUTRAL GREY midpoint. Never a hue at the middle.
  diverging: {
    'neg-2': ['#C46406', '#D4771A'],
    'neg-1': ['#E0A268', '#A8600F'],
    mid: ['#E1E5EB', '#434D5C'],
    'pos-1': ['#8A9CF2', '#3E4E9E'],
    'pos-2': ['#3B5BDB', '#6478E4'],
  },
  rules: [
    'Never a dual-axis chart. Two measures of different scale become two charts, small multiples, or an indexed series.',
    'Colour follows the entity, never its rank: a filter that removes a series must not repaint the survivors.',
    'For 2 or more series a legend is always present; 4 or fewer are also direct-labelled, so identity is never colour-alone.',
    'Values, labels and legend text wear text tokens - never the series colour.',
    'Every chart has a table view. It is the accessible equivalent, not an extra.',
    '2px surface gap between adjacent or stacked fills; 2px surface ring where marks overlap.',
  ],
};

/**
 * Foreground/background pairs that MUST hold, and the rule each one answers to.
 *
 *   'body'   WCAG 2.2 AA SC 1.4.3 - 4.5:1 for text below 18.66px regular / 14px bold.
 *   'large'  WCAG 2.2 AA SC 1.4.3 - 3:1 for text at or above that size.
 *   'ui'     WCAG 2.2 AA SC 1.4.11 - 3:1 for visual information REQUIRED to identify a
 *            control or its state (input outlines, focus rings, checkbox edges).
 *   'decor'  NOT a WCAG requirement. Card outlines, table rules and banner edges are
 *            decorative: removing them loses polish, not meaning. House floor 1.15:1 so
 *            separation stays visible without forcing heavy chrome onto dense tables.
 *   'exempt' WCAG explicitly exempts inactive (disabled) components from 1.4.3 and
 *            1.4.11. House floor 3:1 anyway, because unreadable disabled text is a
 *            usability failure even when it is a conformance pass.
 *
 * Status colour is never the only signal: every status surface also carries an icon and
 * a text label (SC 1.4.1 Use of Colour). That is a component rule, enforced in the
 * library, not something a contrast ratio can express.
 */
export const CONTRACT = [
  ['text/primary', 'bg/canvas', 'body'],
  ['text/primary', 'bg/surface', 'body'],
  ['text/primary', 'bg/surface-raised', 'body'],
  ['text/secondary', 'bg/canvas', 'body'],
  ['text/secondary', 'bg/surface', 'body'],
  ['text/tertiary', 'bg/surface', 'body'],
  ['text/link', 'bg/surface', 'body'],
  ['text/inverse', 'bg/inverse', 'body'],
  ['text/on-accent', 'bg/brand', 'body'],
  ['text/primary', 'bg/hover', 'body'],
  ['text/primary', 'bg/selected', 'body'],
  ['text/disabled', 'bg/disabled', 'exempt'],

  ['action/primary/fg', 'action/primary/bg', 'body'],
  ['action/primary/fg', 'action/primary/bg-hover', 'body'],
  ['action/danger/fg', 'action/danger/bg-hover', 'body'],
  ['action/secondary/fg', 'action/secondary/bg', 'body'],
  ['action/danger/fg', 'action/danger/bg', 'body'],
  ['action/success/fg', 'action/success/bg', 'body'],

  ['status/success/fg', 'status/success/bg', 'body'],
  ['status/warning/fg', 'status/warning/bg', 'body'],
  ['status/danger/fg', 'status/danger/bg', 'body'],
  ['status/info/fg', 'status/info/bg', 'body'],

  ['nav/rest-fg', 'bg/surface', 'body'],
  ['nav/active-fg', 'nav/active-bg', 'body'],
  ['nav/zone-fg', 'bg/surface', 'body'],
  ['text/brand', 'bg/surface', 'body'],
  ['text/brand', 'bg/canvas', 'body'],

  // Identify a control or its state -> WCAG 1.4.11 applies.
  ['border/control', 'bg/surface', 'ui'],
  ['border/control', 'bg/canvas', 'ui'],
  ['border/strong', 'bg/surface', 'ui'],
  ['border/focus', 'bg/surface', 'ui'],
  ['border/focus', 'bg/canvas', 'ui'],
  // The two-tone focus ring must survive being placed on a same-hue control.
  ['border/focus', 'border/focus-offset', 'ui'],
  // A FILLED control with no border is identified by its fill alone, so the fill
  // must separate from whatever it sits on (SC 1.4.11). The contract had no such
  // pair until 28-Aug-2026 — which is how a dark-mode primary button could have
  // been darkened for white text and stopped being visible against the surface
  // with every declared check still green.
  ['action/primary/bg', 'bg/surface', 'ui'],
  ['action/primary/bg', 'bg/canvas', 'ui'],
  ['action/primary/bg-hover', 'bg/surface', 'ui'],
  ['action/danger/bg', 'bg/surface', 'ui'],
  ['action/danger/bg', 'bg/canvas', 'ui'],
  ['action/success/bg', 'bg/surface', 'ui'],
  ['action/success/bg', 'bg/canvas', 'ui'],

  // The boundary against every surface a filled button actually sits on -
  // INCLUDING `bg/surface-raised`, which the fill pairs above never covered and
  // which is the surface a dialog uses. That omission is how a 2.37:1 control
  // passed a green gate (D-026).
  ['action/primary/border', 'bg/surface', 'ui'],
  ['action/primary/border', 'bg/surface-raised', 'ui'],
  ['action/primary/border', 'bg/canvas', 'ui'],
  ['action/danger/border', 'bg/surface', 'ui'],
  ['action/danger/border', 'bg/surface-raised', 'ui'],
  ['action/danger/border', 'bg/canvas', 'ui'],
  ['action/success/border', 'bg/surface', 'ui'],
  ['action/success/border', 'bg/surface-raised', 'ui'],
  ['action/success/border', 'bg/canvas', 'ui'],
  ['border/focus-offset', 'action/primary/bg', 'ui'],
  ['border/focus-offset', 'action/danger/bg', 'ui'],
  ['border/focus-offset', 'action/success/bg', 'ui'],
  ['border/focus-offset', 'bg/inverse', 'ui'],

  // Decorative separation -> house floor only.
  ['border/subtle', 'bg/surface', 'decor'],
  ['border/default', 'bg/surface', 'decor'],
  ['border/default', 'bg/canvas', 'decor'],
  ['status/success/border', 'status/success/bg', 'decor'],
  ['status/warning/border', 'status/warning/bg', 'decor'],
  ['status/danger/border', 'status/danger/bg', 'decor'],
  ['status/info/border', 'status/info/bg', 'decor'],
];

export const SPACE = { 0: 0, 25: 2, 50: 4, 75: 6, 100: 8, 150: 12, 200: 16, 250: 20, 300: 24, 400: 32, 500: 40, 600: 48, 800: 64, 1000: 80, 1200: 96 };
export const RADIUS = { none: 0, xs: 4, sm: 6, md: 8, lg: 12, xl: 16, pill: 999 };

// FONT — the families the type scale binds, so no Dart file ever hardcodes one.
//
// EXPORTED FROM FIGMA, not chosen here. Both values are the `Type` collection's
// `family/ui` and `family/mono` variables, verified against
// docs/programme/figma-variables.json by tools/check-figma-variables.mjs.
//
// `mono` was briefly written as 'Inter' on the reasoning that no frame uses a
// monospace face and app/pubspec.yaml bundles only Inter. That was wrong twice:
// the design file DOES declare Roboto Mono, and substituting a different family
// in code is exactly the invention the UI Source Rule forbids. The parity gate
// caught it on its first run.
//
// The app does not bundle Roboto Mono, so `type['mono/md']` currently falls back
// to a platform face. That is a recorded deviation, not a silent one — see
// tools/design-deviations.json and Q-011. Nothing renders in mono today.
/* Inter carries NO Devanagari — U+0905, U+0915 and U+093F are absent from every
 * bundled weight, read out of the TTF cmap on 28-Aug-2026. The product is used
 * in India and the route ledger shows free-text names throughout, so without a
 * named fallback the platform picks one and the same string gets a different
 * metric on every device. `uiDevanagari` names it instead (Q-008, D-022). */
export const FONT = {
  ui: 'Inter',
  uiDevanagari: 'Noto Sans Devanagari',
  mono: 'Roboto Mono',
};

// COMPONENT — the geometry and token bindings of the library components.
//
// MEASURED, not designed here. Every number below was read out of the component
// set in Figma file bIRI07j8SI8A8AOzCxHGfg on 28-Aug-2026 with the Plugin API,
// including which semantic variable each fill, stroke and label is bound to.
// Nothing in this block is a choice made in JavaScript; changing a value here
// without changing the frame makes the two disagree.
//
// This exists because the app's single ThemeData bakes the LEGACY scale into 8
// Material sub-themes, so a screen that drops a FilledButton inherits legacy
// geometry ambiently - no import, no symbol, nothing a scanner can see. The
// contract differs on every dimension: button height 40 vs 48, radius 8 vs 12,
// label 14/Medium vs 15/w600.
//
// These are NOT applied globally. They are emitted as a scoped Theme an adopted
// screen opts into; see AnvTheme in packages/anvatrix_ds.
export const COMPONENT = {
  button: {
    height: 40,
    padX: 16,
    padY: 10,
    gap: 8,
    radius: 8,
    label: 'label/md',                 // 14 / Medium
    focus: { ring: 2, offset: 2, radius: 10, color: 'border/focus' },
    variants: {
      // primary and danger carry a border because their FILL cannot satisfy
      // SC 1.4.11 on a dark raised surface (2.37:1 and 2.51:1). In light the
      // border resolves to the same value as the fill, so it is invisible.
      primary:   { bg: 'action/primary/bg',   bgHover: 'action/primary/bg-hover', fg: 'action/primary/fg',   border: 'action/primary/border' },
      secondary: { bg: 'action/secondary/bg', bgHover: 'bg/hover',                fg: 'action/secondary/fg', border: 'border/control' },
      danger:    { bg: 'action/danger/bg',    bgHover: 'action/danger/bg-hover',  fg: 'action/danger/fg',    border: 'action/danger/border' },
      ghost:     { bg: null,                  bgHover: 'bg/hover',                fg: 'text/primary',        border: null },
    },
    disabled: { bg: 'bg/disabled', fg: 'text/disabled', border: 'border/default' },
  },

  field: {
    height: 40,
    padX: 12,
    radius: 8,
    gap: 6,                            // label -> control -> helper
    bg: 'bg/surface',
    border: 'border/control',
    borderWidth: 1,
    text: 'body/md',                   // 14 / Regular
    textColor: 'text/primary',
    placeholder: 'text/tertiary',
    label: 'label/sm',                 // 13 / Medium
    labelColor: 'text/secondary',
    helper: 'caption',                 // 12 / Regular
    helperColor: 'text/tertiary',
    focus: { ring: 2, offset: 2, radius: 10, color: 'border/focus' },
    error: { border: 'status/danger/fg', borderWidth: 2, helperColor: 'status/danger/fg' },
    disabled: { bg: 'bg/disabled', border: 'border/default', fg: 'text/disabled' },
  },

  card:    { radius: 12, bg: 'bg/surface', border: 'border/subtle', borderWidth: 1 },
  // `titleColor` is NOT optional. Every AnvType style is `inherit: false` with a
  // baked LIGHT text colour, so a title emitted without an explicit colour paints
  // #1C232D on a dark #2E3643 dialog - 1.30:1. `menu`, `tooltip` and `toast` all
  // carry a colour; dialog was the only one that did not, and that omission was
  // the whole bug (found by the D-026 audit).
  dialog:  { radius: 16, pad: 24, gap: 12, bg: 'bg/surface-raised', title: 'heading/md', titleColor: 'text/primary' },
  toast:   { radius: 10, padX: 14, padY: 12, gap: 12, text: 'body/md', textColor: 'text/primary' },
  // Menu — the action menu. Its ITEM metrics were measured 9-Sep-2026 (D-369) from
  // component 34:70; the container half was already here from 28-Aug.
  menu: {
    radius: 10, padY: 6, bg: 'bg/surface-raised', border: 'border/subtle', borderWidth: 1,
    item: 'label/md', itemColor: 'text/primary',
    itemHeight: 38, itemPadX: 12, itemGap: 8, icon: 18,
    dangerColor: 'status/danger/fg',
  },

  // Select — the OPEN panel of the Select component, 34:61 State=Open. It is NOT the
  // menu: a menu row is 38 and a select row is 36, and the select marks its current
  // option where a menu has no selection at all. Kept apart so a later re-measure of
  // one cannot silently move the other.
  selectPanel: {
    radius: 10, padY: 6, bg: 'bg/surface-raised', border: 'border/subtle', borderWidth: 1,
    rowHeight: 36, rowPadX: 12, check: 16,
    row: 'body/md', rowColor: 'text/primary',
    selectedBg: 'bg/selected', selectedFg: 'nav/active-fg', selectedRow: 'label/md',
  },

  // Drawer — component 36:74, measured 9-Sep-2026 (D-370). Its description is the
  // contract: "for work that needs room but must keep the screen behind it visible
  // and in context… Focus is trapped, Escape closes, focus returns to the trigger.
  // BELOW THE TABLET BAND IT BECOMES THE BOTTOM SHEET."
  //
  // It is a RIGHT-hand panel, so only its left edge is drawn and its shadow is cast
  // leftward — both measured, and both wrong if the panel is ever mirrored without
  // re-measuring. `width` is the design width; below the tablet band the component
  // is not a drawer at all and `bottomSheet` governs instead.
  drawer: {
    width: 420, bg: 'bg/surface-raised',
    borderSide: 'left', border: 'border/subtle', borderWidth: 1,
    shadowBlur: 28, shadowX: -8, shadowY: 0, shadowSpread: -6, shadowAlpha: 0.14,
    headerHeight: 56, headerPadTop: 16, headerPadRight: 16, headerPadBottom: 16,
    headerPadLeft: 20, headerBorderBottom: 1, title: 'heading/sm',
    titleColor: 'text/primary', close: 20,
    contentPad: 20, contentGap: 16,
    footerHeight: 72, footerPadY: 16, footerPadX: 20, footerGap: 8,
    footerBorderTop: 1, footerBg: 'bg/surface',
  },

  // Bottom sheet (mobile) — component 34:92, whose own description is the rule this
  // component set enforces: "what a Dialog, Select or Menu becomes below the tablet
  // band", with "rows 52px so they clear the 44px touch minimum comfortably" and
  // "bottom padding clears the home indicator". The owner ruled for the design system
  // when a governed description and a shipped widget disagree about presentation
  // (D-240), so these numbers are the contract, not the current code.
  bottomSheet: {
    radiusTop: 16, bg: 'bg/surface-raised',
    handleW: 36, handleH: 4, handlePadTop: 10, handlePadBottom: 6,
    handleColor: 'border/default',
    titlePadX: 16, titlePadTop: 4, titlePadBottom: 12, title: 'heading/sm',
    titleColor: 'text/primary', close: 20,
    rowHeight: 52, rowPadX: 16, check: 18,
    row: 'body/md', rowColor: 'text/primary',
    selectedBg: 'bg/selected', selectedFg: 'nav/active-fg', selectedRow: 'label/md',
    bottomInset: 24,
  },
  tooltip: { radius: 8, padX: 10, padY: 7, bg: 'bg/inverse', text: 'label/sm', textColor: 'text/inverse' },
  // Status chip. Geometry measured 28-Aug-2026; the indicator and the five tone
  // triplets were added 8-Sep-2026 (D-366) from component set 11:24 — Success
  // 11:9, Warning 11:12, Danger 11:15, Info 11:18, Neutral 11:21.
  //
  // NEUTRAL is the one that cannot be derived. The other four are a status/<tone>
  // triplet; neutral is bg/hover + border/default + text/secondary, which no rule
  // would have produced from the pattern.
  chip: {
    height: 24, padLeft: 8, padRight: 10, padY: 4, gap: 6, radius: 999,
    text: 'label/sm', indicator: 8,
    tones: {
      success: { bg: 'status/success/bg', border: 'status/success/border', fg: 'status/success/fg' },
      warning: { bg: 'status/warning/bg', border: 'status/warning/border', fg: 'status/warning/fg' },
      danger:  { bg: 'status/danger/bg',  border: 'status/danger/border',  fg: 'status/danger/fg' },
      info:    { bg: 'status/info/bg',    border: 'status/info/border',    fg: 'status/info/fg' },
      neutral: { bg: 'bg/hover',          border: 'border/default',        fg: 'text/secondary' },
    },
  },
  // Data table — the desktop list shell, measured 10-Sep-2026 from the approved
  // W2 list frames (Departments 60:656, Designations 4034:148, Branches 60:434),
  // NOT from the governed Data table row 15:54.
  //
  // That is the owner's ruling in D-373 and the reason is recorded there: 15:54 is
  // 950 wide and carries an 18x18 select cell plus a Bulk selection bar 155:199,
  // and the product implements row selection nowhere. Adopting the component would
  // have meant designing a feature inside a list rebuild. The screen frames draw
  // 960 without it, and that is what ships.
  //
  // A TABLE IS A DESKTOP FORM. All three frames draw card rows at Tablet 834 and
  // Mobile 390 - measured, not assumed: 66:1690 has no Data table header anywhere
  // in it - which is exactly where context.useDataTable already flips (1024).
  //
  // The three 12px weights are measured, not chosen. The Type collection carries
  // caption at 12/16 Regular and nothing heavier, so the weights are emitted as
  // numbers for the same reason stateBlock.compact.titleWeight is: inventing a
  // type token would put check-figma-variables at odds with the file.
  dataTable: {
    cardRadius: 12, cardBg: 'bg/surface', cardBorder: 'border/subtle',
    headerHeight: 54, headerBg: 'action/primary/bg', headerFg: 'action/primary/fg',
    headerText: 'caption', headerWeight: 600,
    rowHeight: 52, rowBg: 'bg/surface', rowHoverBg: 'bg/hover',
    rowPadX: 16, cellGap: 16, rowDivider: 'border/subtle',
    // The hover row lifts only its NAME cell, on a 6 radius inside an 8 inset.
    hoverCellRadius: 6, hoverCellPadX: 8,
    controlBandHeight: 68, controlBandPadX: 16, controlBandPadY: 12,
    footerHeight: 56, footerBg: 'bg/sunken', footerPadX: 16, footerPadY: 12,
    footerText: 'caption', footerWeight: 700, footerColor: 'text/secondary',
    pagerHeight: 32, pagerGap: 6, pagerButton: 34,
    // The in-cell tag is NOT the Status chip. 11:24 is 24 tall with an indicator;
    // this is 20 tall with none, and it carries metadata rather than state. The
    // card bands use the real chip instead - measured at 24/4-10-4-8/gap 6 on both
    // 67:1941 and 66:1690, which IS 11:24's geometry with a neutral fill.
    tagHeight: 20, tagRadius: 999, tagPadX: 8, tagPadY: 2,
    tagBg: 'bg/sunken', tagBorder: 'border/subtle', tagFg: 'text/secondary',
    tagText: 'caption', tagWeight: 600,
    // The column-header filter: a 12x12 funnel sitting 6 after the label,
    // inside the header cell (600:20294, 600:20297, 600:20302). The frame
    // draws it on exactly the three columns the code already filters on.
    funnel: 12, funnelGap: 6,
  },

  // Record row — what a list becomes below 1024, measured 10-Sep-2026 from
  // Departments Mobile 390 `67:1941` (rows 600:7198 active, 600:7265 inactive)
  // and confirmed against Tablet 834 `66:1690`, whose rows are the same
  // composition at 786.
  //
  // It is NOT the governed `Record card (mobile)` 15:67, and this is not the
  // 15:54 situation. 15:67 is a CARD: 342 wide, radius 12, a border on four
  // sides, 16 padding, and label/value pairs ("Emp code / EMP-04182"). This is
  // a full-bleed LIST ROW: the band width, no radius, a bottom divider only,
  // 12/16 padding, and chips. Two different components for two different jobs,
  // so neither has to give way.
  //
  // THE META CHIP IS A THIRD THING, and one frame row proves it by using all
  // three at once: `Status chip` 11:24 carries STATE (24 tall, an 8px dot, a
  // border, 13/Medium); `dataTable.tag` carries metadata inside a table cell
  // (20 tall, no glyph); and this carries metadata inside a card row - 11:24's
  // box with a 12px GLYPH instead of the dot, no border, and a 12/Medium label.
  recordRow: {
    padX: 16, padY: 12, gap: 12, mainGap: 6, chipGap: 8,
    bg: 'bg/surface', divider: 'border/subtle', dividerThickness: 1,
    icon: 22, iconRadius: 4, iconColor: 'text/link',
    title: 'label/md', titleWeight: 500,
    titleColor: 'text/primary', titleMutedColor: 'text/secondary',
    subtitle: 'body/sm', subtitleColor: 'text/secondary',
    menu: 20, menuDot: 3, menuColor: 'text/tertiary',
    // The list itself reserves room for the filter FAB; 67:1941's list frame
    // 600:7197 is padded 88 at the bottom and the FAB is 56 at (318,700).
    listBottomInset: 88,
    metaChip: {
      height: 24, padLeft: 8, padRight: 10, padY: 4, gap: 6, radius: 999,
      icon: 12, iconColor: 'text/tertiary',
      bg: 'bg/hover', fg: 'text/secondary',
      text: 'caption', textWeight: 500,
    },
  },

  // Branch card — what the Branches list becomes below 1024, measured
  // 10-Sep-2026 from `65:1205`: list 600:6801, card 600:6802, tile 600:6803,
  // title row 600:6806, meta chips 600:6809 / 600:6811, subtitle 600:6813,
  // chips 600:6815 / 600:6818, chevron 600:6821.
  //
  // It is a CARD where Departments and Designations are ROWS, and that is the
  // owner's ruling in `D-379` rather than an inconsistency to iron out: a frame
  // is the visual authority for its own surface, and here the frame and the code
  // already agreed. The three list screens will not match one another.
  //
  // ITS CHIP IS A FOURTH PILL GEOMETRY. 20 tall at pad 2/6 with a 12px glyph, a
  // border/default stroke and a 12/BOLD label - not the table tag (2/8, no
  // glyph, Semi Bold), not the meta chip (24, 4/10/4/8, no border, Medium), not
  // the Status chip (24, a dot, 13/Medium). Four geometries for two jobs is
  // recorded as debt in `D-379` and queued for reconciliation; it is built as
  // measured so this screen matches its frame in the meantime.
  branchCard: {
    radius: 12, pad: 16, gap: 12, listGap: 8,
    bg: 'bg/surface', border: 'border/subtle',
    tile: 44, tileRadius: 8, tileBg: 'bg/selected',
    tileIcon: 20, tileIconColor: 'text/link',
    contentGap: 6, metaGap: 6, chipsGap: 8,
    title: 'label/md', titleWeight: 600, titleColor: 'text/primary',
    subtitle: 'body/sm', subtitleColor: 'text/tertiary',
    chevron: 24, chevronColor: 'text/secondary',
    chip: {
      height: 20, padX: 6, padY: 2, gap: 4, radius: 999, icon: 12,
      bg: 'bg/hover', border: 'border/default', fg: 'text/secondary',
      text: 'caption', textWeight: 700,
    },
  },

  // Detail card — a read-only record's fields, measured 11-Sep-2026 from Branch
  // detail `532:2846`: sections 532:3047, cards 600:21288 / 600:21313, rows
  // 600:21290 etc, dividers as 1px RECTANGLEs at the card's inner width.
  //
  // It is NOT `Section card` 17:34, whose header is a 56-tall band at pad 16/20
  // above a FULL-BLEED divider and a content slot at gap 8. This card carries
  // its title as a direct child at pad 18/20 gap 12, and its dividers are inset
  // to the content. That looked like a divergence to settle until the file was
  // counted: 17:34 has ZERO instances anywhere, and so do Menu 34:70 and List
  // item 35:108 (`D-381`). The governed card is not a rule these frames broke;
  // it is a component no frame has ever used.
  //
  // EVERY TYPE VALUE LANDS ON A TOKEN EXACTLY - heading/sm 16/24 Semi Bold for
  // the title, label/md 14/20 Medium for the label, caption 12/16 Regular for
  // the helper and the value - so this is the first component in the track that
  // needs no weight override at all.
  detailCard: {
    radius: 12, padX: 20, padY: 18, gap: 12, sectionsGap: 24,
    bg: 'bg/surface', border: 'border/subtle',
    title: 'heading/sm', titleColor: 'text/primary',
    divider: 'border/subtle', dividerThickness: 1,
    rowPadY: 12, rowGap: 12, labelGap: 2,
    label: 'label/md', labelColor: 'text/primary',
    helper: 'caption', helperColor: 'text/secondary',
    value: 'caption', valueColor: 'text/secondary',
  },

  // Form card — the section card a full-page FORM is built from, measured
  // 11-Sep-2026 (D-384) from New branch `528:2405`: Form body 528:2553, cards
  // 600:21132 / 600:21204 / 600:21254, header rows 600:21133 / 600:21205 /
  // 600:21255, fields rows 600:21135 / 600:21207 / 600:21257, action bar
  // 528:2577. Confirmed against Tablet 834 `4072:11030` (cards 730 wide, the
  // same composition).
  //
  // It is neither of the two cards already here. `AnvSection` is r16 with a
  // uniform 20 pad and no header rule; `detailCard` is r12 at pad 18/20 with
  // rules BETWEEN rows. This one pads **0 vertically and 20 horizontally**, puts
  // its title in a 48-tall row at pad 14/20 over a rule inset to that 20, then
  // pads the fields another 20 — so the title and the fields sit at 40 from the
  // card edge while the rule sits at 20. Nothing else in the file does that.
  //
  // The title is 14/**Semi Bold** and `label/md` is 14/20 MEDIUM, so unlike
  // detailCard this one needs a weight override. Emitted as an int, the
  // precedent being stateBlockCompactTitleWeight.
  //
  // `columnGap` is the gap BETWEEN the two field columns and `fieldGap` the gap
  // between fields down one column — 20 and 16, not one number used twice.
  //
  // THE MOBILE BAND IS NOT A SOURCE FOR THIS GROUP. `4072:9484` keeps the
  // desktop's two-column fields row at 390, giving each column 101px to hold a
  // 269px helper sentence; `D-383` measures it and Q-OVF-1 is open on it.
  formCard: {
    radius: 12, padX: 20,
    bg: 'bg/surface', border: 'border/subtle', borderWidth: 1,
    headerHeight: 48, headerPadX: 20, headerPadY: 14,
    title: 'label/md', titleColor: 'text/primary', titleWeight: 600,
    headerRule: 'border/subtle', headerRuleThickness: 1,
    fieldsPad: 20, columnGap: 20, fieldGap: 16,
    bodyPadX: 28, bodyPadY: 24, bodyGap: 16,
    actionBarHeight: 68, actionBarPadX: 28, actionBarPadY: 14, actionBarGap: 8,
    actionBarRule: 'border/subtle', actionBarRuleThickness: 1,
  },

  // Window tabs — the in-page tab strip, measured 11-Sep-2026 (D-388) from Tasks
  // `55:85`: strip 288:14456, tabs 288:14457 (active) / 288:14459 (rest).
  // IDENTICAL in every band — d1280 288:14456, d1280D 289:9228, t834 289:13581
  // and m390 289:14822 all carry the same 42-tall strip at gap 4 with the same
  // 10/14/12/14 tab padding. The only thing that changes across bands is what
  // sits BELOW it.
  //
  // These are page windows, not navigation between routes, but the file paints
  // the active one with `nav/active-fg` and the rest with `text/secondary` — read
  // off the nodes' own variable bindings, and the dark twin agrees.
  //
  // `label/md` is 14/20 Medium, so the resting tab needs no weight override and
  // the active one does. Both weights are emitted as ints.
  windowTabs: {
    height: 42, gap: 4, padX: 14, padTop: 10, padBottom: 12,
    label: 'label/md',
    activeColor: 'nav/active-fg', activeWeight: 700,
    restColor: 'text/secondary', restWeight: 500,
    indicator: 2.5, indicatorColor: 'nav/active-fg',
    // The count badge a tab may carry, measured 12-Sep-2026 (D-389) from Lead
    // inbox `280:1940` / `280:1944`. Tasks' tabs have none; Lead inbox gives
    // every one of its six a count.
    //
    // The badge does NOT follow the tab: on the active tab the LABEL turns
    // nav/active-fg while the badge stays `text/secondary` on `bg/hover`
    // (`280:1944`, read off its own binding). And the gap between label and
    // badge is **0** — measured twice, on "All" (label ends 31, badge starts 31)
    // and on "Lead" (48/48). They touch; the badge's own 6 of padding is the
    // only separation.
    countHeight: 18, countPadX: 6, countPadY: 1, countRadius: 999, countGap: 0,
    countBg: 'bg/hover', countText: 'caption', countColor: 'text/secondary',
    countWeight: 500,
    rule: 1, ruleColor: 'border/subtle',
  },

  // Task item — the row a task list is made of, measured 11-Sep-2026 (D-388)
  // from Tasks tablet `66:1145` (items 66:1191 etc, shell 66:1186) and mobile
  // `65:1060` (items 65:1067 / 65:1094).
  //
  // It is NOT `recordRow`. That one's title is 14/Medium and its leading slot is
  // a 22px GLYPH; this title is 14/Semi Bold and its leading is a 24px CONTROL —
  // the frames' own note calls it "the only done control". Different composition,
  // different component.
  //
  // The two bands differ by ONE number and one container: the side padding is 14
  // on mobile and 16 on tablet, and mobile draws each item as its own card while
  // tablet stacks bare rows inside one shell. Both are recorded rather than
  // averaged.
  //
  // OVERDUE TAKES `status/danger/fg`, NOT `action/danger/bg`. The light frames
  // bind the FILL token to this text; in light the two tokens are the same
  // #C02626 so nothing looked wrong, but in dark `action/danger/bg` is #CC3E3E
  // on `bg/surface` = **3.26:1**, under the 4.5:1 body target. The dark twin
  // `66:2056` worked around it by painting the line `text/primary` — which is
  // legible but drops the overdue signal the frames' own note says this line
  // carries alone. `status/danger/fg` is #C02626 in light (pixel-identical) and
  // #FDECEC in dark at 13.85:1, so it is the only value that satisfies both.
  taskItem: {
    radius: 12, gap: 8,
    padY: 12, padXMobile: 14, padXTablet: 16,
    leadGap: 12, lineGap: 4,
    toggle: 24, spinner: 22,
    bg: 'bg/surface', border: 'border/subtle', borderWidth: 1,
    title: 'label/md', titleColor: 'text/primary', titleWeight: 600,
    subtitle: 'caption', subtitleColor: 'text/primary', subtitleWeight: 600,
    meta: 'caption', metaColor: 'text/secondary', metaWeight: 400,
    overdueColor: 'status/danger/fg', overdueWeight: 600,
    doneColor: 'action/success/bg',
    shellRadius: 12, shellGap: 12, shellPadX: 14, rowRule: 1,
    // The page body around the list, measured per band from 55:231 (1040, pad
    // 24/28, gap 16), 66:1180 (834, pad 24/20, gap 16) and 65:1064 (390, pad
    // 14/16, gap 8). Three different gutters, which is what the frames draw —
    // recorded rather than averaged into one.
    bodyPadXDesktop: 28, bodyPadXTablet: 20, bodyPadXMobile: 16,
    bodyPadYDesktop: 24, bodyPadYMobile: 14,
    bodyGap: 16, bodyGapMobile: 8,
  },

  // Lead card — what a lead looks like below the data-table band, measured
  // 12-Sep-2026 (D-389) from Lead inbox tablet `63:2593` and mobile `63:550`.
  //
  // Radius **16**, not the 12 every other card in this system uses. Measured on
  // both bands and recorded as drawn rather than rounded to the house value.
  //
  // The two bands differ in exactly two numbers: the card pads 14/16 on tablet
  // and a uniform 16 on mobile, and the right-hand block stacks at gap 6 on
  // tablet against 4 on mobile. Everything else is identical.
  //
  // The avatar is `action/primary/bg` with `action/primary/fg` initials — the
  // filled brand control, not a neutral tile. The score chip is a full
  // `status/success/*` triplet at radius 999, and the two round actions are
  // 32x32 on `bg/hover`.
  leadCard: {
    radius: 16, gap: 12,
    padTablet: 14, padTabletX: 16, padMobile: 16,
    bg: 'bg/surface', border: 'border/subtle', borderWidth: 1,
    avatar: 44, avatarBg: 'action/primary/bg', avatarFg: 'action/primary/fg',
    avatarText: 'label/md', avatarWeight: 600,
    lineGap: 2,
    title: 'label/md', titleColor: 'text/primary', titleWeight: 600,
    meta: 'label/sm', metaColor: 'text/secondary',
    chipsHeight: 28,
    railGapTablet: 6, railGapMobile: 4,
    scoreHeight: 24, scoreRadius: 999, scoreText: 'caption', scoreWeight: 700,
    actionSize: 32, actionRadius: 999, actionBg: 'bg/hover',
    // The page body around the list, per band: 51:69 pads 24/28 at gap 20,
    // 63:2573 pads 24/20 at gap 20, 63:541 pads 14/16/10/16 at gap 12. Note the
    // mobile body's bottom is 10, not 14 — it is the one asymmetric pad in the
    // three, and it is recorded rather than squared off.
    bodyPadXDesktop: 28, bodyPadXTablet: 20, bodyPadXMobile: 16,
    bodyPadYDesktop: 24, bodyPadTopMobile: 14, bodyPadBottomMobile: 10,
    bodyGap: 20, bodyGapMobile: 12,
  },

  // Registry body — the page gutter the three Team registries share, measured
  // 12-Sep-2026 (CF-003) from Branches `600:20065` / `66:1658` / `600:6793`,
  // Departments `600:20270` / `66:1724` and Designations `4034:183` /
  // `4036:802`. Nine light frames, one set of numbers.
  //
  // This is a BODY group, not a component: it has no widget of its own. It
  // exists because the frames put the page header, the control band and the
  // table shell at the SAME inset, and the app was giving the header the
  // app-wide `pageHeaderPadding` and the table nothing at all.
  //
  // Tablet is 24, NOT the 20 `leadCard` carries. Lead inbox's tablet body
  // really is 20 (`63:2573`) and these really are 24 — two screens, two
  // numbers, recorded rather than reconciled.
  //
  // The mobile DARK twins (`66:2147` and the Designations pair) draw 16/16 at
  // gap 8 against their light twins' 16/14 at gap 12. That pair is already
  // baselined in `frame-twins.json` under `nodeCountDiffers`; the light frame
  // is the one this contract follows, as everywhere else in the programme.
  // Record card — the labelled-fact card Customer 360 is built from, measured
  // 12-Sep-2026 (`D-391`) from Desktop `55:316` (Details `55:492`, Consent
  // `55:532`, Tasks `55:542`), Tablet `63:2791` (`63:2851` / `63:2892` /
  // `63:2900`) and Mobile `65:1128` (`65:1157` / `65:1174` / `65:1150`).
  //
  // It is NOT `detailCard`. That one is r12 at pad 18/20 with a rule between
  // every row and a 16/24 Semi Bold title; this one is r12 with NO rules, a
  // 14/20 Semi Bold title in its own 20/14 header row, and a body of icon+label
  // +value rows at gap 12. A settings form and a read-only record look alike
  // from a distance and pad differently everywhere it matters.
  //
  // THE MOBILE BAND PADS TWICE, AND THAT IS WHAT IS DRAWN. On desktop and
  // tablet the card frame pads 0 and its `b` section pads 20/16. On mobile the
  // CARD pads 16 and `b` pads another 16/12 inside it, so a row starts 32 from
  // the card edge against 20 on the wider bands. All three mobile cards do it,
  // so it is the band's pattern rather than one frame's slip; recorded as
  // drawn, with a test that says a change to it is a frame change.
  //
  // The row is an 18x18 icon slot (radius 4, no fill of its own), a FIXED 110
  // label at `body/sm` `text/tertiary`, and a FILL value at `label/sm`
  // `text/primary` — 13/18 Regular against 13/16 Medium, two different line
  // heights on one row, measured rather than levelled.
  //
  // `why*` is the score explainer `288:13819`: indented 34 so it hangs under
  // the label column rather than the icon, 8 below, its lines 2 apart, and its
  // heading 12/**Semi Bold** — the one weight override in the group.
  recordCard: {
    radius: 12, bg: 'bg/surface', border: 'border/subtle', borderWidth: 1,
    bodyPadX: 20, bodyPadY: 16, rowGap: 12,
    headerPadX: 20, headerPadY: 14,
    padMobile: 16, bodyPadXMobile: 16, bodyPadYMobile: 12, rowGapMobile: 8,
    iconSlot: 18, iconSlotRadius: 4, rowGapX: 12, labelWidth: 110,
    label: 'body/sm', labelColor: 'text/tertiary',
    value: 'label/sm', valueColor: 'text/primary',
    title: 'label/md', titleColor: 'text/primary', titleWeight: 600,
    action: 'label/sm', actionColor: 'text/link',
    whyPadLeft: 34, whyPadBottom: 8, whyGap: 2,
    whyTitleWeight: 600,
    why: 'caption', whyColor: 'text/tertiary',
    // The page body around the cards: `55:489` pads 28/20/28/24 at gap 16,
    // `63:2849` pads 20/20/20/24 at gap 16, `65:1149` pads 16/14 at gap 12.
    bodyGutterDesktop: 28, bodyGutterTablet: 20, bodyGutterMobile: 16,
    bodyPadTop: 20, bodyPadBottom: 24,
    bodyPadTopMobile: 14, bodyPadBottomMobile: 14,
    bodyGap: 16, bodyGapMobile: 12,
  },

  // Employee list — the Team > Employees surface, measured 12-Sep-2026
  // (`D-392`) from Desktop `119:1936` (content `119:1958`, page header
  // `119:2008`, banner `119:2019`, table `119:2040`, control band `288:13403`,
  // header `119:2041`, footer `630:18583`, scroll note `288:13578`), Tablet
  // `121:1998` (content `121:2020`, row list `121:2171`, row card `121:2172`)
  // and Mobile `123:2228` (body `600:6909`, row list `600:6928`, card
  // `600:6929`).
  //
  // ITS DESKTOP GUTTER IS NOT THE REGISTRIES'. `registryBody` pads the whole
  // body 28 and puts the table shell inside that. Here the content frame pads
  // NOTHING: the page header carries its own 20, and the table card sits at
  // dx 0 — flush to the content edge — with its 24 inside. Measured on all six
  // children of `119:1958`, every one of them at dx 0.
  //
  // The mobile body reserves **88** below the list for the filter FAB at
  // (318,700); the tablet content does the same. That is a real reservation,
  // not a margin: without it the last card sits under the button.
  //
  // The row card is the same on both compact bands — r12, pad 16/14, gap 8, a
  // 16/24 Semi Bold name over a 12/16 `text/tertiary` contact line and a 13/18
  // `text/secondary` posting line, then a status chip beside two **40x40**
  // actions. The frame gives the CARD real touch targets; only the desktop
  // table's ACTION column is 56, which is `Q-ACT-2`.
  employeeBody: {
    padXDesktop: 20, padXTablet: 24, padXMobile: 16,
    padTopMobile: 14, fabReserve: 88,
    tableGutterDesktop: 0, tableRadius: 12, tablePad: 24,
    listGap: 8,
    cardRadius: 12, cardPadX: 16, cardPadY: 14, cardGap: 8,
    cardBg: 'bg/surface', cardBorder: 'border/subtle', cardBorderWidth: 1,
    cardTitle: 'heading/sm', cardTitleColor: 'text/primary',
    cardContact: 'caption', cardContactColor: 'text/tertiary',
    cardPosting: 'body/sm', cardPostingColor: 'text/secondary',
    cardActionSize: 40, cardActionGap: 6, cardFooterPadTop: 4,
    // The DESKTOP TABLE's own action cell, re-measured 13-Sep-2026 (`D-399`)
    // from `119:2049`'s last cell and its two children, and from the dark
    // twin `300:13239`. Both draw `Set salary` and `Open employee` at 40x40
    // with **8** between them - NOT the card's 6, which is a different node
    // (`288:14986` / `300:13476`) and keeps its own value above.
    //
    // Two 40s at 8 need 88. The frame draws that cell **56** wide and clips
    // 32px off the second control, which is `Q-ACT-2` / `CF-004`. Only the
    // measured parts are emitted here; the 88 is composed in the page so the
    // divergence stays visible instead of being laundered into a constant.
    tableActionSize: 40, tableActionGap: 8,
  },

  // ── G4: Employee 360 ───────────────────────────────────────────────────────
  // The record body, measured 13-Sep-2026 (`D-399`) from the G4 pilot frames:
  // Desktop `23:256` — record header `23:318`, body `23:347`, its two columns
  // `23:348` and `23:349` — and Mobile `28:727` — record header `28:728`, body
  // `28:753`.
  //
  // THE DESKTOP BODY IS A 2:1 FLEX SPLIT, NOT TWO FIXED WIDTHS. `23:348` is
  // drawn 645 and `23:349` 323, but both are FILL with layoutGrow 2 and 1
  // inside 984 at gap 16, so 645/323 is what 2:1 resolves to at 1280 and not a
  // width to hard-code. Mobile stacks the same sections in one column.
  //
  // There is no tablet frame for this screen. The tablet gutter is the house 20
  // that every other adopted body uses (`D-389`…`D-395`), named here rather
  // than invented at the call site.
  employee360Body: {
    padXDesktop: 28, padXTablet: 20, padXMobile: 16,
    padTopDesktop: 20, padTopMobile: 16,
    padBottomDesktop: 24, padBottomMobile: 16,
    gapDesktop: 16, gapMobile: 12,
    headerPad: 24, headerGap: 12,
    splitLeftGrow: 2, splitRightGrow: 1, splitGap: 16,
    cardHeaderPadX: 16, cardHeaderPadY: 12,
    cardBodyPadX: 16, cardBodyPadY: 14, cardBodyGap: 8,
    // The drawer is its OWN surface, not a narrow copy of the route: sheet
    // bodies `3912:11192` (Desktop 520) and `3915:9442` (Mobile 390) both pad
    // 16 top, 20 at the sides and 20 at the bottom, at gap 16 - identical in
    // both bands, which is why these are not banded.
    sheetPadTop: 16, sheetPadX: 20, sheetPadBottom: 20, sheetGap: 16,
  },

  // ── G4: New employee ──────────────────────────────────────────────────────
  // The form body, measured 13-Sep-2026 (`D-399`) from Desktop `21:192` — form
  // body `21:302`, the `Identity` section `21:306` with its header `21:307` and
  // field block `21:309`, sticky action bar `21:366` — and Mobile `27:695` —
  // form body `27:701`, action bar `27:722`.
  //
  // THE DESKTOP FORM IS TWO COLUMNS. `21:309` lays its fields out horizontally
  // as two FILL columns at grow 1 (462 each inside 984) with **20** between the
  // columns and **16** between the fields down each one. The app draws a single
  // 560-wide column, which is recorded as a divergence in `D-399` rather than
  // levelled away here — these are the frame's numbers, not the app's.
  employeeFormBody: {
    padXDesktop: 28, padXTablet: 20, padXMobile: 16,
    padYDesktop: 24, padYMobile: 16,
    gap: 16,
    sectionHeaderPadX: 20, sectionHeaderPadY: 14,
    fieldsPad: 20, fieldsColumnGap: 20, fieldGap: 16,
    actionBarPadXDesktop: 28, actionBarPadYDesktop: 14,
    actionBarPadXMobile: 16, actionBarPadTopMobile: 12, actionBarPadBottomMobile: 28,
    actionBarGap: 8,
  },

  // ── W3: the call surfaces ─────────────────────────────────────────────────
  // Measured 13-Sep-2026 (`D-400`) from all three call screens at all three
  // bands, and they agree completely:
  //
  //   Call report      `75:326` / `80:393` / `600:21351`
  //   Call sync health `75:597` / `80:480` / `600:21508`
  //   Call coaching    `76:344` / `80:561` / `600:21589`
  //
  // Desktop pads 24 down and 28 across, tablet 24 and 20, mobile 16 both ways;
  // the section gap is 16 on the wide bands and 12 on a phone. Nine bodies, one
  // set of numbers - so this is one contract, not three screens that happen to
  // look alike. The Top bar above each of them takes the same 28 / 20 / 16.
  //
  // THE ANDROID CALL LOG IS THE EXCEPTION. `600:21747` pads **nothing** and
  // sets no gap: its call rows run edge to edge and divide themselves, the way
  // the Social inbox list does (`D-395`). That zero is measured, not missing.
  callBody: {
    padXDesktop: 28, padXTablet: 20, padXMobile: 16,
    padYDesktop: 24, padYMobile: 16,
    gapDesktop: 16, gapMobile: 12,
    logBodyPad: 0,
  },

  // ── W4: Workforce ─────────────────────────────────────────────────────────
  // Measured 13-Sep-2026 (`D-401`) across the whole wave, not a sample. The team
  // surfaces carry their body in a node named `Content`, and SIXTEEN of them —
  // Correction approvals `92:293`/`93:581`, Leave approvals `92:413`/`93:709`,
  // Leave balances `92:535`/`93:839`, Trip approvals `92:626`/`93:938`, Live map
  // `92:739`/`93:1059`, Trip history `92:799`/`93:1127`, Asset custody
  // `92:895`/`93:1231`, Attendance register `504:2439` and Year calendar
  // `535:2579` — all pad **24 down, 28 across, gap 16**.
  //
  // THE TABLET GUTTER IS 28, NOT THE HOUSE 20. This is the one number a W3
  // reader would get wrong by assumption, and the structure is why: a W3 tablet
  // wraps an unpadded `Content` around a `body` that pads 20 (`80:381` / `80:393`),
  // where a W4 tablet has no `body` at all — its `Content` IS the body and pads
  // 28 (`93:598`). Same band, same wave-mate screens, different number, measured
  // rather than inherited.
  //
  // The mobile team screens — `96:1406`, `96:1545`, `96:1679` — pad 16 at gap 12,
  // which is the house phone body.
  // ── W5 CONFIRMS THIS SAME GROUP (`D-403`, measured 14-Sep-2026) ───────────
  // Thirty-seven W5 "Operations & Setup" bodies were measured independently —
  // Organisation `97:3`, Connections `97:140`, Message templates `97:252`,
  // Consent import `97:386`, Automations `98:195`, Users `98:595`, Attendance
  // permissions `98:714`, Custom fields `99:710`, Leave types `99:837`, HR
  // policy `99:976`, Security `3906:12274`, Audit log `3906:12372`, DPDP
  // `3906:12455`, Shifts `3906:12550`, Imports `3906:12636`, SSO `509:3035`,
  // Data export `509:3457`, Tracking `515:3312`, Outbound webhooks `519:3402`,
  // Website forms `519:4136`, CRM settings `521:3792`, AI agents `521:4310`,
  // WhatsApp `524:4106`, New shift `533:4517`, Import leads `533:5935`, plus the
  // tablet and mobile twins of six of them — and EVERY ONE lands on these
  // numbers: 24/28 at gap 16 on desktop and tablet, 16 at gap 12 on mobile.
  //
  // So W5 reuses this group rather than duplicating it. The NAME is historical:
  // it was first measured on W4's workforce screens (`D-401`) and now serves two
  // waves. Measured twice, independently, to the same answer — which is the only
  // reason reuse is safe rather than an assumption.
  workforceBody: {
    padXDesktop: 28, padXTablet: 28, padXMobile: 16,
    padYDesktop: 24, padYMobile: 16,
    gapDesktop: 16, gapMobile: 12,
  },

  // ── W4: the personal "Today" screens ──────────────────────────────────────
  // Phone-only by design — these are what an agent uses on their own handset and
  // no desktop or tablet frame exists for any of them. Measured 13-Sep-2026
  // (`D-401`) from My attendance `90:138`, My corrections `90:320`, My leave
  // `90:440`, Leave request detail `90:521`, My trips `90:570`, My payslips
  // `90:643`, My assets `90:688`, Leave balance `535:2979` and Trip detail
  // `505:2548`: every one pads **16** and stacks at **12**.
  //
  // Punch `88:3` is the single exception in the family and stacks at **16**, not
  // 12 — one screen, eight state frames, all agreeing with each other. It is a
  // full-bleed action surface rather than a list, so it gets its own value here
  // instead of being levelled into the other nine.
  todayBody: {
    pad: 16, gap: 12, punchGap: 16,
  },

  // Stat tile — the governed KPI tile, component set `17:33`, measured
  // 12-Sep-2026 (`D-393`) from its four variants: Default `17:21`, Attention
  // `17:25`, Empty `17:29` and Positive `3558:41018`.
  //
  // FIFTY-FOUR instances across the file, so this is a real shared component
  // rather than one screen's card. All four variants are geometrically
  // identical — r12, pad 20, gap 4, a 1px stroke — and differ only in their
  // colour triplet. The label is `text/secondary` in EVERY state, including the
  // two that tint their value and caption; that is the variants' own binding,
  // not a simplification.
  //
  // `display/md` 32/40 Bold for the value, `label/sm` 13/16 Medium for the
  // label, `body/sm` 13/18 Regular for the caption.
  statTile: {
    radius: 12, pad: 20, gap: 4, borderWidth: 1,
    value: 'display/md', label: 'label/sm', caption: 'body/sm',
    bg: 'bg/surface', border: 'border/subtle',
    labelColor: 'text/secondary',
    valueColor: 'text/primary', captionColor: 'text/tertiary',
    attentionBg: 'status/warning/bg', attentionBorder: 'status/warning/border',
    attentionFg: 'status/warning/fg',
    positiveBg: 'status/success/bg', positiveBorder: 'status/success/border',
    positiveFg: 'status/success/fg',
    emptyFg: 'text/tertiary',
  },

  // Sales overview — the body around those tiles, measured 12-Sep-2026
  // (`D-393`) from Desktop `56:357` (body `56:503`, header `56:504`, stats
  // `56:507`, cards `288:13855`, rows `288:13908`, card `288:13884`), Tablet
  // `66:1338` (body `66:1373`) and Mobile `288:15824` (body `600:19445`,
  // stats `600:19446`, cards `600:19464`).
  //
  // The stat row is 12 apart and the CARD grid is 16 — two gaps, one screen,
  // measured rather than levelled. The mobile stats stack instead of sitting in
  // a row, at gap 8.
  //
  // THE TILES ON THIS SCREEN LEAD WITH THE NUMBER. All fifteen `Stat tile`
  // instances in the Sales-overview family — every band, both modes — put the
  // 32/Bold value above the 13/Medium label, where all thirty-nine other
  // instances in the file put the label first. Fifteen frames drawn the same
  // way is a decision, so `AnvStatTile` carries a `valueFirst` flag.
  overviewBody: {
    padXDesktop: 28, padXTablet: 20, padXMobile: 16,
    padYDesktop: 24, padYMobile: 14,
    gap: 16, gapMobile: 12,
    statGap: 12, statGapMobile: 8, statHeight: 124,
    cardRadius: 12, cardPad: 16, cardGap: 12, cardHeaderHeight: 32,
    cardHeaderGap: 8, gridGap: 16,
  },

  // Pipeline board — measured 12-Sep-2026 (`D-394`) from Desktop `54:47` (body
  // `54:173`, page header `54:174`, lost rule `115:1946`, Board `54:183`,
  // column `54:184`, col header `54:185`, value line `54:190`), Tablet
  // `63:2653` (body `63:2688`, Board `63:2696`) and Mobile `63:613` (body
  // `63:631`, deal `63:633`).
  //
  // The board is four 300-wide columns 16 apart on BOTH wide bands — 300x4 plus
  // three 16s is 1248 in a 794 tablet body, so the tablet scrolls it, which is
  // what `300:13636` says. The tablet body also reserves 96 below for the
  // filter FAB.
  //
  // A column pads 10 with 12 at the bottom and stacks at 8; its header pads 12
  // horizontally and 2 at the bottom, at gap 8, and opens with a **3px** bar at
  // radius 999 bound to `chart/categorical/N` — the stage's own colour, taken
  // from the chart ramp rather than invented per stage.
  //
  // The mobile deal card is r12 at pad 16 gap 6 on `bg/surface` inside a 1px
  // `border/subtle`: a 14/Semi Bold title, a 12/Regular `text/tertiary` line,
  // then a row whose amount is 15/Semi Bold — a size the type scale does not
  // carry, so it is recorded as a number rather than bound to a token.
  pipelineBoard: {
    padXDesktop: 28, padXTablet: 20, padXMobile: 16,
    padYDesktop: 24, padYMobile: 14, fabReserveTablet: 96,
    bodyGap: 16, bodyGapMobile: 8,
    columnWidth: 300, columnGap: 16,
    columnPad: 10, columnPadBottom: 12, columnItemGap: 8,
    headerPadX: 12, headerPadBottom: 2, headerGap: 8,
    stageBarWidth: 3, stageBarRadius: 999,
    dealRadius: 12, dealPad: 16, dealGap: 6, dealBorderWidth: 1,
    dealAmountSize: 15,
    lostRuleRadius: 10, lostRulePadX: 14, lostRulePadY: 10,
    lostRulePadMobile: 16,
  },

  // The last four W2 surfaces, measured 12-Sep-2026 (`D-395`) from
  // **Conversation** `56:176` (content `56:199`, top bar `56:200`, thread
  // header `600:19734`, thread `600:19752`, session window `600:19802`,
  // composer `600:19806`), `66:1250` and `63:675`; **Social inbox** `58:306`
  // (page header `300:13471`, split `58:452`), `66:1407` (split `66:1442`) and
  // `67:1874` (filters `600:19306`, list `600:19315`); **Consent** `532:3442`
  // (body `532:3473`), `4072:11645` and `4072:9801`; **Broadcasts** `58:531`
  // (body `58:677`), `66:1545` (body `66:1581`) and `65:1277` (body
  // `600:19091`).
  //
  // ONE GUTTER RUNS THROUGH ALL FOUR: **28 / 20 / 16**. It is the same number
  // Lead inbox, Customer 360, Sales overview and Pipeline carry, so this is the
  // house gutter for the Work zone rather than four coincidences. The Team
  // registries' 24 at tablet (`registryBody`) and Employees' 20 at desktop
  // (`employeeBody`) are the two surfaces that genuinely differ.
  //
  // What varies here is the vertical rhythm, and each number is per-screen:
  // Consent stacks its sections **20** apart where Broadcasts uses 16; the
  // tablet Broadcasts body reserves **92** below for its filter FAB and the
  // mobile one **80**; Conversation's composer pays an extra **24** at the
  // bottom on a phone for the home indicator.
  //
  // Social inbox's list is FULL BLEED on desktop and mobile — `58:452` and
  // `600:19315` both pad 0 — and only the tablet `66:1442` insets its split by
  // the gutter. Recorded so a later tidy-up cannot level the three.
  workBody: {
    padXDesktop: 28, padXTablet: 20, padXMobile: 16,
    padYDesktop: 24, padYMobile: 14,
    consentGap: 20, consentGapMobile: 12, consentPadBottomMobile: 10,
    broadcastGap: 16, broadcastGapMobile: 12,
    broadcastFabTablet: 92, broadcastFabMobile: 80,
    threadPadTop: 20, threadPadTopMobile: 14,
    threadPadBottom: 16, threadPadBottomMobile: 10,
    threadGap: 12, threadGapMobile: 8,
    sectionPadDesktop: 24, sectionPadTablet: 16, sectionPadMobile: 16,
    composerPadBottomMobile: 24,
    inboxHeaderPadX: 20, inboxHeaderPadY: 16, inboxHeaderGap: 12,
    inboxSplitGutterTablet: 20, inboxSplitGap: 16,
    inboxFiltersPadTopMobile: 12, inboxFiltersPadBottomMobile: 8,
    inboxFiltersGapMobile: 8,
  },

  registryBody: {
    padXDesktop: 28, padXTablet: 24, padXMobile: 16,
    padYDesktop: 24, padYTablet: 24, padYMobile: 14,
    gap: 16, gapMobile: 12,
  },

  checkbox: { box: 20, target: 24, radius: 4, focus: { ring: 2, color: 'border/focus' } },
  toggle:   { trackW: 44, trackH: 28, radius: 999, focus: { ring: 2, color: 'border/focus' } },
  divider:  { thickness: 1, color: 'border/subtle' },

  // Async state block — the eleven-variant family that homes ELEVEN of the 30
  // states the ledger declares (tools/state-homes.json): loading, skeleton,
  // empty, error, offline, timeout, permission-denied, success,
  // no-results-after-filter, not-found and related-empty. Three legacy widgets
  // express it today - brand_loading_view, empty_state and app_error_state.
  //
  // MEASURED variant by variant from component set 12:51 on 8-Sep-2026 (D-364),
  // reading each fill, stroke and label through its bound variable. The eleven
  // variant ids are 12:9 / 12:13 / 12:17 / 12:23 / 12:29 / 12:35 / 12:41 /
  // 12:47 / 154:183 / 154:189 / 156:179.
  //
  // `width: 420` is the SPECIMEN width and is deliberately absent: the block
  // fills its column in the app, and the only width that carries meaning is the
  // message measure, which the frames hold at 320 inside a 356 content box.
  // Inline notice — the block that sits ABOVE the content it qualifies rather
  // than replacing it. That is the whole distinction from the state block: the
  // data IS on screen, and a block that replaced it could not say "showing 41
  // of 63 people". Declared home of `partial`, `partial-page`, `partial-data`
  // and `stale` (Tone=Info) in tools/state-homes.json.
  //
  // MEASURED from component set 136:202 on 8-Sep-2026 (D-365) - four tones,
  // Warning 136:178 / Danger 136:186 / Info 136:194 / Success 136:201. The four
  // are geometrically identical; only the tone triplet changes.
  //
  // The geometry is the same as `toast` (radius 10, padX 14, padY 12, gap 12).
  // That is a measured coincidence between two overlay-family components, not a
  // shared definition: they carry different type ramps and different colour
  // behaviour, and collapsing them would make one silently follow the other.
  notice: {
    padX: 14, padY: 12, gap: 12, radius: 10, borderWidth: 1,
    // A dot, not a glyph, and nudged down so it sits on the first line rather
    // than on the box top.
    indicator: 8, indicatorTopInset: 5,
    copyGap: 2,
    title: 'label/md',                 // 14 / Medium
    message: 'body/sm',                // 13 / Regular
    action: 'label/sm',                // 13 / Medium
    // Title, message and action all take the tone's OWN foreground - there is no
    // separate body ink in this component. Success carries no action.
    tones: {
      info:    { bg: 'status/info/bg',    border: 'status/info/border',    fg: 'status/info/fg' },
      success: { bg: 'status/success/bg', border: 'status/success/border', fg: 'status/success/fg' },
      warning: { bg: 'status/warning/bg', border: 'status/warning/border', fg: 'status/warning/fg' },
      danger:  { bg: 'status/danger/bg',  border: 'status/danger/border',  fg: 'status/danger/fg' },
    },
  },

  stateBlock: {
    padX: 32, padY: 40, gap: 12,
    radius: 12, bg: 'bg/surface', border: 'border/subtle', borderWidth: 1,
    iconSlot: 48, iconSlotRadius: 999, icon: 24,
    title: 'heading/sm', titleColor: 'text/primary',
    message: 'body/md', messageColor: 'text/secondary', messageMaxWidth: 320,
    // The icon disc takes the tone of the state. Six variants are neutral, one
    // danger, two warning, one success; Skeleton has no disc at all. D-242
    // filled these discs precisely because a bare status glyph on a page
    // surface loses its tone in dark mode - all four dark status foregrounds
    // are near-white tints and are indistinguishable from one another.
    slotBg: {
      neutral: 'bg/sunken',
      danger: 'status/danger/bg',
      warning: 'status/warning/bg',
      success: 'status/success/bg',
    },
    // Skeleton draws no icon, title or message - three bars, top-aligned.
    skeleton: { bars: 3, barHeight: 14, barRadius: 6, barBg: 'bg/hover', gap: 12 },
    // Related empty (156:179) is the DENSE form, for a section inside a record
    // that plainly exists. Its title is 14/20 Semi Bold, a step the Type
    // collection does not carry - `body/md` is 14/20 Regular and `label/md` is
    // 14/20 Medium. Recorded as measured geometry rather than invented as a
    // 40th type variable, because check-figma-variables diffs the type group
    // against the file export and a token with no Figma variable would fail it.
    compact: { pad: 20, gap: 4, titleSize: 14, titleLine: 20, titleWeight: 600, message: 'body/sm' },
  },
};

// Type scale. Dense-data first: the body step is 14, not 16, because a 42-surface
// table product reads better at 14 with generous line height than at 16 with cramped rows.
export const TYPE = {
  'display/lg': { size: 40, line: 48, weight: 'Bold', track: -0.5 },
  'display/md': { size: 32, line: 40, weight: 'Bold', track: -0.4 },
  'heading/lg': { size: 24, line: 32, weight: 'Semi Bold', track: -0.2 },
  'heading/md': { size: 20, line: 28, weight: 'Semi Bold', track: -0.1 },
  'heading/sm': { size: 16, line: 24, weight: 'Semi Bold', track: 0 },
  'body/lg': { size: 16, line: 24, weight: 'Regular', track: 0 },
  'body/md': { size: 14, line: 20, weight: 'Regular', track: 0 },
  'body/sm': { size: 13, line: 18, weight: 'Regular', track: 0 },
  'label/md': { size: 14, line: 20, weight: 'Medium', track: 0 },
  'label/sm': { size: 13, line: 16, weight: 'Medium', track: 0.1 },
  'caption': { size: 12, line: 16, weight: 'Regular', track: 0.1 },
  'mono/md': { size: 13, line: 20, weight: 'Regular', track: 0, mono: true },
};

// Bands are defined by available width, not device brand (approved-baseline S08).
// THREE bands, not four. `wide` was removed 28-Aug-2026 (Q-009, D-016): it was
// specified here with its own design width, columns and margin, and NOT ONE of
// the 313 approved screens was drawn at it. A fourth band multiplies every
// screen by a width nobody asked for, and G2 had always said three.
//
// Above 1439 the desktop band simply continues, with content centred at a
// `contentMax` of 1440. That is a layout rule inside one band, not a band of its
// own, so a design approved at 1280 stays approved at 2560.
export const BREAKPOINTS = {
  mobile: { min: 320, max: 599, design: 390, columns: 4, gutter: 16, margin: 16 },
  tablet: { min: 600, max: 1023, design: 834, columns: 8, gutter: 20, margin: 24 },
  desktop: { min: 1024, max: null, design: 1280, columns: 12, gutter: 24, margin: 32, contentMax: 1440 },
};

// ELEVATION — geometry and alpha only. There is deliberately NO ink here.
//
// The Figma Elevation page is empty and the six wave pages contain ZERO drop
// shadows (measured 28-Aug-2026), so this file has no visual authority for a
// shadow colour and will not invent one. The Dart emitter therefore requires the
// ink at the call site rather than defaulting it. `blur` is a CSS/Figma radius;
// Flutter's BoxShadow.blurRadius is a different quantity and the emitter
// converts it explicitly. Tracked as Q-012.
/* The colour the shadow is cast in, per mode. Decided 28-Aug-2026 (Q-012,
 * D-021) and drawn on the Figma `Elevation` page, which was empty until then.
 *
 * `dark` is deliberately NULL. Composited over `bg/surface` dark (#1C232D),
 * black at the strongest level's alpha of 0.12 yields #191F28 — a contrast of
 * 1.047:1, which is fainter than the WEAKEST light-mode shadow (1.140:1). A
 * shadow there is not subtle, it is absent. Dark elevation is expressed as a
 * step up the neutral ramp instead: `bg/surface` -> `bg/surface-raised` is
 * 1.299:1, matching light level 4's 1.320:1.
 *
 * The consequence, stated because it constrains screens: dark mode has TWO
 * elevation states, not five. Levels 1-4 are one treatment. */
export const ELEVATION_INK = {
  light: 'neutral.1000',
  dark: null,
  darkTreatment: 'bg/surface-raised with a border/subtle stroke; no shadow.',
};

export const ELEVATION = {
  0: { y: 0, blur: 0, spread: 0, alpha: 0 },
  1: { y: 1, blur: 2, spread: 0, alpha: 0.06 },
  2: { y: 2, blur: 6, spread: -1, alpha: 0.08 },
  3: { y: 6, blur: 16, spread: -2, alpha: 0.1 },
  4: { y: 12, blur: 28, spread: -4, alpha: 0.12 },
};

/* OVERLAY - the veil behind a dialog, drawer or bottom sheet.
 *
 * Deliberately NOT `bg/inverse`. Inverse flips with the mode, which is right for
 * a tooltip and wrong for anything that must stay dark: in dark mode it laid a
 * near-white sheet over the page. That is the SAME failure the `bg/inverse`
 * comment above records for the sign-in brand panel - the second surface to hit
 * it, which is why the scrim now gets a token of its own instead of a rule.
 *
 * A scrim is always a dark ink veil, in both modes. Only the alpha differs: a
 * dark canvas needs a heavier veil for the layer behind to read as behind. The
 * ink/alpha split mirrors ELEVATION_INK + ELEVATION - colour and geometry are
 * two different jobs, so they are two tokens. */
export const OVERLAY = {
  scrim: 'neutral.1000',
  scrimAlpha: { light: 0.56, dark: 0.72 },
};

export const MOTION = {
  'duration/instant': 100,
  'duration/fast': 150,
  'duration/base': 200,
  'duration/slow': 300,
  'duration/deliberate': 450,
  easing: {
    standard: 'cubic-bezier(0.2, 0, 0, 1)',
    decelerate: 'cubic-bezier(0, 0, 0, 1)',
    accelerate: 'cubic-bezier(0.3, 0, 1, 1)',
  },
  reducedMotion: 'All non-essential movement collapses to a 100ms opacity change.',
};

/* ------------------------------------------------------------------- helpers */

export function hexToRgb(hex) {
  const h = hex.replace('#', '');
  return { r: parseInt(h.slice(0, 2), 16) / 255, g: parseInt(h.slice(2, 4), 16) / 255, b: parseInt(h.slice(4, 6), 16) / 255 };
}

export function resolve(ref) {
  const [family, step] = ref.split('.');
  const v = PRIMITIVES[family]?.[step];
  if (!v) throw new Error('unknown primitive: ' + ref);
  return v;
}

const lin = (c) => (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);

export function luminance(hex) {
  const { r, g, b } = hexToRgb(hex);
  return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b);
}

export function contrast(a, b) {
  const [l1, l2] = [luminance(a), luminance(b)].sort((x, y) => y - x);
  return (l1 + 0.05) / (l2 + 0.05);
}

export const THRESHOLD = { body: 4.5, large: 3, ui: 3, decor: 1.15, exempt: 3 };

/** Which thresholds are WCAG conformance vs. a house rule, for honest reporting. */
export const RULE_SOURCE = {
  body: 'WCAG 2.2 AA 1.4.3',
  large: 'WCAG 2.2 AA 1.4.3',
  ui: 'WCAG 2.2 AA 1.4.11',
  decor: 'house rule (decorative - not a WCAG requirement)',
  exempt: 'house rule (WCAG exempts inactive components)',
};
