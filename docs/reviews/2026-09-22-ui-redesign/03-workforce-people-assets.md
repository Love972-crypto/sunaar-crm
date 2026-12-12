# Workforce, people and assets: functional evidence audit

Date: 2026-09-22. Scope: 25 capability IDs from tools/ia-model.json. This is a targeted static source inspection of routes, Flutter pages, service wrappers, models, domain services and selected test cases. It is functional evidence, not visual or interaction design authority. No application, backend or generated design-system code was changed. No database, production service, device, browser or runtime test was used. Tests named below were inspected, not executed. This report does not claim every source line was audited.

## Scope and permission model

The owner (super_admin) is a workspace administrator rather than an employee. Own attendance, leave, movement and asset entry routes redirect the owner to organisational/approval surfaces. Admin, manager and user personas retain their own employee journeys independently of CRM access. Management routes generally admit owner/admin/manager; writes to people, organisation and policy are generally owner/admin. This is not a single universal capability: attendance-register managers can edit; asset managers can read but cannot issue/return/approve; correction company approval is owner/admin; leave and movement managers have narrower decision scope.

Evidence: tools/ia-model.json:114,309,567,714,775; docs/programme/ROUTE-ROLE-STATE-LEDGER.md; backend/src/routes/attendancePermissions.js:41; backend/src/routes/assetAssignments.js:19; backend/src/routes/users.js:553. Detail routes require backend ownership/scope checks even if the router admits every signed-in persona. Preserve opaque 404 responses for inaccessible records, server-forced branch scope, role changes and stale-session handling.

## 1. Attendance and corrections

### Punch / my attendance

Routes: /app/attendance and /app/attendance/history. The punch page fetches today's authoritative server state. Location acquisition is best-effort for displaying the page; a denied or unavailable fix must not blank attendance history. Client distance is explanatory; server geofence, accuracy, mock-location and fine rules decide acceptance.

The action machine is consequential:
- Not punched in -> Punch in.
- Working -> Punch out starts a break; it does not finish the day.
- On break -> Punch in resumes work.
- End day is the only terminal day-close operation, available while working or on break, with confirmation and no same-day repunch.
- Before shift end, the primary action can be break; after shift end, the primary action changes to End day. Early End day is a separate confirmed action.
- Offline queue acceptance is a queued operation, not confirmed attendance. The service generates an idempotency key for all four queueable punch actions.
- 429 respects Retry-After; already-applied state errors refresh the record rather than inviting a duplicate operation. A connectivity failure must not falsely state that a punch was recorded.
- Distinct setup/error states include no branch, unlocated branch, no shift, previous shift not closed, outside geofence, mock location and request already in progress.

Evidence: app/lib/pages/app/punch_in_out_page.dart:43,118,250,327,401,484,514; app/lib/services/attendance_api.dart:183,199,217,235,254; backend/src/routes/attendance.js:218,374,437,499,610; backend/test/attendance.unit.test.js. Month history includes approved leave on dates without attendance rows and preserves missing/future states rather than substituting zero. Employee-detail attendance reads deliberately omit location PII. Evidence: app/lib/models/attendance_month.dart:165,191; app/lib/services/attendance_api.dart:49,58.

### Attendance register

Route: /app/attendance/register. Owner/admin/manager use date range, branch and employee scope, then inspect day cells, event logs and summaries. Actions include CSV export of the entire matching range, opening a day editor, setting/clearing either timestamp, assigning a shift with an effective date, quick attendance status and bulk adjustment.

FD/HD/A/WO/PL/LWP are business classifications; paid versus unpaid leave affects payroll. An empty future cell is not an absence. A failed item in a bulk 207 response must remain individually visible and retryable; do not show an undifferentiated successful bulk snackbar. Shift changes retain effective-date history. Clearing one timestamp requires explicitly sending null rather than omitting a key.

Evidence: app/lib/pages/app/attendance_register_page.dart:146,211,254,1219,1376,1765,1797,1836; app/lib/services/attendance_api.dart:85,106,128,147,166; backend/src/routes/attendance.js:1245,2085,2817,2896,3051; app/lib/models/attendance_register.dart:31. Runtime recomputation and payroll interactions were not executed.

### My corrections / correction approvals / correction detail

Routes: /app/attendance/corrections, /app/attendance/corrections/queue, /app/attendance/corrections/:id. Employee chooses a correctable day, category, requested timestamps and reason where required. Categories: forgot_punch, wrong_time, on_duty, network_issue, other; other requires explanatory text. Monthly cap counts all submissions, including rejected ones. Date window, master enable switch, duplicate open request, insufficient timestamp pairs and cap errors are separate outcomes.

Normal workflow: pending -> branch_approved -> applied. Branch rejection and company rejection are separate terminal statuses. There is no company_approved terminal stage: company approval atomically applies the correction and recomputes attendance. Policy may auto-apply a sufficiently small correction, still with cap and audit enforcement. Finalized payroll may generate arrears rather than rewriting a finalized result. Never collapse these stages into the single approval model used by leave.

The approval UI has pending/done views, exact server pagination, scoped filter catalogs, complete filtered CSV, row detail and bulk branch/company operations. Reject requires a note; manager branch scope and company-tier permissions remain distinct. Self company approval is forbidden. Stale 409 races should refresh authoritative state. A rolling-seven-day pattern count is server data independent of the current page.

Evidence: app/lib/models/correction.dart:1,21,90,146; app/lib/services/attendance_api.dart:294,326,341,396,430,445,475,512,519,527; app/lib/widgets/correction_request_dialog.dart:87; app/lib/widgets/correction_actions.dart:39,69; backend/src/routes/attendance.js:1550,2271,2314,2364,2432. Inspected scenarios: backend/test/corrections.test.js:145,191,201,212,241,301,344,375,430,574; backend/test/correctionsPhase4.test.js:149,342,368,421,477,538.

## 2. Leave

### My leave / leave balance / leave detail

Routes: /app/leave, /app/leave/history (alias), /app/leave/balance, /app/leave/:id. Employee selects an eligible assigned active leave policy, dates, optional reason and single-day half-day AM/PM. Server computes total days; a half-day is 0.5 and PostgreSQL numeric strings must be parsed as decimals.

Assignment must cover the full request range. Rules include financial-year boundary, overlapping pending requests, working-day count excluding weekly offs/holidays, no-working-days, gender and minimum service eligibility, and available paid balance. Unpaid policies display an uncapped meaning, not a fabricated numeric balance. Annual, monthly, earned and on-join policies have different balance meaning; zero posted monthly/earned credit must not mean the employee can never accrue.

States: pending, approved, rejected, withdrawn, cancelled. Withdrawing pending leave does not change balance. Cancelling approved leave requires a distinct confirmation and recredits under a server lock. Own pending withdrawal and own approved cancellation must not become generic delete. A private detail returns 404 to unrelated users.

Evidence: app/lib/models/leave_request.dart:1; app/lib/models/leave_balance.dart:32,40,43,46; app/lib/widgets/leave_request_dialog.dart:57,108; app/lib/pages/app/leave_detail_page.dart:56,211,249,251; app/lib/services/leave_api.dart:68,307,312,348,389; backend/src/routes/leave.js:437,923,1108. Inspected tests: backend/test/leave-requests.test.js:156,181,192,202,211,226,238,246,257,281,302,316.

### Leave approvals / leave balances

Routes: /app/leave/queue and /app/leave/balance-summary. Leave approval is single-tier: pending -> approved/rejected. The queue excludes self and allows eligible branch/reporting approvers; direct self approval is forbidden. Approval revalidates balance at decision time under lock. Bulk outcomes return per-request success/error and preserve race, scope, note and balance checks. A manager's balance-summary scope is forced to their branch; branchless managers receive a specific error.

Company summary grain is active employee x leave type in the selected/current financial-year contract, not a page-derived statistic. History/queue filter choices come from scoped catalogs, not the visible fifty rows. Employee 360 embeds requests and balances for the selected employee.

Evidence: app/lib/services/leave_api.dart:128,176,279,321,333,364; backend/src/routes/leave.js:923; backend/test/leavePhase4.test.js:140,162,185,249,311,328,349,367; backend/test/leave-requests.test.js:325.

## 3. Movement and trips

### My trips / trip approvals / trip detail

Routes: /app/movement/my, /app/movement/queue and /app/movement/:id. A movement request is an approval artifact: pending -> approved/rejected/cancelled. Execution is a separate movement_session: never started, active, completed, force_stopped or auto_completed. Completion review may be needed after collection has already ended. These must remain independent dimensions in the redesigned status model.

Employee submits request, reviews decision, grants/revokes consent, and starts an approved trip from Android. Web supports the request/review surfaces but is not a native collector; show the phone handoff. Start requires own approved request, on-duty state, consent, one-active-session eligibility and device binding. A second pending request can conflict. Pending own request may be cancelled. Managers approve within scope, never their own request, and rejecting requires a reason.

Native readiness is not a boolean location permission. The tracker distinguishes prominent disclosure, permission request in progress, precise/background location, location services, notifications, unavailable bridge and native failure. Background denied/settings-required can be a degraded allowed state. A confirmed start means native foreground collection plus the first exact-session server acknowledgment; it does not mean that a button callback or permission dialog completed.

Active trip actions include completion, health-dependent reconnect, manager force stop, trail viewing and completion review. Reconcile resumes an existing session only. It must never silently start a new trip. Consent revocation can end a current session. Logout/account switch must freeze collection, persist the exact-session stop/drain marker, detach native collection and wait for the boundary before credentials disappear; final buffered upload must not restart collection.

Evidence: app/lib/models/movement_request.dart:6,65,272,772; app/lib/services/movement_api.dart:207,266,317,326,331,410,419,428,530,541,656,666,676; app/lib/pages/app/movement_detail_page.dart:261,839; app/lib/services/movement_tracker.dart:310,351,360,400,494,572,623,651,681,867; app/lib/services/movement_lifecycle_coordinator.dart:289,365,503,915,958. Backend: backend/src/routes/movement.js:829,993,1237,1553,1619,1653,2496,2509.

### Live map / trip history

Routes: /app/movement/live and /app/movement/history. Live board is scoped active-session data with foreground refresh/SSE and a separate points cursor. Scope changes clear previous scope positions; stale same-scope data can remain visibly marked. GPS freshness, route synchronization and business trip status are different: fresh/stale/no GPS, live/updating/delayed, and active/terminal.

Cursor is an opaque BIGINT-compatible string, not a JavaScript number. Points remain chronologically ordered, tie-broken by ID; invalid coordinates are not replaced with 0,0. Quarantined mock/low-accuracy/jump points remain audit evidence but must not draw misleading solid route connections. Continuity proof and route-break metadata prevent both false gaps and invented routes. Server history paginates requests/latest sessions, exports all filtered rows, and logs third-party trail access.

Evidence: app/lib/state/movement_live_controller.dart:12,14,165,250,356,633,652,752; app/lib/models/movement_request.dart:126,138,142,149,199; app/lib/services/movement_api.dart:552,565,582,616; backend/src/routes/movement.js:1781,1971,2298,2367,2391.

Inspected tests, not run: backend/test/movement.test.js:113,133,151,180,188,210,232; movement_session.test.js:195,272,371,422,538,615,732,834,911,958,993,1018; movement_consent.test.js:93,116,143; movementContinuity.test.js:28,33,56,74; movement_reports.test.js:145,177,261; movementWatcherReliability.unit.test.js:9,15,27. Physical Android lifecycle, power restriction, permission, process death and actual reconnect behavior remain unverified.

## 4. Organisation and people

### Organisation overview

Route: /app/org. Read-only snapshot for owner/admin/all branches and manager/own branch. It shows scoped active non-owner headcount, present, approved leave, Not yet in, shift/branch breakdown and today's logins with running timers. Today's no-punch employee is not classified absent. Backend absent compatibility fields remain zero. Branch timezone determines today. Pending biometric enrollment is explicitly null because no enrollment/device backlog data exists; it must not become a fake zero KPI. Today's-login CSV is a page action.

Evidence: backend/src/routes/dashboard.js:133,151,218,275,356; app/lib/pages/app/org_overview_page.dart:120,144,185,260; app/lib/services/dashboard_api.dart:17.

### Employees and employee 360

Routes: /app/users, /app/users/:id, /app/users/new, /app/users/import. Directory is exact paged with active/pending/inactive state, identity/organisation/role filters, search and complete scoped filter choices. Managers read within scope; owner/admin manage. Current server /users/:id is manager-tier, not general self-profile access.

Invitation creates an unverified user and a 24-hour set-password link; delivery can be email or returned link depending on configured SMTP. Employee import is a different workflow: choosing the CSV immediately submits it, creates valid users, skips duplicate/invalid rows, returns row errors and set-password links, and sends no email. Its error/result state must expose partial success and copy/download of links. Do not imply an existing employee-import preview/finalize backend: assets have that contract; employee CSV currently does not.

Form identity includes name/email/mobile/code, role, branch, department, designation, CRM access and lead-receiving preference. Branch -> department -> designation selection is coherent and cascades clears. Existing inactive assignments remain represented on edit. Shift/reporting manager/joining date are explicitly post-invitation edit fields; the current invitation payload does not capture them. Payroll initialization is a distinct cross-module dependency.

Only owner can grant admin. Admin cannot modify owner. A person cannot change their own role or deactivate self. Manager requires a branch. Server rejects department/branch and designation/department mismatches, invalid active references and reporting to self. Deactivation revokes refresh sessions; role change bumps token version; removing CRM access also ends applicable installation sessions.

Employee 360 retains stable URL tab keys: overview, job, compensation (owner/admin only), documents, attendance, leave, assets, details. Embedded sheet shows a reduced profile and full-profile jump. Personal details include date of birth, gender, address and emergency contact; statutory/bank/pay details are separately gated. Document downloads/storage errors, deletes and upload flows have independent states. Own asset clearance is not a blocker to employee deactivation: the server can return a non-blocking return-required asset warning.

Evidence: app/lib/services/user_api.dart:138,205,248,274,328,482,501,508; app/lib/pages/app/user_form_page.dart:217,278,381,423,532,920,965; app/lib/pages/app/user_detail_page.dart:112,253,392,620,769,2031,2244,2288,2485,2547,2852,2878; app/lib/pages/app/employee_import_page.dart:95,124,181,198,328. Backend: backend/src/routes/users.js:129,488,553,587,636,654,674,777,832. Inspected tests: backend/test/users.test.js:173,230,336,343,350,357,388,431,452,471; employee_import.test.js:142,152,163,178.

### Branches / organisational structure

Branches: /app/branches, /:id, /new, /:id/edit. Configuration contains manager, location lat/lng pair, geofence radius, timezone and active/default status. Lists/details include employees. Reads are manager-tier; writes owner/admin. Inactive branch handling and current value preservation matter. Default branch cannot be deactivated; active assigned users block deactivation. Location pair and valid active manager must be validated.

Org structure: /app/departments, /new, /app/designations, /new. Departments belong to branch and can have a head; designations belong to department and have a level. Name uniqueness is scoped to the parent. Filtering is server-side before count/paging. Owner/admin create/edit/deactivate/reactivate; manager read is scoped. Active assigned users block soft deactivation; reassignment is a prerequisite. This is a dependency tree, not three independent free-text pickers.

Evidence: app/lib/services/branch_api.dart:32,42,126,138,175,232; backend/src/routes/branches.js:166,225,249,291,365; app/lib/services/department_api.dart:38,119,138,171; app/lib/services/designation_api.dart:39,124,142,171. Inspected tests: backend/test/departments.test.js:123,141,203,210,217,251,257; designations.test.js:126,144,207,214,244,250.

## 5. Workforce and tenant policy

Workforce-policy routes: /app/shifts, /app/shifts/new, /app/leave-types, /app/holidays, /app/attendance/permissions. Tenant-policy routes: /app/hr-policy and /app/movement/settings.

Shifts are tenant-wide; overnight end-before-start is valid, equal start/end invalid. They hold start/end, grace, half-day/absent thresholds, weekly-off weekday IDs and a configurable late-fine ladder. Empty no-fine ladder and leading free tier are supported. Ceilings, canonical two-decimal nonnegative money, order, maximum tiers and final half-day boundary are validated together; a partial patch must validate the merged row. Active employee assignments block deactivation. Evidence: app/lib/models/shift.dart:6; app/lib/services/shift_api.dart:114,144,179; backend/src/routes/shifts.js:218,255,328; backend/test/shifts.test.js:105,136,196,216,248,287,296,301,307,313,343.

Leave policies have immutable key, mutable name, paid/unpaid, active/archive state, accrual pattern, entitlement, gender/minimum service/document/flexible-off/earned rules. Assignment is an independent effective-dated workflow: select employees, snapshot resolved policy/entitlement, schedule/start, view active/scheduled/history, cancel only future assignments or end effective assignments. Changing type defaults does not rewrite existing assignment history. Cross-type flexible-off overlap is guarded. Published accounting history is not casually deleted: permanent delete requires archival, no historical dependencies and server can_delete eligibility. COMP_OFF is a protected internal identity; UL can be company-authored. Evidence: app/lib/models/leave_type.dart; app/lib/services/leave_type_api.dart:26,33,45; app/lib/widgets/leave_assignment_sheet.dart:176,239,285,380; backend/src/routes/leaveTypes.js:613,673,854,963,1013,1086; backend/test/leave-assignments.test.js:197,255,317,341,429; leave-type-lifecycle-unit.test.js:252,286,353,385,414.

Holidays are company-wide (null branch) or branch-specific, with date/name/type/paid flag. Managers see their branch plus company holidays. Edit permits name/type/is_paid, not date/scope; moving date/scope requires delete/recreate. Delete is policy configuration, not retrospective attendance cleanup. Evidence: app/lib/services/holiday_api.dart:26,49,67,92,110; backend/src/routes/holidays.js:87,137,183,223; backend/test/holidays.test.js:82.

Attendance permissions resolve defaults plus employee overrides for mobile, geofence, auto punch-out, biometric and method. Server scope must determine read/edit eligibility. Single changed-key and bulk changes differ; mixed 207 results and missing-migration 503 require explicit states. Configuring biometric permission does not prove an actual enrollment product exists. Evidence: app/lib/models/attendance_permission.dart:14; app/lib/services/attendance_permissions_api.dart:28,43,71; backend/src/routes/attendancePermissions.js:97,172,197; backend/test/attendancePermissions.test.js:133,184,198,237,268.

HR policy has correction master/cap/window/auto-approve, OT enable/threshold/preapproval/monthly cap, comp-off, photo-punch and default daily-wage basis. Unset/null is off/default/unlimited depending on the key, never blindly zero. Use changed-field patches and explicit clear flags. Turning corrections off stops new requests, not clearing the approval backlog. Per-shift fines and per-payroll-group rules belong to their editors; tenant defaults must not imply retroactive rewrite of group settings. Evidence: app/lib/services/config_api.dart:15,31,43,50,64,102,111; backend/src/routes/settings.js:334,351; backend/test/hrPolicy.test.js:167,208,243,259,305.

Movement settings control interval, stop/long-halt/offline thresholds, retention, batch cap and completion approval. Active sessions retain a start-time config snapshot; changed policy must not silently pretend existing collectors changed cadence. Read/write settings owner/admin. Consent is per employee and separate from company settings. Evidence: app/lib/models/movement_request.dart:809; app/lib/services/movement_api.dart:642,648,656; backend/src/routes/movement.js:2436,2451; backend/test/movement_session.test.js:272.

## 6. Asset custody and My Assets

### Product surfaces and permissions

Management /app/assets includes register, assignments, requests and type/schema workspace. Owner/admin write; manager reads branch scope and cannot enter type administration. Register actions include custom columns/filters/sorts, create/edit, stock adjustment, repair completion, retirement, timeline, labels PDF, CSV export, imports/history/error CSV. My Assets /app/my-assets is own assignments, own requests and own recoveries with entity deep links. Employee 360 embeds an employee-scoped panel.

Server scopes each entity separately: employee ownership, manager assignment/request branch snapshots, admin tenant scope. Manager recovery money/reason fields are redacted in SQL. Own employee-input workflows stay employee-scoped even when the employee has admin/manager role. Missing migration/storage, inaccessible entity, stale revision and unavailable schema are independent states.

Evidence: app/lib/pages/app/asset_management_page.dart:109,118,261,479,493,505,1298,1303,1335,1350,1375,1422,1454; app/lib/pages/app/my_assets_page.dart:171,407,745,810,845; backend/src/routes/assets.js:18,257; backend/src/routes/assetAssignments.js:19; backend/src/services/assets.js:1514,2156,2437; backend/test/assetsDomain.unit.test.js:139,147,165,196,364,377.

### Dynamic schema is a first-class product, not a generic static form

Type policies choose serialized/quantity tracking; return-required/optional/non-returnable; acknowledgment-required/optional/not-required. Schemas have draft/preview/publish and immutable published versions. Contexts are asset_details, issue_handover, return_inspection, incident_replacement. Fields/options use stable IDs and immutable key/type/scope after publication; retiring is different from deleting. Draft type policy must not affect the live published type until publish.

Field families: short/long text, integer, decimal, INR currency, boolean, date/datetime, single/multi-select, image, private document. Per-field help, placeholder, required/default/range/precision/format/unique/file limits, list/filter/search/export flags, visibility and employee-input capability matter. Conditional show/require rules have safe earlier same-scope dependencies, nested all/any and operator restrictions; no executable expressions. Hidden/private fields must not leak into display, export, filter catalog or attachments.

Issue fields use the current published schema. Historical return/incident fields use the assignment's frozen schema. Replacement needs distinct old-return and new-issue schemas. Submitted rendered version IDs plus expected revisions protect against stale UI. On schema conflict, preserve entered data, load the current version and explicitly reconcile; never silently discard or submit keys from a new schema.

Evidence: app/lib/models/asset_management.dart:8,16,31,389,461,612,745; app/lib/widgets/asset_type_builder.dart:32,125,189,241,266; app/lib/widgets/asset_record_sheets.dart:1099,1114; backend/src/services/assetSchemas.js:6,10,17,20; backend/test/assetSchemas.unit.test.js:82,96,125,148,181,259,411,465,529; backend/test/assetSchemaDrift.test.js:94,111,124,158,183,210,253,287,321,382.

### Custody lifecycle

Batch issue is atomic. Serialized quantity is exactly one, no second open assignment; quantity tracking supports three-decimal quantities and adequate on-hand stock. Current asset schema must be published and aligned before issue. Required acknowledgment produces pending_acknowledgement; acknowledge -> active; dispute -> return_pending with evidence text.

Direct return inspects against frozen schema and updates stock and custody together; employee-keeps requires a reason. Transfer closes old custody and creates new employee custody. Replacement atomically handles old assignment, old asset and replacement asset with all three expected revisions and two schema contexts. Retirement, stock adjustments and repair completion are separate operations. Repair completion needs proof-linked prior repair history; a generic in_repair -> available edit or generic positive stock adjustment cannot bypass repair reconciliation.

Employee requests (return, repair, incident, replacement) are own-assignment workflows: pending -> approved/rejected, own pending cancellation -> cancelled, approved -> fulfilled. Duplicate same-type open requests are blocked. Approval is not physical completion: return/replacement request cannot be fulfilled until its lifecycle action closes the assignment.

Recoveries are proposed -> acknowledged/disputed by employee -> approved/waived by administrator. Standard approval needs acknowledgment; only owner can override with documented reason. Waiver needs reason. Money uses canonical two decimals. Settlement can allocate eligible approved outstanding recovery after other deductions, never make net negative, and retains immutable snapshots; this is a payroll dependency, not a front-end subtotal.

Evidence: backend/src/services/assets.js:70,80,88,128,152,1605,1730,1776,1870,1956,2257,2352,2378,2407,2539,2558,2589; app/lib/services/asset_api.dart:554,582,599,622,643,731,755,766,783,839,875,892. Inspected tests: assetsDomain.unit.test.js:9,23,47,69,85,415,435,461,475; assetRepairComplete.test.js:90,144,157,171,184,200; assetFnf.test.js:14,36,46,75,87.

### Attachments, labels and imports

Attachments use presign/upload/confirm and authorized download/delete. Fields are bound to immutable published schemas and entity ownership; pending unclaimed attachments can only be consumed by their uploader. Private visibility applies through lifecycle-event links and quantity-asset custodians too.

Asset import has create/upload -> mapping -> preview -> finalize, unlike employee import. Preview/finalize bind exact bytes by hash and schema version, reject duplicate targets, validate field IDs/options, and finalize atomically. History and error CSV remain accessible. Undo is a guarded 24-hour operation, denied after assignments or post-opening stock movements; it is not unrestricted destructive rollback. Labels export PDF; CSV export retains server scope/custom-field visibility and formula safety.

Evidence: app/lib/services/asset_api.dart:927,947,961,978,985,989,1007,1018,1026,1040,1045,1050,1062; backend/src/routes/assetImports.js:342,364,402,457,545,599,612; backend/src/routes/assetLabels.js:16; backend/test/assetAttachments.unit.test.js:38,51,70,97,105,126,142,161; backend/test/assetImportRows.test.js:29,46,58,69,78,90,102.

## 7. Workforce reports

Routes: /app/reports plus daily-punch, working-hours, leave-taken, corrections, overtime. Read/export owner/admin/manager, with manager forced own branch; branchless manager has explicit error. Common contract: real calendar dates, ordered inclusive range <=62 days, optional branch/employee, exact server page/count, supported surface-specific search/filters, and whole filtered CSV. Unsupported filters should not be silently accepted.

Each report has a different row grain:
- Daily punch: attendance record/day.
- Working hours: employee aggregates and server totals.
- Leave taken: employee x leave type for approved requests overlapping the window; it sums the entire request's total_days, not a prorated window intersection.
- Corrections: reason category/outcome aggregate, not request detail.
- Overtime: employee minutes/hours; current route returns cost:null and cost_available:false even though payroll has OT calculations. Do not invent a rate or imply report cost is available.

Full scoped leave-type options cannot come from the current page. When an emptied later page has no rows, server probes the first page to retain total and let the client clamp. Export must use the same filters and source meaning as the table, without page limit. Evidence: app/lib/services/reports_api.dart:10,97,137,177,217,235,275; app/lib/pages/app/reports/hr_report_scaffold.dart:242,264,415,432,570,609; backend/src/routes/reports.js:631,837,933,977,1024,1094,1196,1235,1268; backend/test/reports.test.js:251,264,270,284,292,304,314,323,338. Cross-checked with the reporting audit agent.

## Concrete inspection findings to resolve before functional sign-off

1. **Asset employee eligibility is inconsistent between UI and backend helper.** UI issue/transfer pickers select active non-owner employees; backend loadEmployee only verifies tenant/id, with no is_active or role predicate. Do not claim the active/non-owner restriction is server enforced. Resolve intended eligibility and add corresponding tests before using it as a redesigned contract. Evidence: app/lib/widgets/employee_assets_panel.dart:53; app/lib/widgets/asset_assignment_admin_sheet.dart:264; backend/src/services/assets.js:314.
2. **Employee form option completeness/failure is weak.** Branch, department, designation, shift and reporting-person loaders request one page of 200, although complete-list services exist. Several catches silently replace failed data with No branch/No department or a hidden picker. Redesign must distinguish loading/error/no selection and decide paginated search or complete scoped catalogs. Evidence: app/lib/pages/app/user_form_page.dart:129,157,170,193,202; app/lib/services/user_api.dart:205.
3. **Employee-detail comments imply self visibility while the actual GET is manager-tier.** Do not broaden access based on Flutter comments. Route guard and backend permission are authoritative unless deliberately changed. Evidence: app/lib/pages/app/user_detail_page.dart:87; backend/src/routes/users.js:488.
4. **Report semantics cannot be guessed from labels.** Leave-taken overlap sums full request days; OT monetary cost is unavailable in the report route; org current-day absence is deliberately Not yet. These are concrete data meanings, not merely copy decisions. Evidence: backend/src/routes/reports.js:1024,837; backend/src/routes/dashboard.js:144.
5. **Biometric enrollment and native Web tracking are not available contracts.** Permission toggles do not create enrollment data; null biometric KPI and Android-only collector remain honest capability limits. Evidence: backend/src/routes/dashboard.js:361; app/lib/services/movement_tracker.dart:310.
6. **Imports and approvals are not interchangeable patterns.** Employee import is immediate partial create while asset import is preview/finalize; leave is single-tier while corrections are two-tier; asset approved request is not fulfilled. Shared visual primitives may be reused, but these workflow semantics must remain distinct.

## Verification and redesign dependencies

Inspected tests establish intended assertions, not a passed test result. No tests were run in this audit and no DB fixtures were created. Unverified runtime work remains: Android permissions/background/process death/account switch/final drain, browser date/time and file downloads, network/offline punch reconciliation, 207 retry UX, exact role/branch fixtures, migration-not-ready handling, attachment storage/presign, large-tenant option completeness, map freshness/continuity, schema-conflict preservation, and actual CSV/PDF contents in both platforms.

For redesign acceptance, use role x ownership/branch x state x platform cases. Keep critical server transitions in business services; change presentation and navigation without reimplementing payroll or geofence math. Every sheet/dialog/form has explicit pending/submitting/error/conflict/success/cancel/back/dirty-state handling. Preserve stable record IDs, tab/deep-link context and full filtered export scope. Static audit evidence is sufficient to write the next plan, not to certify production behavior.

