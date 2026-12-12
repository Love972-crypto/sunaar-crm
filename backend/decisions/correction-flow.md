# Attendance correction flow — state machine + contract (Sprint 12, Day 56 · §7.14)

> **Scope of Day 56:** schema + this spec ONLY. Endpoints land Day 57, Flutter Day 58, FCM Day 59.
> Table: `anvatrix.attendance_corrections` (db/schema.sql) + RLS (db/rls.sql loop). OWNER runs `npm run migrate:rls`.

## What a correction is (and is NOT, in V1)
A 2-tier (branch admin → company admin) request to fix a **WRONG punch time** on an **EXISTING** `attendance_records` row (e.g. punched out at the wrong time, or forgot to punch out and an admin closed it wrong).

**V1 does NOT** correct a **fully-absent day** (no `attendance_records` row at all — employee forgot to punch entirely). `attendance_record_id` is **NOT NULL**, so a missing-day fix is an admin/manual job; the request UI (Day 58) must say so honestly ("This day has no punch to correct — contact your admin"). Reason: handling a no-row day means CREATING a record on approval (branch/shift/geo/fine all from scratch) — deferred past V1.

## States — `final_status` is the SINGLE source of truth
The per-tier `branch_admin_*` / `company_admin_*` columns are **AUDIT only** (who decided, when, the note). They NEVER define the state. The state is `final_status`.

```
                       ┌──▶ branch_rejected     (TERMINAL · notify employee + note)
   pending ────────────┤
 (employee submits)    └──▶ branch_approved ──┬──▶ company_rejected  (TERMINAL · notify employee + note)
                        (branch admin OKs)    └──▶ company_approved ──(auto, SAME txn)──▶ applied
                                               (company admin OKs)       (attendance_records updated;
                                                                          classifyLate recompute;
                                                                          notify employee — approved)
```

| From | Event | To | Who | Side effects |
|---|---|---|---|---|
| `pending` | branch admin approves | `branch_approved` | branch_admin of the snapshot `branch_id` | stamp `branch_admin_*`; notify company admins |
| `pending` | branch admin rejects (**note required**) | `branch_rejected` (terminal) | branch_admin | stamp `branch_admin_*`; notify employee + note |
| `branch_approved` | company admin approves | `company_approved` → `applied` (same txn) | company_admin (admin/super_admin) | stamp `company_admin_*`; **apply** (below); set `applied_at`; notify employee |
| `branch_approved` | company admin rejects (**note required**) | `company_rejected` (terminal) | company_admin | stamp `company_admin_*`; notify employee + note |

- `company_approved` is transient — the apply runs in the SAME transaction and lands `applied`. It exists in the CHECK set only as a safety value; in practice the row reads `applied`.
- **No edit/withdraw of a pending request in V1** (keep it simple; the employee can let it be rejected). Re-submission after a terminal state is allowed (a NEW row), subject to the cap + the open-unique index.

## The APPLY step (Day 57 — contract, NOT built today)
On `company_approved`, in ONE transaction:
1. `UPDATE anvatrix.attendance_records` SET the corrected `punch_in_at` / `punch_out_at` (only those provided), `is_corrected = TRUE`, `corrected_by = <company_admin_user_id>`, `corrected_at = now()`.
2. **Recompute** `late_minutes` / `late_fine_amount` / `status` / `worked_minutes` / `overtime_minutes` by REUSING `services/shiftFines.js classifyLate()` + the overnight-aware SQL late-minute anchor already in `routes/attendance.js` (NEVER re-derive a fine; NEVER the dead blueprint `late_fine_per_min`).
3. **Mutable by a correction:** punch_in_at/out_at, late/worked/overtime minutes, late_fine_amount, status, is_corrected/corrected_by/corrected_at. **FROZEN:** every geo/distance/gps_accuracy/within_geofence/device_id/ip/is_mock/speed audit column (a correction fixes TIME, never tampers with the original GPS evidence).
4. Set `attendance_corrections.final_status='applied'`, `applied_at=now()`.

## Validations (Day 57 — READ from settings, defaults below)
Config is a **forward hook** in V1 — read from `tenants.settings->>'<key>'` with a COALESCE default; there is NO settings UI yet (don't promise per-tenant tuning beyond a direct JSONB edit).
- **`correction_window_days`** (default **7**): the targeted `attendance_records.attendance_date` must be within the last N days (branch-local). Older → 400 `correction_window_exceeded`.
- **`correction_max_per_month`** (default **5**, supersedes blueprint's 3): per-employee count of correction rows created this calendar month (branch tz). **Rejected requests COUNT** toward the cap. Over → 429/400 `correction_limit_reached`. Day 58 form shows a live "X of 5 used".
- Only the OWNER of the record (`requested_by_user_id == req.auth.userId`) may request; record must belong to the caller. The **partial unique index** `ux_att_corrections_open` already blocks a 2nd OPEN request for the same record at the DB layer (don't rely on an app SELECT alone).

## Notifications (Day 59 — recipients, documented now)
In-app `notifications` row ALWAYS + FCM (per `reminderSweeper`/`slaSweeper` pattern). Per transition:
- **new request** → branch admins of the snapshot `branch_id` (`attendance.correction_requested`).
- **branch_approved** → company admins (admin/super_admin) (`attendance.correction_requested` to the next tier).
- **branch_rejected / company_rejected / applied** → the **employee**, WITH the decision note (`attendance.correction_decided`).
- `deep_link` → `anvatrix://correction/<id>` (host `correction`, NOT `attendance` — the `attendance` host already routes to the punch screen for Day-55 reminders and would swallow the path. Handled in `core/deep_link.dart` Day 58; `:id` route reserved.)

## Audit trail (where the forever-history lives)
There is **no tenant-scoped audit_log table** (only `platform_audit_log`, platform-only — never touched by tenant handlers). The forever-retained approval/rejection history IS:
- the correction row's own immutable `branch_admin_*` / `company_admin_*` columns + `reason`, and
- `attendance_records.is_corrected` / `corrected_by` / `corrected_at` as the link from the (now-corrected) record back to the decision.
Day 57 must NOT invent a new audit table.

## Human labels (frozen — never show the raw enum)
`pending`="Pending review" · `branch_approved`="Approved by branch — awaiting company" · `branch_rejected`="Rejected (branch)" · `company_rejected`="Rejected (company)" · `company_approved`/`applied`="Approved & applied".

## Reserved identifiers (Day 58/59 must match)
- Routes: `/app/attendance/corrections`, `/app/attendance/corrections/:id`.
- `core/deep_link.dart` host: `correction` → those routes.
- Event types: `attendance.correction_requested`, `attendance.correction_decided`.
