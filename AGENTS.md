# Anvatrix AI CRM - Agent UI Rules

This file is mandatory for any agent working in this workspace.

## Database Migration Gate (MANDATORY — Codex + Claude)

Before creating or changing any schema, RLS policy, index, constraint, DB seed/backfill,
or `backend/db/migrate-*.sql`, read `backend/db/migrate-all.js`,
`backend/db/run-sql.js`, `backend/db/check-migrations.js`, and
`backend/test/migrateAll.test.js`.

- Agents author migration/code files only; they NEVER execute a DB-writing migration.
  The owner runs the normal catch-up command: `cd backend && npm run migrate:all`.
  Do not prescribe a per-file `run-sql` + `migrate:rls` sequence for normal deploys.
- Every new migration must be registered exactly once, in dependency order, in
  `migrate-all.js`: `beforeRls` when it creates a table referenced by `rls.sql`, and
  `afterRls` for additive work on existing/RLS-ready tables. Every tenant-scoped table
  must enter `rls.sql`; platform-global tables stay out and require explicit grants,
  explicit denial/revocation from `PUBLIC`/`anvatrix_app`, and matching strict probes.
- Transactional SQL files start with `BEGIN;` then
  `SET LOCAL search_path = anvatrix, public;` and end with `COMMIT;`. Keep objects
  schema-qualified and never rely on a previous file/session. PostgreSQL commands
  forbidden inside a transaction (`* CONCURRENTLY`, `VACUUM`, etc.) are not allowed
  in `migrate:all`; use a transactional design or stop and obtain an owner-approved
  maintenance procedure outside the normal migration chain.
- Migrations must converge safely from fresh, partially applied, and current states.
  A repeat run on a correct schema must be an operational no-op: use catalog guards,
  `IF [NOT] EXISTS`, and guarded/`ON CONFLICT` DML. Never unconditionally DROP+ADD an
  already-correct object or rerun a historical backfill. Minimize strong locks and use
  one deterministic parent-to-child lock order.
- Normal-chain migrations must use expand/contract and remain backward-compatible with
  the currently running backend. Destructive rename/drop/tightening cutovers require a
  later contract release or an explicit owner-approved maintenance window.
- Ship exact required probes in `check-migrations.js` for every changed invariant
  (definition/type/default/action/RLS/grants, not existence alone) and tests for manifest
  order, transaction/search-path contract, partial/repeat convergence, and probes.
- Before handoff, from `backend/` run the filesystem-only
  `npm run migrate:all -- --check-manifest` plus relevant `node --test ...` suites.
  Do not hide deterministic SQL failures with retries;
  the runner retries only PostgreSQL deadlock/serialization conflicts (`40P01`/`40001`).

## UI Source Rule (MANDATORY — Figma-first, 28-Aug-2026)

Before any UI/UX, layout, responsive, mobile, navigation, card/container/chip/table/form/filter,
route screen, Flutter widget appearance, or visual-polish work — however small, even a one-line
tweak or a bug fix that touches a build method — read, in this order:

1. `docs/programme/FIGMA-SOURCE-MANIFEST.md` — the approved Figma workspace, file model,
   page-status rules and the frame/version ID contract. **Figma is the sole visual and
   interaction authority.**
2. `docs/programme/PROHIBITED-UI-SOURCES.md` — what may never be used as a design source.
3. `docs/programme/ROUTE-ROLE-STATE-LEDGER.md` — the route × role × action × state ledger:
   which roles see the route, which guard enforces it, and which states are mandatory.

**Functional authority stays in this repository.** Routes, roles, permissions, validation,
data contracts, RLS and workflow behavior are read from code and tests — never from a design.
If Figma and functional reality conflict, stop and resolve the contract with design and
engineering before merging. Neither side guesses.

**PERMANENT EXCLUSION.** No UI-related Markdown file — including `UIUX.md`, `FinalUIrule.md`,
`UI Designe MD.md`, `UI Designe Code.MD`, `docs/UI-UX-STANDARDS.md` or any successor rulebook —
may be used as a design input, in planning, prompting, Figma work, implementation, review or QA.
Those files were deleted at revision `c636af6`; the historical text is archived, non-authoritative,
in `docs/archive/LEGACY-UI-RULES-SUPERSEDED.md`. Screenshots of the running app are behavioral
evidence only, never a visual reference.

Run `node tools/check-ui-sources.mjs` before handing off any UI-touching change. The frozen legacy
baseline was cleared to **zero** on 30-Aug-2026 (`D-069`), so the gate now fails on **any** reference
to a prohibited source in tracked code — there is nothing left for it to excuse. Never re-seed it
with `--update-baseline`.

Run `node tools/check-wave-briefs.mjs` before handing off any change to a `docs/programme/`
wave brief. The G2 doc and the route ledger are generated, so they cannot silently disagree with
the model — the six G5 wave briefs are hand-written, and a pre-sign-off audit (`D-010`) found
band tables that did not sum to their own totals, a README quoting different numbers from the
briefs it links to, and risk ids cited but defined nowhere. The check asserts exactly the things
a reader would otherwise have to add up by hand.

## UI Delivery Rule (replaces the UI Sheet Sync Rule)

A UI-facing change must, in the same work batch:

- Name the **approved Figma frame ID + version** it implements. No frame, no implementation
  (approved-baseline §05 HARD RULE).
- Update `docs/programme/ROUTE-ROLE-STATE-LEDGER.md` when it changes routes, route guards,
  role visibility, nav placement, actions, required states, or breakpoint applicability.
- Record any deliberate divergence from the frame as a dated implementation note, or get the
  frame corrected. Silent drift is a release blocker (approved-baseline §16).
- Add a dated entry to `docs/programme/UI-REBUILD-DECISION-LOG.md` for any scope or authority
  decision, including every temporary legacy-UI adapter (owner + expiry milestone + removal test).

New routes must enter the ledger with: path, page widget, guard, allowed roles per persona,
nav group/placement, actions, data contract, required states, desktop/tablet/mobile applicability,
Figma frame, implementation PR, test evidence and cutover status.

## Design System Rule (G6, 28-Aug-2026)

`packages/anvatrix_ds` is the Dart design system. **Every value in it is generated** from
`docs/programme/design-tokens.json`, which is generated from `tools/foundations.mjs`.

- **Never hand-edit** anything under `packages/anvatrix_ds/lib/src/generated/`, and never
  hand-edit `docs/programme/design-tokens.json`. To change a value, edit
  `tools/foundations.mjs` and run `npm run build:design-system`.
- **Never add a dependency** to `packages/anvatrix_ds/pubspec.yaml`. The package sits at the
  repository root so that `package:anvatrix_crm/...` cannot resolve inside it — a legacy-theme
  import is a compile error, not a lint. A dependency on the app would undo that, so the
  manifest is byte-frozen.
- **Never import the package from `app/lib`** unless that file is listed in
  `tools/design-adoption.json`. Adoption is per-file and follows G5 per-wave sign-off; the list
  ships empty apart from the theme seam.
- **Invent nothing.** If a value is not in the contract, the Dart layer must require it at the
  call site rather than supply one — that is why `AnvElevation.levelN.shadows(ink)` takes an
  argument. Adding it to `foundations.mjs` instead is only correct when it is *derived from the
  approved frames*, and the derivation belongs in the comment beside it.

**`tools/foundations.mjs` is checked against the design file itself.** `docs/programme/figma-variables.json` is a literal export of the Figma variables, and `node tools/check-figma-variables.mjs` diffs the two — so the one hop of the chain that used to be
protected only by review now fails a command. Where they differ, **foundations.mjs is what
changes**, unless the design file is itself wrong, in which case fix the frame and re-export.
Never "fix" a parity failure by editing the export.

**Every screen the router renders must have a frame, and the gate counts them.**
`docs/programme/frame-coverage.json` maps each of the **115 distinct page widgets** in
`docs/programme/route-ledger.json` to the Figma frame family that designs it, and
`node tools/check-frame-coverage.mjs` fails when a page widget has no entry, when an entry names a
frame that is not in the committed inventory snapshot, when a gap is recorded without a wave,
breakpoints and a reason, or when a frame family designs no routed screen at all. A screen may be
undrawn; it may not be *silently* undrawn. Refresh the inventory in the same change that adds or
renames a frame (`D-059`).

**A gate that compares two documents cannot see the artefact.** `check-contrast` proves the token
contract is sound and was green while the wordmark sat at 1.05:1 on ~130 dark frames.
`node tools/check-frame-contrast.mjs` reads `docs/programme/frame-contrast.json` — a committed export
of every ink-on-ground pairing the frames actually paint — and recomputes the ratio. Refresh that
export in the same change that alters frame colours. A failing pairing must be either exempt with a
WCAG clause or baselined with a diagnosis and a fix; a defect that has been fixed must LEAVE the
baseline, and the gate checks that too (`D-067`).

Run `npm run gates` before handing off any change to `tools/`, `docs/programme/`,
`packages/anvatrix_ds/`, `app/lib/core/theme.dart` or `app/pubspec.yaml`. It runs all nine
programme gates, and `.github/workflows/gates.yml` runs the same command on every push.

## Programme Gate Rule

The UI rebuild runs the dependency-ordered gates G0–G8 defined in
`docs/Anvatrix_AI_CRM_Figma_First_Full_UI_Rebuild_Plan.docx` and tracked in
`docs/programme/`. **Do not start production screen implementation before G0–G4 are approved.**
Every gate reports evidence, verification and remaining risks.

## Android Release Signing (CONFIGURED 2026-07-20 — DO NOT BREAK)

Release signing is already set up on the owner's machine. Do not undo, re-create, or "improve" it.

- `app/android/key.properties` EXISTS and is gitignored. It points to the owner's existing
  Play **upload** keystore, which lives OUTSIDE the repo on the owner's machine. The four
  values (`storeFile` / `storePassword` / `keyAlias` / `keyPassword`) and the `.jks` file are
  secrets — never read, print, copy, commit, or regenerate them. The keystore is **PKCS12**,
  so store password and key password are identical.
- NEVER generate a new keystore or change the key alias. The app is published (or will be)
  under this exact upload key; a different key makes Google Play reject every future update.
- NEVER remove or weaken the fail-closed signing guard in `app/android/app/build.gradle.kts`
  (`validateReleaseSigning`). A release APK/AAB must never fall back to Android's debug key.
- Build releases from `app/` with `flutter build apk --release` / `flutter build appbundle
  --release` — Flutter locates the JDK itself. To run `gradlew.bat` directly, first set
  `$env:JAVA_HOME = "C:\Program Files\Android\Android Studio\jbr"`. `keytool` is not on PATH;
  use `C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe`.
- The KGP build warning naming `anvatrix_bg_bridge`, `file_saver`, `sentry_flutter` is a
  non-blocking future-Flutter notice — do not reactively "fix" it during a release.
- Full procedure and rationale: `docs/ANDROID-RELEASE-SIGNING.md`.
