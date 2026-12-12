# Anvatrix AI CRM — Day-by-Day Task Plan

> **Source of truth:** `Finalblueprint.md` (every task references a section there)
> **Owner:** Vipin Panchal · **Locked:** 2026-05-28
> **Total:** 210 working days = 42 weeks ≈ **10 calendar months**

---

## Working assumptions

- **Schedule:** 5 days/week (Mon-Fri), 8 hours/day focused work. Saturday = optional buffer/catch-up. Sunday = OFF.
- **Day = 1 working day** (not calendar day). 5 days = 1 sprint = 1 week.
- **Solo dev (Vipin) with AI assist** (Claude / Flutter AI). At 2-3 devs, you can compress ~30%.
- **Phase 0 = DONE** (auth foundation, Vipin user, FCM wired, Neon + R2 connected).
- **Each day's tasks are atomic** — designed to ship something testable by EOD.
- **"Test" means** unit test OR integration test OR manual smoke test, depending on context.
- **Buffer rule:** if a day's tasks overflow, push the lightest task to next day's first 30 min. Never skip the EOD deliverable check.

## Timeline summary

| Phase | Weeks | Days | Outcome |
|---|---|---|---|
| Phase 0 ✅ DONE | — | — | Auth foundation, FCM, Vipin user |
| **Phase 1** | 1-14 | **1-70** | Multi-tenant + CRM + HRMS + Razorpay + First paying customer |
| **Phase 2** | 15-22 | **71-110** | WhatsApp (Cloud API direct) + Phone-sync call tracking + recording-disclosure attestation + FCM/in-app notifications + transactional email (Resend, **dormant** behind `EMAIL_PROVIDER`). SMS deferred (Sprint 21 skipped). |
| **Phase 3** | 23-30 | **111-150** | Lead source integrations + Workflow builder + Tenant webhooks + DPDP compliance |
| **Phase 4** | 31-42 | **151-210** | Payroll + AI + Advanced reports + Enterprise polish |

---

# PHASE 1 — Foundation → First Paying Customer (Days 1-70)

## Week 1 — Sprint 1: Multi-tenant refactor

### Day 1 (Mon): Database foundation on Neon
- T1: Verify Neon connection from backend (`DATABASE_URL` in `.env`, `node -e "require('./src/db').query('SELECT 1')"`)
- T2: Create migration #001: `CREATE SCHEMA anvatrix` + `SET search_path = anvatrix, public` + extensions (`pgcrypto`, `pg_trgm`, `citext`, `btree_gin`)
- T3: Create roles `anvatrix_app` (NOINHERIT) and `anvatrix_platform_app` (BYPASSRLS); GRANT USAGE
- T4: Create `current_tenant_id()` loud-fail function (per §6.4)
- T5: Create all enums from §6.1 (tenant_plan, tenant_status, isolation_mode, user_role, platform_role, etc.)
- **EOD:** `psql` connects to Neon, `anvatrix` schema exists, function `SELECT anvatrix.current_tenant_id()` raises insufficient_privilege when no SET LOCAL
- Ref: §6 preamble, §6.1, §6.4

### Day 2 (Tue): Tenants + platform_users tables
- T1: Create `tenants` table with full DDL (slug CITEXT, plan, status, settings JSONB, timezone, audit cols)
- T2: Create `platform_users` table per §7.18.1 (totp_secret, totp_enabled, token_version, recovery_codes)
- T3: Create `platform_audit_log` PARTITIONED BY RANGE (created_at) + default partition
- T4: Create `file_access_log` table per §7.18.1
- T5: Index strategy: `tenants(slug) WHERE deleted_at IS NULL`, `tenants(plan, status)`, `platform_users(email) WHERE deleted_at IS NULL`
- **EOD:** 4 platform-level tables exist; default partition prevents first INSERT crash
- Ref: §7.18.1, §6.6 partition defaults

### Day 3 (Wed): Users + branches + JWT refactor
- T1: Create `branches` table (tenant_id FK, latitude, longitude, geofence_radius_m, timezone, manager_user_id deferred FK)
- T2: Refactor `users` table: add `tenant_id`, `department_id`, `designation_id`, `reporting_to_user_id`, `shift_id`, `is_crm_user`, `date_of_joining`, `token_version`
- T3: Add `branches.manager_user_id FK → users(id)` as DEFERRABLE INITIALLY DEFERRED (breaks the FK cycle)
- T4: Create `refresh_tokens` table per §5.4.4 (tenant + platform refresh tokens in one table with `user_type` column)
- T5: Implement JWT module: separate `JWT_SECRET_TENANT` and `JWT_SECRET_PLATFORM`, dual shapes per §5.4.1/§5.4.2
- **EOD:** Login issues tenant JWT with `tid` claim; verifier rejects token if aud mismatches route
- Ref: §5.4, §5.4.4, §7.18

### Day 4 (Thu): Tenant context middleware + RLS enable
- T1: Express middleware `tenantContext`: BEGIN → SET LOCAL `app.tenant_id` + `app.user_id` + `app.role` → COMMIT on res.finish
- T2: Apply RLS enable script to all tenant tables (loop in §6.4) — at this stage only `users`, `branches` exist; loop is safe
- T3: Create platform middleware: validates `aud=anvatrix-platform`, checks `mfa_verified`, requires `is_platform_user=true`
- T4: Migrate existing Vipin Panchal user: move from current `users` table to `platform_users` with role=`platform_owner`
- T5: Bootstrap script: idempotent `INSERT ... ON CONFLICT DO NOTHING` for first platform_owner
- **EOD:** Vipin logs in at `admin.anvatrix.org` (mock route), gets platform JWT; tenant route refuses platform JWT
- Ref: §5.3, §6.4, §7.18.6

### Day 5 (Fri): Sprint 1 integration tests + Sprint review
- T1: Write integration test: create 2 tenants, each creates a user, verify tenant A cannot see tenant B's users (RLS proof)
- T2: Write integration test: missing SET LOCAL → query raises `insufficient_privilege` (loud-fail proof)
- T3: Write integration test: refresh token rotation, parent-chain reuse detection
- T4: Write integration test: platform user impersonation logs to `platform_audit_log`
- T5: Sprint review: confirm Sprint 1 acceptance criteria green, document any gotchas in `decisions/sprint-1-notes.md`
- **EOD:** All 4 integration tests green. Sprint 1 = DONE.
- Ref: §6.4, §5.3, §7.18.5

---

## Week 2 — Sprint 2: Customer data model + REST APIs

### Day 6 (Mon): Customers + sources + pipelines schema
- T1: Create `customers` table with full DDL (phone_e164, email_normalized, lifecycle_stage, custom_fields JSONB, consent_status JSONB, soft-delete)
- T2: Create `customer_sources` table (per-source attribution with UTC + consent)
- T3: Create `pipelines` + `pipeline_stages` tables (per-tenant configurable)
- T4: Create `customer_stage_transitions` + `customer_stage_history` tables (audit trail with reason)
- T5: Create indexes: `(tenant_id, phone_e164) WHERE deleted_at IS NULL`, `(tenant_id, lifecycle_stage, created_at DESC)`, GIN on `custom_fields` + `tags`
- **EOD:** Tables exist with full constraints + indexes; RLS enabled
- Ref: §6.2, §6.3, §7.5

### Day 7 (Tue): Phone normalization + dedup logic
- T1: Implement `normalizePhone()` per §7.2 (libphonenumber-js, handles `00` prefix, leading `0`, Excel `.0` artifact)
- T2: Implement `dedupCustomer()` with 4-tier matching per §7.3 (exact phone, normalized phone, email, fuzzy name via pg_trgm)
- T3: Same-day re-engagement rule: <24h match → append to `customer_sources`, not new lead
- T4: Implement `INSERT ... ON CONFLICT (tenant_id, phone_e164) DO UPDATE` race-safe pattern
- T5: Unit tests: 20 phone normalization edge cases (with country code, without, leading zero, scientific notation)
- **EOD:** Phone normalization + dedup functions covered by 30+ unit tests
- Ref: §7.2, §7.3

### Day 8 (Wed): Customer REST endpoints
- T1: `POST /v1/customers` (with idempotency-key support per §7.12.1)
- T2: `GET /v1/customers?stage=&assigned_to=&search=&page=&limit=` (filtered, paginated, RLS-scoped)
- T3: `GET /v1/customers/:id` (returns full 360° profile: customer + sources + recent comms + tasks)
- T4: `PATCH /v1/customers/:id` (partial update, returns updated row)
- T5: `DELETE /v1/customers/:id` (soft delete: `deleted_at = now()`, audit logged)
- **EOD:** 5 REST endpoints live; Postman collection passes; Zod validation on every body
- Ref: §7.3, §7.5, §7.12.1

### Day 9 (Thu): Tasks + stage transitions
- T1: Create `tasks` table (assignee, due_at, type, status, related customer/lead)
- T2: `POST /v1/customers/:id/tasks` + `GET /v1/tasks?assigned_to=me&due=today`
- T3: `POST /v1/customers/:id/stage` (atomic stage transition: write to history + update customer, with reason)
- T4: Add `customer_stage_history` indexes for "show history of customer X" pattern
- T5: Authorization middleware: role-based filters (agent sees own assigned, branch_manager sees branch, admin sees all)
- **EOD:** Stage history works; tasks endpoint returns RLS-scoped results
- Ref: §7.5, §6.3

### Day 10 (Fri): Sprint 2 tests + cleanup
- T1: Backend integration tests: create customer → assign → move stage → add task → soft delete (full lifecycle)
- T2: Test idempotency: same request with same Idempotency-Key returns cached response
- T3: Test RLS: tenant A cannot read tenant B's customer even with raw `SELECT *`
- T4: API documentation: OpenAPI spec generated from Zod schemas (use `zod-to-openapi`)
- T5: Sprint review + decisions log update
- **EOD:** Sprint 2 done; 80%+ test coverage on customer/task routes
- Ref: §6.4, §7.3

---

## Week 3 — Sprint 3: Flutter customer pages

### Day 11 (Mon): Flutter project setup + API client
- T1: Set up API client in Flutter: baseUrl from `.env`, default header `Authorization: Bearer <accessToken>` (from app state)
- T2: Add app state vars: `currentUser`, `currentTenant`, `accessToken`, `refreshToken`, `selectedCustomerId`
- T3: Refresh-token interceptor: on 401, call `/v1/auth/refresh` once, retry original request
- T4: Set up custom widget: `EmptyState` (per §7.22.6 — title, icon, action button)
- T5: Set up theme tokens: `Colors.primary`, `Colors.secondary`, spacing scale, typography — Material `ThemeData` (per §7.22 design system)
- **EOD:** Flutter dev build (`flutter run`) shows empty LoginPage with theme applied; API client ping returns 200
- Ref: §7.1, §7.22.6

### Day 12 (Tue): LeadInboxPage (list + filters + search)
- T1: LeadInboxPage scaffold: AppBar + search bar + filter chips (stage, assigned_to, source)
- T2: Bind `GET /v1/customers` to ListView; pagination via infinite scroll
- T3: Filter chips trigger refetch with new query params
- T4: Pull-to-refresh + skeleton loader during initial fetch
- T5: Empty state: "No leads yet. Try importing from Excel or adding manually."
- **EOD:** LeadInboxPage shows live data, filters work, search debounced 300ms
- Ref: §7.2 list pattern

### Day 13 (Wed): CustomerDetailPage (360° profile)
- T1: CustomerDetailPage with tabs: Profile | Communications | Tasks | History | Notes
- T2: Profile tab: photo + name + phone (tap to call) + email + lifecycle_stage chip + custom fields
- T3: Communications tab: list of `customer_communications` filtered by customer_id (calls, WhatsApp, SMS, email — V1 manual entry, real comms in Phase 2)
- T4: Tasks tab: list of pending + completed tasks, FAB to add new
- T5: History tab: `customer_stage_history` timeline view
- **EOD:** Tapping a lead in inbox opens detail page with all 5 tabs populated
- Ref: §7.5, §7.6

### Day 14 (Thu): Add/Edit customer forms
- T1: AddCustomerPage form: phone, name, email, source, assigned_to, custom_fields per industry
- T2: Phone field with live normalization preview ("+91 9358402382" shown below input)
- T3: Submit calls `POST /v1/customers` with Idempotency-Key; success → navigate to detail page
- T4: EditCustomerPage = AddCustomerPage with pre-filled values; PATCH on submit
- T5: Form validation: required fields, phone E.164 check, email format, max length
- **EOD:** Can add + edit customer end-to-end via UI
- Ref: §7.2, §7.3

### Day 15 (Fri): Pipeline view + Tasks page + responsive polish
- T1: PipelinePage with simple stage-grouped columns (NOT drag-drop yet — that's Sprint 4)
- T2: Each column shows count + scrollable list of customers in that stage; tap → CustomerDetailPage
- T3: TasksPage: "My tasks today" + "Overdue" + "Upcoming" tabs; from `GET /v1/tasks?assigned_to=me`
- T4: Responsive: test on mobile (360px), tablet (768px), desktop (1280px) by resizing the browser / using device emulators
- T5: Run `flutter analyze`, commit with message `"Sprint 3: customer pages live"`
- **EOD:** 6 pages live in the Flutter app; responsive on all 3 breakpoints; first end-to-end flow works
- Ref: §7.5, Flutter responsive

---

## Week 4 — Sprint 4: Pipeline + tasks + workflow

### Day 16 (Mon): Drag-drop Kanban (custom widget)
- T1: Research Flutter custom widget approach for drag-drop (`flutter_kanban_board` package or custom `ReorderableListView`)
- T2: Create custom widget `KanbanBoard(stages, customers, onStageChange)`
- T3: On drag-end, call `POST /v1/customers/:id/stage` with new stage + auto-reason "drag-drop"
- T4: Optimistic UI update (move card immediately, rollback on error)
- T5: Test on web (mouse drag) + Android (touch hold + drag)
- **EOD:** Drag a card from "New" to "Contacted" works on web and mobile
- Ref: §7.5, custom widget pattern in CLAUDE.md

### Day 17 (Tue): Tasks/reminders with FCM
- T1: When task created with `due_at`, schedule a BullMQ delayed job: send FCM at due_at - 1h (warning) and at due_at (due now)
- T2: FCM notification payload includes deep link `anvatrix://tasks/:taskId` per §7.8
- T3: Deep link handler in the Flutter app opens TaskDetailPage when notification tapped
- T4: Notification dedupe: don't fire `due_now` if `due_1h` was sent within last 30 min (§7.8 dedupe rule)
- T5: User notification preference: per-event opt-in/out via `notification_preferences` table
- **EOD:** Create task due in 5 min → receive FCM at 4 min mark on the Flutter app
- Ref: §7.8, §7.21.6

### Day 18 (Wed): Stage transition rules + SLA breach sweeper
- T1: Implement stage transition validation: forward transitions OK, backward requires reason
- T2: Add SLA config per stage (e.g., "Contacted" → 24h SLA before alert)
- T3: Cron sweeper every minute: scan customers where `current_stage_entered_at < now() - sla_hours` AND no alert sent
- T4: Send FCM to assigned agent + manager when SLA breached
- T5: Mark `sla_alert_sent = true` on customer to dedupe; reset on stage change
- **EOD:** Customer parked at "Contacted" for 24h triggers manager alert
- Ref: §7.5, §7.21.6

### Day 19 (Thu): Pipeline UI polish + stage-aging view
- T1: Add stage-aging column on pipeline cards: "5d in stage" with color (green <1d, amber 1-3d, red >3d)
- T2: Computed via generated column on customers (`current_stage_entered_at`)
- T3: PipelineFiltersBottomSheet: filter by assigned_to, date range, source
- T4: Empty pipeline state: "No leads in this stage yet — try moving one from New"
- T5: Pipeline page perf test: load 500 customers, scroll smoothly
- **EOD:** Pipeline shows aging chips; filters work; perf < 100ms for 500 cards
- Ref: §7.5

### Day 20 (Fri): Sprint 4 tests + integration
- T1: E2E test: create customer → assign → drag through 5 stages → SLA breach → resolved
- T2: Unit test: dedup notification rule (suppress dup pings within window)
- T3: Manual test on real Android phone: drag-drop responsiveness, FCM delivery
- T4: Bug-fix buffer: address top 3 issues from manual testing
- T5: Sprint 4 review + retrospective notes
- **EOD:** Sprint 4 complete; pipeline + tasks + SLA fully functional
- Ref: All Sprint 4

---

## Week 5 — Sprint 5: CSV/Excel import + basic reports

### Day 21 (Mon): Import wizard UI (5-step flow)
- T1: ImportWizardPage with 5 steps: Upload → Encoding → Column Map → Date Format → Preview
- T2: Step 1: file picker (native `file_picker` package), uploads to backend `/v1/imports/upload` (presigned R2 PUT for files >5MB)
- T3: Step 2: encoding detection on backend using `chardet`; show detected + allow override (UTF-8 default, Windows-1252 fallback for old Excel)
- T4: Backend creates `import_runs` row with status='queued', rows_total
- T5: Step navigation: forward only after backend confirms each step
- **EOD:** Upload .xlsx file → encoding step shows "Detected: UTF-8"
- Ref: §7.10

### Day 22 (Tue): Column mapping + date format detection
- T1: Step 3: backend parses headers, sends to the Flutter app; user maps each header to a customer field (dropdown)
- T2: Step 4: backend samples 10 rows from each date column, detects format (dd/mm/yyyy vs mm/dd/yyyy)
- T3: If ambiguous, prompt user: "Detected '03/04/2024' — is this 3-April or 4-March?"
- T4: Special handling: Indian lakh format `1,00,000` → strip commas, parse as integer
- T5: Save mapping config to `import_runs.mapping_config JSONB`
- **EOD:** Mapping + date format step confirmed for sample file
- Ref: §7.10 date detection, Indian gotchas

### Day 23 (Wed): Bulk insert with dedup + BullMQ
- T1: Step 5: backend validates entire file (Zod row schema), shows preview of first 10 rows + error count
- T2: On user confirm, enqueue BullMQ job `import_run` with import_run_id
- T3: Worker processes rows in batches of 500: `INSERT ... ON CONFLICT (tenant_id, phone_e164) DO UPDATE`
- T4: Update `import_runs.rows_processed` every batch; Flutter app polls status every 5s for progress bar
- T5: Tier-1 dedup (exact phone) auto-merges; Tier-2 fuzzy → flag for manual review (rows_flagged column)
- **EOD:** Import 1,000 rows in < 60 seconds; progress bar updates live
- Ref: §7.10, §7.3 dedup

### Day 24 (Thu): Import report + undo + basic dashboard
- T1: ImportReportPage: rows imported, updated, skipped, errored; download error CSV
- T2: Undo within 24h: BullMQ job rolls back inserts via `import_runs.undo_token`
- T3: BasicDashboardPage: counts by stage (today/week/month), recent activity feed, tasks due today
- T4: Source ROI widget: leads by source over last 30 days (group by `customer_sources.source`)
- T5: All dashboard queries respect RLS, use materialized snapshots for >100k row tenants
- **EOD:** Dashboard shows live numbers; import undo works for the just-imported batch
- Ref: §7.9, §7.10

### Day 25 (Fri): Sprint 5 tests + performance audit
- T1: E2E test: upload 5k row CSV → process → 4,800 imported, 200 dedup-merged → undo → all gone
- T2: Perf test: 50k row import completes in < 5 min
- T3: Edge case tests: Hindi text encoding, weird phone formats, missing required cols, scientific-notation phones
- T4: Bug fixes from testing
- T5: Sprint 5 review
- **EOD:** Sprint 5 done; import handles 50k rows reliably
- Ref: §7.10

---

## Week 6 — Sprint 6: Branch + user management + settings

### Day 26 (Mon): Branch management UI + endpoints
- T1: `POST/GET/PATCH/DELETE /v1/branches` with lat/lng + geofence_radius_m + timezone
- T2: BranchListPage (Flutter): table view with name, city, manager, # employees
- T3: AddBranchPage: form with Google Maps picker (or simple lat/lng input for V1) for geofence center
- T4: Geofence radius slider (50m - 500m, default 100m, max enforced server-side at 5km)
- T5: BranchDetailPage: shows employees assigned to branch, current geofence on map
- **EOD:** Create branch → see it on map → assign user to it
- Ref: §7.13, §7.14

### Day 27 (Tue): User management + RBAC
- T1: UserManagementPage: list with role chips, status (active/disabled), last_login
- T2: AddUserPage: name, email, mobile, role (4 active V1), branch_id, department_id, designation_id, shift_id, is_crm_user
- T3: Invitation flow: backend sends email with one-time signup link (24h TTL); creates `tenant_invitations` row
- T4: User clicks link → SetPasswordPage → user created with `tenant_id` from invitation
- T5: Authorization decorators on backend: `@requireRole('admin', 'super_admin')` for sensitive endpoints
- **EOD:** Admin invites user → user receives email → completes signup → can login
- Ref: §7.1, §7.13

### Day 28 (Wed): Settings page (tenant + per-user)
- T1: TenantSettingsPage: company name, logo upload (R2 presigned), timezone, working_days, industry template (read-only after signup)
- T2: PerUserSettingsPage: name, mobile, profile photo, notification preferences (link to next task)
- T3: NotificationPreferencesPage: toggle per event type (task_due, lead_assigned, sla_breach, etc.) per channel (push, email)
- T4: QuietHoursConfigPage: per-tenant default + per-user override (start/end time)
- T5: Save → updates `tenants.settings` or `notification_preferences` table
- **EOD:** Tenant + per-user settings all editable; quiet hours respected by FCM dispatcher
- Ref: §7.8, §7.21.3

### Day 29 (Thu): Departments + Designations + Shifts
- T1: `POST/GET/PATCH/DELETE /v1/departments` (per branch)
- T2: `POST/GET/PATCH/DELETE /v1/designations` (per department)
- T3: `POST/GET/PATCH/DELETE /v1/shifts` (start_time, end_time, late_grace_min, late_fine_per_min, weekly_offs)
- T4: Flutter pages: DepartmentManagementPage, DesignationManagementPage, ShiftManagementPage
- T5: Validation: cannot delete department if employees assigned; shift end_time must be > start_time (or night-shift flag)
- **EOD:** Full HR hierarchy editable: Company → Branch → Dept → Designation → Employee
- Ref: §7.13

### Day 30 (Fri): Sprint 6 tests + polish
- T1: E2E test: create tenant → add branch → add dept → add designation → add shift → invite employee → employee logs in
- T2: Test RBAC: agent role cannot access /v1/branches, gets 403
- T3: Test tenant isolation: create 2 tenants with same branch name "Mumbai", they don't collide
- T4: Polish: empty states for every list, loading skeletons, error toasts
- T5: Sprint 6 review
- **EOD:** Sprint 6 done; HR hierarchy + user mgmt fully functional
- Ref: §7.13

---

## Week 7 — Sprint 7: Razorpay subscriptions + plan management

### Day 31 (Mon): Razorpay account + plan tables
- T1: Razorpay account setup (KYC, GST upload); generate test + live keys; configure webhook endpoint URL
- T2: Create `subscription_plans` table; seed Free/Starter/Growth/Enterprise with feature flags + limits JSONB
- T3: Create `tenant_subscriptions` table (`razorpay_customer_id`, `razorpay_plan_id`, `razorpay_subscription_id`, status enum)
- T4: Create `payments` table (raw payload, signature, amount_paise BIGINT, method, status)
- T5: Create `webhook_events_raw` with `UNIQUE (razorpay_event_id)` for idempotency
- **EOD:** Test keys in `.env`, plans seeded, tables exist
- Ref: §7.15, §9.1

### Day 32 (Tue): Razorpay Subscriptions API integration
- T1: `POST /v1/billing/customer` — creates Razorpay customer + stores `razorpay_customer_id` in tenant_subscriptions
- T2: `POST /v1/billing/subscription` — creates Razorpay subscription (with plan_id from Razorpay dashboard mapped to our plan)
- T3: UPI AutoPay mandate flow: redirect to Razorpay-hosted authentication; on success, webhook updates status
- T4: Card mandate flow as fallback (3DS authentication)
- T5: Frontend: BillingPage in Flutter — shows current plan, payment method, next charge date
- **EOD:** Create Razorpay subscription from the Flutter app → redirects to Razorpay → completes UPI mandate
- Ref: §7.15

### Day 33 (Wed): Webhook signature verification + handlers
- T1: `POST /v1/webhooks/razorpay` route: verify `X-Razorpay-Signature` HMAC-SHA256 against webhook secret (P0)
- T2: Idempotency check: `INSERT INTO webhook_events_raw ... ON CONFLICT (razorpay_event_id) DO NOTHING`; if exists, return 200 without re-processing
- T3: Event router: dispatch to handler based on event type
- T4: Handlers: `subscription.authenticated`, `subscription.activated`, `subscription.charged`, `subscription.cancelled`, `subscription.halted`, `subscription.paused`, `subscription.resumed`, `subscription.pending`, `payment.failed`, `payment.captured`
- T5: Each handler updates `tenant_subscriptions.status` + creates payment row + audit log
- **EOD:** Razorpay webhook tester fires all 10 events; all handled correctly
- Ref: §7.15, §7.12.1

### Day 34 (Thu): GST invoice generation + sequential numbering
- T1: Create `gst_settings` table (tenant GSTIN + state code; Anvatrix's own GSTIN + state)
- T2: Place-of-supply logic: same state → CGST+SGST split; different state → IGST
- T3: Create `invoice_counters` table + `CREATE SEQUENCE invoice_seq_FY26 START 1` (resets every April)
- T4: PDF generation: `pdfkit` or `puppeteer` rendering HTML template with company branding + tax breakdown
- T5: Email invoice via Nodemailer (Phase 0 SMTP); store URL in `billing_invoices.pdf_storage_key` (R2)
- **EOD:** First test invoice generated with correct GST split + PDF attached to email
- Ref: §7.15

### Day 35 (Fri): Plan limits + dunning + Sprint 7 tests
- T1: Plan limit middleware: before INSERT customer/user/branch, check current count vs plan limit; use `SELECT ... FOR UPDATE` to prevent TOCTOU race
- T2: 402 Payment Required if exceeded; surface upgrade prompt in the Flutter app
- T3: Failed payment 3-strike retry state machine: `trial → past_due → suspended → expired` over 14 days
- T4: Dunning emails: T+0 (failed), T+3 (warning), T+7 (final), T+14 (suspended)
- T5: E2E test: complete signup → trial → trial expires → payment fails → suspended → re-pay → reactivated
- **EOD:** Sprint 7 complete; first end-to-end paid subscription flow works in test mode
- Ref: §7.15, §9

---

## Week 8 — Sprint 8: Self-serve signup + 3 industry templates

### Day 36 (Mon): Signup wizard scaffold + industry template schema
- T1: SignupWizardPage in Flutter: 5 steps (company → contact → industry → plan → checkout)
- T2: Step 1: company name, GSTIN (optional), city, state (dropdown), employees count
- T3: Step 2: super_admin name, mobile (OTP via MSG91), email (link verification), password
- T4: Industry template JSON schema (per §8.1): pipelines, custom_fields, workflows, sample_data, compliance_overlays
- T5: Create `industry_templates` table (platform-level, NOT under RLS): id, key, name, version, config JSONB
- **EOD:** Signup wizard step 1-2 work; OTP flow live
- Ref: §7.1.5, §8.1

### Day 37 (Tue): Real Estate template
- T1: Real Estate template JSON: pipeline (New → Site Visit Scheduled → Visited → Negotiating → Token → Won/Lost)
- T2: Custom fields: property_type, budget_range, location_pref, rera_number, possession_timeline
- T3: Default workflows: birthday auto-greeting, site-visit reminder, 11-month possession follow-up
- T4: Sample data: 5 sample leads for sandbox testing
- T5: Apply template flow: `POST /v1/tenants/:id/apply-template { template_key: 'real_estate' }` seeds all entities
- **EOD:** New tenant with Real Estate template has working pipeline + custom fields + sample leads
- Ref: §8.2 #1

### Day 38 (Wed): Edu-tech + Loan DSA templates
- T1: Edu-tech template: pipeline (Enquiry → Demo Scheduled → Demo Done → Counseling → Enrolled), fields (student_name, grade, course_interest, parent_phone)
- T2: Edu-tech compliance flag: `requires_parental_consent = true` for any lead with `grade` field set
- T3: Loan DSA template: pipeline (Lead → Documents → Eligibility Check → Sanction → Disbursed → Rejected), fields (loan_type, amount, cibil, employer)
- T4: Loan DSA compliance flag: `rbi_kyc_required = true`, `recording_disclosure_required = true`
- T5: Each template's default notification templates (WhatsApp + SMS placeholders for Phase 2)
- **EOD:** All 3 V1 templates apply correctly to a fresh tenant
- Ref: §8.2 #2, §8.2 #5

### Day 39 (Thu): Step 3-5 of signup wizard + Razorpay checkout
- T1: Step 3: industry picker — 3 cards (Real Estate, Edu-tech, Loan DSA) — large icon + description; on tap, store choice
- T2: Step 4: plan picker — Free (default highlighted) + Starter trial card; clicking Starter triggers Razorpay checkout (from Sprint 7)
- T3: Step 5: success screen — tenant created + super_admin logged in + redirected to OnboardingTour
- T4: Backend tenant provisioning: atomic transaction creates tenant + super_admin + default branch + applies template + creates subscription (free or trial)
- T5: 7-day trial flow: `tenant_subscriptions.trial_ends_at = now() + 7 days`; status='trial'
- **EOD:** New person can self-serve signup → choose Edu-tech → land in dashboard with sample data in < 60 seconds
- Ref: §7.1.5, §7.15

### Day 40 (Fri): Sprint 8 tests + onboarding wizard
- T1: OnboardingTourPage: 4 steps (welcome → invite team → import first leads → first WhatsApp template — placeholder)
- T2: Progress tracked in `tenant_onboarding_progress` table
- T3: E2E test: signup with each SELF-SERVE industry (Real Estate + Loan DSA), complete onboarding, create first lead. Edu-tech is validated at the template level only — self-serve 400s (DPDP §10.2.1, Day-40 decision D11).
- T4: Test 7-day trial expiry: fast-forward `trial_ends_at`, verify the trial→Free transition (sweeper sets status='expired' on tenant_subscriptions + tenants → planFor drops to Free). NOTE (Day-40 decision D1): card-free trial → **Free**, NOT a read-only 'suspended' lockout (Finalblueprint §3936/§4379 promise).
- T5: Sprint 8 review
- **EOD:** Sprint 8 done; self-serve signup live for **2 industries** (Real Estate, Loan DSA). Edu-tech template seeded but DPDP-gated (~Day 143).
- Ref: §7.1.5, §7.22.6

---

## Week 9 — Sprint 9: Polish + 4 industry templates

### Day 41 (Mon): Jewellery template (4th V1 vertical)
- T1: Jewellery template: pipeline (Browsing → Quote Sent → Booking → Delivered → After-sales), fields (occasion, metal_type, weight_target, family_member, ring_size)
- T2: Jewellery-specific: per-store flat pricing (₹1,299/store/mo); seasonal calendar (Akshaya Tritiya, Dhanteras, wedding season)
- T3: PMLA reporting flag: `compliance.pmla_required = true` for cash transactions > ₹2L
- T4: Sample data: 10 sample customers across occasions (engagement, anniversary, festival, gift)
- T5: Template selection screen now shows 4 industry cards
- **EOD:** Jewellery template applies cleanly; pricing model handles per-store flat
  - ✅ **DONE (2026-06-05, Path A):** seeded-only 4th template (disabled "Coming soon" card, NOT in self-serve enum); 7-stage blueprint pipeline + 8 fields + 5 samples; per-store pricing + PMLA stored **INERT** (no billing change — per-seat locked 2026-06-05); landing/wizard copy made honest. Self-serve stays **2 industries**. Custom-field rendering deferred to a dedicated task. See `docs/DAY41-PLAN.md`.
- Ref: §8.2 #4

### Day 42 (Tue): Email notifications (welcome, trial, receipt, upgrade)
- T1: Resend account setup (post-launch will replace Gmail SMTP); for now keep Gmail SMTP
- T2: Email templates: welcome (signup), trial-expiring (T-2, T-1, T-0), payment receipt, plan upgrade confirmation
- T3: Use MJML or React Email for templates (renders responsive across mail clients)
- T4: Backend job `enqueue_email(type, tenant_id, data)` queues via BullMQ
- T5: Per-tenant template overrides (in `tenants.email_templates JSONB`) for future white-label
- **EOD:** All transactional emails sent reliably; rendered correctly on Gmail, Outlook, mobile
- Ref: §7.21.6, §9

### Day 43 (Wed): In-app help + tour
- T1: Help icon ("?") on every page → opens contextual help drawer
- T2: Help articles indexed in `help_articles` JSONB config (key → markdown content)
- T3: First-time user tour using a custom widget (or `showcaseview` package): highlights LeadInboxPage features
- T4: Track tour completion in `tenant_onboarding_progress.tour_completed`
- T5: "What's new" badge on changelog icon for users with `last_seen_changelog_at < latest_changelog_at`
- **EOD:** Help drawer works on all main pages; first-time tour fires on initial login
- Ref: §7.22.6, §7.22.7

### Day 44 (Thu): Compliance baseline pages
- T1: Static pages: PrivacyPolicy, TermsOfService, DPA template, GrievanceOfficer info
- T2: Consent text on signup: "I agree to receive transactional + marketing communications; I confirm authority to share data"
- T3: Recording disclosure preamble file (English + Hindi) uploaded to R2 for Phase 2 use
- T4: Cookie consent banner (V1 minimal — strictly-necessary + analytics opt-out)
- T5: Grievance officer email auto-routed to `admin@anvatrix.org` (or Vipin's email V1)
- **EOD:** Compliance baseline pages live; can be linked from app footer
- Ref: §10.8, §10.11

### Day 45 (Fri): Performance audit + Sprint 9 review
- T1: Load test backend: 100 concurrent tenants, 1000 req/min each, measure p50/p99 latency
- T2: DB query analyzer: identify any sequential scans → add indexes
- T3: Flutter app perf: profile LeadInboxPage with 5000 customers; optimize list rendering (use ListView.builder, not ListView)
- T4: Bundle size audit: Flutter web bundle should be < 5MB compressed; lazy-load heavy widgets
- T5: Sprint 9 review + Phase 1 mid-point retrospective
- **EOD:** p99 < 500ms backend, Flutter web < 5MB, 4 industry templates green
- Ref: §12.4, §12.5

---

## Week 10 — Sprint 10: HRMS hierarchy

### Day 46 (Mon): Departments + Designations refactor (already started Day 29)
- T1: Validate Day 29 tables; ensure `departments`, `designations`, `shifts` are RLS-enabled
- T2: Add `users.department_id`, `users.designation_id`, `users.reporting_to_user_id`, `users.shift_id`, `users.is_crm_user`, `users.date_of_joining` columns
- T3: Migration: backfill existing users (set to NULL initially; admin must update)
- T4: Validation: cannot delete a department if employees assigned; cannot delete a designation if employees hold it
- T5: Cascade rules: branch delete → departments restricted; designation delete → SET NULL on users
- **EOD:** Schema migration applied; existing users continue to work
- Ref: §7.13

### Day 47 (Tue): Branch management UI with geofence picker
> ✅ **ALREADY SHIPPED (Days 26/27/30) — Day 47 was a RECONCILE + harden pass (see docs/DAY47-PLAN.md).** SDK is **google_maps_flutter** (NOT mapbox — original line was stale).
- T1: ✅ Google Maps geofence picker (`branch_map.dart`, google_maps_flutter) — built Day 26
- T2: ✅ Tap **or drag** the pin → lat/lng; live geofence-circle overlay (+ place-search + typed coords)
- T3: ✅ Radius slider (50 m–5 km, 10 m steps; server hard-caps [10, 5000]) — widened from 50-500 in the Day-47 pass to kill a silent-shrink edge
- T4: ✅ Timezone dropdown (curated India-first IANA list, default 'Asia/Kolkata'); server now validates the zone via an ICU probe
- T5: ✅ Cross-tenant isolation covered by `branches.test.js` (2 tenants, RLS 404) + a new invalid-timezone test
- **EOD:** ✅ Visual geofence picker + per-branch timezone — all live + tested
- Ref: §7.13, §7.14

### Day 48 (Wed): Department + Designation + Shift management pages
> ✅ **ALREADY SHIPPED (Day 29) — Day 48 was a RECONCILE + harden pass (see docs/DAY48-PLAN.md).** Stale text corrected: level is **1-99** (not 1-10); overnight is **auto-derived** from end&lt;start (NO is_night_shift flag); late fine is a **tiered ladder** (`late_fine_slabs`, not flat late_fine_per_min).
- T1: ✅ DepartmentsPage + form — per-branch list, add/edit/**deactivate**; head picker filtered to the branch (now **server-enforced** too, Day-48)
- T2: ✅ DesignationsPage + form — per-department list, seniority **level 1-99**
- T3: ✅ ShiftsPage + form — time pickers, grace, **tiered fine ladder**, weekly-offs Mon-Sun, **auto-overnight**; Day-48 added the shift **Deactivate** action + a dirty-state fix
- T4: ✅ Overnight auto-derived (end&lt;start → "ends next day"); start==end blocked; deactivate guarded ("reassign N employees first")
- T5: ✅ Per-entity tests + a NEW combined **hierarchy E2E** (2 branches → 3 depts each → 2 designations each → employees → assert joins/counts)
- **EOD:** ✅ Full HR hierarchy creatable via UI (org placement itself is EDIT-only — Day 46)
- Ref: §7.13

### Day 49 (Thu): Employee onboarding refactor
- T1: AddEmployeePage refactor (was AddUserPage): branch → dept → designation → shift → role + is_crm_user toggle + reporting_to_user_id
- T2: Reporting hierarchy picker: filtered to users with seniority level higher than this employee
- T3: Bulk employee import: CSV with mapping (similar to lead import); deduped on (tenant_id, email) and (tenant_id, mobile)
- T4: Employee directory page: filterable by branch/dept/designation/shift; export to CSV
- T5: ProfilePage: employee's own view of their hierarchy (branch, dept, designation, reporting_to)
- **EOD:** Onboarding flow uses full HR hierarchy; bulk employee import works
- Ref: §7.13

### Day 50 (Fri): Sprint 10 tests + polish
> ✅ **DONE (2026-06-07) — see docs/DAY50-PLAN.md.** Tests + targeted polish; **ZERO new DDL**. 19-agent review (`wf_e33d7038-438`) re-scoped T4: **skeletons DROPPED** (BrandLoadingView already satisfies "loading" per UI-UX-STANDARDS §0) + **breadcrumbs DEFERRED** (sheet-vs-page asymmetry). Review caught + fixed a real PII leak (`users.js:157` null/null branch_manager detail read). **Verified: backend npm test 478/478 · flutter test 212/212 · analyze clean · build web ✓ · security fix red→green · sibling-hunt clean.** EOD honesty: ships = Org/People Directory + onboarding, NOT a full HRMS (attendance/leave/payroll = Sprint 11+).
- T1: E2E test: full HR hierarchy creation → employee onboard → employee logs in → sees their org
- T2: Test role-based visibility: branch_manager sees only own-branch employees in directory
- T3: Test cross-branch: super_admin sees all branches' employees; admin sees all (unless restricted)
- T4: Polish: empty states for every HR page, loading skeletons, breadcrumb navigation
- T5: Sprint 10 review
- **EOD:** Sprint 10 done; HR hierarchy module shippable as standalone HRMS-lite
- Ref: §7.13

---

## Week 11 — Sprint 11: Attendance — Punch in/out with GPS

### Day 51 (Mon): Attendance schema + Haversine
> ✅ **BUILD DONE 2026-06-07 (awaiting owner migration) — see docs/DAY51-PLAN.md.** Backend-only foundation; 21-agent review (`wf_af44b76c-d06`). Built: `attendance_records` table (schema.sql) + RLS loop entry; pure-JS `services/attendance.js` (haversine Δλ-normalized + geofence with 150m accuracy cap + impossible-speed soft-flag); `POST /v1/attendance/punch-in|out` **501 stub**; T5 reconcile (5km cap already in branches.js + 2 boundary tests). **Decisions (Vipin):** mock GPS = HARD reject, no-GPS branch = HARD block 409, impossible-speed = soft flag. **Verified:** unit 15/15 · `npm test` 495 pass / 2 skip (RLS self-skip until migration) / 0 fail. **🔴 Owner: `npm run migrate:rls` → `npm test` (→497) → commit. The punch LOGIC is Day 52.**
- T1: Create `attendance_records` table (denormalized: worked_minutes, late_minutes, late_fine_amount, overtime_minutes, status)
- T2: Implement Haversine distance function (SQL) for geofence check
- T3: Server-side validation: `distance_meters - gps_accuracy_meters <= branch.geofence_radius_m`
- T4: GPS spoofing detection: Android `Location.isFromMockProvider()` → flag client-side; server flags impossible-speed-between-punches
- T5: Max geofence radius enforcement: server rejects branches > 5km radius
- **EOD:** Backend functions ready; punch-in endpoint scaffolded
- Ref: §7.14

### Day 52 (Tue): Punch in/out endpoints
> ✅ **DONE 2026-06-07 — see docs/DAY52-PLAN.md.** Both handlers built (backend-only; UI = Day 53). 21-agent review (`wf_336cfef2-873`). Geofence (150m accuracy-cap) + `classifyLate` status/fine + overtime (apptask T4, `OT_GRACE_MIN=30`) + per-(tenant,user) advisory lock + `ON CONFLICT DO NOTHING` (punch-in) / guarded UPDATE (punch-out) + impossible-speed soft-flag + 6 hard-rejects (mock 422, no-branch 400, no-geo 409, no-shift 400, outside-geofence 422, already-punched 409). All timezone/overnight math in SQL (no date lib). **Decisions (Vipin):** weekly-off = raw status now (reclassify Day 56-57); overtime = compute now. **Verified:** `npm test` **511 pass / 0 fail / 0 skip** (14 new integration tests). 🔴 Owner: `npm test` + commit (NO migration — code-only). **NEVER blueprint §7.14 pseudocode (dead late_fine_per_min); classifyLate is the only fine producer.**
- T1: `POST /v1/attendance/punch-in` body: lat, lng, accuracy_m, is_mock_location, device_id; userId from auth (NOT from body)
- T2: Validate: user has shift assigned; current_time within shift_start ± late_grace; not already punched in today
- T3: Compute status: present / late / half_day (based on shift + late thresholds); compute late_fine if applicable
- T4: `POST /v1/attendance/punch-out` body: lat, lng; computes worked_minutes; overtime if > shift_end + 30 min
- T5: Both endpoints write to `attendance_records` with idempotency-key support
- **EOD:** Postman tests: punch-in/out work end-to-end with geofence enforcement
- Ref: §7.14

### Day 53 (Wed): PunchInOutPage (the hero page)
> ✅ **DONE 2026-06-07 — see docs/DAY53-PLAN.md.** 21-agent review (`wf_58c93fee-da2`). Built FULL in one day. **Needed a backend addition:** `GET /v1/attendance/today` (button state from latest-open-row + branch geo + shift, one call). Native: `geolocator`+`permission_handler`+`confetti` + AndroidManifest INTERNET/location/foreground perms (release manifest had ZERO!) + iOS plist. Plumbing: AttendanceApi (fresh idempotency-key/tap, `is_mock_location` always sent) + PunchResult/TodayStatus (late_fine STRING) + LocationService + DI. **Routing (Vipin):** non-CRM employee (isCrmUser=false) lands on `/app/attendance` + CRM tiles hidden; everyone punches. Page: 7-state GPS lifecycle + confetti(present-only) + full error-map (incl. previous_shift_not_closed, 429-graceful, 409-after-timeout=soft-success) + admin-actionable dead-ends. **Verified:** `npm test` 514 · `flutter test` 218 · analyze clean · `build apk` ✓. 🔴 Owner: commit (no migration). **Flag:** invite/import should set `is_crm_user=true` for sales staff.
- T1: Huge centered punch button — "PUNCH IN" green / "PUNCH OUT" red based on current state
- T2: Above button: current location + branch distance shown (e.g., "85m from Mumbai Branch ✓")
- T3: Below button: shift info ("Morning Shift: 9:00 AM - 6:00 PM"), today's status
- T4: Success state: confetti animation + "Punched in at 9:23 AM (5 min late)"
- T5: Error states: "Out of geofence (250m away)", "Already punched in", "Mock location detected"
- **EOD:** Hero punch page tested on Android with real GPS
- Ref: §7.14

### Day 54 (Thu): MyAttendancePage + BranchAttendanceTodayPage
> ✅ **DONE 2026-06-07 — see docs/DAY54-PLAN.md.** 20-agent review (`wf_724008ff-734`). Built FULL in one day. **Needed 2 new backend GETs** (apptask was UI-only): `GET /v1/attendance/me?month=` (own history + summary) + `GET /v1/attendance/branch-today?branch_id=` (roster). **Honest summary (Vipin):** present/late(+late_fined)/half/overtime/fine + caption — **absent + leaves OMITTED** (no absent-row generator; leave is Day 63+ — those counters would read ~0 = lying to the owner). **Privacy:** endpoints exclude lat/lng/ip/device (distance-only). branch_manager server-forced to own branch (null→400); admin must pass branch_id. Separate `readLimiter` 60/min (punch limiter never reused → polling can't 429 a punch). MyAttendancePage = custom month-grid + status dots + day-detail sheet (reached via a punch-page link). BranchAttendanceTodayPage = roster + 30s polling (pause-on-background, in-flight guard, last-good-on-fail + "Updated HH:MM" + counts) + admin branch-picker; role-gated nav tile + router guard. **Verified:** `npm test` 520 · `flutter test` 222 · analyze clean · `build apk` ✓. 🔴 Owner: commit (no migration).
- T1: MyAttendancePage: calendar view (CalendarKit widget or custom) of own attendance, color-coded by status
- T2: Monthly summary card: present days, late days, half days, leaves, overtime hours, total fine
- T3: Tap on a day → bottom sheet with detail (punch in time, punch out time, location, status)
- T4: BranchAttendanceTodayPage (for branch_manager + admin): live list of all employees with status (punched in / not yet / punched out)
- T5: Polling every 30 sec for real-time updates
- **EOD:** Employee sees own history; branch_manager sees today's status across branch
- Ref: §7.14

### Day 55 (Fri): FCM reminders + Sprint 11 tests
> ✅ **DONE + VERIFIED 2026-06-07 — see docs/DAY55-PLAN.md + docs/SPRINT-11-REVIEW.md.** 20-agent review (`wf_1f808476-4a5`). **⚠️ "BullMQ" SUPERSEDED:** the codebase has NO Redis/BullMQ — every background job is an in-process `setInterval` sweeper. Day 55 = `jobs/attendanceReminderSweeper.js` on that proven pattern (reminderSweeper/slaSweeper); BullMQ deferred to a scale phase. **Built:** a NEW `attendance_reminders` dedup table (`UNIQUE(tenant,user,date,kind)` + ON-CONFLICT claim = fire-once, no 15× spam); fire-time in **branch.timezone** (NOT tenant — `tenants.timezone` doesn't exist); excludes null-branch/no-geo-branch/null-shift + suppresses `weekly_off_days`; recipient = the employee (in-app row ALWAYS + FCM gated by mute, but **quiet-hours BYPASSED** per Vipin — punch reminders are time-critical); 2 new event types + deep_link → `/app/attendance`; config knobs (lead 15 / grace 30 / interval / batch / enabled). Punch-out targets open rows past shift_end+grace (overnight-aware), skipping the 18h forgotten-punch CORRECTION case (Day 56). **Honest gap:** holiday/leave NOT suppressed (no data until Day 64). **Migration applied (owner): `npm run migrate:rls`.** **Verified:** `npm test` **524 pass / 0 fail / 0 skip** (the 4 sweeper E2E tests un-skipped + PASS) · flutter 222 · analyze clean. ✅ Sprint 11 CLOSED.
- T1: BullMQ scheduled job: 15 min before shift_start, send "Punch in reminder" to all employees who haven't punched in
- T2: 30 min after shift_end, send "Punch out reminder" to all who punched in but not out
- T3: Per-tenant timezone respected (job fires at local 8:45 AM not UTC 8:45 AM)
- T4: E2E test: employee misses punch-in → gets reminder at 8:45 → punches in at 9:00 → reminder at shift end
- T5: Sprint 11 review
- **EOD:** Sprint 11 done; full GPS attendance with reminders
- Ref: §7.14, §7.21.3

---

## Week 12 — Sprint 12: Attendance corrections — 2-tier workflow

### Day 56 (Mon): Corrections schema + state machine
> ✅ **DONE 2026-06-07 — see docs/DAY56-PLAN.md + backend/decisions/correction-flow.md.** 21-agent review (`wf_1cb2999e-0cf`). SCHEMA + DOC only (endpoints Day 57, Flutter Day 58). **Vipin's decisions:** edit-existing-only (`attendance_record_id` NOT NULL — fully-absent/no-row days NOT correctable in V1, admin handles those; UI says so); **cap 5/month** (blueprint's 3 SUPERSEDED). Built: `attendance_corrections` (UUID PK, BIGINT FK→attendance_records, **denormalized branch_id snapshot** for stable queue, **single `final_status` source-of-truth** + tier-audit columns, **partial-unique open-correction guard**, CHECKs) + `corrected_at` column + rls.sql loop entry; pending→branch_approved→company_approved→applied state machine documented (apply REUSES `classifyLate`, mutates only time/status/fine — geo FROZEN; reject note required + counts toward cap); window/cap = `tenants.settings` forward-hook (no settings UI). **Verified:** `npm test` 524 pass / 0 fail / 3 skip (RLS tests self-skip pre-migration). 🔴 Owner: `npm run migrate:rls` + commit.
- T1: Create `attendance_corrections` table: requested_by_user_id, attendance_record_id, requested_punch_in_at, requested_punch_out_at, reason
- T2: Status fields: branch_admin_status, branch_admin_user_id, branch_admin_decided_at, branch_admin_note; same for company_admin
- T3: Final status: pending → branch_approved → company_approved (auto-applies) → applied
- T4: Time window: max 7 days back (configurable per tenant in `tenants.settings.correction_window_days`)
- T5: Rate limit: max 5 correction requests per employee per month
- **EOD:** Schema ready; state machine documented in `decisions/correction-flow.md`
- Ref: §7.14

### Day 57 (Tue): Correction request + approval endpoints
> ✅ **DONE 2026-06-07 — see docs/DAY57-PLAN.md.** 21-agent review (`wf_294ef743-653`). 6 backend endpoints (in routes/attendance.js, reusing classifyLate + the overnight SQL anchors): POST /correction-request (window + cap + ownership + advisory-lock + dedup), GET /corrections (branch-scoped queue), **GET /corrections/me** (history + live cap counter — blocker for Day 58), POST /:id/branch-decision + /:id/company-decision (atomic CAS transitions). **Apply** on company-approve (SAME txn, req.db — never a new client): recompute via classifyLate + the record's STORED shift + corrected times → byte-identical to a fresh punch; geo/device/ip **FROZEN**. **Vipin:** flexible 2-tier (admin can carry both tiers, self-approve allowed → no solo-founder deadlock). Errors: cap 429, window 400, dup 409, invalid-state 409, cross-branch 403. Notifications = Day 59. Also fixed: ME_COLS + `AttendanceRecord.id` (the form's missing record-id). **Verified:** `npm test` 535 · `flutter test` 222 · analyze clean. 🔴 Owner: commit (no migration — Day-56 table live).
- T1: `POST /v1/attendance/correction-request` (employee): validates date in window + not already corrected
- T2: `GET /v1/attendance/corrections?status=pending&branch_id=` (branch admin queue, scoped to their branch)
- T3: `POST /v1/attendance/corrections/:id/branch-decision` body: approve/reject + note
- T4: `POST /v1/attendance/corrections/:id/company-decision` body: approve/reject + note
- T5: On final approve: update `attendance_records` + audit log + recompute late_fine
- **EOD:** Workflow endpoints work; state transitions enforced
- Ref: §7.14

### Day 58 (Wed): Flutter correction pages (employee + branch admin)
> ✅ **DONE 2026-06-09 — see docs/DAY58-PLAN.md + §0.26.** 21-agent review (`wf_f77fedfd-277`). **2 Vipin decisions:** (1) **END-TO-END** — the queue exposes the **company-decision (apply)** step to admin/super_admin (request → branch-approve → APPLIED all in Day 58; the solo-founder/owner-is-admin profile no longer dead-ends); (2) **dropped the dead `company_approved` status** (`db/migrate-corrections-drop-company-approved.sql` — 🔴 Vipin runs). Built: `models/correction.dart` + `core/correction_status_style.dart` (5 frozen labels) + 5 `AttendanceApi` methods; **deep-link bug FIX** (`deep_link.dart` host `correction` — the `attendance` host was swallowing `/corrections/<id>` to the punch screen; +8 unit tests). **Deviations from the literal T-lines (review-driven):** T1 employee request is a day-sheet CTA → a compact `CorrectionRequestDialog` (showTimePicker, UTC-ISO, client guards) — NOT a standalone page (the day sheet is the ONLY surface holding the record id); T2 `MyCorrectionsHistoryPage` + the cap card; T3 `PendingCorrectionsQueuePage` uses **explicit Approve/Reject buttons** (NOT swipe — accidental-swipe risk on an irreversible 2-tier action; slidable would be a mobile-only accelerator) + a required-note reject dialog + **3 client-filtered tabs** (Pending / Awaiting-company / Decided — a pending-only list dead-ends the admin) + the company-tier Apply for admins; **T4 bulk-approve DEFERRED → Day 60** (no backend bulk endpoint; partial-failure trust trap); T5 empty states per tab. Plus routes (`/queue` + a `:id` deep-link stub) + a role guard (queue only) + a branch-today entry. **Verified:** `flutter analyze` clean · `flutter test` **231** · `npm test` **536** (backend code unchanged — schema.sql + migration + doc only). 🔴 Owner: run the migration + commit.
- T1: AttendanceCorrectionRequestPage: form with date picker, requested punch in/out time, reason text
- T2: MyCorrectionsHistoryPage: list of own corrections with status badges
- T3: PendingCorrectionsBranchPage (branch admin): swipe to approve/reject (with note required for reject)
- T4: Bulk approve: select multiple → approve all (with single note applied to all)
- T5: Empty state when no pending corrections
- **EOD:** Employee can submit + track corrections; branch admin can decide
- Ref: §7.14

### Day 59 (Thu): Company-tier approval page + FCM notifications
> ✅ **DONE 2026-06-09 — see docs/DAY59-PLAN.md + §0.27.** 21-agent review (`wf_1fbaaeef-219`). **2 Vipin decisions:** (1) **FULL scope** — fix the never-working FCM foundation + a real `:id` detail page + the notify wiring; (2) the phone-push acceptance test runs on a **REAL Android device** (Vipin/team) — the in-app bell is the contractual deliverable. **BIG FINDING:** FCM push had **NEVER worked on Android 8+** (the `anvatrix_default` channel was created nowhere + POST_NOTIFICATIONS absent → every push silently dropped) — fixed FIRST (MainActivity.kt channel + manifest meta-data + permission; APK built). **Deviations from the literal T-lines (review-driven):** T1 'PendingCorrectionsCompanyPage' was a **NO-OP** (the Day-58 queue already does the company tier) → reframed as `CorrectionDetailPage` for the `:id` deep-link (it dead-ended every admin tap onto their own list) + a new role-scoped `GET /corrections/:id`; T2-T4 FCM = `services/notify.js` (in-app row in-txn via the NEW `tenantContext.req.afterCommit` post-COMMIT hook + best-effort FCM on adminPool, self-suppress, **SAVEPOINT-isolated** so a notify error never rolls back the decision) wired into all 4 transitions, **2 event_type strings only** (`correction_requested`/`correction_decided`, outcome via `payload.final_status`), recipient SQL locked; T5 deep-link → the detail page (foreground push also handled — bell badge + toast). Plus 2 `_iconFor` arms (applied=green/rejected=red), a "Correction updates" mute category, empty-state copy. **Verified:** `flutter analyze` clean · `flutter test` **231** · `npm test` **536**. 🔴 Owner: the real-device push test + commit (NO migration).
- T1: PendingCorrectionsCompanyPage (super_admin + admin): final tier review
- T2: FCM notification: branch admin gets "New correction request from {{employee}}"
- T3: FCM notification: employee gets "Your correction was approved/rejected" (with note)
- T4: FCM notification: company admin gets "Branch approved correction; awaiting your decision"
- T5: Deep link: tapping FCM opens the specific correction detail page
- **EOD:** Full 2-tier workflow with notifications at every transition
- Ref: §7.14, §7.8

### Day 60 (Fri): Sprint 12 tests + edge cases
> ✅ **DONE 2026-06-09 — see docs/DAY60-PLAN.md + docs/SPRINT-12-REVIEW.md + §0.28.** 20-agent review (`wf_6ec67c19-bb3`). **3 Vipin decisions:** (1) **bulk-approve DEFERRED** (own day — not a test-day task); (2) scope = tests + review ONLY (the "money invisible" + audit + Apply-confirm UI → Day 61); (3) cap keeps counting rejected re-files (copy softened; fairness = a future product call). **Reviewers killed a FABRICATED defect** — the null-shift `applyCorrection` "NULL write" is NOT real (`GREATEST(0,NULL)=0`, verified on live Neon) → production code UNTOUCHED, only a regression test added. **T1/T3/T4 already passed** (the existing 9 corrections tests) — net-new = **+8 backend** (resubmit-after-reject, `GET /:id` authz matrix, window boundary, `GET /corrections` scoping, notify fan-out, CAS-replay, null-shift, CHECK-drop guard) + **+6 Flutter render** (the correction screens had ZERO coverage). T3 doc typo fixed (400 `correction_window_exceeded`, not 422). **Deferred (owned, in the Sprint review):** bulk-approve, the money/audit/confirm UI, §7.14 pattern-flag + fine-waiver, the cap-fairness call. **Verified:** `npm test` **544** · `flutter test` **237** · analyze clean. **NO migration.** 🔴 Owner: commit + the still-pending real-device push test.
- T1: E2E test: employee submits → branch approves → company approves → attendance record updated → fine recomputed
- T2: Test rejection: employee submits → branch rejects with note → employee re-submits → company decides
- T3: Test correction beyond window: a record older than `correction_window_days` (default 7) → rejected with **400 `correction_window_exceeded`** (SHIPPED contract; the old "422 outside_correction_window" was a blueprint-era typo — the Flutter `_friendlyError` switch + the `oldest_allowed` body depend on the exact 400 + string)
- T4: Test rate limit: 6th correction in a month → 429
- T5: Sprint 12 review
- **EOD:** Sprint 12 done; corrections workflow battle-tested
- Ref: §7.14

---

## Week 13 — Sprint 13: Leave management

### Day 61 (Mon): Leave tables + accrual job
> ✅ **BUILT 2026-06-09 — see docs/DAY61-PLAN.md + §0.29.** 19-agent review (`wf_469fe858-4db`). **2 Vipin decisions:** (1) FY anchor = **Apr-1 default, `tenants.settings`-overridable** (shared `getLeaveFyStart`, used by accrual + Day-62); (2) seed = **full set EL 18(monthly)/CL 12/SL 12/ML 182(female,on-join)/PtL 15(male,on-join), FLAT** across industries. **Reviewers caught (live-tree-verified) show-stoppers that would have broken the migration / silently corrupted data:** `tenants.timezone` doesn't exist (gate on `branches.timezone` anchor branch) · `users.gender` doesn't exist (added — Day-62 maternity needs it) · `doc_file_id`→`anvatrix.files` FK absent (bare UUID) · RLS-loop gap (all 5 tables appended) · bare UPDATE silent-skips first-of-FY (→ INSERT ON CONFLICT DO UPDATE) · `accrual_pattern='monthly'` filter (else 12× over-credit) · `/30` pro-rata → actual days-in-month · date-fns/node-cron NOT installed (SQL date math). **Built:** `migrate-leave-tables.sql` (4 tables + `leave_accrual_runs` + `users.gender` + holidays NULL-safe partial indexes; 🔴 owner runs + `migrate:rls`); `services/dateUtils.js` + `jobs/leaveAccrualSweeper.js` (branch-TZ gate, ON-CONFLICT upsert, monthly-only, pro-rata, date-injectable `runAccrual({asOfDate})` seam, claim via `leave_accrual_runs`); `config.leaveAccrual` + server start/stop; `services/leaveDefaults.js` + `provisionTenant` seed (to_regclass-guarded) + `db/seed-leave-types-bootstrap-tenant.js` + `db/run-accrual-now.js`. T2 reframed flat; `leave_type_key` ALTER DROPPED (Day-64 scope; status CHECK already has leave/holiday/weekly_off). **Verified:** `npm test` **544 pass · 6 leave-tests SKIP** (self-skip until the migration runs on the test Neon) · 0 fail; no provisioning regression. 🔴 Owner: run the migration + `migrate:rls` + the bootstrap backfill, THEN the 6 leave tests un-skip + verify. **Deferred-owned (Sprint-13):** leave notifications (Day 62), nav/route/policy-editor/bulk-approve (Day 63), attendance-summary caption (Day 64), half-day/doc-upload UX, status vocabulary, FY-boundary reject — all in DAY61-PLAN.md.
- T1: Create `holidays`, `leave_types`, `leave_balances`, `leave_requests` tables per §7.16.2
- T2: Seed default leave types per industry template (e.g., 12 CL + 12 SL + 18 EL for Real Estate)
- T3: Implement monthly accrual cron (§7.21.6): 1st of month at 02:00 local TZ
- T4: Idempotency on accrual: `(tenant_id, fy_start_date, accrual_month) UNIQUE` in `leave_accrual_runs`
- T5: Pro-rata accrual for mid-month joiners: `monthly_quota × (days_remaining / 30)`
- **EOD:** Tables exist; first accrual job tested manually
- Ref: §7.16

### Day 62 (Tue): Leave request + approval endpoints
> ✅ **BUILT 2026-06-09 — see docs/DAY62-PLAN.md + §0.30.** 21-agent review (`wf_59eb43ff-952`). **2 Vipin decisions:** (1) ML/PtL **HIDDEN** in the Day-63 dropdown until a gender-capture field ships (backend 3-branch gender gate built as the safety-net; `users.gender` is set nowhere yet); (2) **self-cancel BUILT now** (pending→withdrawn no-change; approved→cancelled + `used -= total_days` re-credit). **Reviewers caught (live-verified) 2 BLOCKERS + ~8 high bugs:** 🔴 only EL (monthly) ever gets a balance row — CL/SL (annual) + ML/PtL (on_join) had NO credit path → every non-EL request 422'd forever → fixed by **lazy-provisioning** the balance (`accrued = default_annual_quota`, ON CONFLICT) in POST /requests · cancel-of-approved would silently lose days (→ re-credit) · total_days source = per-user `shifts.weekly_off_days` not tenant working_days (+ null-shift → empty-array COALESCE, else all days wrongly excluded) · `readLimiter`/`notifySafe` NOT exported from attendance.js (→ local copies) · null-branch INNER JOIN → 500 (→ LEFT JOIN) · FY anchor from **from_date** not today (+ same-FY 422 guard) · approve needs CAS + advisory-lock + FOR UPDATE re-validate (CAS alone lets 2 requests overdraw) · self-approval 403 · routing fallback reporting→branch-mgr→admins (never a black-hole queue) · `notifyCorrection` is correction-table-bound (→ NEW parallel `notifyLeave`/`LEAVE_EVENTS` 'leave.leave_*'). **Built:** `routes/leave.js` (POST/GET /requests, /:id/decide, /:id/cancel, GET /balance) mounted at /v1/leave; `notify.js` +LEAVE_EVENTS/leaveManagerRecipients/leaveMeta/notifyLeave (notifyCorrection untouched); `migrate-leave-halfday-check.sql` (owner-hand). **Verified:** `npm test` **560 pass · 0 fail · 0 skipped** (6 leave-accrual now un-skipped + 9 new leave-requests). 🔴 Owner: run `migrate-leave-halfday-check.sql` (belt-and-suspenders — tests pass without it). **Deferred-owned:** leave email (§7.16.4 — afterCommit hook ready, TODO) · bulk-approve = **v1.1-D2** (post-launch, scheduled) · gender field + un-hide ML/PtL · punch-vs-leave reconcile + attendance-summary leave counter (Day 64).
- T1: `POST /v1/leave/requests` (employee): leave_type_id, from_date, to_date, is_half_day, half_day_session, reason; computes total_days (excl. weekly_offs + holidays) — path NORMALIZED to plural (was `/request`; the Day-63 client matches)
- T2: Validate: leave_balances.closing >= total_days; minimum service met; gender restriction (maternity)
- T3: `GET /v1/leave/requests?status=pending&assigned_to_me=true` (manager queue)
- T4: `POST /v1/leave/requests/:id/decide` body: approve/reject + note
- T5: On approve: deduct from `leave_balances.used`; on reject: no change
- **EOD:** Leave request lifecycle works end-to-end
- Ref: §7.16.4

### Day 63 (Wed): Leave UI (apply + manager queue)
> ✅ **BUILT 2026-06-09 — see docs/DAY63-PLAN.md + §0.31.** 21-agent review (`wf_6febde65-35a`) + 2 Vipin decisions (live count = range-span **"up to N days"**; **build the detail page + GET /:id**). The full Flutter leave UI on the Day-62 backend, corrections-mirrored. 🔴 reviewers caught (live-verified): the date picker was PAST-only (corrections) → leave UN-bookable → **`firstDate today, +365`**; the nav-tile-deferred feature was UNREACHABLE on desktop → MANDATORY **entry cards** (history-view + branch-today); `anvatrix://leave/<id>` dead-ended at the Leads inbox → **deep_link leave case** added; the `LoadingController` mandate was fabricated (dialogs use local `_submitting`); `opening` was a phantom-column claim → **3-value card**; the queue role-guard needed the decide SUPERSET (incl manager/team_leader); GET /requests returned a raw UUID → safe **leave_types JOIN**; self-cancel UI was omitted → added (Withdraw/Cancel + confirm + balance re-fetch). **Built — backend (2 safe read-only adds, money-path FROZEN):** GET /requests + GET /:id leave_types JOIN; NEW `GET /v1/leave/requests/:id` (role-scoped, 404-on-stranger); GET /balance +lt.id. **Flutter:** `LeaveApi` + `LeaveRequest`/`LeaveBalance` models (double-parse → 0.5 safe), `LeaveRequestDialog`, `LeaveBalancePage`, `LeaveHistoryPage` (hub), `LeaveApprovalPage` (2-tab, own-row drop), `LeaveDetailPage` (role-aware back); router (5 routes, literals-before-:id, queue guard superset); deep_link; main Provider; 2 entry cards; notifications `_iconFor` + 'Leave updates' mute. T2 "swipe actions" + T3 "opening" were stale draft → explicit buttons + 3-value card. **Verified:** `flutter analyze` **clean** · **18 leave tests** + 245 other PASS · `npm test` leave isolated **10/10**. ⚠️ The 1 npm `cancel` fail = a known concurrent-Neon flake (10/10 isolated); the 4 `import_wizard` golden fails = a pre-existing font/render-env drift (NO import-wizard widget is modified in the tree) — NEITHER is leave-related. **Deferred-owned:** gender field + un-hide ML/PtL · server `from_date>=today` guard · FY-anchor-per-request (cancel re-credit) · server `?from_date` history window (Day-64).
- T1: LeaveRequestPage: leave_type dropdown with balance shown, date range picker, half-day toggle, reason text
- T2: Live total_days calculation as dates change; warning if balance insufficient
- T3: LeaveBalancePage: per-leave-type cards showing opening, accrued, used, closing
- T4: LeaveApprovalPage (manager): list of pending requests with swipe actions
- T5: LeaveHistoryPage: filterable by year, status, leave_type
- **EOD:** Full leave UI flow works
- Ref: §7.16

### Day 64 (Thu): Holiday calendar + attendance integration
> ✅ **BUILT 2026-06-10 — see docs/DAY64-PLAN.md + §0.32.** 21-agent review (`wf_eea8b406-3a3`) + 2 Vipin decisions: **READ-TIME** derivation (NOT the eager-write the apptask literally directs — eager would 409 `already_punched_in` on a same-day approved-leave day [verified] + needs cancel/holiday-delete compensation; read-time = NO synthetic rows, NO migration, auto-corrects); **T5 report + `absent_days` DEFERRED to Day 65**. 🔴 reviewers caught (live-verified): the branch roster mis-bucketed leave/holiday as "Currently in office" (the CASE) → `on_leave`/`on_holiday` states + counts (EXCLUDED from not_yet); `applyCorrection` would flip a leave/holiday day to 'present' → **422 guard** (request-time + apply re-check); the reminder sweeper nagged on-leave employees (read-time leaves no row → the gap stays OPEN) → leave+holiday **suppression**; the company-wide-holiday **OR-predicate** (a naive `=` hides Diwali); the holiday **nav-tile** (org-config, not entry-card-only); future approved-leave was invisible on the calendar → `leave_spans` overlay + tappable. **Backend (read-time, NO migration):** NEW `routes/holidays.js` (CRUD, company-wide OR, advisory-lock pre-check → 409, RBAC) + `GET /me` +leave_days/holiday_days +`leave_spans`/holidays + roster states/counts + reminder suppression + the correction guards. **Flutter:** model (+leaveDays/holidayDays + LeaveSpan/HolidayMark + roster counts) + `AttendanceStatusStyle` on_leave/on_holiday + summary Leave/Holiday tiles + legend + future-leave **calendar overlay** (tappable) + roster tile-arms/chips + **HolidayCalendarPage** (admin, attendance-grid style, '__company' sentinel, past+future picker) + `HolidayApi` + nav-tile + route + Provider + the mobile **punch-screen "My leave" card** (Vipin's ask). 🔴 the /me `= ANY(subquery)` bug (int = int[]) caught + fixed (cross-join ctx). **Verified:** `npm test` **560** (holidays Day64 + /me/roster **25/25 isolated**; the 2 red = leave concurrent-flake) · `flutter analyze` clean · **flutter test +250 ALL pass** (no regression; goldens green) + **4 day64 render tests**. T2/T3 are READ-TIME-derived (no `attendance_records` write); T4 ships **leave+holiday** (absent → Day 65); T5 → Day 65.
- T1: HolidayCalendarPage: branch-level holidays editable by admin; gazetted vs restricted vs optional
- T2: Integration with attendance: approved leave → `attendance_records.status = 'leave'`, sub-type from leave_type.key
- T3: Holidays auto-marked: `attendance_records.status = 'holiday'`, no fine, no LOP
- T4: Monthly attendance summary now distinguishes absent vs holiday vs leave
- T5: Reports update: "Leave balance summary" report per employee
- **EOD:** Holidays + leave + attendance fully integrated
- Ref: §7.16.5

### Day 65 (Fri): Sprint 13 tests + polish
> ✅ **BUILT 2026-06-10 — Sprint-13 CLOSE; see docs/DAY65-PLAN.md + docs/SPRINT-13-REVIEW.md + §0.33.** 21-agent review (`wf_26f2a135-4c9`) + 1 Vipin decision (build absent_days now). A real BUILD day (not tests-only): the Day-64-deferred report + absent_days. 🔴 reviewers caught (live-verified): T2/T3/T4-as-written ALREADY GREEN (don't rebuild) → net-new = **gender_mismatch** + **2nd-month accrual** + **T1 weekend** (needs a NEW `{0,6}` shift, **CL not EL** [EL monthly→0→422], holiday on a WORKING day → total_days=2); **absent_days = the 4-BUCKET PARTITION** (NOT `working−recorded−leave`, which undercounts + won't reconcile), branch-TZ today-capped; the report MUST be **`req.db`/RLS** (adminPool = cross-tenant PII leak), RBAC admin/manager (branch-mgr own-branch, 400 on null), READ-ONLY projection; **CSV client-side** FileSaver (backend `?format=csv`+url_launcher → 401 no-auth) + formula-injection guard; mandatory entry-card + literal-before-:id route; **"feature-complete" is FALSE**. **Built:** `GET /me` absent_days (4-bucket lh-CTE + branch-TZ JOIN) · NEW `GET /v1/leave/balance/summary` (req.db, RBAC, projection, pending_days) · `LeaveBalanceSummaryPage` (vertical cards, FY, CSV+formula-safe) + `LeaveApi.balanceSummary` + branch-today entry-card + route+guard · the **Absent (so far)** summary tile · 5 net-new tests in the EXISTING leave-requests/leave-accrual files. 🔴 the 2-day **"concurrent-Neon flake" ROOT-CAUSED + FIXED** (cancel/approve tests read the balance before `tenantContext` committed on the response 'finish' → poll-until-committed). **Verified:** `npm test` green (billing's lone red = a cross-file `adminPool.end()` race — 18/18 isolated, leave-unrelated) · `flutter analyze` clean · `flutter test` green. **NO migration.** Deferred-OWNED (ML/PtL gender · carry-forward · doc-upload · payroll-LOP · bulk-approve) ledgered in SPRINT-13-REVIEW.md.
- T1: E2E test: employee applies for 3-day EL spanning weekend + holiday → total_days = 2 (weekend + holiday excluded)
- T2: Test gender restriction: male user requests maternity → 422
- T3: Test min service: new joiner (< 30 days) requests leave → 422
- T4: Test accrual: fast-forward to 1st of next month → balance increases correctly
- T5: Sprint 13 review
- **EOD:** Sprint 13 CLOSED — foundation + request/approval/cancel + accrual + holidays + read-time attendance integration + admin balance report SHIPPED; ML/PtL (gender field), FY carry-forward, doc-upload, payroll-LOP, bulk-approve DEFERRED-OWNED (see docs/SPRINT-13-REVIEW.md). NOT "feature-complete".
- Ref: §7.16

---

## Week 14 — Sprint 14: Launch sprint

### Day 66 (Mon): Onboarding tour wrap + email sequences
> ✅ **BUILT 2026-06-10 — see docs/DAY66-PLAN.md + §0.34. SCOPE HARD-CUT** (20-agent review `wf_7c023caa-d2d` + 2 Vipin decisions: full nodemailer lifecycle; actionable tour step). Day 66 as written = 5 launch-week workstreams, 3 spec-WRONG (all live-verified). 🔴 **DEFERRED → Day 106** (physically impossible / launch-eve risky): **T2 Resend SDK swap** (`resend`/`svix` NOT installed; needs the Resend account + SPF/DKIM/DMARC DNS — a botched cutover drops EVERY OTP/invoice; Day 42 itself said "Resend post-launch") + **T4 email_events tracking webhook** (structurally impossible on nodemailer — SMTP Message-ID ≠ Resend email_id → 100% orphan events; the Day-106 build needs `svix` + a separate `RESEND_WEBHOOK_SECRET` + unique-svix_id idempotency + limiter-exemption + an RLS-FREE adminPool table). 🔴 **Spec-fixes:** **T1 "5 steps" → 4** (the tour is already 4-step BUILT Day 40; 6 render tests assert "Step N of 4" — a 5th = migration + breaks 6 tests for zero value); **T5 → NOT notification_preferences** (push-only `muted_push_events`, no email column → a silent no-op + a DPDP/CAN-SPAM launch violation) → `tenants.marketing_optin`/`marketing_email_unsubscribed_at`. **Built (existing nodemailer, launch-SAFE):** mail.js per-tenant logo `wrapper` (r2-`isOwnPublicUrl`-revalidated + a blocked-image-safe text brand line) + the marketing/transactional FREEZE list + 3 marketing senders · **`jobs/onboardingDripSweeper.js`** (welcome T+0 in provisionTenant after-COMMIT + stage-stamp · check-in T+1 / feature-highlight T+3 via a strict-ordinal CAS on `onboarding_drip_stage`, `tenants.created_at`-anchored, `runDrip({asOfDate})` seam, adminPool explicit tenant_id, progress-flag-conditional deep-linked copy, feature = SHIPPED features NOT WhatsApp) + server wiring · **`emailMarketingAllowed`** send-side gate — 🔴 keys on `marketing_email_unsubscribed_at` **ONLY** (marketing_optin DEFAULTs FALSE at signup → gating on it would suppress the drip for nearly every tenant; onboarding = service email) · public **`/v1/unsubscribe`** (GET = branded confirm-page that **NEVER writes** [prefetch / List-Unsubscribe-POST safety], POST = flip + Re-subscribe, stateless HMAC token) · **tour step-4 repurpose** (dead "WhatsApp coming soon" → "You're all set" + Add-logo/Mark-attendance CTAs, 4 steps kept) + 2 new render tests (360px, push-pop). 🔴 trial-ending T-2/T-1/T-0 emails UNTOUCHED (existing `sweepTrialExpiring`/`trial_reminder_stage` — NOT duplicated). **In-app settings email-toggle DEFERRED** (the email page's Re-subscribe + the GET-no-write design already cover reversibility). **🚩 OWNER-HAND:** `node db/run-sql.js migrate-onboarding-drip.sql` (adds `onboarding_drip_stage` + `marketing_email_unsubscribed_at`; the drip/unsubscribe paths 500 until run). **Verified:** `npm test` green (the onboarding-drip tests SELF-SKIP till the migration — 1 pure-`dripAction` pass + 4 skip; no regression) · `flutter analyze` clean · tour render `+9`. **T1=4 steps; T2/T4 → Day 106.**
- T1: OnboardingTourPage final polish: 5 steps with progress dots; can skip; persists progress
- T2: Email sequences live in Resend (switch from Gmail SMTP): welcome (T+0), check-in (T+1 day), feature highlight (T+3), trial-ending (T-2), trial-ending (T-1), trial-end (T+0)
- T3: Per-tenant email signature with tenant logo + Anvatrix footer
- T4: Email tracking: opens + clicks via Resend webhook → `email_events` table
- T5: Unsubscribe one-click → updates `notification_preferences`
- **EOD:** New-tenant lifecycle emails (welcome T+0 / check-in T+1 / feature-highlight T+3 on the EXISTING nodemailer) + a working one-click unsubscribe + per-tenant logo + the actionable 4-step tour SHIPPED. Resend transport-swap (T2) + open/click tracking webhook (T4) DEFERRED to Day 106 (see DAY66-PLAN.md / §0.34). NOT "live in Resend".
- Ref: §7.22.6, §7.21.6

### Day 67 (Tue): CORS hardening + per-tenant rate limiting
> ✅ **BUILT 2026-06-10 — see docs/DAY67-PLAN.md + §0.35. LAUNCH-SAFE CUT** (21-agent review `wf_b350cbaf-a80` + 1 Vipin decision; 6 reviewers UNANIMOUS). 🔴 **DEFERRED → post-launch hardening** (Day-66 Resend-defer precedent): **T2 Redis token-bucket** (`ioredis` NOT installed; at single-process V1 the in-memory `MemoryStore` is CORRECT — one Node process, no counters to diverge; swap to rate-limit-redis ONLY before a 2nd app instance) + **T4 5 endpoint-classes** (one aggregate per-tenant bucket at `rate_per_min` covers V1; a 25-router (method,path)→class table is unjustified launch-eve surface). 🔴 **DEFERRED-elsewhere:** audit_logs-on-429 → Sprint 27-28 (the table doesn't exist → would 500; Day 67 logs 429s via **pino** instead) + 10×-burst auto-page → Day 69 (PagerDuty). 🔴 **Spec-fix T5:** `X-RateLimit-Remaining` → **`RateLimit-Remaining`** (express-rate-limit v7 `legacyHeaders:false` emits the draft-6 name). **Built:** CORS **fail-CLOSED in prod** (empty `CORS_ORIGINS` → deny, was a silent wildcard-reflect-any-origin PII leak) + boot-WARN + a NEW `backend/.env.example` · `services/planRateCache.js` (the `tenant_subscriptions` JOIN — NOT the verified-stale `tenants.plan` which is 'free' for every paid tenant → would throttle them to 60/min — + a 120s TTL cache + comp/no-sub→5000 + billing/dunning `invalidate()`) · the per-tenant in-memory limiter `middleware/tenantRateLimit.js` on /v1 (soft-decodes the Bearer JWT→tid via auth's verify, **fail-OPEN**, emits `RateLimit-Remaining`+`Retry-After`, isTest-bypass) · 🔴 **the shared-office-NAT punch fix** (#1 launch-day ticket: authRequired-before-attendanceLimiter + a **per-USER key** so a 30-person branch behind ONE office IP isn't pooled into one 12/min bucket → the 13th 9am punch no longer 429s) · sensitiveLimiter isTest-bypass + ip:email keying (the Day-69-bug-bash founder-self-lockout fix) · the global IP floor 300/15min → 3000/min (anti-DDoS only; the per-tenant limiter is the fair throttle) · `backend/loadtest/rate-limit.js` (owner-hand 429 gate). **Flutter:** `api_client` 429 arm (Retry-After toast, **`/auth/refresh` 429 → NO logout**, `__429_toasted` flag) + the punch **"WAIT Ns" countdown** (real Retry-After, not the stale "PUNCH IN" dead-button). **Verified:** `npm test` **572 pass** (the lone red = `onboarding.test.js` cross-file adminPool race — **5/5 isolated**; the per-tenant limiter skips under isTest so the suite is untouched) · `flutter analyze` clean · `flutter test` **267 pass** + 5 new 429 tests. **🚩 Owner: set `CORS_ORIGINS=https://crm.anvatrix.org,https://admin.anvatrix.org` at deploy** (`.env.example` reminds; missing → prod denies all browser traffic). **NO migration** (rate_per_min already seeded). T1 domain corrected **app→crm.anvatrix.org** (5 docs).
- T1: CORS allowlist: `crm.anvatrix.org`, `admin.anvatrix.org` only — drop wildcard `*`
- T2: Implement per-tenant rate limiter — **in-memory MemoryStore (Redis token bucket DEFERRED → post-launch; correct for single-process V1)** per §7.12.2
- T3: Plan-stamped limits: Free 60/min, Starter 300/min, Growth 1000/min, Enterprise 5000/min (resolved via the `tenant_subscriptions` JOIN + a 120s cache, NOT stale `tenants.plan`)
- T4: Endpoint classes (auth/read/write/bulk/report) — **DEFERRED → post-launch; V1 ships ONE aggregate per-tenant bucket at `rate_per_min`**
- T5: 429 response with `Retry-After` header + **`RateLimit-Remaining: 0`** (draft-6 name; the `X-RateLimit-Remaining` in the old spec is the deprecated legacy header)
- **EOD:** CORS locked (fail-closed) + per-tenant in-memory limits enforced + the shared-office-NAT punch fix + the Flutter-429 handling shipped; `backend/loadtest/rate-limit.js` (owner-hand) verifies 429 fires. Redis + 5-classes + audit-log/auto-page DEFERRED (see the Day-67 marker / §0.35).
- Ref: §7.12.2

### Day 68 (Wed): DR drill #1 + DPDP MVP checklist
> ✅ **BUILT 2026-06-10 — see docs/DAY68-PLAN.md + §0.36. OPS/COMPLIANCE day, REFRAMED** (21-agent review `wf_406f67fd-fe9` + 1 Vipin decision: foundation + honest triage). 6 reviewers UNANIMOUS: the literal 'DPDP MVP all green / RTO<4h verified' EOD is **un-executable + false-green** — the backup infra (pg_dump→R2, rclone→B2, Backblaze account, prod Neon, deployed app) **DOES NOT EXIST** (verified: zero scripts). Reframed to **honest triage + author the foundation + dated owner-actions**. **Authored:** `RUNBOOK.md` (Neon-PITR restore + a FALSIFIABLE RTO-clock + the row-count/RLS-survival verification query set + a `dr-drill/`-prefix-ONLY R2 canary [🔴 R2 has NO versioning] + the manual two-bucket tenant-purge [`imports/<tid>/` private + `tenant/<tid>/` public — real code prefixes]) · `backend/scripts/backup-db.sh` (nightly pg_dump→R2) + `mirror-r2-b2.sh` (weekly rclone→B2) — AUTHORED, Vipin schedules/provisions · `docs/DPDP-MVP-AUDIT.md` (every §10.11 item GREEN[evidence]/DEFERRED[date]/OWNER[name+date], **zero unclassified** = 6/6/6; PII-access-log = PARTIAL [tables exist, ZERO writers → Sprint 27-28]; tenant-purge + tenant-MFA = DEFERRED v1.1) · grievance-officer NAMED (Vipin Panchal, Founder + 72h — placeholder killed) · `services/compliance.js` (EN+HI recording-disclosure). 🔴 the actual DR DRILL = **owner-hand** (disposable Neon branch / non-prod R2 prefix, once prod infra exists). **OWNER-actions (dated, in the audit):** cyber-insurance ₹2Cr quote (blocked on entity registration → written deviation) · `admin@anvatrix.org` mailbox create+monitor+test · legal URLs = Day-70 deploy gate · Hindi-legal EN-only deviation. PII-writer + tenant-purge-worker DEFERRED (own reviewed day). **NO migration, no feature-code.** Blueprint §7.22.12 false-✅ un-ticked.
- T1: DR drill: simulate Neon failure → restore via Neon branching → verify all data intact
- T2: R2 file restore — **B2 mirror NOT-BUILT** (scripts AUTHORED: backup-db.sh + mirror-r2-b2.sh; Vipin provisions B2 + schedules); drillable TODAY = a `dr-drill/`-prefix synthetic-canary round-trip (R2 has no versioning — never a real key)
- T3: `RUNBOOK.md` (repo root) authored — Neon-PITR restore + falsifiable RTO-clock + verification queries + manual two-bucket tenant-purge; Neon-console screenshots = owner-hand
- T4: §10.11 → **`docs/DPDP-MVP-AUDIT.md`** — every item GREEN/DEFERRED(date)/OWNER(name+date), ZERO unclassified (no false-green)
- T5: legal URLs — **Day-70 deploy gate** (the legal pages are routes in the crm.anvatrix.org build → not live until the Day-70 deploy); grievance officer NAMED + the mailbox = owner-action
- **EOD:** `docs/DPDP-MVP-AUDIT.md` + `RUNBOOK.md` committed — an honest DR foundation + every §10.11 item triaged (zero false-green); the actual drill + the dated owner-actions (cyber-insurance, mailbox) are owner-hand. (Reframed from the false 'all green / RTO<4h verified' — see §0.36.)
- Ref: §7.22.12, §10.11

### Day 69 (Thu): On-call rotation + bug bash + monitoring
> ✅ **BUILT 2026-06-10 — see docs/DAY69-PLAN.md + §0.37. Sprint-14 CLOSE, launch-eve.** 21-agent review (`wf_2ef517f5-4e4`) + 1 Vipin decision (Sentry CODE + web-bug-fix + code-audit pre-pass). Launch-safe pattern (CODE committable; external-SaaS accounts owner-hand; honest EOD — prod deploy is Day 70, so the monitors have no live target yet). **Built (CODE):** `@sentry/node` 8.55.2 — `src/sentry.js` (DSN-GATED init [unset/isTest = no-op → dev/test/CI never phone home] + `beforeSend` PII-scrub [Authorization/Cookie/refresh-token/password/otp denylist; the body arrives as a JSON STRING → parse-redact-restringify; tenant_id/user_id as TAGS not the JWT] + `setupExpressErrorHandler` + 🔴 `uncaughtException`/`unhandledRejection` handlers [were ABSENT — an uncaught async throw silently killed the process]) · `sentry_flutter` 8.14.2 (pinned to NOT downgrade the geolocator/maps native tree) — gated SentryFlutter.init + FlutterError/PlatformDispatcher hooks (disabled when DSN empty) · 🔴 the known **web `/auth/refresh` ERR_CONNECTION_RESET** fix (`keepAliveTimeout=65000`/`headersTimeout=66000` — a keep-alive TCP race, NOT the refresh code [audit confirmed api_client's single-flight refresh is correct]). **Code-audit pre-pass: GO — ZERO P0s** (the new-tenant happy path signup→provision→lead→task→punch→leave→invoice→legal is defensively coded throughout; the 4 import_wizard goldens RESOLVED [--update-goldens run]; the web reset is transport-level). **Verified:** `npm test` **572** · `flutter test` **270** · analyze clean (Sentry no-op without DSN → zero regression). 🚩 **OWNER-actions:** Sentry project+DSN (set at deploy) · UptimeRobot → `/health` LIVENESS `/` (not `/db`) · PagerDuty (solo single-responder) + burst-auto-page = alert-rule on the `logger.error` line · SMS = paid (free = email/push) · the 2h GUI bug-bash. 🔴 **CRITICAL pre-launch (audit):** run `npm run seed:razorpay` + `seed:templates` on the PROD DB before the first signup (else provision → 503 plan/template_not_found). T1-T5 reframed.
- T1: Set up Sentry: backend errors auto-reported; configure source maps for Flutter web
- T2: Configure UptimeRobot: `/health` ping every 5 min; alert to Vipin's phone via SMS
- T3: PagerDuty free tier setup; primary on-call = Vipin, backup = TBD; rotation weekly
- T4: 2-hour bug bash: walk through every page + flow as a fresh tenant; log top 10 bugs
- T5: no P0s to fix (the audit was clear); the web `/auth/refresh` keep-alive race FIXED in CODE
- **EOD:** Sentry SDKs wired + gated + zero-regression (npm 572 / flutter 270 green) + the web-reset fix + a clean code-audit (GO); the LIVE monitors (Sentry/UptimeRobot/PagerDuty) go live with the Day-70 deploy as dated owner-actions. 🔴 run `seed:razorpay` + `seed:templates` on PROD before the first signup. (Reframed from 'Monitoring live' — see §0.37.)
- Ref: §7.22.9, §12

### Day 70 (Fri): 🎉 LAUNCH — First paying customer
> ✅ **GO-LIVE FOUNDATION BUILT 2026-06-10 — see docs/DAY70-PLAN.md + LAUNCH-RUNBOOK.md + §0.38. OPS day, no feature-code.** 21-agent review (`wf_7edb729b-dcd`) + 2 decisions (Render; GST-registered). 6 reviewers: the literal 'first paying customer / all stable' EOD is a **false-green** until the prod substrate exists (the repo had ZERO deploy infra). **Authored:** `LAUNCH-RUNBOOK.md` (repo root — the ordered, falsifiable go-live: prod-env checklist → Render deploy → the migration/seed GATES in LOAD-BEARING order [🔴 `migrate-gst-invoice-tables.sql` BEFORE `migrate:rls` — RLS enables on the GST/leave tables in an unguarded loop; the plan's gate list had MISSED it] each with a verifier query → Razorpay LIVE [webhook at crmapi.anvatrix.org, events matched to the handler] → Flutter-web prod build [🔴 ship a prod `.env` `API_BASE_URL=https://crmapi.anvatrix.org` — the default is localhost] + static deploy + a login smoke-test → DNS → monitors-live + synthetic-alert proofs → first PAID-plan charge → 🎉 → rollback) · `render.yaml` (Singapore, `/health` check, 24 `sync:false` env vars) + `backend/Dockerfile` + `.dockerignore` · `seed-gst-settings.js` confirmed env-driven (`GST_SELLER_*`, never hardcoded) + `npm run seed:gst`. 🔴 **first-charge honesty:** the pilot must pick a PAID plan (the seed has no trial) — a 7-day-trial signup = NO charge/invoice/confetti today. **🚩 ALL owner-hand:** the deploy, prod Neon, the env, the migrations+seeds (verifier green), the Razorpay live webhook, the Flutter build+deploy, DNS, the monitors, the marketing site, the pilot signup. **No feature-code; npm 572/flutter 270 unaffected.**
- **⚙️ PRE-LAUNCH (wire these FIRST — see `LAUNCH-CHECKLIST.md`):** Razorpay webhook + LIVE keys + `RAZORPAY_WEBHOOK_SECRET`, prod SMTP + SPF/DKIM, R2 creds, DNS (`api`/`txn`.anvatrix.org). All this CODE is done since Sprint 7 — this is config/accounts only, deliberately deferred from Days 31-35.
- T1: Marketing landing page (anvatrix.org) goes live (built in parallel during Phase 1)
- T2: Soft launch: tweet + LinkedIn post + WhatsApp message to network
- T3: First paying signup walkthrough (with founder/CEO of pilot customer on call) — Real Estate or Edu-tech most likely
- T4: First Razorpay charge succeeds → GST invoice emailed → confetti 🎉
- T5: Phase 1 retrospective; document learnings for Phase 2
- **EOD (honest):** the GO-LIVE FOUNDATION is committed (`LAUNCH-RUNBOOK.md` + `render.yaml` + `Dockerfile` + the GST seed) + npm 572/flutter 270 green. The actual deploy + prod-seed + monitors + the first PAID-plan customer are owner-hand (RUN THE RUNBOOK). **'PHASE 1 COMPLETE' = TRUE once the runbook's gates pass + a pilot completes a PAID signup on a call** — not auto-guaranteed by EOD. (Reframed from the optimistic 'first paying customer onboarded' — see §0.38.)
- Ref: §13 Phase 1 launch criteria

---

## ⭐ Post-launch v1.1 — Corrections + HR-config (right after the Day-70 launch; pushes Phase 2 ~4 days)
> Vipin's 16-yr-experience priority (locked 2026-06-09), scheduled AFTER launch — it's config/tooling/reporting, NOT launch-blocking (the correction cap is already backend-configurable, corrections default-on). Full epic detail + source: `docs/HR-CONFIG-BACKLOG.md`. Each day gets a `/day-plan-review` first.
- **v1.1-D1 — HR Policy settings screen:** corrections on/off toggle + monthly-cap UI (`correction_max_per_month` / `correction_window_days` already configurable) + overtime on/off + OT-threshold (after how many minutes OT counts).
- **v1.1-D2 — Corrections queue v2:** bulk approve/reject (branch-tier, 207 partial-result) + select-all / single-select checkboxes + pagination.
- **v1.1-D3 — Reporting + nav:** correction report (who filed how many + outcomes) + Excel/CSV export + a role-gated dedicated "Corrections" nav tile.
- **v1.1-D4 — Polish + tests:** reason = category dropdown · auto-approve small diffs · pattern-flag (>2/week) · render + backend tests.
- **v1.1-D5 — Forgot-to-punch-out auto-close (midnight sweeper)** 🔴 _Vipin-reported 2026-06-10, re-raised 2026-06-11:_ today a punched-in employee who never punches out leaves a STALE OPEN row that keeps "running" (a 29 h+ live timer) and dead-ends on `Oops — previous shift wasn't closed, contact your admin`. **Desired:** an in-process **per-branch-TZ midnight sweeper** that, at branch-local 00:00, finds `attendance_records` with `punch_in_at` set, `punch_out_at IS NULL`, and the punch-in DATE before the branch's "today" → **auto-closes** them: `status='absent'`, `worked_minutes=0`, **`punch_out_at` stays NULL** (never fabricate an out-time), plus an `auto_closed_forgot_punchout` flag for audit. Then the employee is FREE next day → the punch screen shows a fresh **PUNCH IN** (no stale open shift, no admin dead-end). If they really worked, they file the existing **CORRECTION** to claim the hours. **Decision (Vipin 2026-06-11): auto-ABSENT by default** (a forgotten punch-out is the employee's lapse; correction is the fix-path) — NOT an admin-mandatory block. Touches: the new sweeper (mirror `attendanceReminderSweeper`'s branch-TZ gate + `leave_accrual_runs`-style claim), the `/me` + `/today` + branch-roster reads (a prior-day open row must NOT count as "actively working"), and the punch screen's fresh-day state. Needs `/day-plan-review` + §7.14 attendance-logic regression tests (a forgotten-out row must classify absent, re-open via correction, and never fabricate worked-minutes).
- **v1.1-D6 — Leave fast-follows (completes the shipped EL/CL/SL module):** gender field on the employee profile (`PATCH /auth/me` zod enum + a `settings_page.dart` field) → **un-hide ML/PtL** (the backend 3-branch gate already exists; the UI hides it because `users.gender` is written nowhere); **FY carry-forward** branch in `leaveAccrualSweeper.js` (read `carry_forward_max` into the new-FY `opening` — today every Apr-1 opening balance is 0); **document-upload** on long leaves (`requires_doc_above_days` seeded, no UX yet); **manager-facing absenteeism report** (branch absence roster — reuse the read-time `absent_days` SQL scoped to a branch). Source: `docs/SPRINT-13-REVIEW.md` §"Deferred-OWNED". _Carried-forward 2026-06-19._
- **v1.1-D7 — Approvals + consent/MFA/erasure tooling (carried-forward):** leave-queue **bulk-approve** (the GET /requests body already carries id/status/total_days); corrections **fine-waiver** direct path (`POST /records/:id/waive-fine` + reason/audit columns — corrections ≠ waiver today); **"make corrections sellable"** (surface `late_fine_amount` + decider name/date on the cards + a confirm dialog on the irreversible company-tier Apply — **zero migration**, columns exist); **tenant-admin opt-in MFA** (TOTP — trigger = first enterprise / security-sensitive customer; platform MFA is already live); **tenant-deletion → R2 prefix-purge worker** (interim = the manual two-bucket procedure in `docs/RUNBOOK.md`). Sources: `docs/SPRINT-12-REVIEW.md`, `docs/SPRINT-13-REVIEW.md`, `docs/DPDP-MVP-AUDIT.md`. _Carried-forward 2026-06-19._
- **→ Payroll sprint (§7.17):** OT PAYOUT calc (fixed / salary-multiplier / hourly-rate from monthly salary) + comp-off — needs the per-employee salary + the payroll engine, so it lands there, not in v1.1.

---

# PHASE 2 — Communications + Telephony (Days 71-110)

## Week 15-16 — Sprint 15-16: WhatsApp integration

> **🔁 ADD-ON (2026-06-17 + Day 80 follow-up) — Meta Cloud API DIRECT + the "Connect WhatsApp" page (`/feature-dev`, Vipin request):** Vipin set up his own Meta App + WhatsApp number and went **Meta Cloud API DIRECT** (own App, Tech-Provider path, **no BSP monthly fee**) instead of 360Dialog. Added as a THIRD provider `wa_active_bsp='cloud_api'` ALONGSIDE 360Dialog/AiSensy (legacy/fallback code untouched). Built **Settings → "Connect WhatsApp"** for Phone number ID + WABA ID + permanent System User token + webhook verify token + Meta App Secret (secrets AES-256-GCM-encrypted), the Cloud API send path (`graph.facebook.com`), Cloud API receive at `GET/POST /v1/webhooks/whatsapp/cloud/:tenantId`, and Cloud template submission through Meta Graph `/message_templates`. Migration `migrate-wa-cloud-api-creds.sql`. **E2E proven:** connected + `hello_world` sent with a real `wamid`. **Pending:** self-serve embedded signup = V2 (needs Meta App Review + Tech Provider verification). Full detail → SESSION-HANDOFF **§0.47–§0.48**.
> **Provider decision guard:** all NEW WhatsApp work must use **Meta Cloud API direct**. 360Dialog references are legacy/fallback only. See `docs/WHATSAPP-PROVIDER-DECISION.md`.

### Day 71 (Mon): 360Dialog account + webhook
- T1: Sign up 360Dialog (request waba.io live access); complete Meta Business verification
- T2: Set up webhook URL: `https://crmapi.anvatrix.org/v1/webhooks/whatsapp/360dialog/{tenant_id}`
- T3: Webhook signature verification (D360-Signature HMAC against tenant's webhook secret)
- T4: Store per-tenant 360Dialog API key in `tenant_dlt_config` (encrypted at rest)
- T5: First test inbound message arrives → logged to `customer_communications`
- **EOD:** Inbound WhatsApp message routed correctly
- Ref: §7.6

### Day 72 (Tue): AiSensy failover client
- T1: AiSensy account setup as backup BSP
- T2: Implement BSP abstraction: `bspClient.send(tenant_id, ...)` → routes to active BSP
- T3: Failover trigger: 360Dialog returns 5xx OR >5s for 3 consecutive sends → flip to AiSensy for 15 min
- T4: After 15 min: probe 360Dialog with synthetic Service-tier send; if OK, flip back
- T5: Log every failover to `bsp_failover_log` table for ops visibility
- **EOD:** Failover simulation: kill 360Dialog mock → AiSensy takes over → restore → flips back
- Ref: §7.6

### Day 73 (Wed): Template management + Meta submission
- T1: TemplateManagementPage (Flutter): list tenant's templates with status (pending/approved/rejected/paused)
- T2: SubmitTemplatePage: form with name, language, category (Marketing/Utility/Auth/Service), body with variables
- T3: Backend submit to 360Dialog API; store in `whatsapp_templates` table
- T4: Poll status webhook handler: update template status on Meta review (~24-48h)
- T5: Quality rating tracker: HIGH → MEDIUM → LOW → PAUSED via webhook
- **EOD:** First template submitted via UI → Meta review → approval received
- Ref: §7.6

### Day 74 (Thu): Pre-send compliance gate
- T1: Implement `canSendWhatsApp(tenant, customer, channel)` function checking 4 things:
- T2: 1. Customer opted out for `whatsapp_promo` or `whatsapp_txn` channel → REJECT
- T3: 2. Frequency cap: > X messages in 24h → REJECT (X = tenant config, default 3)
- T4: 3. Quiet hours: `21:00-09:00` per customer's timezone for marketing → REJECT
- T5: 4. Consent expired: `consent_status.granted_at < now() - tenant.consent_ttl_days` → REJECT
- **EOD:** Pre-send gate logged + bypassed correctly; all 4 reject reasons tested
- Ref: §7.6

### Day 75 (Fri): Inbound → auto-create lead + Sprint 15 review
- T1: Inbound message from unknown number → create new lead with source='whatsapp_inbound', consent='implied_24h_window'
- T2: Inbound from known number → append to `customer_communications` with conversation thread
- T3: 24h customer service window timer: starts on each inbound; UI shows countdown ("Free reply window: 23h 45m")
- T4: Quick reply from customer detail page → uses template if window expired, free-form if window open
- T5: Sprint 15 review
- **EOD:** Sprint 15 done; inbound WhatsApp + send works
- Ref: §7.6

### Day 76 (Mon): Conversation logging + UI improvements
- T1: `customer_communications` partitioned by month (created_at) — verify default partition catches all inserts
- T2: ConversationPage: thread view with timestamps, delivery status (sent/delivered/read), reply box
- T3: Status webhook: delivery + read receipts update message rows
- T4: Mark conversation as resolved button → moves to "resolved" tab in inbox
- T5: Bulk send: select N customers → send template → enqueued one-by-one with rate limiting
- **EOD:** Conversation UI (thread + delivery/read status + template-send) functional. T1 = a partition-verify test (no build); **T4 (mark-resolved) → Day 77, T5 (bulk-send) → Day 78+** (no queue infra; in-request loop dies on Neon idle-txn) — see docs/DAY76-PLAN.md.
  - ✅ **DONE (2026-06-16):** Core T2 + T3 + template-send shipped + verified. 21-agent day-plan-review (`wf_c6afa0c4-86f`) + 15-agent post-build bug-hunt (`wf_7389e424-5a2`: 9 real findings, all fixed). **Backend (NO migration):** `parseStatuses` + monotonic/direction-guarded delivery/read receipts (95d status bound), scope-gated thread `GET` (IDOR closed, PII-projected, keyset pagination), template-send (approved-only + `{{n}}` param guard), idempotency on the send route. **App:** dedicated `ConversationPage` (thread + status ticks + 2-mode composer + states) + shared `whatsapp_window_chip.dart`. **Verified:** backend whatsappPolicy/whatsappWebhook **44/44** · `flutter analyze` clean · `flutter test` **292**. ⚠️ **Open (Vipin decision):** `SENDER_ROLES` excludes `user`/`branch_manager` — only super_admin/admin can SEND today (DAY76-PLAN §11). Idempotency doesn't cover a mid-BSP client abort (tracked).
- Ref: §7.6

### Day 77 (Tue): Messaging rate card + cost tracking
- T1: Create `messaging_rate_card` table with effective_from / effective_to
- T2: Seed Apr-2025 Meta India rates: Marketing ₹0.7846, Utility ₹0.115, Auth ₹0.1955, Service FREE
- T3: Each send writes to `communication_costs` table for billing reconciliation
- T4: Monthly cost report per tenant: count by category + total ₹ + plan-included vs overage
- T5: Auto-invoice overage at month-end (link to Sprint 7 billing logic)
- **EOD:** Cost per message tracked; report shows margin
- Ref: §7.6, §9.3

### Day 78 (Wed): Consent capture + UI polish
- T1: ConsentManagerPage: per-customer view of all 7 consent channels with timestamps + opt-out one-click
- T2: Bulk consent import (for migrated customers): CSV with proof URL → batch update
- T3: Opt-out from inbound WhatsApp message (`STOP` keyword) → auto-update consent_status
- T4: Opt-out audit: all changes logged with IP + user_agent + source
- T5: Consent expiry reminder: 30 days before expiry, send re-confirmation message
- **EOD:** Full consent lifecycle covered
- Ref: §10.3, §7.6

### Day 79 (Thu): Performance + edge cases
- T1: Load test: 1000 inbound webhooks/min — verify all logged without drops
- T2: Edge case: customer changes number → reconcile by name + email fallback
- T3: Edge case: template variable mismatch → graceful error to user
- T4: Test failover under load: 360Dialog returns 503 → AiSensy picks up seamlessly
- T5: Bug fixes
- **EOD:** WhatsApp infra production-ready
- Ref: §7.6

### Day 80 (Fri): Sprint 16 review + Phase 2 mid-point checkin
- T1: E2E test: lead via WhatsApp → conversation → quote sent via template → customer replies → deal closed
- T2: Documentation: WhatsApp integration runbook in RUNBOOK.md
- T3: Train pilot customers (if any) on template submission flow
- T4: Buffer for any unfinished work from Sprints 15-16
- T5: Phase 2 mid-point: assess pace, adjust Sprint 17-20 estimates if needed
- **EOD:** WhatsApp module = LIVE for paying customers
- Ref: §7.6

---

## Week 17-20 — Sprint 17-20: Phone-sync call tracking (4 sprints)

### Day 81 (Mon): Android CallLog reader (Sprint 17 start)
- T1: Create Kotlin module in the Flutter Android project: `CallLogReader.kt`
- T2: Permission flow: READ_CALL_LOG → READ_PHONE_STATE → READ_MEDIA_AUDIO (API 33+) → MANAGE_EXTERNAL_STORAGE (with Play Console allowlist note)
- T3: ContentResolver query on `CallLog.Calls.CONTENT_URI` returns last 6 months
- T4: Normalize fields: number, type (incoming/outgoing/missed), duration, date
- T5: Bridge to Flutter via MethodChannel: `flutter_call_log_bridge`
- **EOD:** Flutter app reads 6 months of call log on real device
- Ref: §7.7

### Day 82 (Tue): CallLog dedup + backend sync
- T1: Generate `device_call_id` deterministic hash (number + date_ms + type)
- T2: `POST /v1/calls/sync` body: array of call entries; backend dedupes via `(tenant_id, agent_user_id, device_install_id, device_call_id) UNIQUE`
- T3: Match incoming/outgoing number to existing customer via `normalizePhone()` + lookup
- T4: If matched, link `call_logs.customer_id`; if no match, create lead with `source='call_log_unknown'`
- T5: Backfill initial 6 months on first sync; thereafter incremental
- **EOD:** Calls from device synced to backend, deduped, linked to customers
- Ref: §7.7

### Day 83 (Wed): Permission flow UX + onboarding
- T1: PermissionsOnboardingPage: explains why we need each permission with screenshots
- T2: Per-OEM guide: Xiaomi/MIUI shows "Enable AutoStart" with deep link to MIUI settings
- T3: Battery whitelist: deep link to `Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS`
- T4: Permission denied state: friendly explainer + retry button
- T5: Test on Xiaomi, Samsung, OnePlus, Realme, Vivo, OPPO — 6 device matrix
- **EOD:** Permission flow tested on 6 OEMs
- Ref: §7.7

### Day 84 (Thu): Sync state machine + WorkManager
- T1: WorkManager periodic worker every 15 min: incremental call log fetch + upload
- T2: Foreground service for initial backfill (6 months) to avoid OS killing it
- T3: Retry logic: exponential backoff on network failure (5s → 30s → 5min → 30min)
- T4: Battery-aware: skip sync if battery < 15% (configurable)
- T5: Sync status indicator on app: "Last synced 5 min ago"
- **EOD:** Background sync runs reliably for 24+ hours on test device
- Ref: §7.7

### Day 85 (Fri): Sprint 17 wrap + perf
- T1: Test on Pixel + Nothing phones — confirm log-only mode (no recordings on these)
- T2: Verify call_logs.recording_id stays NULL for these devices
- T3: Test on Xiaomi MIUI — confirm CallLog + recording file scan both work
- T4: Storage projection: per-agent 50 calls/day × 1 KB metadata = 50 KB/day = 18 MB/year
- T5: Sprint 17 review
- **EOD:** Sprint 17 done; CallLog sync working on 6+ OEMs
- Ref: §7.7

### Day 86 (Mon): OEM recording folder discovery (Sprint 18)
- T1: Codify OEM path matrix in `oem_recording_paths.kt` constants:
- T2: Xiaomi MIUI: `/storage/emulated/0/MIUI/sound_recorder/call_rec`, HyperOS: `/Recordings/Call/`
- T3: Samsung: `/storage/emulated/0/Recordings/Call/` (OneUI 5+) and `/storage/emulated/0/Call/` (older)
- T4: OnePlus: `/Recordings/Call/` (OxygenOS 13+), `/PhoneRecord/` (older)
- T5: OPPO ColorOS 12+: `/Recordings/Call/`, `/CallRecord/`; Vivo/iQOO: `/Music/Recordings/Call/`; Realme: `/Recordings/`; Honor: `/MagicOS/Sound_Recorder/CallRecord/` or `/Recordings/Call/`
- **EOD:** Path constants ready; OS-version filter logic stubbed
- Ref: §7.7

### Day 87 (Tue): Filesystem scanner + path matching
- T1: `FilesystemScanner.kt`: walk OEM-specific paths; filter by audio extensions (.amr, .m4a, .wav, .mp3)
- T2: Filename pattern matching: extract timestamp + counterpart number from typical formats
- T3: Match recording to CallLog entry: closest timestamp (± 30 sec) + matching number
- T4: Per-file metadata: duration (via `audio_metadata_reader`), size, mime_type
- T5: Unit tests per OEM: 5 sample filenames each → correct parse
- **EOD:** Recording-to-call matching works for 8 OEMs
- Ref: §7.7

### Day 88 (Wed): Recording upload to R2
- T1: For each matched recording, request presigned PUT URL: `POST /v1/calls/:callId/recording/upload-url`
- T2: Backend creates `call_recordings` row with status='pending' + storage_key `tenants/{tid}/recordings/{call_id}.{ext}`
- T3: Client uploads file directly to R2 with presigned URL
- T4: On upload success, client POSTs `/confirm` → backend HEADs R2 object → marks status='active'
- T5: Recording linked back to `call_logs.recording_id`
- **EOD:** Recordings uploaded to R2; metadata in Postgres
- Ref: §7.7, §7.19.5

### Day 89 (Thu): Pre-call disclosure enforcement
- T1: Tenant flag: `recording_disclosure_required` (true for Loan DSA, Collection NBFC, Insurance)
- T2: Client-side check: if disclosure_required AND recording_duration < 3s → REJECT upload (no time for disclosure)
- T3: Server-side enforcement: reject `/recording/upload-url` if disclosure metadata missing
- T4: UI: warning banner if tenant has disclosure_required but no preamble configured
- T5: Phase 2 day 102 will add server-side TTS preamble; placeholder for now
- **EOD:** Disclosure gate enforced
- Ref: §7.7, §10.4

### Day 90 (Fri): Sprint 18 review + storage cost validation
- T1: Storage projection: 100 agents × 10 recordings/day × 480 KB (AAC 64kbps) × 180 days = 86 GB → R2 cost = ~$1.30/mo
- T2: Realistic coverage check: 60% of agents on OEMs with recording support (Xiaomi, Samsung, etc.); 40% on Pixel/Nothing (no recording)
- T3: Sample upload on 3 real devices → check R2 bucket
- T4: Bug fixes from device matrix testing
- T5: Sprint 18 review
- **EOD:** Sprint 18 done; recording scan + upload working
- Ref: §7.7, §7.19

### Day 91 (Mon): Background WorkManager refinement (Sprint 19)
- T1: WorkManager `PhoneSyncWorker` runs every 15 min via `PeriodicWorkRequest`
- T2: Constraints: requires network, not low battery; flex period 5 min
- T3: Foreground service `BackfillService.kt` for initial 6-month backfill (notification: "Syncing your calls...")
- T4: Stop foreground service after backfill completes; transition to periodic worker
- T5: Worker logs to `phone_sync_runs` table for ops visibility
- **EOD:** Reliable background sync verified for 48h
- Ref: §7.7

### Day 92 (Tue): Battery whitelist + autostart (per-OEM)
- T1: Detect OEM via `Build.MANUFACTURER` → display per-OEM autostart instructions
- T2: Xiaomi: deep link to "Autostart Manager" + step-by-step (cannot fully automate)
- T3: Oppo: ColorOS settings deep link + battery optimization exemption
- T4: Vivo: Funtouch OS autostart + background activity
- T5: Tutorial videos (host on R2) for top 3 OEMs (Xiaomi, Samsung, Vivo cover 70% of Indian Android)
- **EOD:** Per-OEM autostart guides accessible from app
- Ref: §7.7

### Day 93 (Wed): Sync reliability monitoring
- T1: Heartbeat: app pings backend every sync run; if no heartbeat for 24h, flag agent in dashboard
- T2: Agent self-diagnostic page: shows last sync, errors, count of synced calls
- T3: Admin view: "Agents not syncing" — surfaces those needing OEM-specific re-onboarding
- T4: Auto-retry on app open: if last sync >2h ago, trigger immediate sync
- T5: Test: kill background services on Xiaomi → app open triggers re-sync
- **EOD:** Sync reliability monitoring + auto-recovery in place
- **🔁 Carried-forward (2026-06-19, from `docs/DAY80-90-REVIEW.md` + `DAY91-PLAN.md`):** (a) **First-class `rejected` / `blocked` / `voicemail` call types** — V1 buckets them all to "missed", under-counting; needs a `call_type` CHECK migration (owner-hand) + lead/touch-gate + UI. (b) **True native background sync (WorkManager)** — deliberately NOT built (safe-token model + 15-min access TTL make a bare-token worker dead weight); Day 91 shipped **foreground resume-sync** instead. Revisit only if customers need sync while the app is never opened — needs a backend long-lived device-token (or cross-isolate refresh lock + rotation grace).
- Ref: §7.7

### Day 94 (Thu): Call recording UI on customer detail page
- T1: ConversationPage adds Calls section: list of calls with this customer + duration + recording play button
- T2: Audio player widget (`just_audio` package); plays presigned R2 URL
- T3: Download recording button (presigned GET URL, 15 min TTL)
- T4: Mark important call: flag for manager review; appears in manager's "Coaching review" queue
- T5: Quick agent notes attached to call record
- **EOD:** Recording playback works on customer detail page
- Ref: §7.7

### Day 95 (Fri): Sprint 19 review + reliability dashboards
- T1: Sync success rate per OEM dashboard (PostHog event tracking)
- T2: Recording match rate per OEM dashboard
- T3: Storage usage per tenant dashboard
- T4: Bug fixes
- T5: Sprint 19 review
- **EOD:** Sprint 19 done; sync + monitoring in place
- Ref: §7.7

### Day 96-100 (Mon-Fri): Sprint 20 — Polish + advanced features
- D96: Resumable multipart upload for large recordings (>10MB)
- D97: Daily cron: delete expired recordings per tenant retention policy (default 180 days)
- D98: Call timeline aggregation: customer detail page shows day-by-day call summary
- D99: Manager coaching workflow: flagged calls → manager reviews → adds note → agent sees feedback
- D100: Sprint 20 review + Phase 2 mid-checkpoint
- **EOD Day 100:** Phone-sync call tracking module fully production-ready
- **⏩ Pulled-forward (2026-06-20, ahead of D172 + D178):** **Call report → full analytics page SHIPPED.** Manager/owner Call report (`/app/calls/report`) rebuilt from a flat log into a tabbed CEO report: KPI cards (total · incoming · outgoing · missed · connected-rate · total talk-time · avg call · recording-coverage), call-mix donut + per-day trend chart, **branch-wise** + **agent-wise** (expandable) breakdowns, **most-active-numbers**, IST date-range filter (default last 30d), and **CSV export**. New backend `GET /v1/calls/report/summary` (pre-rolled aggregates; same RBAC/scope as `/report`; **no DB migration**) + `from`/`to`/`branch_id` added to `/report`. Files: `backend/src/routes/calls.js`, `app/lib/pages/app/call_report_page.dart`, `app/lib/models/call_report_summary.dart`, `app/lib/services/call_log_api.dart`. Verified: backend `node --check` + Flutter `analyze` clean; 2× code-review pass. Remaining for D172: meetings booked / deals closed / revenue (need tasks + deals data).
- **⏩ Pulled-forward (2026-06-20, ahead of D109):** **Recording-disclosure CAPTURE step SHIPPED (attestation-only).** The Day-89 gate was blocking every regulated-tenant recording because no step produced the `disclosure_preamble_version` + `disclosure_accepted_at` proof the backend requires (the in-app "Call recording upload is paused" banner). Built that capture as a **per-call agent attestation** — the OEM makes the audio, so the app cannot inject a preamble. On Call-logs, a recording needing proof now shows **"Attestation needed"** + an **"Attest & enable upload"** action (plus a bulk **"Attest all visible (N)"** on the disclosure banner); a sheet shows the preamble + hi/en choice (default Hindi) + a required confirm; the proof is stored locally keyed by `device_call_id` and attached to the recording's `/sync` payload + upload presign so the gate passes and the recording uploads on the next sync. `preamble_version` = sha256 hash of the active preamble text. **Decisions (Vipin, 2026-06-20):** attestation-only (covers incoming + native-dialer + app-dial uniformly), agent-reads-and-attests. **Then added an admin ONE-TIME "auto-attest" switch** (Settings → Recording disclosure → tenant setting `recording_disclosure_auto_attest`): when ON, every agent's app stamps the standing proof on every recording automatically — **zero per-call action**, recordings just upload; when OFF, the per-call attest flow (with the bulk "Attest all visible") applies. Tenant-level so one admin toggle propagates to all employees' apps (foreground page + background scheduler both honour it). Files: `app/lib/models/device_call_log.dart`, `app/lib/models/tenant_settings.dart`, `app/lib/services/call_sync_api.dart`, `app/lib/services/call_sync_scheduler.dart`, `app/lib/services/settings_api.dart`, `app/lib/pages/app/call_logs_page.dart`, `app/lib/pages/app/settings_page.dart`; backend `src/routes/settings.js` + `src/services/compliance.js` (new tenant setting — **NO DB migration**, rides `tenants.settings` JSONB; the call schemas + upload gate were already ready). Tests: `test/device_call_log_test.dart`, new `test/call_disclosure_attestation_test.dart`, `test/call_logs_page_render_test.dart`, `test/call_sync_scheduler_test.dart`, `test/settings_render_test.dart`. Verified: `flutter analyze` clean · `flutter test` **407** pass · backend settings+compliance **33** pass · code-review pass (2 concurrency/lifecycle bugs found + fixed). Remaining for D109: OPTIONAL server-side TTS-prepend enhancement (audio-embedded disclosure) — NOT required for the gate to pass now.
- **⏩ Pulled-forward (2026-06-20):** **Recording→call MATCHER hardened (root-caused a real "recordings not coming" report).** A regulated tenant's recording (`+919358402382-2606201803.mp3`) never matched its call: the filename's date used a **2-digit year** (`2606201803` = 2026-06-20 18:03), but `FilesystemScanner.parseTimestamp` only understood 4-digit years → the file was silently skipped (never matched → nothing to upload). Two fixes: (1) parse a 2-digit-year `YYMMDDHHMM(SS)` form (YY clamped to 20–39 so an Indian mobile, which starts 6–9, can never be misread as a date); (2) **stop depending on the filename at all** — every audio file is now a candidate using its **file last-modified time (≈ call end)** as a universal fallback timestamp, matched against the call END (duration passed through). Number-in-filename → precise number+time match; no number → **time-only, but ONLY when unambiguous** (one recording in the window) so the wrong audio is never attached. Verified the full pipeline + ambiguity/stray-file cases via simulation. Files: `app/android/.../FilesystemScanner.kt`, `app/android/.../CallLogReader.kt` (native Kotlin — no Dart/Flutter test harness; verified by `flutter build apk --debug` ✓ + logic sims). **Honest ceiling:** device-recording can never be 100% (Android 10+ blocks app-level call recording; OEM recorders vary) — true 100% = cloud telephony (deferred, Vipin's call 2026-06-20).
- **⏩ Pulled-forward (2026-06-20, ahead of D172):** **Call report "All calls" tab — searchable filters + Lead flag + in-card recording player.** Added three **searchable** dropdowns (the shared `AppSearchableSelect`): **Branch**, **Agent/User**, and the **direction** ("All calls") filter — combinable. Each call card now shows a **Lead / Not-a-lead** flag (green when the number is linked to a customer, via `customer_id`) and, when an ACTIVE recording exists, an **inline ▶️ play control** (play/pause + seek slider) that streams via the proven `CallAudioPlayer` + `fetchRecordingUrl` (the customer Calls-tab player, reused). **Frontend-only — the backend `/report` already exposed `agent_id`/`branch_id` filters, `customer_id`, `recording_status`, `phone`.** Files: `app/lib/pages/app/call_report_page.dart` (+ `import app_searchable_select.dart`, `call_audio_player.dart`). Tests: new `test/call_report_render_test.dart` (lead flags, agent filter narrows the query, play fetches a URL + shows the player). Verified: `flutter analyze` clean · `flutter test` **410** pass · `flutter build apk --debug` ✓.
- Ref: §7.7

---

## Week 21 — Sprint 21: SMS integration

> **⏭️ SKIPPED (Vipin, 2026-06-21):** Entire Sprint 21 (Days 101–105, SMS/MSG91/DLT) is **skipped for now — not needed yet, revisit later.** No work to be done on these days; pick up the next sprint after Day 100. Re-evaluate before scheduling.

### Day 101 (Mon): MSG91 account + DLT — ⏭️ SKIPPED (2026-06-21, revisit later)
- T1: MSG91 account setup; obtain auth key
- T2: DLT setup wizard for tenants: register entity on Jio Trueconnect
- T3: Backend stores tenant's `principal_entity_id` (PE ID) in `tenant_dlt_config`
- T4: SMS test send via MSG91 transactional route (no DLT-compliant template yet, smoke test only)
- T5: SMS receipt logged to `customer_communications`
- **EOD:** MSG91 connection live; PE ID stored
- Ref: §7.6

### Day 102 (Tue): Sender ID + template registration UI — ⏭️ SKIPPED (2026-06-21, revisit later)
- T1: SenderIdManagementPage: tenant registers 3-6 char header per operator (Jio/Vi/Airtel/BSNL)
- T2: Suffix selector: -P (promo), -T (txn), -S (service), -I (implicit), -G (govt) — 5 suffixes
- T3: SMSTemplateRegistrationPage: form with template body, variables, category
- T4: Submit to DLT operator API (per-operator integration); store status in `sms_templates`
- T5: Pre-tagging variables (Nov 2025 mandate): each variable annotated with type (name/amount/date/url/otp)
- **EOD:** DLT registration UI works; templates submittable
- Ref: §7.6

### Day 103 (Wed): Send SMS endpoint + 9PM-9AM block — ⏭️ SKIPPED (2026-06-21, revisit later)
- T1: `POST /v1/sms/send` body: customer_id, template_id, variables
- T2: Pre-send compliance gate (same as WhatsApp): opt-out, frequency cap, consent expiry, quiet hours
- T3: Server-side enforcement: 9 PM – 9 AM IST block for promotional sends (TRAI mandate)
- T4: DND scrub: automatic via DLT route (MSG91 handles)
- T5: Delivery report webhook from MSG91 → updates `customer_communications.status`
- **EOD:** SMS send with full compliance live
- Ref: §7.6

### Day 104 (Thu): OTP send for password reset + Edu-tech parental consent — ⏭️ SKIPPED (2026-06-21, revisit later)
- T1: OTP send endpoint integrated with §7.1.4 password reset (was placeholder)
- T2: Rate limit: 5 OTPs/hour per mobile; 30 min TTL; 6-digit numeric
- T3: Edu-tech parental consent OTP: when lead has `grade` field set, send OTP to parent phone, store in `consent_status.parent_otp_verified_at`
- T4: OTP validation endpoint: `POST /v1/auth/verify-otp` body: mobile, otp; returns success or 422
- T5: All OTP events logged to `otp_logs` for forensics
- **EOD:** OTP works for password reset + Edu-tech parental consent
- Ref: §7.1.4, §10.2.1

### Day 105 (Fri): Sprint 21 tests + edge cases — ⏭️ SKIPPED (2026-06-21, revisit later)
- T1: E2E test: tenant signs up → enters PE ID → submits template → MSG91 approves → sends to customer
- T2: Test 9PM-9AM block: schedule send at 9:30 PM → rejected → reschedule for 9 AM next day
- T3: Test DND scrub: customer on NCPR list → MSG91 returns "blocked" → no charge
- T4: Test bulk send: 1000 SMS via campaign → throttled correctly
- T5: Sprint 21 review
- **EOD:** Sprint 21 done; SMS production-ready
- Ref: §7.6

---

## Week 22 — Sprint 22: Email + Notifications + Recording disclosure UX

### Day 106 (Mon): Resend integration (replaces Gmail SMTP)
- T1: Resend account verification; domain setup for anvatrix.org
- T2: SPF, DKIM, DMARC records in DNS for anvatrix.org
- T3: Replace Nodemailer SMTP with Resend SDK; update `src/mail.js`
- T4: Per-tenant subdomain emails: `noreply@<tenant_slug>.anvatrix.org` (optional, Phase 3)
- T5: Suppression list: bounced emails auto-suppressed; tenant admin can view/remove
- **EOD:** All transactional emails go through Resend; deliverability checked via mail-tester.com
- Ref: §7.21.6, §9
- **✅ CODE SHIPPED (2026-06-21, after `/day-plan-review` Day 106 — 21-agent review, findings applied):**
  **T3 (transport swap) + T5 (suppression backend + svix webhook + admin Flutter page) built; dormant behind a provider switch.**
  - **Rollback-safe cutover:** new `config.email` block + `EMAIL_PROVIDER` env (**default `smtp` → nothing changes in prod until the owner flips it**). `mail.send()` branches Resend⇆nodemailer internally; ALL 10 senders + the 7 `isEnabled()` call-sites unchanged. `isEnabled()` widened to `transporter||resendClient` (else silent total email outage). One-env-var revert documented in LAUNCH-RUNBOOK §9.
  - **Review fixes baked in:** Resend has NO call timeout + resolves `{data,error}` (doesn't throw) → `Promise.race` 10s deadline so `/auth/otp/send` can't hang, and `result.error` is surfaced as a throw. PDF attachment passes through as a **Buffer** (verified resend@6 accepts `{content:Buffer, contentType}` — NO base64 mangle; both reviewers were wrong). `config.email.enabled` bakes in `!isTest` FIRST (suite never hits the live API). `missingCritical()` refuses prod boot if `provider=resend` && no key. Invoice/dunning carry an `idempotencyKey` (no double-send on a Razorpay redelivery).
  - **T5 suppression:** platform-level RLS-FREE `email_suppression` + `email_events` tables (`migrate-resend-suppression.sql`, registered in `migrate-all.js`, kept OUT of `rls.sql` + named in its exclusion comment). `POST /v1/webhooks/resend` is **svix**-verified (NOT an HMAC clone) over the raw body, one adminPool txn gated on `ON CONFLICT(svix_id) DO NOTHING` (idempotent), missing-secret→503 / bad-sig→400 / pre-migration→200 (no retry storm). Pre-send gate: **hard_bounce blocks ALL mail, complaint blocks MARKETING only** (a spam-complaint can NEVER lock a user out of OTP); transactional FAILS OPEN, marketing FAILS CLOSED; 5-min cache so the OTP path isn't a per-send DB hit. `/v1/webhooks/*` exempted from BOTH the global IP floor (server.js) and the per-tenant limiter (also fixes the existing WhatsApp webhook).
  - **T5 admin UI (owner chose "build now"):** Settings → **Bounced emails** (`/app/settings/email-suppression`, admin-only). Scoped server-side to the tenant's OWN customers/users (RLS-joined) so it NEVER leaks another tenant's addresses; restore = un-block. Files: `app/lib/pages/app/email_suppression_page.dart`, `services/email_suppression_api.dart`, router + provider + Settings tile.
  - **Owner DECISIONS (Vipin, 2026-06-21):** (1) **single sending identity `admin@anvatrix.org`** for all mail (NOT the blueprint's txn/marketing split) — accepted trade-off: promo + OTP share one domain reputation, mitigated app-side by the marketing/transactional suppression split. (2) Build the admin suppression page **now** (done, leak-safe).
  - **Files:** `backend/src/{config.js,mail.js,server.js}`, `backend/src/services/emailSuppression.js`, `backend/src/routes/{webhooks.js,emailSuppression.js}`, `backend/src/middleware/tenantRateLimit.js`, `backend/db/{migrate-resend-suppression.sql,migrate-all.js,rls.sql}`, `backend/package.json` (+`resend`,`svix`), `.env.example`, `render.yaml`, `LAUNCH-RUNBOOK.md`. Tests: `backend/test/mail-resend.test.js` (9), `app/test/email_suppression_render_test.dart` (3). Verified: backend suite **788 pass** (the 3 fails are pre-existing date/DB-state flakes in attendance/callSync — reproduced WITHOUT this change), `flutter analyze` clean, flutter render tests green.
  - **⏳ OWNER-HAND REMAINING (T1/T2 — code waits for it):** create the Resend account, verify `anvatrix.org` (add SPF/DKIM/DMARC in the domain DNS — Google Domains is now Squarespace), set `RESEND_API_KEY` + `RESEND_WEBHOOK_SECRET`, run `migrate-resend-suppression.sql`, then flip `EMAIL_PROVIDER=resend` ONLY after Resend shows **Verified** + mail-tester ≥9/10.
  - **⏭️ DEFERRED (named, not dropped):** **T4 per-tenant subdomain** (`noreply@<slug>.anvatrix.org`) → Phase 3 (each subdomain needs its own Resend domain verification; not launch-relevant). **Open/click tracking** → future day (needs a per-send `email_id` log table; suppression keyed on the address does NOT need it, so it shipped without).

### Day 107 (Tue): FCM dispatcher — shared core + `lead.assigned` wired (proof event)
> Re-scoped after the mandatory Day-107 plan review (run `wf_ebfe7d31-a27`, 2026-06-21). The literal
> "all 17 events" is NOT buildable in a day: 11 of the §7.8 17 have **no producer** in the codebase,
> and T3/T4's email/SMS channels have no schema columns and no SMS provider. Honest, verifiable scope:
- T1: Extract a shared request-time `dispatch(req, {...})` core in `services/notify.js` (durable in-app
  row in-txn + post-commit gated FCM + actor self-suppress); the 3 existing notifiers
  (correction/leave/coaching) delegate to it. Recipients are a `uuid[]` batch, NOT a scalar `user_id`.
  Background sweepers keep their own adminPool / SKIP-LOCKED lifecycle (NOT routed through `dispatch`).
- T2: Freeze the canonical event catalogue in `services/eventTypes.js` — the §7.8 17 + the live
  out-of-taxonomy strings, using the **code wire strings** (e.g. `customer.sla_breach`, NOT `sla.breach`,
  or existing mutes/icons silently break). The phantom strings `lead.replied` / `attendance.late` /
  `leave.approved` are NOT real events (approval is `leave.leave_decided` + `payload.final_status`).
  `producer: true` flags events that have a source today.
- T3: Respect the EXISTING `notification_preferences` (`muted_push_events` + quiet hours) via `pushAllowed()`
  — **push + in-app only**. Per-event email/SMS prefs are DEFERRED (no schema columns, no SMS provider).
- T4: Channel routing is **per-event from the catalogue** (push + in-app), not a blanket priority→channel
  rule. Email is a logged no-op stub for the only 2 email-bearing §7.8 events (`task.overdue`,
  `customer.sla_breach`) — DEFERRED, never sends today. Quiet-hours critical-override is encoded in the
  catalogue; the pre-existing `slaSweeper` quiet-hours suppression bug is fixed.
- T5: Wire `lead.assigned` end-to-end as the ONE new producer — PATCH `/v1/customers/:id` (assignment read
  under a `FOR UPDATE` lock; fire only when the assignee actually changes to a different real user, after
  the committed UPDATE). Route-level integration test: PATCH assignee → an in-app `lead.assigned` row +
  unread-count for the new assignee. Flutter mirror added for `lead.assigned` only (icon + mute category;
  the `lead` deep-link host already routes `anvatrix://lead/<id>` → `/app/leads/<id>`).
- **EOD:** Shared `dispatch` core live (3 notifiers delegate); catalogue frozen on code strings;
  `lead.assigned` wired + tested as the proof event; `slaSweeper` critical-override fixed. The other ~11
  §7.8 events (call.missed, deal.won, note.mention, customer.birthday/anniversary, lead.temp_hot,
  lead.bulk_assigned, followup.reminder, target.milestone, whatsapp.reply, daily.digest) and the email/SMS
  channel are DEFERRED with named future days.
- Ref: §7.8

### Day 108 (Wed): In-app notification center + deep linking
> ✅ SHIPPED — re-scoped after the mandatory Day-108 plan review (run `wf_101e193c-1ff`, 2026-06-22).
> The notification center (T1–T5) was already built across Days 17/55/58/59/99/107 — panel, controller
> (poll + badge), shared `deep_link.dart`, FCM tap routing, and the 4 backend endpoints all exist and are
> tested. The review found the original wording carried four **stale/misleading** facts (corrected inline
> below) and ONE genuinely unbuilt path. Net-new work done this day = the pre-login deep-link replay + a
> dark-mode loader fix + the missing tap→navigate test. Zero backend changes; the proposed `reminderSweeper`
> "task → customer" edit was **dropped** (it referenced a `customer_id` column the reminder query doesn't select).
- T1: ✅ Notification center = the right **side-sheet** `NotificationsPanel` (every secondary surface uses
  `showAppSideSheet`), NOT a separate `/app/notifications` page route — lists unread+read with relative
  timestamps, loading/empty/error states, mark-all-read, pull-to-refresh.
- T2: ✅ Unread-count poll → bell badge, every **45s** (NOT 30s — FCM push is the real-time path, the poll is
  a battery-safe fallback; §7.8 specifies no interval). Backoff on network failure + app-resume refresh.
- T3: ✅ Tap a row → optimistic mark-read → close sheet → deep-link. **NEW this day:** a notification tapped
  while logged out / from a cold start now **stashes in `AppState.pendingDeepLink` and replays after login**
  (was silently dropped to the dashboard before — the one real gap §7.8 mandated). Native-only (web push
  taps open home — documented limitation).
- T4: Deep-link contract handled by shared `routeForDeepLink` (consumer is host-agnostic, accepts singular+
  plural). Live producer strings: `anvatrix://lead/<id>` → `/app/leads/<id>`, `anvatrix://correction/<id>` →
  `/app/attendance/corrections/<id>`, `anvatrix://tasks/<id>` → `/app/tasks` (the **list** — the `<id>` is
  preserved for a future TaskDetailPage but discarded today; no task-detail route in V1).
- T5: FCM data payload key is **`deep_link`** (an `anvatrix://…` URI), NOT `route`. `FcmService` reads
  `message.data['deep_link']` → `routeForDeepLink()` → go_router path. (Single key only — never add a
  parallel `route` key; it would split-brain the producer/consumer contract.)
- **EOD:** ✅ Notification center works; deep links open the correct page on native (incl. the logged-out
  cold-start replay). Known V1 limitations: web OS-notification taps open home (in-app bell still routes
  correctly); panel shows the most recent 30 rows.
- Ref: §7.8

### Day 109 (Thu): Server-side TTS recording disclosure
> ⛔ T1–T5 DROPPED — re-scoped after the mandatory Day-109 plan review (run `wf_13111b9c-b9c`, 2026-06-22;
> 17 agents, 6 adversarial reviewers). A post-hoc server-side TTS prepend adds **zero** legal value under
> DPDP §10.4 / the Telegraph Act: consent must be **heard live, pre-call** — bolting a TTS clip onto the
> front of a stored OEM recording is audio handling, not consent. The disclosure gate is **already satisfied**
> by the client-side per-call attestation shipped 2026-06-20 (backend `disclosureUploadError` enforces
> `disclosure_preamble_version` + `disclosure_accepted_at`). None of the T1–T5 infra exists (`has_disclosure_prepended`
> is absent everywhere; no Polly/ElevenLabs SDK, no R2 preamble cache) and building it would be multi-day net-new
> work + a new AWS IAM secret class — explicitly out of scope. **Not built; column NOT created** (adding an unused
> column + secret class is pure attack surface). Audio-embedded TTS is preserved as a **Phase-4 / enterprise ask**
> (only if a contract specifically requires audio-archival consent), provider undecided.
- ~~T1: TTS preamble via AWS Polly or ElevenLabs~~ — DROPPED (no legal benefit over attestation).
- ~~T2: Bilingual EN+HI preamble~~ — DROPPED.
- ~~T3: Preamble cached in R2 `disclosures/{tenant_slug}_{lang}.mp3`~~ — DROPPED (slug-keyed cache was also unsafe — slug is mutable; would have needed `{tenant_id}/{sha256(text)}`).
- ~~T4: ffmpeg-merge prepend on upload~~ — DROPPED (would have blocked the `/confirm` hot path; no pre-call consent value).
- ~~T5: store back with `has_disclosure_prepended=true`~~ — DROPPED (column intentionally NOT created).
- **✅ Done instead (the honest Phase-2 close):** committed + verified the large uncommitted working tree and fixed
  the genuine issues the review found in it — (1) `config.js`: `isTest` now gated on `!isProd` so a leaked
  `NODE_TEST_CONTEXT` can never disable rate/tenant limiters in production [security]; (2) holiday "All branches"
  view made truly **read-only** (central write guard + every add/edit/delete affordance hidden) — the documented
  contract was not enforced; (3) `calls.js`: `realtime.emit('calls')` added on the two multipart/complete
  early-returns so a retried/raced large-recording complete still lights the play button without a manual refresh.
  New tests: holiday All-branches read-only (`day64_render_test`), multipart-complete emit assertion
  (`callRecordingMultipart.test.js`), and the new shared widgets `FilterToolbar` + `OfficeSimSheet`.
- **EOD:** ✅ `flutter analyze` clean · `flutter test` 458 pass · backend `node --check` + call/recording suites pass.
- Ref: §10.4, §7.7

### Day 110 (Fri): Sprint 22 review + Phase 2 close
> Re-scoped after the mandatory Day-110 plan review (run `wf_f9e00e12-495`, 2026-06-22; 21 agents,
> 6 adversarial reviewers — 3 Human + 3 AI/system). The original EOD ("All communication channels live")
> was **factually false** and the T1 user-journey referenced producers that do not exist — both corrected
> below. This is a CLOSE day, not a feature-build day: the deliverable is the honest close-of-phase
> record + ONE buildable smoke test. **LIVE:** WhatsApp (Meta Cloud API direct), phone-sync call tracking
> + per-call recording-disclosure **attestation**, FCM push + in-app notifications (**11 live producers**
> of 24 catalogue events), transactional email via Resend (**dormant** behind `EMAIL_PROVIDER=smtp` until
> the owner verifies DNS + flips it). **NOT a channel:** SMS does not exist (Sprint 21 skipped 2026-06-21
> — no MSG91 client, no send route, no UI). Customer-facing email send also does not exist (only platform
> lifecycle mail + an admin bounce-suppression page).
- T1: ✅ Backend E2E smoke test (`backend/test/e2e_day110_phase2close.test.js`) of the chain that
  **actually fires** — PATCH `/v1/customers/:id` reassign → durable `lead.assigned` notification row
  (deep_link `anvatrix://lead/<id>`, priority HIGH) + unread-count for the new assignee → `/sync` call →
  recording `/upload-url`→`/confirm` on a **non-regulated, opt-in** disclosure tenant (foreground session
  token; D144 owns the regulated verticals) → asserts `call_recordings.status='active'` +
  `disclosure_accepted_at` set + `realtime.emit(tenantId,'calls')` (the play-button signal). Mocks the
  r2 singleton (`isConfigured`/`presignPut`/`headObject`) + spies `realtime.emit`; `eventually()` on every
  cross-request read; disjoint prefix `zz110e2e-`; composite migration self-skip (EOD must verify the
  suite RAN, not skipped). **No `lead.created` and no `call.completed`/`call.missed` producer exist** —
  "notification of call completion" is the realtime SSE signal, NOT an FCM push; **no new producer built.**
  FCM tray delivery stays a manual real-device step (post-commit best-effort).
- ~~T1 (orig): tenant gets FCM about NEW lead → … → notification of CALL COMPLETION~~ — reworded: only
  `lead.assigned` (on reassignment) exists, not `lead.created`; there is no call-completion producer.
- T2: ✅ Phase 2 retrospective → `docs/SPRINT-22-REVIEW.md` (Sprints 15–22). Honest gap inventory —
  **11 of 24 catalogue producers live / 13 `producer:false`** (named future days); `whatsapp.reply` is the
  highest-impact gap (inbound WhatsApp replies fire **no** agent notification — a ~2-line Phase-3 fix);
  recording coverage ceiling = OEM-recorder devices only (no fabricated %); Resend dormant; D109 TTS dropped.
- T3: ✅ Communications runbook → `docs/COMMS-RUNBOOK.md` — ops-first, grounded in service files, opening
  with a "REALITY DELTA vs blueprint" header: WhatsApp = Cloud API direct ONLY (360Dialog/AiSensy removed,
  `bsp_failover_log` historical-only); SMS NOT built; Email = Resend dormant; the
  `RECORDING_EXPIRY_ENABLED`/`CALL_LOG_RETENTION_ENABLED` no-op-until-set cutover flags. Includes the
  owner-hand pilot-readiness checklist.
- ~~T4: Train pilot customers on SMS + email features~~ — DROPPED. SMS + customer-email do not exist;
  training pilots on them is a trust landmine, and it is an owner activity, not an agent task. Replaced by
  the pilot-readiness checklist in `docs/COMMS-RUNBOOK.md` (tell pilots WhatsApp + call tracking + FCM/in-app
  are LIVE; SMS + customer-email are Phase 3; verify a `lead.assigned` push on one real Android device per
  pilot). Pilot SMS/email training deferred to Phase 3 (gated on MSG91 + per-tenant DLT registration +
  customer-facing compose UI).
- T5: Buffer — absorbed the honest-close write-ups + the working-tree review. A large uncommitted
  Day-108/109 tree exists (pre-login deep-link replay via `AppState.pendingDeepLink`, one-tap recording
  access, MediaStore recording discovery, the shared-`FilterToolbar` refactor). **Owner commits it**
  (behavior changes — office-SIM privacy pause, `READ_EXTERNAL_STORAGE`≤32 — confirmed by owner). Until
  committed, HEAD does not build its test suite (committed tests import the as-yet-uncommitted widgets).
- **EOD:** **PHASE 2 CLOSED (honest scope).** LIVE: WhatsApp (Cloud API direct) · phone-sync call tracking
  + recording-disclosure attestation · FCM push + in-app notifications (11 live producers) · transactional
  email via Resend (dormant behind `EMAIL_PROVIDER`). DEFERRED (named days): SMS/MSG91/DLT (Sprint 21
  skipped), customer-facing email send, the 13 `producer:false` events incl. `whatsapp.reply` (Phase 3),
  Resend go-live (owner DNS + env flip). CANCELLED with cause: server-side TTS disclosure (D109 — live
  pre-call attestation already satisfies the DPDP §10.4 / Telegraph-Act gate).
- Ref: §7.6, §7.7, §7.8

---

# PHASE 3 — Social + Automation + Compliance (Days 111-150)

## Week 23-24 — Sprint 23-24: Lead source integrations

### Day 111-115 (Sprint 23 = W23): External lead sources
- D111: Facebook Lead Ads — Meta webhook subscription + leadgen event handler; field mapping to customers table
- D112: Instagram DMs — Meta Graph API integration; inbound DMs → lead creation
- D113: Website form embed: JS snippet (`<script src="https://crmapi.anvatrix.org/embed/{tenant_slug}.js">`) — collects form data + consent + posts to backend
- D114: Form embed customization UI: tenant configures fields + colors + redirect URL
- D115: Sprint 23 review

### Day 116-120 (Sprint 24 = W24): More lead sources + Sheets sync
- D116: Google Sheets bi-directional sync via Sheets API; webhook on changes + scheduled push back
- D117: Generic webhook (Zapier-compatible) `POST /v1/webhook/leads/:tenant_slug` with HMAC signature verification
- D118: Source attribution: customer_sources table tracks UTM params + campaign + ad_id from each source
- D119: Source ROI report: leads → won by source × time period
- D120: Sprint 24 review

---

## Week 25-26 — Sprint 25-26: Workflow automation builder

### Day 121-125 (Sprint 25 = W25): Workflow engine core
- D121: Event bus: Postgres LISTEN/NOTIFY for `customer.*`, `task.*`, `attendance.*`, `payment.*` events
- D122: Cron scanner for time-based triggers: `idle_for_minutes`, `birthday_today`, `anniversary_today`
- D123: Rule storage in `automations` table; JSONLogic filter DSL for safe sandboxed conditions
- D124: Action library: `assign_lead`, `send_template`, `create_task`, `escalate`, `webhook_call`, `tag_add`, `move_stage`
- D125: Sprint 25 review

### Day 126-130 (Sprint 26 = W26): Visual builder + safety
- D126: WorkflowBuilderPage: visual rule editor (trigger → conditions → actions) using ReactFlow-style canvas (custom widget)
- D127: Pre-built templates: "Auto-greet new lead", "Birthday WhatsApp", "11-month possession follow-up"
- D128: Per-tenant rate limit (§7.12.2): 100 automation executions/min/tenant
- D129: `automation_runs` table for debugging; ops dashboard shows recent runs + failures
- D130: Sprint 26 review

---

## Week 27-28 — Sprint 27-28: Tenant webhooks + API versioning + audit UI

### Day 131-135 (Sprint 27 = W27): Outbound tenant webhooks
- D131: `tenant_webhooks` table: tenant subscribes to event types + webhook URL + secret
- D132: `webhook_deliveries` table tracks each delivery with status + retry_count + last_error
- D133: HMAC signature header `t={ts},v1={sig}`; tenant verifies on receipt
- D134: Retry policy: exponential backoff 1m → 5m → 30m → 2h → 6h → 24h → dead
- D135: Sprint 27 review

### Day 136-140 (Sprint 28 = W28): Webhook UI + API versioning + audit log UI
- D136: WebhookDeliveriesPage (tenant admin): list with replay button + view request/response
- D137: WebhookSubscriptionsPage: subscribe/unsubscribe + secret rotation
- D138: API versioning: `Anvatrix-Api-Version: 2026-NN-DD` header support; transformers for breaking changes
- D139: AuditLogPage (tenant admin): filterable by user, date, action, entity; export to CSV
- D140: Sprint 28 review

---

## Week 29-30 — Sprint 29-30: Compliance hardening (DPDP enforcement countdown)

### Day 141-145 (Sprint 29 = W29): DPDP rights
- D141: DSR portal: `POST /v1/dpdp/dsr` — customer files data subject request (access/correction/erasure)
- D142: Grievance officer field mandatory at signup; published in tenant's privacy policy
- D143: Children's consent UX live: Edu-tech leads require parental OTP verify before processing
- D144: Recording disclosure UX: tenant config page verified (preamble editor + auto-attest toggle, already shipped); **attestation flow** confirmed end-to-end on regulated verticals (loan_dsa / collection_nbfc / insurance) — seed a test tenant per vertical, then assert the full chain `/sync` (with disclosure metadata) → `/upload-url` → PUT → `/confirm` lands `call_recordings` with `disclosure_required=true` + `disclosure_accepted_at` populated + `status='active'`. (Server-side TTS prepend was dropped on D109 as adding no §10.4 value over attestation — see the D109 note; revisit only as a Phase-4 enterprise ask.)
- D145: Sprint 29 review

### Day 146-150 (Sprint 30 = W30): Data export + privacy v2
- D146: Tenant data export: scheduled job generates encrypted ZIP with all tenant data → R2 → email link with 7-day TTL
- D147: Right-to-erasure: scheduled job that hard-deletes customer + audit-logs the erasure
- D148: Privacy policy v2 published with sub-processor list (Meta, MSG91, Resend, Razorpay, Cloudflare, Neon, Firebase)
- D149: DPA v2 template; sent to all existing tenants for re-signing
- D150: Phase 3 retrospective
- **EOD Day 150:** **PHASE 3 COMPLETE.** DPDP compliance + automation + integrations live.

---

# PHASE 4 — Payroll + AI + Enterprise (Days 151-210)

## Week 31-32 — Sprint 31-32: Payroll foundation

### Day 151-155 (Sprint 31 = W31): Salary structure
- D151: `wage_components` master table with `is_pf_wage`, `is_esi_wage`, `is_bonus_wage`, `is_gratuity_wage`, `is_lta_eligible` flags
- D152: `salary_structures` table per employee + version history
- D153: Salary structure builder UI: drag-drop components with auto-calc validation (Basic ≥ 50% CTC per EPFO rule)
- D154: `state_minimum_wages` master table + quarterly refresh job; Bonus Act calc references it
- D155: Sprint 31 review

### Day 156-160 (Sprint 32 = W32): Statutory engines
- D156: EPF formula: `employer_epf = (12% × Basic+DA) − min(8.33% × Basic+DA, ₹1,250)` (NOT hardcoded 3.67%)
- D157: ESI calc: 0.75% employee + 3.25% employer of gross; cap ₹21k (₹25k disabled)
- D158: PT engine: state-aware; Maharashtra gender column; full slab tables for all states
- D159: TDS engine: new regime + old regime FY 2025-26 slabs; 87A rebate; surcharge
- D160: Sprint 32 review

---

## Week 33-34 — Sprint 33-34: AI features

> ⏸️ **AI-CALLING features PARKED → `docs/pending/AI-CALLING-DEFERRED.md` (2026-06-28, Vipin's call).**
> Call transcription (D161), diarization (D162), Claude summary (D163), action-items (D164), Sprint-33
> review (D165), call **sentiment** (D168) and AI **follow-up suggestions** (D169) are REMOVED from the
> active plan — each carries per-call API/GPU cost that can't be absorbed at flat per-seat pricing right
> now. Rebuild later as a paid Enterprise add-on / when a customer pays. Full scope + cost model + the
> 26-agent locked review → `docs/pending/AI-CALLING-DEFERRED.md` (deep review: `docs/DAY161-170-AI-ARC-REVIEW.md`).
> **Active now = lead scoring only (zero API/server cost).**

### Day 166-167 (Sprint 34 = W34): Smart lead scoring — ✅ SHIPPED 2026-06-28 (no API/server cost)
- **D166 ✅ Lead scoring V1 (rule-based):** source quality + call engagement + contact recency + pipeline
  stage → a 0–100 score in a NEW `score_computed` column (NOT `score_current` — that's live-aliased to
  `{var:score}` in `ruleEngine.enrich`, so writing it would fire every tenant's score rule = automation
  storm). Demographics (gender/marital_status/dob/city) EXCLUDED — DPDP §5. `score_breakdown` JSONB for
  "why 80?". In-process `leadScoringSweeper` (mirrors `slaSweeper`; adminPool + explicit `WHERE tenant_id`;
  no domain event). App: "Lead score" chip + "Why this score?" (renamed from the misleading "AI score").
- **D167 ✅ Behavioral scoring V2 (model `v2`):** adds call talk-time ("conversation length") + WhatsApp
  inbound replies ("responsiveness", 90-day bounded on the partitioned comms table). `intent` (from
  transcripts) is a reserved presence-gated NULL slot — 0 now, lights up if D161-164 un-park. Sweeper
  re-scores automatically on a model-version change.
- **+ Sort-by-score:** lead-inbox "Hottest first" toggle (`?sort=score` → `score_computed DESC NULLS LAST`).
- **D170 ✅ Sprint 34 review:** Sprint 34 = lead scoring only (sentiment D168 + AI follow-up D169 parked →
  `docs/pending/AI-CALLING-DEFERRED.md`). **Verified:** backend `leadScoring` 13/13 unit tests + syntax
  clean; app `dart analyze` clean + model 3/3. **🔴 OWNER-HAND:** `node db/run-sql.js migrate-lead-scoring.sql`
  (BEFORE deploy — the customers list now selects `score_computed`), restart, commit. Migration = 4 `score_*`
  columns + claim index; NO `migrate:rls` (no new table).

---

## Week 35-36 — Sprint 35-36: Advanced reports + analytics

### Day 171-175 (Sprint 35 = W35): Standard reports library
- D171: Funnel report: leads → qualified → won at each stage; conversion rates
- D172: Agent productivity: calls made, meetings booked, deals closed, revenue
  - **✅ "calls made" portion DONE early (2026-06-20 — shipped on the Call report page, see Day 100 ⏩ note):** call-volume KPIs + branch/agent-wise breakdown + per-day trend + call-mix + date filter + CSV. **REMAINING here:** meetings booked, deals closed, revenue (needs tasks + deals data).
- D173: Source ROI: leads by source × conversion × revenue per source
- D174: SLA breach report: who missed SLAs, by stage, by branch
- D175: Sprint 35 review

### Day 176-180 (Sprint 36 = W36): Custom reports + scheduled email
- D176: Custom report builder (drag-drop columns + filters + grouping)
- D177: Scheduled email reports (daily/weekly/monthly to chosen recipients)
- D178: Export to PDF / Excel
  - **✅ CSV export DONE early (2026-06-20)** on the Call report page; PDF / Excel still pending here.
- D179: Embed dashboards (read-only iframe) for external stakeholders
- D180: Sprint 36 review

---

## Week 37-38 — Sprint 37-38: Enterprise features

### Day 181-185 (Sprint 37 = W37): SSO + advanced auth
- D181: SAML 2.0 SSO for Enterprise plan (Okta, Azure AD, Google Workspace)
- D182: SCIM provisioning (auto-create users from IdP)
- D183: IP allowlist per tenant
- D184: Session timeout policy per tenant (15 min - 8h)
- D185: Sprint 37 review

### Day 186-190 (Sprint 38 = W38): White-label + dedicated infra
- D186: White-label config: custom domain (CNAME setup), logo, color theme
- D187: Tenant-isolated database option (silo mode in `tenants.isolation_mode`)
- D188: Per-tenant API rate limits (configurable above plan default)
- D189: Custom DPA + contract addenda
- D190: Sprint 38 review

---

## Week 39-40 — Sprint 39-40: Mobile polish + iOS prep

### Day 191-195 (Sprint 39 = W39): Android optimizations
- D191: APK size reduction (R8/ProGuard); target < 30 MB
- D192: Offline mode improvements: queue writes, retry on connect
- D193: Tablet layout (10"+ devices) — manager dashboard view
- D194: Accessibility: TalkBack support, font scaling, contrast
- D195: Sprint 39 review

### Day 196-200 (Sprint 40 = W40): iOS prep + tablet polish
- D196: Flutter iOS build config (deferred from Phase 1)
- D197: Apple Developer account, certificates, provisioning
- D198: iOS-specific: APNs (vs FCM auto-handling), Safari quirks
- D199: TestFlight beta with 5 pilot customers
- D200: Sprint 40 review

---

## Week 41-42 — Sprint 41-42: Scale + observability + final polish

### Day 201-205 (Sprint 41 = W41): Observability + perf
- D201: Distributed tracing (OpenTelemetry → Grafana Cloud)
- D202: Per-tenant metrics dashboard (PostHog or custom)
- D203: Query optimization audit; add indexes for hot queries
- D204: Caching layer for read-heavy endpoints (Redis with proper invalidation)
- D205: Sprint 41 review

### Day 206-210 (Sprint 42 = W42): Final polish + V1.0 release
- D206: Bug bash week — top 20 issues
- D207: Documentation cleanup (in-app help, admin docs, API reference)
- D208: Marketing site refresh; case studies from 10 paying customers
- D209: Pricing page polish; ROI calculator
- D210: **V1.0 RELEASE 🚀** — Anvatrix AI CRM marked GA. Champagne 🍾

---

# Reality checks + buffers

## Built-in buffer days

The 210-day plan assumes 5 days/week, 50 working weeks/year (after holidays). Indian working calendar realities:

- **Public holidays:** ~12 days/year (Diwali week alone is 3-4 days, Holi, Republic Day, etc.) — already excluded from the 210
- **Sick days:** assume 5-10/year — use Saturdays as catch-up
- **Bug-fix sprints:** every 4 sprints, a "bug bash + tech debt" sprint may be needed; I've baked these in as Day 70, 100, 110, 150, 200, 207

## What happens if you fall behind

- **1 day behind on a sprint?** Use Saturday morning. No formal slip.
- **2-3 days behind?** Defer the lowest-priority deliverable to the next sprint. Update this file.
- **5+ days behind?** Reassess sprint scope. Likely a real estimation miss; adjust upstream sprints.

## What happens if you finish early

- **Pull next sprint's stretch goals forward.**
- **Polish existing features** (animations, error messages, edge cases).
- **Write more tests** (every untested code path is future tech debt).
- **Don't sandbag** — early ship → faster feedback → better product.

---

# Sprint completion criteria (re-usable checklist)

Every sprint Friday EOD:

- [ ] All tasks marked done
- [ ] Tests written + green
- [ ] Code merged to main
- [ ] Deployed to staging
- [ ] Manual smoke test passed
- [ ] Documentation updated
- [ ] Sprint retro notes in `decisions/sprint-N-retro.md`
- [ ] Next sprint plan reviewed

---

# Files this plan references

- `Finalblueprint.md` — locked spec, every § reference points here
- `.env` — secrets (R2, Neon, JWT, Firebase, SMTP) — see `PRE_LAUNCH_CHECKLIST.md` for rotation schedule
- `RUNBOOK.md` — DR drills, deployment, incidents (to be created Day 68)
- `decisions/` — sprint retros + decisions log
- `references/` — Flutter code patterns (start here for every page)

---

# Daily rhythm

**Morning (9:00 - 12:00):**
- 9:00 — Read today's tasks + last sprint retro notes
- 9:15 — Code: Task 1 (the hardest one)
- 11:00 — Coffee break
- 11:15 — Code: Task 2

**Afternoon (13:00 - 18:00):**
- 13:00 — Lunch
- 14:00 — Code: Task 3
- 16:00 — Code: Task 4
- 17:30 — EOD check: did the deliverable land? Push to git. Update `daily-log.md`.

**Evening (optional):**
- 19:00-20:00 — Customer calls / sales conversations (Phase 1 onwards)
- 20:00 — Stop. Family. Sleep.

---

_Locked: 2026-05-28 · Owner: Vipin Panchal · 210 days to V1.0 GA._
_Update this file weekly with actual progress; deviations logged in `decisions/`._
