# G1 Baseline Report

**Date:** 28 August 2026 · **Branch:** `day-109-phase2-close` · **Audit revision:** `c636af6`

Establishes the reproducible starting point the UI rebuild is measured against, and
records which baselines are **trusted** versus **not yet trusted** (approved-baseline
§02, §13, §14). No database-writing migration was executed and no Android signing
configuration was read or changed.

## 1. Verified this session

| Check | Command | Result | Evidence |
|---|---|---|---|
| Flutter static analysis | `flutter analyze --no-pub` (from `app/`) | **PASS** — "No issues found!" | exit 0, 417.7 s |
| Migration manifest (filesystem only) | `npm run migrate:all -- --check-manifest` (from `backend/`) | **PASS** — 121 migrations + 1 supporting SQL file; *no database changes made* | runner output |
| Migration runner tests | `node --test test/migrateAll.test.js` | **PASS** — 17/17, 3 suites, 0 fail | 5.21 s |
| Prohibited-source gate | `node tools/check-ui-sources.mjs` | **PASS** — 80 frozen legacy entries, 0 new | seeded at G0 |
| Route ledger generator | `node tools/build-route-ledger.mjs` | **PASS** — 127 routes × 8 personas derived from the router guard | `route-ledger.json` |
| Flutter widget/unit tests | `flutter test --no-pub` (from `app/`) | **PASS** — "All tests passed!", 1,920 tests | exit 0, ~4 min |

## 2. Measured repository scale

Re-counted at `c636af6`; deviations from the planning DOCX §02/§A are called out because
a forecast built on the wrong denominator is a forecast that slips.

| Metric | Planning DOCX | Measured | Note |
|---|---:|---:|---|
| Flutter `lib/` files | 442 | **442** | matches |
| Flutter `lib/` lines | ~209,866 | **209,866** | matches |
| Flutter test files | 231 | **206** (`.dart` under `app/test/`) | DOCX figure likely counted a different glob; 204 match `*_test.dart` |
| Flutter test lines | ~68,556 | **68,556** | matches |
| `GoRoute` declarations | 128 | **127** | one fewer; the DOCX likely counted the `GoRouter(` constructor |
| Backend source files | 250 | **250** | matches |
| Backend source lines | ~87,918 | **87,918** | matches |
| Backend test files | 214 | **214** | matches |
| Backend route handlers | ~603 | **492** | `router.{get,post,put,patch,delete}` + 2 `app.*` across 76 route modules. The DOCX figure is ~110 higher — reconcile the counting method before it anchors an estimate |
| Migrations | 121 | **121** (+1 supporting SQL) | matches |
| Background jobs | 30 | **30** | matches |

**Action:** the handler-count and Flutter-test-count discrepancies must be reconciled
before the G1 forecast is locked (approved-baseline §02 ESTIMATION RULE).

## 3. Design-unit correction to the forecast

From `ROUTE-ROLE-STATE-LEDGER.md`:

| Quantity | Value |
|---|---:|
| Declared routes | 127 |
| Alias / redirect-only routes (no page widget) | 4 |
| **Distinct page widgets — the real design unit** | **115** |
| Page widgets serving more than one route | 9 |
| Behaviourally distinct personas | **8** (7 authenticated + signed out) |
| Authenticated persona × route pairs to design and verify | **512** |
| `/app/*` routes with no navigation destination | **50** |

The route count is *not* the screen count, and the role count is *not* 4 — the
`is_crm_user` flag crosses every non-owner role, producing 7 authenticated personas.

## 4. Not yet a trusted baseline

| Item | Status | Why it matters | Owner / next step |
|---|---|---|---|
| Full backend test suite (214 files) | **NOT RUN this session** | The planning baseline (§02) already records local test-database drift. The suite connects to a live PostgreSQL test database; running it here would have mutated local data outside the requested scope. | `Q-004` — engineering lead isolates environment drift from deterministic defects and publishes a reproducible green baseline before G1 exits |
| Flutter test suite | **TRUSTED** — 1,920 tests pass | Behavioural coverage the rebuild must preserve | Reusable as the parity oracle; visual assertions retire with their screens |
| Backend contract/endpoint inventory | **Not built** | The ledger names API *service modules* per screen, not endpoints, shapes or per-action permissions | Per-wave pass against `backend/src/routes/` before each G5 |
| Per-route action & validation inventory | **Not built** | Required by approved-baseline §04 | Per-wave, before G5 |

## 4b. Observations from the test baseline

- Two **temporary visual probe tests are committed** and run on every suite execution:
  `app/test/zz_tmp_hint_probe_test.dart` and `app/test/zz_probe_border_inset_test.dart`.
  The first prints `PROBE w=… hintBoxW=… fullTextW=…` diagnostics to stdout across ~15
  viewport widths. They measure **legacy** hint-text and border-inset geometry, i.e. they
  encode a legacy visual contract. They pass, so they are not blocking, but they retire
  with the screens they measure and must not be treated as a design source
  (`PROHIBITED-UI-SOURCES.md` §1).

## 5. Constraints honoured

- **No DB-writing migration executed.** Only the filesystem-only `--check-manifest` path ran (approved-baseline §13 DATABASE EXECUTION GATE, `AGENTS.md` Database Migration Gate, decision `D-005`).
- **Android release signing untouched.** `app/android/key.properties`, the keystore, the key alias and `validateReleaseSigning` were not read, printed, copied or modified.
- **No production screen implementation started.** G0–G4 approval is still outstanding; all work this session is governance, inventory and tooling.
- **No legacy UI Markdown used as a design source.** `UIUX.md` and `FinalUIrule.md` do not exist in the working tree (deleted at `c636af6`); the archived copy of the `AGENTS.md` rulebook is marked non-authoritative and was not used for any visual decision.

## 6. How to reproduce

```bash
cd app && flutter analyze --no-pub
cd app && flutter test --no-pub
cd backend && npm run migrate:all -- --check-manifest
cd backend && node --test test/migrateAll.test.js
cd backend && npm run check:ui-sources
node tools/build-route-ledger.mjs
```
