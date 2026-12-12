# Sprint 29 — DPDP rights (decisions & owner actions)

Days 141–145 (W29): DSR portal → Grievance Officer (mandatory at signup) → Children's
consent (parental email-OTP) → Recording-disclosure E2E on the regulated verticals → review.
The data-principal-rights half of DPDP, layered onto the Sprint-25/26 consent + recording machinery.

> 🚩 OWNER runs (once, against each DB):
> ```
> node db/run-sql.js migrate-dpdp-requests.sql
> node db/run-sql.js migrate-parental-consent.sql
> npm run migrate:rls          # dpdp_requests added to the FOREACH array
> ```
> (Both are also registered in `db/migrate-all.js`, so a fresh-DB `npm run migrate:all` is enough.
> `migrate-dpdp-requests.sql` is in `beforeRls` (new tenant-scoped table); `migrate-parental-consent.sql`
> is in `afterRls` (additive columns on the already-RLS-enabled `customers`).)

---

## Day 141 — DSR portal: `POST /v1/dpdp/dsr` (SHIPPED + verified)

`anvatrix.dpdp_requests` (tenant-scoped, RLS): the intake/management register for a data principal's
DPDP rights — `request_type ∈ (access, correction, erasure)`, `status ∈ (pending, in_progress,
completed, rejected)`, the principal's `subject_name/email/phone` (free text — the principal may not
be a stored customer), an optional `customer_id` (ON DELETE **SET NULL**, so a completed erasure keeps
the audit row), and `requested_by/resolved_by/resolved_at/resolution_note`.

**Design decision** — this CRM has NO customer-facing login (customers are leads stored BY tenants),
so a DSR is RECORDED by the fiduciary's staff (admin-tier), transcribing a request the principal sent
by email/letter. The register is the auditable record DPDP requires the fiduciary to keep. `POST /` is
admin-tier (super_admin/admin), `req.db`/RLS, keyset pagination + status/request_type filters (mirrors
`routes/auditLog.js`). A `subject_required` refine rejects an unidentifiable request (no customer + no
contact). Moving an `erasure` row to `status='in_progress'` is the explicit APPROVAL the Day-147
right-to-erasure sweeper drains.

`routes/dpdpRequests.js` mounted at `/v1/dpdp/dsr`. 9 tests (`dpdpRequests.test.js`).

## Day 142 — Grievance Officer mandatory at signup (SHIPPED + verified)

DPDP §13.3 — every Data Fiduciary must name a Grievance Officer whose contact is published in its
privacy policy. `provisionSchema` now REQUIRES `grievance_officer_name` + `grievance_officer_email`
(rejected server-side if omitted, exactly like the consent gates), threaded into `tenants.settings`
at provision (email lowercased). Surfaced in `GET /v1/settings` (`shapeTenant`) and editable by admins
via `PATCH /v1/settings` (non-nullable — you can change it but never clear it).

Flutter: the signup wizard's Company step collects both fields (validated, mandatory); the Settings
page has an editable **Grievance Officer** card (admin) / read-only row (member). `auth_api.provision`,
`settings_api.updateTenant`, `TenantSettings`, and `SignupWizardData` carry the new fields.

Tests: `provision.test.js` (+2: missing → 400, persisted lowercased), `settings.test.js` (+1: GET null
→ admin edit → member 403), `signup_wizard_render_test.dart` (override updated). No new migration —
the officer rides the existing `tenants.settings` JSONB.

## Day 143 — Children's consent: parental email-OTP (SHIPPED + verified)

DPDP §9 — edu-tech leads may be minors, so before processing them a parent/guardian must verify
consent. The channel is an **email OTP to the guardian** (there is NO SMS/MSG91 in this product — see
`auth.js` §OTP; the existing `otp_verifications` table is reused under a customer-BOUND namespaced key
`pcons:<customerId>` so a parental code can never be confused with a signup OTP or reused across leads).

- Migration (`migrate-parental-consent.sql`, afterRls): additive `customers.guardian_name`,
  `guardian_email`, `parental_consent_verified_at`.
- `services/parentalConsent.js`: `parentalConsentRequired` (industry === edutech), `parentalConsentSatisfied`,
  a `columnsReady` probe (enforcement no-ops before the migration), and `consentGate(db, tenantId,
  customerId)` (returns a block reason or null — **fails OPEN** before migration / for non-edu-tech).
- `routes/parentalConsent.js` at `/v1/dpdp/parental-consent`: `GET /:id` (status), `POST /:id/send`
  (record guardian + email a code; anti-bomb 30s/5-per-15min, mirroring `/auth/otp/send`), `POST
  /:id/verify` (check code → stamp consent). Scope-gated (`applyScope`) so an agent can only act on a
  lead they can see. Changing the guardian email resets a prior verification.
- **Enforcement** in `routes/messages.js`: the WhatsApp send path blocks an unverified edu-tech lead
  with `422 send_blocked / reason=parental_consent_required` (+ an auditable `blocked` comms row),
  placed right after the visibility probe and before the existing compliance gate.
- `mail.sendParentalConsentOtpEmail` — guardian-addressed copy (distinct from the signup OTP).

Flutter: `ParentalConsentApi` + a `ParentalConsentSheet` (guardian name/email → send → 6-digit code →
verify) surfaced on the Consent Manager page when the lead requires it. 6 backend + 7 Flutter tests.

**Integrity hardening (post-security-review):** the §9 gate's value depends on the guardian being a
real parent — not an agent self-attesting. Two server-side controls close the easiest forgery:
(1) `/send` REFUSES a `guardian_email` that belongs to any workspace user (the caller or a colleague) →
`400 guardian_email_internal`, so an agent can't route the OTP to their own/a teammate's inbox; and
(2) `/verify` writes a `customer.parental_consent_verified` audit event (actor = the verifying user) to
the domain-event ledger, so any approval — including via an external personal address, which can't be
blocked in-band — is traceable to a specific agent in the tenant audit log. (A cross-tenant leak was
never possible — scope/tenant/OTP bindings always held; this hardens the compliance integrity.)

## Day 144 — Recording disclosure verified E2E on the regulated verticals (VERIFIED)

No new code — the disclosure machinery shipped Day 89/101/107 (preamble editor + auto-attest toggle +
the Day-107 device-sync gate; server-side TTS prepend was DROPPED on D109 as adding no §10.4 value over
attestation — see the D109 note). D144 closes the verification gap the Day-110 smoke test deferred:

`dpdpRecordingDisclosureRegulated.test.js` seeds a tenant per regulated vertical (`loan_dsa` /
`collection_nbfc` / `insurance`, each with a configured preamble) and asserts the FULL chain — `/sync`
(with disclosure metadata) → `/upload-url` → PUT (faked R2) → `/confirm` — lands `call_recordings` with
`disclosure_required=true` (by INDUSTRY, no settings toggle), `disclosure_accepted_at` populated,
`status='active'`, and `expires_at=NULL` (regulated industries are EXEMPT from the retention sweeper).
Plus the Day-107 guard: a device-sync (background-worker) token without standing auto-attest is refused
`403 auto_attest_not_enabled`. 4 tests, all green.

## Day 145 — Review (VERIFIED)

Full backend suite green; 3-agent review (bugs/security · conventions/DRY · Flutter) applied. New tests:
`dpdpRequests` (9) · `parentalConsent` (6) · `dpdpRecordingDisclosureRegulated` (4) · `provision` (+2) ·
`settings` (+1); Flutter: `parental_consent_sheet_render` (3) · `consent_manager_render` (+1) ·
`signup_wizard_render` (override).
