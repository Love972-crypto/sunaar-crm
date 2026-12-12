# Sprint 6 — decisions & PENDING owner actions

Week 6 (Day 26–30): Branch + user management + settings + org structure.
All code/tests are GREEN; the items below are **Vipin's hand** (per the risk-caution
rule — migrations against live Neon are run by the owner, never automatically).

## PENDING — Vipin's hand (run in this order)

### 1. Migrations — `cd backend && npm run migrate`
Idempotent (re-runnable). Required before the matching feature works:

| Migration (in `db/schema.sql`) | Added by | Without it |
| --- | --- | --- |
| `branches.code` → backfill + `NOT NULL` + unique index | Day-26 "Branch Code mandatory" | `/v1/branches` list/detail 500 (SELECT references `b.code`) |
| `customers.import_run_id` (+ index) | Day-24 import undo | import run/undo fails |
| `shifts.is_active` (idempotent ALTER) | **Day-29 T3 Shifts** | **`/v1/shifts` 500s** ("column s.is_active does not exist") on list/get/create/patch/delete |
| `shifts.late_fine_slabs` JSONB `DEFAULT '[]'` (+ array/length CHECK via a DO block) | **Tiered fines (§7.13)** | **`/v1/shifts` 500s** ("column s.late_fine_slabs does not exist"); late fines can't be configured at all |
| `tenants.logo_url` + `users.avatar_url` (idempotent ALTER) | **Day-30 photo/logo upload** | **`/v1/settings`, `/auth/me`, `/v1/users` 500s** (their SELECTs now reference the columns) — run BEFORE the next restart |
| `notification_preferences` table (+ RLS policy via `db/rls.sql`) | **Day-28 T3/T4 Notifications** | `/v1/settings/notifications` 500s; the FCM sweepers can't read prefs (fail OPEN → all push sent) |

> Run migrate ONCE; it applies all of the above. The `branches.code` backfill must run
> BEFORE the backend restart (the branch list SELECT hard-depends on the column).

> **Tiered fines (§7.13) — design divergence from the original blueprint.** The flat
> `late_fine_per_min` (rate × minutes) is REPLACED by an ordered JSONB ladder
> `late_fine_slabs` of `{ upto_min (inclusive last fined minute), fine (canonical 2dp money
> STRING) }`. Convention: the last slab ends at `half_day_after_late_min − 1` (so the owner's
> "46–90 = ₹100, 91 = half-day" maps literally). Supports multi-tier, a single flat fine (one
> slab), and no-fine (empty `[]`). Validation authority is `services/shiftFines.js`
> `validateLadder` (R8–R16), mirrored 1:1 in Flutter (`app/lib/core/shift_fines.dart`) and the
> `classifyLate` engine. Fines are now FLAT-per-band, NOT per-minute — a behaviour change the
> owner ratified via the example. The old `late_fine_per_min` column is **kept** (deprecated,
> no longer read) and should be **DROPPED in a LATER owner-run step** AFTER this deploys, so
> in-flight old code never 500s. `Finalblueprint.md`/`apptask.md` still describe the old flat
> field — they are the historical plan; the implemented reality is the slab ladder.
> The `shifts.test.js` T5 HTTP suite asserts all of this but only runs AFTER the migration.

### 2. Backend restart
Loads every Sprint-6 route added this week:
`/v1/branches`, `/v1/users` (+ `/v1/users/:id`, PATCH, resend-invite), `/v1/geocode`,
`/v1/settings`, `PATCH /auth/me`, `/v1/departments`, `/v1/designations`, `/v1/shifts`.

### 3. App — fresh `flutter run`
New packages / routes / providers landed this week → a FULL restart (not hot-reload);
web also needs a hard refresh (Ctrl+Shift+R). New left-nav tiles (admin/manager):
Branches · Users · Departments · Designations · Shifts · Settings.

### 4. Google Maps Platform (Day-26 follow-up — only if using location search/maps)
- Enable in Google Cloud: **Places API (New)** + **Maps SDK for Android** + **Maps JavaScript API**.
- `GOOGLE_MAPS_API_KEY=<server key>` in `backend/.env` (server-side proxy for `/v1/geocode`).
- Android map key in `android/local.properties` (`MAPS_API_KEY=`), web key already in
  `web/index.html` (referrer-restrict it).

### 5. SMTP (optional — for real invite emails)
SMTP is off in dev, so **inviting a user returns the set-password link + a temp password
in a dialog** — use that to complete signup → login without email. Configure
`SMTP_HOST/SMTP_USER/SMTP_PASSWORD` in `backend/.env` to send real emails.

## Tests
Per-feature live-Neon integration suites (`npm test`, need the Day-4 RLS cutover env):
`branches.test.js`, `users.test.js`, `settings.test.js`, `departments.test.js`,
`designations.test.js`, `shifts.test.js` (disjoint prefixes zz6–zz11). Each was preceded
by a 10–19-agent adversarial bug-hunt; all confirmed findings fixed.

## Day-28 Notifications bug-hunt (11-agent) — outcomes
4 confirmed, all LOW (zero crit/high/med; no notification ever dropped/duplicated —
in-app always stored, push gate fails OPEN). All 4 traced to ONE root cause:
- **FIXED** — `notifyPrefs.js` quiet-hours window compared a sub-second `now()::time`
  against minute-granular stored times, so the inclusive `BETWEEN … quiet_end` excluded
  the whole **end minute** (a push at 23:59:30 leaked past an all-day 00:00–23:59 window;
  same ~60s/day gap at every same-day/overnight window's last minute, and an intermittent
  T4 flake at IST 23:59). Fix: `date_trunc('minute', …)` on the local time so both sides
  are minute-granular (matches the HH:MM UI). One line, covers both branches.
- **DEFERRED (not a bug)** — `slaSweeper.js` gates push per-recipient with a serial
  `await pushAllowed()` loop (N round-trips/breach/tick). Pure latency; no correctness
  impact (fail-open preserved, no drop/dup). Optional future optimization: one
  `unnest($userIds) LEFT JOIN notification_preferences` set-returning query, defaulting
  missing rows to allowed. Verifier confirmed "not required for this sprint."
