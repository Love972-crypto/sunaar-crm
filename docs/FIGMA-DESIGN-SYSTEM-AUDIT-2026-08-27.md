# Audit brief — Anvatrix Design System (Figma)

**For the auditor.** Hand this whole file to whoever is reviewing — a person or an AI agent with Figma access. It states what was built, what was deliberately *not* built, the standard to judge it against, and the specific things worth checking. Read §5 before reporting anything, so you don't spend time re-finding what is already known.

**File under audit:** [`Anvatrix Design System`](https://www.figma.com/design/VadnpZ0j7pWIIZwjecmFzN) · key `VadnpZ0j7pWIIZwjecmFzN`
**Built:** 27 Aug 2026 · **Owner:** Vipin Panchal
**Standard:** `Master Application Audit and Refactoring Prompt — Figma-First UI/UX Edition`, §10 and §11
**Companion tracker:** `27 Aug 2026.md` at the repo root

---

## 1. What you are auditing

A design system built **from the shipped Flutter code**, not from imagination. The app is live at `crm.anvatrix.org` — 113 authenticated screens, ~210k lines of Dart. Almost every token in this file already existed in `app/lib/core/theme.dart`; the file makes them visible and governable.

| Area | What exists |
|---|---|
| Pages | 24 |
| Variables | 7 collections, 123 variables — Primitives, Color (Light/Dark), Spacing, Radius, Typography, Size, Motion |
| Styles | 16 text styles, 10 effect styles |
| Foundations docs | Cover · Getting Started · Color · Typography · Spacing & Radius · Elevation & Motion |
| Gate 1 | Information Architecture · Route Inventory · Role Journeys |
| Components | **10 sets, 73 variants** — Button (20) · Icon Button (20) · Chip (10) · Text Field (6) · State Block (5) · Searchable Select (4) · Side Sheet (2) · Data Table (2) · Confirm Dialog (2) · Loading (2) |
| Icons | 26 components |
| Code counterpart | `AppType` in `app/lib/core/theme.dart`, locked by `app/test/app_type_ramp_test.dart` |

---

## 2. Explicitly out of scope

Do **not** report these as gaps. They are deliberate, and the owner has been told:

1. **No screens are designed.** Gates 3–7 have not started. High-fidelity module screens, responsive variants per screen, and prototypes do not exist yet, by decision — the owner wants to approve the foundations first.
2. **The existing 113 routes are not redesigned.** Owner decision, 27-Aug-2026: build the design system plus new/changed screens only. The existing routes are inventoried as-is, not reimagined.
3. **Only 26 of 587 icons are drawn.** The app uses Material Icons Rounded/Outlined. Duplicating 587 glyphs would be 587 chances to diverge from what actually renders. The rest are referenced by their exact Flutter identifier.
4. **No owner approval is recorded.** Gate 5 has not happened. That is what this audit feeds.
5. **The type ramp is not adopted across the app.** `AppType` exists and is tested, but the ~1,250 existing hardcoded `fontSize:` call sites have not been migrated — that happens per screen, not as a sweep.

---

## 3. The standard

Judge against the mandate's own gates, not against a generic design-system checklist.

**§10.12 gates**

| Gate | Claim being made | Verify |
|---|---|---|
| 0 | Access, canonical file, ownership, page structure, library inventory | Cover page carries owner, status, approved version, source-of-truth statement |
| 1 | Current-state audit, role journeys, information architecture, low-fi wireframes | Three pages exist and match the real app |
| 2 | Foundations, variables, component architecture | Variables, styles, and representative components exist and are bound |
| 3–7 | — | **Not claimed.** Not started. |

**§10.5 / §11 — the rules the file claims to follow**

- Semantic variables alias primitives; no raw value is duplicated in the semantic layer
- Every variable is scoped — `ALL_SCOPES` appears nowhere
- Every variable carries code syntax
- Components bind fills, strokes, padding and radius to variables rather than holding literals
- No detached instances in approved work
- No one-off colours, spacing, font sizes, radii, shadows or control heights
- Realistic sanitised content — no lorem ipsum, no fake charts, no repeated placeholder names

---

## 4. Specific checks

Work through these. Each has a verifiable answer.

### 4.1 Tokens

1. Open the Variables panel. Confirm **7 collections** and **123 variables**.
2. Pick 10 variables at random across collections. Does **every one** have a scope set, and is that scope narrower than `ALL_SCOPES`?
3. Does every variable carry code syntax on the **ANDROID** platform? (Flutter has no CSS custom properties, so the WEB slot is deliberately empty — confirm it is empty rather than filled with a fake `var()` name.)
4. In the `Color` collection, confirm every value in both Light and Dark is an **alias**, not a raw colour.
5. Switch a foundations page between the Light and Dark modes of the `Color` collection. Does it hold up, or does anything become unreadable?
6. Cross-check five colour primitives against `app/lib/core/theme.dart` (`AppColors`, `AppPalette.light`, `AppPalette.dark`). They should be byte-for-byte identical.

### 4.2 Typography — the one genuinely new thing

7. Confirm the ramp is **8 whole-number steps**: 11, 12, 13, 14, 15, 16, 18, 22. No half-points.
8. Confirm all 16 text styles have `fontSize` and `lineHeight` **bound** to Typography variables, not typed in.
9. Open the Typography page's migration table. Does the claim *"no text gets smaller"* actually hold for every row?
10. Cross-check against `AppType` in `app/lib/core/theme.dart`. Run `cd app && flutter test test/app_type_ramp_test.dart` — it should pass. If it fails, design and code have drifted and that is the highest-severity finding available.

### 4.3 Components

11. For each of the 8 sets: are all fills, strokes, radii and padding **bound to variables**, or are there literals?
12. Button: do the 4 variants × 5 states match `app/lib/widgets/app_button.dart`? Particularly the hover treatment (accent lerped 7% toward black), the disabled treatment (muted surface + border, foreground at 62%), and the loading state (spinner *replaces* the label, 20 diameter, 2.4 stroke).
13. Chip: is the tint 14% with a 38% border, and does each variant use its AA-safe ink for the label rather than the bright hue?
14. Text Field: is read-only visually distinct from disabled? (It should be — read-only keeps full-strength text on a muted surface; disabled dims to 62%.)
15. State Block: are Empty and No results genuinely different, and does Error look unmistakably unlike Empty?
16. Side Sheet: is anything redrawn, or is it composed entirely of Icon Button, Text Field and Button instances?
17. Are there **any detached instances** anywhere in the file?

### 4.4 Icons

18. Zoom every icon to at least 3×. Is each glyph optically centred in its 24 box?
19. Do multi-segment glyphs (check, chevrons, arrow-back, download) have clean **joins** at their vertices, or blunt overlapping caps?
20. Are all children set to `SCALE` constraints, so the component can be dropped at 12, 13, 18, 20 or 24 without breaking?
21. Is each icon named for its **exact Flutter identifier** (`Icons.refresh_rounded`), not a designer alias?
22. Does the stroke weight scale with the glyph? At 18 it should be 1.5, not 2.

### 4.5 Gate 1 accuracy

23. Route Inventory claims **127 GoRoutes / 115 authenticated / 113 screens + 2 aliases**. Verify against `app/lib/core/router.dart`.
24. Spot-check 10 routes: does each one's listed screen match the actual builder?
25. Role Journeys claims six personas mapped onto four real roles plus `isCrmUser`. Does the mapping match `FinalUIrule.md §6.1` and the router guards?
26. Information Architecture claims the rail rests at 72 and expands to a 248 overlay with a constant 72 gutter. Verify against `app/lib/pages/app/app_shell.dart`.

### 4.6 Honesty

This matters more than polish. The file makes claims about the code.

27. Getting Started has a "built vs pending" table. Is **anything** marked built that is not actually in the file?
28. Every component page has a "Findings from the code" section. Are those findings real? Spot-check two against the source.
29. Is any content lorem ipsum, a fake chart, or a repeated placeholder name?
30. Does any page claim a gate is passed that is not?

---

## 5. Already known — do not re-report

These are recorded in `27 Aug 2026.md`. Confirm or challenge them, but they are not new findings.

**Code issues the design system surfaced**

| # | Finding |
|---|---|
| 1 | `AppColors` has `successInk`, `errorInk`, `tertiaryInk`, `secondaryInk` but **no `warningInk`** — the warning chip derives it at runtime via `Color.lerp(warning, black, 0.55)`. Figma now holds `ink/warning` (#6E4705). |
| 2 | Dense chip padding is off-scale — horizontal `6` (written `AppSpacing.sm - 2`) and vertical `2` are not spacing tokens. |
| 3 | `AppTextField` horizontal padding is `18` (token is 16), prefix icon is `20` (token is 18), and `FieldLabel`'s `6`/`2` gaps are not tokens. |
| 4 | **Read-only text fields look identical to editable ones** — the widget passes `readOnly` straight to `TextFormField`. `UIUX.md` itself requires the distinction. The design system gives read-only a muted surface. |
| 5 | Route drift — live count is 127/115; `FinalUIrule.md §6.3` records 128/116. |
| 6 | **No auditor role exists.** §30 and §22.10 need read-only filtered audit access; the app has four roles and the audit log is gated to `super_admin`/`admin` only. Needs a product decision. |
| 7 | `app/test/zz_tmp_hint_probe_test.dart` is a leftover temporary debug probe still running in the suite. |

**Deliberate deviations from the shipped code**

| # | Deviation | Why |
|---|---|---|
| A | Read-only field styled distinctly | §13 requires the distinction; the code does not make it |
| B | `ink/warning` added as a token | Every other status ink is a token; this one was computed at runtime |
| C | Dense chip padding kept off-scale | Left as-is so the design matches what ships today; recorded rather than silently corrected |
| D | Chip label 11.5 → 12 | Half-points are banned by the ramp; rounds up, so it gains legibility |

---

## 5b. Already self-audited

Before handing this over, the checks in §4.1 and §4.3 were run programmatically. Results:

| Check | Result |
|---|---|
| Variables using `ALL_SCOPES` | **0** |
| Variables missing code syntax | **0** |
| Raw values in the `Color` collection (should all be aliases) | **0** |
| Text styles without `fontSize` and `lineHeight` bound | **0** of 16 |
| Unbound solid paints across all 10 component sets | **0** of 427 nodes walked |
| Icons not optically centred in their 24 box | **0** of 26 |
| Icons without `SCALE` constraints | **0** of 26 |

Treat these as *claims to falsify*, not as settled. If you find a counter-example, that is a high-value finding — it means the verification script had a blind spot.

Known blind spots in that script, worth checking by hand:

- **Effect colours are not variable-bound.** Figma effects cannot bind a colour variable the way fills can, so the Button and Icon Button glow shadows carry literal rgba derived from the brand and error hues. Confirm those literals match `brand/primary` and `status/error`.
- It did not check for **detached instances** — check by eye.
- It did not check **copy quality**, only structure.

---

## 6. How to report

For each finding:

```
Severity:  blocker | major | minor | question
Where:     page / component / variable, with the node link
Claim:     what the file says or shows
Reality:   what you actually found, with evidence
Impact:    what breaks or misleads if this ships as-is
```

**Severity guide**

- **Blocker** — the file states something about the code that is untrue, or a token/component would produce a screen that cannot be built as designed
- **Major** — a mandate rule (§10.5, §11) is broken: an unscoped variable, a literal in a component, a detached instance, a duplicated raw value
- **Minor** — optical or copy issue that does not mislead
- **Question** — a decision you would have made differently; say what and why

**Finish with a verdict on Gates 0, 1 and 2 specifically.** Pass, pass-with-fixes, or fail — and if pass-with-fixes, list exactly what must change before the owner records a Gate 5 approval.

---

## 7. If you are an AI agent

You can verify most of §4 programmatically rather than by eye:

- `figma.variables.getLocalVariableCollectionsAsync()` and `getLocalVariablesAsync()` — check counts, `scopes`, `codeSyntax`, and that every `Color` value is a `VARIABLE_ALIAS`
- `figma.getLocalTextStyles()` — check `boundVariables.fontSize` and `boundVariables.lineHeight` exist on all 16
- Walk each component set and assert every `fills`/`strokes` paint has `boundVariables.color`; report any that do not
- `node.absoluteRenderBounds` against the parent frame — proves icon centring numerically instead of by eye
- Compare token values directly against `app/lib/core/theme.dart`

Do not accept a claim in the file as evidence for itself. Every number in this system came from the code, so the code is the thing to check it against.
