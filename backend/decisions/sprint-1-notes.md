# Sprint 1 — Multi-tenant refactor — review & decisions

_Week 1 (apptask Days 1–5). Status at close: **DONE**. RLS is live and enforced on Neon._

## Acceptance criteria

| # | Criterion | Status | Evidence |
|---|-----------|--------|----------|
| 1 | Tenant data isolated by RLS (tenant A cannot see tenant B) | ✅ | `test/sprint1.test.js` T1 — `anvatrix_app` + tenant context returns ONLY the in-context tenant's rows |
| 2 | Missing tenant context fails loudly, never silent-empty | ✅ | T2 — query with no `SET LOCAL` raises SQLSTATE `42501`; cross-tenant INSERT blocked by `WITH CHECK` |
| 3 | Refresh-token rotation + reuse detection | ✅ | T3 — rotate revokes+chains; replay of a spent token returns `reuse_detected` and kills the whole active chain |
| 4 | Platform audit-log foundation | ✅ (storage) | T4 — `platform_audit_log` insert routes through the DEFAULT partition and reads back with FKs intact |
| 5 | Platform auth (separate `platform_users`, mandatory 2FA, cross-audience tokens) | ✅ | Day 3–4; verified live (seed → login → 2FA enroll → full session) |

## Connection / role architecture (Finalblueprint §6.5)

Three role identities, one physical Neon endpoint (only user+password differ):

- **`anvatrix_app`** — runtime tenant queries. RLS-enforced via `tenant_iso_*` policies (`tenant_id = current_tenant_id()`). Used by `withTenant()` / `tenantContext` on the app `pool`.
- **`anvatrix_platform_app`** — pre-auth / cross-tenant / `platform_users` / refresh-token work with NO tenant context. Cross-tenant visibility comes from permissive `platform_all_*` policies (`USING(true) WITH CHECK(true)`), used on `adminPool`.
- **`neondb_owner`** — DDL + bootstrap ONLY, via the on-demand `makeOwnerPool()` (migrate/seed/verify). The long-running server never holds owner creds.

## Gotchas (so we never re-learn them)

1. **`SET LOCAL app.x = $1` cannot be parameterized** — it's a utility statement; bind params are rejected (`syntax error at or near "$1"`). Use `SELECT set_config('app.x', $1, true)` everywhere (the transaction-local, parameterizable equivalent). Mandatory under Neon/pgBouncer pooling so context can't leak across multiplexed sessions.

2. **Neon owner is NOT a superuser** (`rolsuper=false`, though `rolbypassrls=true`). Only a superuser can set the `BYPASSRLS` attribute, so `CREATE ROLE … BYPASSRLS` FAILS on Neon. Pivot: `anvatrix_platform_app` is a plain `LOGIN NOINHERIT` role; its cross-tenant access is granted by the `platform_all_*` RLS policies, not a role attribute. (`neondb_owner` still bypasses RLS via its own `rolbypassrls=true`, so the owner pool works for DDL.)

3. **`current_tenant_id()` is a loud-fail resolver** — it `RAISE`s with `ERRCODE='insufficient_privilege'` (SQLSTATE `42501`) when `app.tenant_id` is unset, rather than returning NULL and silently filtering to zero rows (the worst debugging UX). Tests assert on `42501`.

4. **FORCE ROW LEVEL SECURITY + role with no applicable policy = default-deny (0 rows).** Every tenant-scoped (`tenant_id`) table MUST be listed in the `db/rls.sql` loop. A table left out is a SILENT isolation gap — `file_access_log` was caught and added (→ 11 tenant tables total).

5. **otplib v13.4.0 is a TS/ESM rewrite, NOT the v12 `authenticator` API.** Use the functional API (`generateSecret`/`generateURI`/`verifySync`/`generateSync`); `verifySync()` returns a discriminated union — read `.valid === true` (the object is always truthy). `epochTolerance`/`epoch` are in SECONDS.

6. **`POST /2fa/setup` rotates the stored `totp_secret` on every call.** Re-running setup after a failed code mints a new secret while the authenticator still holds the old one → guaranteed `invalid_totp`. `enroll-2fa.js` now calls setup exactly once and verifies codes locally first. Operational rule: delete the old authenticator entry before adding a freshly-printed secret.

7. **Windows PowerShell 5.1:** `&&` is not a statement separator (use `;`); `curl` is an `Invoke-WebRequest` alias (use `curl.exe`); `taskkill /F /IM` uses single-slash (double-slash is git-bash); `Invoke-RestMethod` POST occasionally throws "underlying connection was closed" — retry, or use `curl.exe --data "@-"`.

## Deviations from the apptask Day-5 plan

- **T4 originally said "platform user impersonation logs to `platform_audit_log`."** The impersonation/comp-grant **endpoints** ship in a later sprint (not built in Sprint 1), so T4 here validates the **storage layer** those endpoints depend on — partition routing through the DEFAULT partition + the `platform_user`/`tenant` FKs. When impersonation lands, the audit-write path is already proven sound; add an end-to-end endpoint test then.

## How to run the tests

```
cd backend
npm test            # node --test  → runs test/sprint1.test.js
```

**Runs against the LIVE Neon DB** (deliberate choice). Safe by construction: it only
creates rows prefixed `zztest-` and tears them down in FK-safe order on success and
failure, pre-cleaning orphans from any crashed prior run. It never touches the real
`anvatrix` tenant or `admin@anvatrix.org`. A preflight refuses to run unless the app
pool is `anvatrix_app` and the admin pool is `anvatrix_platform_app` (i.e. the Day-4
cutover env vars are present) — running as the owner would bypass RLS and give false greens.
