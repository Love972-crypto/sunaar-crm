/// In-app help content — a COMPILE-TIME map of nav-key → markdown article (§7.22.7).
///
/// Day-43 V1 is deliberately CLIENT-ONLY: NO `help_articles` table, NO `/v1/help` route,
/// NO migration. The topbar "?" action opens the article for the CURRENT page
/// (`AppShell.activeNav`); a key with no dedicated article falls back to `general`, so the
/// help drawer is NEVER blank (standing UI rule). Keys mirror the nav ids in `app_shell.dart`.
library;

const String _generalKey = 'general';

const Map<String, String> helpArticles = {
  // ── Full articles ──────────────────────────────────────────────────────────
  'leads': '''
# Leads

Your **Leads** inbox is every prospect in one place — from a first enquiry to a won customer.

## Add a lead
Tap **Add lead** (top right). Name is required. We de-duplicate by phone, so re-adding the **same** number merges into the existing lead — but a customer who messages from a **new** number can appear as a second lead you can merge.

## Find & filter
- **Search** by name, phone, or email.
- Filter by **stage**, **owner**, **source**, or the date a lead was added.

## Move a lead forward
Open a lead and change its **stage** as it progresses. A backward move (or any move to *Lost*) asks for a quick reason — that history is kept on the lead.

> Tip: industry-specific fields (budget, occasion, CIBIL…) appear under **Industry details** on the lead form once your workspace template is set.
''',
  'pipeline': '''
# Pipeline

The **Pipeline** board shows your leads as cards in columns, one per stage — a visual snapshot of where every deal stands.

## Work the board
- **Drag** a card to a new column to move that lead's stage.
- Each column shows its **count** and the leads waiting there.
- Use the filters to focus on one owner, source, or date range.

## Stages
Your stages come from your industry template (e.g. *Inquiry → Site Visit → Negotiation → Won*). The board reads the lead's lifecycle stage.

> Tip: a lead that sits too long in a stage is surfaced by the SLA nudge so nothing goes cold.
''',
  'tasks': '''
# Tasks

**Tasks** are your follow-ups — calls, site visits, reminders — attached to a lead or standalone.

- Add a task with a **due date**; you'll get a reminder before it's due.
- Mark a task **done** when complete. Overdue tasks are highlighted.
''',
  // ── Concise stubs (every nav key resolves — never a blank drawer) ───────────
  'source-performance': '''
# Source performance

See which lead **source** actually produces business — leads captured → how many became **won**, with the conversion %.

- **First-touch**: each lead is credited to the source that *originally* created it, so this can differ from the inbox chip (which shows the latest touch).
- **Conversion** reflects a lead's **current** status, so a past period can rise over time as older leads close.
- **Won value** appears only once you record deal values on your won leads.
- Pick any **date range** — it defaults to the last 90 days.
''',
  'calls': '''
# Call logs

Your calls for one selected day — today by default. Tap the **date pill** above the search bar to pick any older date; older days also pull your synced history from Anvatrix, so calls this phone no longer holds (a reinstall or a new phone) appear as **Synced** rows with their uploaded recordings playable.

- Grant **Call log** access to load local metadata.
- The **Sync settings** button in the header opens device-sync setup any time: recording folder, battery, and Auto-start.
- Set **Battery** to unrestricted so background sync is not paused by Android.
- On OEMs like Xiaomi, OPPO, Vivo, Realme and Honor, turn on **Auto-start** (the exact menu varies by phone — the setup guide has per-device buttons) so background sync isn't killed.
- Search by name or number, and filter by call type, duration, recording, or lead state.
- Use **Sync calls** to send the device's scan window to the backend. Known numbers link to existing leads; unknown incoming/outgoing numbers create `call_log_unknown` leads.
- Recording-folder access is shown separately. If your workspace requires disclosure, recordings must be at least 3 seconds and include disclosure proof before upload.

Private numbers and missed unknown calls are logged without creating leads.
''',
  'dashboard': '''
# Dashboard

A snapshot of your workspace: new leads, pipeline value, tasks due, and recent activity. Use it as your daily starting point. Tap any stat to jump to the full list.
''',
  'branches': '''
# Branches

**Branches** are your offices/locations. Add a branch, then assign users and leads to it. Managers see their branch; admins see all. (Manager-tier and above.)
''',
  'users': '''
# Users

Invite teammates and set each one's **role** (super admin, admin, branch manager, agent). Roles control what each person can see and do. Resend an invite from a pending user's page.
''',
  'departments': '''
# Departments

Group users into **departments** within a branch for cleaner org structure and reporting. (Manager-tier and above.)
''',
  'designations': '''
# Designations

**Designations** are job titles within a department (e.g. *Sales Executive*). Assign them to users to reflect your org hierarchy. (Manager-tier and above.)
''',
  'shifts': '''
# Shifts

Define **work shifts** (timings, working days, late-fine rules) used by attendance. Assign a shift to users. (Manager-tier and above.)
''',
  'billing': '''
# Billing

See your current **plan**, usage, and invoices. Upgrade or change plan anytime — your data is never touched. GST invoices are emailed on each charge. (Admin-tier.)
''',
  'settings': '''
# Settings

Your workspace **name**, **timezone**, **working days**, and brand **logo**. Per-user notification preferences (mute events, quiet hours) live here too.

Admins can also configure the **Recording disclosure** preamble used before call recordings are uploaded. Loan DSA, Collection NBFC, and Insurance workspaces require this preamble.
''',
  'crm-settings': '''
# CRM Settings

Use this hub for CRM-specific setup instead of searching through general Settings.

- **Custom fields** controls the extra information captured on lead forms.
- **Automations** runs follow-up rules when CRM events happen.
- **Lead import** and **Import history** bring existing customer data into CRM and show previous batches.
- **Bounced emails** keeps invalid addresses out of future sends.
- **WhatsApp templates** manages approved outbound message templates.
- **Recording disclosure** and **Device call sync** configure compliant call-log and recording upload.

Open the tile for the job you need. General workspace, security, billing, and HR settings remain under **Settings**.
''',
  'social-inbox': '''
# Social Inbox

Read and reply to connected Facebook and Instagram conversations in one CRM queue.

- Use **Filters** to narrow by platform, unread state, or assignment.
- Open a conversation to read its history, reply, like supported messages, or mark it read.
- If a connection has expired, ask an admin to reconnect it from **Integration**.

Only CRM-enabled users can open this page. The inbox never exposes a channel that is not connected to the workspace.
''',
  // ── HRMS: attendance ────────────────────────────────────────────────────────
  'attendance': '''
# Attendance

Track who's in, on leave, or absent — per branch, per day.

## Punching in & out
Staff punch from the mobile app; a punch is stamped with time and (if enabled) location. A shift with a **split** (a lunch break) records segments. Forgot to punch out? The row is auto-closed to an **unpaid, correction-needed** state at the next branch midnight — never a fake time.

## The register & corrections
The **register** is the day's roster. A wrong or missing punch is fixed through a **correction request**: the employee raises it, a manager reviews, an admin (or super admin) gives final sign-off. Nothing money-affecting changes without that chain.

> Shifts, weekly-offs, and late-fine rules are set under **Shifts**; holidays under **Holidays**.
''',
  // ── HRMS: leave ─────────────────────────────────────────────────────────────
  'leave': '''
# Leave

Apply for leave, track balances, and approve your team's requests.

## Balances & accrual
Each leave type has its own balance. **Earned leave accrues monthly**; some types are unpaid with no cap. Your current balance shows before you apply.

## Applying & approving
Pick the type and dates, add a reason, submit. Your manager approves or declines — you're notified either way. Managers see a **queue** of pending requests for their branch.

> Holidays (branch calendar) don't consume leave.
''',
  'movement': '''
# Live Tracking

Live Tracking keeps approved field trips in one workflow: request, approval, consented GPS tracking, completion, review, and reporting.

## Employee flow
- **My trips** shows your requests and current trip state.
- A manager must approve the request before tracking can start.
- Starting a trip asks for explicit location consent. You can stop sharing by completing the trip; the saved trail remains part of the work record.

## Manager flow
- **Approvals** is the pending decision queue.
- **Live map** shows only actively tracked, approved trips and the last successful position time.
- **Trip reports** provides searchable history and date-scoped export.

## Settings and privacy
Tracking settings control collection interval, allowed distance, retention, and review behavior. Access is role-gated: employees see their own trips; managers see eligible teams/branches; configuration is admin-only. If a location is stale or permission is unavailable, the UI says so instead of implying live data.
''',
  // ── HRMS: payroll ───────────────────────────────────────────────────────────
  'payroll': '''
# Payroll

Run monthly or daily-rate payroll from attendance, effective employee compensation, assigned leave/off entitlement, and statutory rules.

## The run
A **payroll run** starts as a **draft**, is recomputed from the period's attendance + each employee's effective Compensation record + resolved Payroll Group, then **finalized** (numbers freeze) and **paid**. Payslips generate from those frozen figures and never change afterward.

Use **Payroll setup** in the Run payroll header as the single workflow map for employee pay, payroll policy, leave/flexible-off assignments, statutory rules, recoveries, settlements, and finalized history.

## What feeds it
- **Employee 360 → Compensation** — the only normal place to set monthly salary or daily rate; changes create effective versions.
- **Leave Types → Assign employees** — gives one employee or a bulk selection the recurring monthly leave/flexible-off amount payroll uses.
- **Payroll groups** — the reusable building blocks (earning/deduction heads, divisor, off-day and statutory rules).
- **Loans / advances** & **arrears** — recovered from the run automatically.

> Full-&-Final (**FnF**) settles a leaving employee separately, accelerating any outstanding loan. (Admin-tier for money actions; managers can read.)
''',
  // ── CRM reports ─────────────────────────────────────────────────────────────
  'crm-reports': '''
# Reports

Understand your funnel, team, and sources with built-in reports.

- **Funnel** — conversion from lead to won, by lifecycle stage.
- **Agent productivity** — activity and outcomes per person.
- **Source performance** — which channels bring the best leads (ROI).
- **SLA** — where leads wait too long.

Export any report as **CSV** or **PDF**; schedule a report to email itself on a cadence. (Admin-tier.)
''',
  // ── Incentives (20-Dec-2026) ────────────────────────────────────────────────
  // ── Performance (21-Dec-2026) ──────────────────────────────────────────
  'crm-performance': '''
# Performance

Who is working their leads, and which leads nobody has connected yet.

- **Connected** — the lead has at least one call that was picked up (talk time above zero).
- **Never called** — an open lead with no outgoing call at all.
- **Called, not picked** — the lead was dialled but nobody ever answered.
- **First call / follow-up call** — a call to a lead for the first time, or to a lead that was already called on an earlier day.

**Leaderboard** (owner and admin) ranks the CRM team for a month by the bills that counted for incentive, with calls, connected calls, talk time and follow-ups done. **Daily report** shows one day per person — new leads and how many were called, follow-ups due and done — and downloads as CSV. Tap a person to open their dashboard; from there **See never called** opens exactly those leads so they can be reassigned.

A CRM user sees **My performance** — only their own dashboard.
''',
  'incentives': '''
# Incentives

What each CRM user earns on the bills they converted, one month at a time. The owner and admins see everyone; a CRM user sees **My incentive** — only their own bills and amount.

- **A bill is a customer** — showroom code + Customer ID. Each customer counts once, for all time; the entry made first is the one that counts.
- **Split bills** — bills of the same customer within a day or two are added together.
- **Big bill** — a large total counts as 2 or 3 bills.
- **Slab** — the month's bill count picks one rate, paid on every bill of that month.
- **Kitty** earns no incentive.

Every entry of the month is listed with why it counted (**Counted**) or was left out (**Split bill**, **Duplicate**). Tap a person to see only their entries.

**Rules** (owner and admin) changes the big-bill amounts, the rate per bill and the showroom-bill settings. **Conversion CSV** (owner and admin) downloads every conversion entered between two dates.

**From the start month set in Rules**, bills come from the showroom billing by themselves and only the month of a customer's first purchase counts: every bill of that month is added together, and purchases in later months show as **Later month**.
''',
  // ── Showroom bills + Calling (23-Dec-2026) ─────────────────────────────────────
  'erp-bills': '''
# Showroom bills

Every bill made in the showroom billing, and whose account it went on. Owner and admin only.

A bill is put on a CRM person **by itself** when all of this is true:

- a lead in the CRM has the bill's mobile number;
- the CRM person who holds that lead had a **connected call** with that number on or before the bill date;
- the customer had **never bought before** that first conversation;
- it is a real sale above zero (not an advance, not fully returned).

Every other bill shows the reason: **No call before bill**, **Old customer**, **Later month**, **No lead**, **No usable number**, **Not a sale**.

Open a bill to **Put on a lead**, **Take this bill off**, or **Hand back to the rules**. A hand decision needs a reason, shows a lock, and is left alone by the automatic rules until it is handed back.
''',
  'calling': '''
# Calling

Three calling lists, made by the system every morning from the showroom billing:

- **Thank you** — everyone who bought yesterday. One call per customer, however many bills.
- **Birthday / anniversary** — customers whose day is today.
- **Kitty instalment** — customers with an instalment pending this month; the most pending first.

Tap **Call**, then **Result** to record how it went. Whether the call was made and picked up is read from your phone's call log by itself.

Owner and admin: **Who calls what** ticks the calling each person does — the list is shared equally among them — and **Give to** moves one call to somebody else. The **Calling report** is a tab of Team performance.
''',
  // ── Calls: reliability ──────────────────────────────────────────────────────
  'sync-health': '''
# Call sync & recordings

Anvatrix logs your team's calls and (where enabled) attaches their phone's own recordings.

Anvatrix does **not** record calls itself — it reads the recordings your phone already makes, on the office SIM, and uploads them. **Sync health** shows what's synced, pending, or stuck, and how much recording storage you're using. A call shows a **play** button only once its recording is confirmed uploaded.

> Recording is gated by the office SIM and, for regulated workspaces, a disclosure preamble.
''',
  // ── Integrations hub ────────────────────────────────────────────────────────
  'integrations': '''
# Integrations

Connect the channels your leads come from.

- **WhatsApp** — connect your number (Meta Cloud API) to message leads, send approved templates, and auto-create a lead from an inbound message within the 24-hour service window.
- **Facebook / Instagram** — one-click connect to pull in Lead Ads.
- **Google Sheets** — sync a sheet of leads in (and status back out).
- **Website forms** & **lead webhooks** — capture leads from your own site or any tool.

Each connector has its own setup page with step-by-step guidance.
''',
  'assets': '''
# Asset Management

Track company property from stock to employee custody and final clearance.

## Workspaces
- **Register** shows serialized items and quantity-based stock, availability, branch and status.
- **Assignments** shows current and historical handovers. A pending handover becomes active after employee acknowledgement.
- **Requests** is the approval and fulfilment queue for returns, repair, incidents and replacements.
- **Types & Fields** lets admins define an asset type and its Asset Details, Issue, Return and Incident fields. Save a draft, review the impact, then publish it; published history stays immutable.

## Safe lifecycle actions
Issue, transfer, return and replacement update stock and custody together. Replacement also records what happened to the old item and can open a recovery proposal. If a revision or schema changed while you were entering data, Anvatrix keeps your values visible so you can review and retry.

## Import, export and labels
Import one published asset type at a time and resolve every blocking preview error before finalizing. Export includes all matching records, not only the visible page. QR labels are available only for serialized assets; the code itself does not grant access.

> Managers see their own branch read-only. Recovery amounts and admin-only fields are never sent to them.
''',
  'my-assets': '''
# My Assets

See the company items currently assigned to you and their handover, return and request history.

- **Acknowledge** a correct handover, or report that it arrived damaged/incorrect.
- Request a **return, repair or replacement** and attach evidence when the form asks for it.
- Track the decision and fulfilment separately; an approved replacement may still wait for stock.
- Review an asset recovery proposal and **acknowledge or dispute** it.

Only employee-visible fields appear here. Contact your admin if an item or history entry is incorrect.
''',
  // ── Fallback (never removed) ────────────────────────────────────────────────
  _generalKey: '''
# Help

Welcome to **Anvatrix** 👋

- Use the left **navigation** to move between Leads, Pipeline, Tasks, and your team settings.
- The **"?"** on any page opens help for that page.
- The **🔔 bell** (top right) shows your notifications.

Need a hand? Email **admin@anvatrix.org** and we'll help you out.
''',
};

/// Alias map — several related nav ids share ONE well-written article instead of
/// stubbing 40 near-duplicates (quality over count). Keys are nav ids; values are
/// an article key present in [helpArticles].
const Map<String, String> helpAliases = {
  // Attendance suite → the attendance article
  'attendance-register': 'attendance',
  'my-attendance': 'attendance',
  'punch': 'attendance',
  'corrections-queue': 'attendance',
  'pending-corrections': 'attendance',
  'my-corrections': 'attendance',
  'holidays': 'attendance',
  'attendance-permissions': 'attendance',
  // Leave suite → the leave article
  'leave-balances': 'leave',
  'leave-balance-summary': 'leave',
  'leave-history': 'leave',
  'leave-queue': 'leave',
  'leave-approval': 'leave',
  'leave-types': 'leave',
  'hr-policy': 'leave',
  // Live Tracking suite → the movement article
  'movement-settings': 'movement',
  'movement-my': 'movement',
  'movement-queue': 'movement',
  'movement-live': 'movement',
  'movement-reports': 'movement',
  // Payroll suite → the payroll article
  'payroll-overview': 'payroll',
  'payroll-groups': 'payroll',
  'process-payroll': 'payroll',
  'finalized-payroll': 'payroll',
  'my-payslips': 'payroll',
  'loan-advance': 'payroll',
  'arrears': 'payroll',
  'fnf': 'payroll',
  // Reports suite → the reports article
  'reports': 'crm-reports',
  'source-performance': 'crm-reports',
  'call-report': 'crm-reports',
  'report-schedules': 'crm-reports',
  'custom-reports': 'crm-reports',
  // Calls → the sync-health article
  'calls': 'sync-health',
  'coaching-queue': 'sync-health',
  // Integrations suite → the integrations article
  'whatsapp-connect': 'integrations',
  'whatsapp-templates': 'integrations',
  'whatsapp-broadcasts': 'integrations',
  'wa-usage': 'integrations',
  'facebook-connect': 'integrations',
  'instagram-connect': 'integrations',
  'google-sheets-connect': 'integrations',
  'website-forms': 'integrations',
  'lead-webhooks': 'integrations',
  'connected-webhooks': 'integrations',
  // Org config → their nearest article
  'branches': 'users',
  'org-overview': 'users',
  'usage': 'billing',
};

/// Nav ids that INTENTIONALLY use the `general` fallback (config/utility pages where
/// a bespoke article would add no value). Listed explicitly so the coverage test can
/// tell a deliberate fallback from a forgotten one.
const Set<String> kGeneralFallbackNavIds = {
  'dashboard',
  'custom-fields',
  'audit-log',
  'security',
  'sso',
  'sso-config',
  'email-suppression',
  'data-export',
  'dpdp',
  'dpdp-dsr',
  'import-leads',
  'import-history',
  'consent-import',
  'automations',
  'automation-runs',
  'embed-manager',
};

/// The markdown article for [navKey] — resolves aliases first, then a direct key,
/// then the `general` fallback. NEVER null, so the help drawer always has content.
String helpArticleFor(String? navKey) {
  if (navKey == null) return helpArticles[_generalKey]!;
  final resolved = helpAliases[navKey] ?? navKey;
  return helpArticles[resolved] ?? helpArticles[_generalKey]!;
}
