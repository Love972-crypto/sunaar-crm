---
trigger: always_on
---

# Anvatrix AI CRM — Agent Rules

`AGENTS.md` at the repo root is the full, binding rulebook. Read it before working.
This file is the short canonical pointer; where the two differ, **`AGENTS.md` wins**.

Repository layout: `app/` Flutter client · `backend/` Node/Express + PostgreSQL ·
`deploy/` runbooks · `docs/programme/` the UI rebuild programme.

## Three non-negotiable gates

### 1. UI/UX — Figma is the sole visual authority (28-Aug-2026)

Before **any** UI/UX, layout, responsive, mobile, navigation, screen, widget-appearance or
visual-polish work — however small — read `docs/programme/FIGMA-SOURCE-MANIFEST.md`, then
`docs/programme/PROHIBITED-UI-SOURCES.md`, then the route's row in
`docs/programme/ROUTE-ROLE-STATE-LEDGER.md`.

- Figma frames listed in the manifest are the only admissible visual source. Name the
  **frame ID + version** in every UI change.
- **Never** use `UIUX.md`, `FinalUIrule.md`, `UI Designe MD.md`, `UI Designe Code.MD`,
  `docs/UI-UX-STANDARDS.md`, app screenshots, or existing legacy widget styling as a design
  source. Those rulebooks were deleted at revision `c636af6`; the archived copy in
  `docs/archive/` is historical only.
- The repository remains the **functional** authority: routes, roles, permissions, validation,
  data contracts, RLS, workflow. If design and code conflict, resolve the contract — never guess.
- Do not start production screen implementation before programme gates G0–G4 are approved.
- Run `node tools/check-ui-sources.mjs` before handing off a UI-touching change.

### 2. Database migrations — author only, never execute

Read the **Database Migration Gate** in `AGENTS.md` in full before touching schema, RLS,
indexes, constraints, seeds, backfills or `backend/db/migrate-*.sql`.

- Agents author and verify migration files. **Agents never run a DB-writing migration.**
  The owner runs `cd backend && npm run migrate:all`.
- Register every migration exactly once in `migrate-all.js` (`beforeRls` / `afterRls`),
  put every tenant-scoped table in `rls.sql`, wrap transactional SQL in
  `BEGIN; SET LOCAL search_path = anvatrix, public; … COMMIT;`, converge safely from
  fresh/partial/current states, and ship exact probes in `check-migrations.js` plus tests.
- Verify with the filesystem-only `npm run migrate:all -- --check-manifest`.

### 3. Android release signing — do not touch

Release signing is configured on the owner's machine (`app/android/key.properties`, gitignored,
pointing at an off-repo upload keystore). Never read, print, copy, commit or regenerate the
keystore or its secrets; never change the key alias; never weaken `validateReleaseSigning` in
`app/android/app/build.gradle.kts`. Full procedure: `docs/ANDROID-RELEASE-SIGNING.md`.
