# Anvatrix redesign — pehle yeh padhein

22 September 2026. **Haan, supplied Claude Design direction mein app ko rebuild karna feasible hai.** Source review ke baad yeh sirf theme replacement nahi, shared components + real workflows + safe module rollout ka project hai.

Is review mein app ke **56 capabilities, 127 declared routes aur 113 routed page widgets** ka functional map banaya gaya. Har capability ke liye journey, permissions, critical states, source evidence aur unverified runtime work recorded hai. Machine check mein 56/56 coverage, zero missing/duplicate IDs aur zero invalid evidence paths/lines mile.

Yeh static code/domain review aur targeted test evidence hai. Har screen ko real device par chala kar, har integration ya financial action perform karke production certification nahi ki gayi. Woh detailed execution plan ke acceptance gates hain.

## Aapko kya mila

| Document | Isme kya milega |
|---|---|
| [Complete 0-to-end execution plan](06-REDESIGN-EXECUTION-PLAN.md) | Phase 0 se W10 tak delivery order; exact capability ownership; per-screen packets; tests; live rollout; historical output protection; final completion criteria |
| [Design package and migration review](05-design-source-and-migration.md) | Base/update precedence, missing component contracts, design sample defects, font/responsive requirements, old/new coexistence |
| [Identity, Settings and governance](01-platform-auth-settings-security.md) | Boot/login/OTP/SSO, onboarding, account/workspace, sessions, notifications, offline queue, security/audit/export/erasure |
| [CRM, calls, AI and integrations](02-crm-communications-automation.md) | Leads/tasks/pipeline, WhatsApp/FB/IG, calls/recordings, AI/knowledge, automation, connectors/webhooks/imports |
| [Workforce, people and assets](03-workforce-people-assets.md) | Punch/corrections/leave, trips/maps/native lifecycle, employee/org/policy and asset schema/custody/recovery |
| [Money, reports and public outputs](04-money-reports-public.md) | Payroll/loans/arrears/FnF, billing, reports/schedules/embed, public/legal, PDF/email/server HTML/external snippets |
| [Screen-by-screen route spreadsheet](route-capability-map.csv) | Har route ka capability, page source, navigation ID aur permitted persona mapping |
| [Machine-readable application inventory](application-inventory.json) | Import relationships, page sources, overlays/API discovery and source hashes |
| [Coverage verification](coverage-check.json) | 56 capability evidence records and completeness results |

## Application ki complete picture

| Area | Actual functional scope |
|---|---|
| Entry/account | Signup wizard/OTP/consent, login/SSO/reset/verification, onboarding, session restore/logout, settings, branding/documents, notifications |
| Daily workforce | Punch/break/end-day, attendance/history/register, corrections, leave/balances, trip requests/execution/approvals, live/history maps |
| Organisation | Employee directory/invites/import/360, branches, departments/designations, shifts, leave assignments, holidays, HR/movement/attendance policy |
| Assets | Dynamic versioned schemas, stock/register, issue/acknowledge/dispute, transfer/return/replacement/repair, employee requests and recoveries, imports/labels |
| Revenue | Lead ingestion/list/create/edit/profile, pipeline stages, tasks/follow-ups, consent, sales overview |
| Communications | Android device calls, recording/upload/playback, coaching/sync health/reports, WhatsApp conversations/templates/broadcasts, Facebook/Instagram inbox |
| Configuration/automation | Custom fields, AI agents/knowledge/budgets, structured automation/runs, email suppression, OAuth connections, Sheets, forms and incoming/outgoing webhooks |
| Money | Compensation/payroll groups, draft/recompute/finalize/paid, payslips, loans/arrears/FnF/assets dependency, subscriptions/usage and invoices |
| Insight/governance | HR/sales/call reports, bounded custom reports, schedules/embed, audit, SSO/security, data-subject requests and asynchronous exports |
| External surfaces | Landing and bilingual legal pages, verification/reset/checkout/unsubscribe HTML, email, PDFs/CSV, pasted lead-form snippets, splash/icons/provider transitions |

## Deep review ki sabse important findings

1. **Punch out aur End day same nahi hain.** Break/resume recoverable hai; End day final closure hai. Queued punch ko recorded success nahi dikhana.
2. **Approvals ka ek universal flow nahi hai.** Corrections two-stage; leave single-stage; asset approval physical fulfillment nahi; trip approval native collection start nahi.
3. **Offline account switching needs a fix/reproducer.** Persisted generic queue mein originating tenant/user ownership nahi mila; shared Dio current session token lagata hai. Is finding ko W2 se pehle resolve karna hai.
4. **Permissions ki UI/backend parity har jagah same nahi hai.** Imports aur asset employee eligibility ke concrete mismatches mile. Money reads, social assignment scope aur scheduled-report recipients bhi apne rules follow karte hain.
5. **Customer conversation multi-wave hai.** Leads page W4, WhatsApp conversation/CallsTab W5; templates/connections/custom-field contracts W6-owned dependencies hain. Named adapters/pre-staged contracts ke bina early completion claim nahi hoga.
6. **Financial output historical hai.** Payslip regeneration old object replace kar sakta hai; finalized_at reopen par badalta hai. Historical renderer selection aur publication policy explicitly resolve hongi.
7. **WhatsApp billing wording aur cost writer disagree karte hain.** Delivered-message label ke saath conversation-based cost calculation mila. UI copy approve karne se pehle unit reconcile karni hogi; review ne charges nahi badle.
8. **Sample components production-ready proof nahi hain.** Compact number formatter, repeated-label selection, date validation, chart data limits aur dialog focus ke issues ko port se pehle address karna hai.
9. **Reports ko same filters/exports nahi milte.** HR/call server exports full matching scope hain; custom report/SLA returned-data caps hain; OT report cost unavailable hai.
10. **Theme se bahar bhi UI hai.** Root overlays, native setup, server emails/HTML/PDF, externally copied snippets aur web release assets ko separate ownership chahiye.

Inke saath plan mein total 17 decision/risk entries hain. Yeh all-app security audit ya confirmed production incident list nahi hai; har entry apni evidence/verification boundary batati hai.

## Recommended delivery sequence

Baseline/source freeze → foundation/interaction contract → W0 coexistence pilot → W1 entry/shell/settings → W2 daily workforce → W3 organisation/assets → W4 CRM → W5 calls/conversations → W6 integrations/AI/automation → W7 money → W8 reports → W9 governance/public/output completion → W10 verified retirement.

Independent design aur fixture work parallel ho sakta hai. Live cutover dependencies ke baad hi hoga. Primary capability wave aur actual sub-surface completion alag track honge. Build-time registry use hogi; remote rollout system introduce nahi hoga.

## Verification jo abhi ki gayi

- Existing Flutter suites: offline queue, session idle guard, governance router, contextual Back and OAuth URL cleanup — **32 passed**.
- `npm run gates` — current **10 programme gates passed**. Output still has historical exemptions/baselines; yeh new Claude design ka approval nahi hai.
- Route/capability inventory — **127/127 routes mapped**, all 113 widgets have source locations; **56/56 evidence coverage**.
- Wave plan — **56 IDs assigned exactly once as primary ownership**. Sub-surface dependencies remain explicit.
- 3 non-routed page-class candidates classified: old SignupPage is redirected/unreachable via router; DepartmentFormPage and DesignationFormPage are active imperative dialogs in `sheets.dart:144–156`.

No application/business code, database, signing configuration, external service or live deployment was changed by this review. New files are audit/plan artifacts and the inline scope explorer. Existing user work was preserved.

## Reproduce the report checks

From repository root:

```powershell
node docs/reviews/2026-09-22-ui-redesign/build-audit-inventory.mjs --require-coverage
node docs/reviews/2026-09-22-ui-redesign/check-plan-completeness.mjs
npm run gates
```

Focused tests (no live backend; the queue test uses fake transport):

```powershell
cd app
flutter test test/offline_queue_test.dart test/session_idle_guard_test.dart test/governance_router_test.dart test/contextual_back_navigation_test.dart test/oauth_url_cleanup_policy_test.dart --reporter expanded
```

**Agla implementation batch clearly defined hai:** baseline/source governance, critical contract decisions, full token/component normalization, aur isolated W0 pilot. Production screens ka mass rewrite first step nahi hai.
