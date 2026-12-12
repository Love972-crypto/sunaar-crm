# Phase 3 Retrospective — DPDP compliance + automation + integrations

**EOD Day 150 — PHASE 3 COMPLETE.**

Phase 3 took Anvatrix from "a working CRM" to "a CRM a regulated Indian SMB can deploy under the
Digital Personal Data Protection Act, 2023." This retro focuses on the DPDP-rights work that closed
the phase (Sprints 29–30, Days 141–150); it builds on the automation engine + outbound webhooks +
audit log + integrations shipped earlier in Phase 3 (Sprints 25–28).

---

## What shipped (Sprints 29–30)

### DPDP data-principal rights
- **DSR register** (`/v1/dpdp/dsr`) — access / correction / erasure intake the fiduciary's staff record
  and manage; approved erasure rows feed the erasure job.
- **Grievance Officer** — mandatory at signup (DPDP §13.3), stored in `tenants.settings`, editable in
  Settings, surfaced via `/v1/settings`, and named in the privacy policy.
- **Children's consent** (DPDP §9) — edu-tech leads require a parent/guardian to verify by email OTP
  before any outbound messaging; enforced in the WhatsApp send path (fails open pre-migration /
  non-edu-tech, fails closed for unverified minors).
- **Recording disclosure** (DPDP §10.4) — verified end-to-end on the regulated verticals
  (loan_dsa / collection_nbfc / insurance): the full `/sync → /upload-url → /confirm` chain lands
  `disclosure_required` + `disclosure_accepted_at` + `status=active` + retention-exempt `expires_at`.

### DPDP data lifecycle
- **Tenant data export** (DPDP §11) — a scheduled job builds an AES-256-GCM-encrypted ZIP of all
  tenant data (dynamic table discovery minus a secrets denylist) → R2 → a 7-day presigned link emailed
  to the requester.
- **Right-to-erasure** (DPDP §12) — a scheduled job hard-deletes the customer (clean FK cascade;
  recordings retained for §10.4 legal hold), audit-logs the erasure to the domain-event ledger, and
  closes the DSR — all in one transaction.

### Published policy refresh
- **Privacy Policy v2** + **DPA v2** with the full sub-processor list (Meta, MSG91, Resend, Razorpay,
  Cloudflare, Neon, Firebase), EN + HI; in-app DPA acceptance + version tracking + a re-sign broadcast
  script for existing tenants.

## Key decisions
- **No customer-facing login exists**, so DSRs are a fiduciary-side *register* (staff record/transcribe
  requests) rather than a self-service portal — the auditable record DPDP requires, without inventing an
  auth surface the product doesn't have.
- **Email-only OTP for parental consent** — there is no SMS/MSG91 integration in the product (despite
  MSG91 being listed as a planned sub-processor), so the guardian verifies via the existing
  `otp_verifications` table under a customer-bound namespaced key.
- **Encrypt the export at rest** with the app key (not ZIP-password / not relying on R2 SSE alone) so a
  leaked 7-day link never exposes raw PII.
- **Erasure retains recordings** (SET NULL, not delete) — regulated verticals are under a legal retention
  hold; the erased *identity* link is severed, which satisfies erasure without destroying audit evidence.
- **Closed DSRs are append-only** — the PATCH route 409s on re-opening a terminal DSR so the closure
  accountability record can't be erased.

## What's verified
- New backend tests: `dpdpRequests` (10), `parentalConsent` (6), `dpdpRecordingDisclosureRegulated` (4),
  `tenantExport` (2), `erasureSweeper` (2), `dpa` (5), plus `provision`/`settings` deltas. Flutter:
  `parental_consent_sheet_render` (3), `consent_manager_render` (+1), `legal_pages_render`,
  `signup_wizard_render`.
- All sweepers follow the proven in-process setInterval pattern (start only in `server.start()`, adminPool
  cross-tenant, FOR UPDATE SKIP LOCKED, graceful stop) and are config-gated.
- 3-agent review (bugs/security · conventions · Flutter) applied at the Sprint-29 gate; fixes landed for
  the column-readiness cache (latch-on-true), OTP stamp-before-burn ordering, DSR closure-audit guard,
  and the Flutter sheet/provider edge cases.

## Known limitations / follow-ups
- **Export row cap** — tables are capped at `DPDP_EXPORT_MAX_ROWS_PER_TABLE` (100k); a very large tenant
  could be truncated (flagged in the manifest's `capped` per table). Streaming/paged export is a follow-up.
- **DSR / export admin UI** — the backend is complete; an in-app DSR management page and an "Export my
  data" button are a thin Flutter follow-up (the Consent Manager already surfaces parental consent).
- **DPA in-app accept banner** — `dpa_needs_resign` is surfaced in `/v1/settings`; wiring a Settings banner
  + accept tap is a small follow-up (the accept endpoint + re-sign email are live).
- **Erasure of R2 recording bytes** for NON-regulated tenants is left to the existing retention-expiry
  sweeper rather than the erasure job (avoids the regulated-exemption branch in the hot delete path).

## Phase 3 status
DPDP compliance + automation + integrations are live. The product is deployable for the regulated
Indian SMB verticals it targets. Phase 4 (enterprise) candidates: audio-archival TTS consent (the
D109-deferred item), streaming exports, and a customer-facing self-service DSR portal.
