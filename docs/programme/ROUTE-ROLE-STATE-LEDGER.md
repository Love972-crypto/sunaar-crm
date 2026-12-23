# Route x Role x Action x State Ledger (G1)

> **Generated — do not hand-edit.** Produced by `node tools/build-route-ledger.mjs` from
> `app/lib/core/router.dart` and `app/lib/pages/app/app_shell.dart`. Machine-readable
> companion: `docs/programme/route-ledger.json`. Re-run and diff after any router change.
>
> **Functional authority only.** This ledger records what the repository enforces:
> routes, guards, role reachability, nav placement and data contracts. It makes **no**
> visual claim — Figma is the sole visual authority
> (`FIGMA-SOURCE-MANIFEST.md`).

## 1. Method

Every reachability cell is computed by an evaluator that mirrors the `redirect` guard in
`app/lib/core/router.dart` **in declaration order** (go_router evaluates redirects
sequentially, not longest-prefix). The evaluator is the `guard()` function in
`tools/build-route-ledger.mjs`; when a guard changes, the ledger changes with it.

Legend: **Y** renders · **A**¹ Android app only · **W**² web only ·
**⇢ /path** guard redirects there.

¹ `/app/calls` reads the device call log via a MethodChannel, so it is Android-only.
² `/app/calls/report` is open to a plain agent on web only (owner rule 22-Jul-2026).

## 2. Personas

The product has 4 roles (`super_admin`, `admin`, `manager`, `user`) crossed with the
tenant `is_crm_user` flag. `super_admin` is exempt from the CRM boundary, so **7 personas**
are behaviourally distinct — every design gate must cover all 7, not 4.

| Persona | Role | `is_crm_user` | Landing route |
|---|---|---|---|
| signed out | — | — | `/login` |
| super_admin (owner) | `super_admin` | n/a (exempt) | `/app/org` |
| admin - CRM | `admin` | true | `/app/attendance` |
| admin - HR-only | `admin` | false | `/app/attendance` |
| manager - CRM | `manager` | true | `/app/attendance` |
| manager - HR-only | `manager` | false | `/app/attendance` |
| user - CRM | `user` | true | `/app/attendance` |
| user - HR-only | `user` | false | `/app/attendance` |

## 3. Coverage summary

**132 declared routes** (`GoRoute` count in `router.dart`).

| Persona | Routes reachable | Guarded away | Coverage |
|---|---:|---:|---:|
| signed out | 12 | 115 | 9% |
| super_admin (owner) | 118 | 9 | 93% |
| admin - CRM | 128 | -1 | 101% |
| admin - HR-only | 80 | 47 | 63% |
| manager - CRM | 75 | 52 | 59% |
| manager - HR-only | 53 | 74 | 42% |
| user - CRM | 45 | 82 | 35% |
| user - HR-only | 28 | 99 | 22% |

Sum of **authenticated** persona-route pairs to design and verify: **527**
(before breakpoint and state multipliers).

## 4. Deduplication (approved-baseline §02 ESTIMATION RULE)

Route declarations are **not** unique screens. Before any forecast is committed:

| Class | Count | Detail |
|---|---:|---|
| Declared routes | 132 | — |
| Alias / redirect-only (no page widget) | 4 | `/signup`, `/app/leave`, `/app/social/instagram-inbox`, `/app/settings/whatsapp-broadcasts` |
| Parameterised (`:id`) routes | 13 | `/app/attendance/corrections/:id`, `/app/leave/:id`, `/app/movement/:id`, `/app/crm-performance/user/:id`, `/embed/:token`, `/app/settings/automations/:id/edit`, `/app/branches/:id/edit`, `/app/branches/:id`, `/app/users/:id`, `/app/leads/:id/edit`, `/app/leads/:id/conversation`, `/app/leads/:id/consent`, `/app/leads/:id` |
| Distinct page widgets | 118 | the real screen-design unit |
| Page widgets serving >1 route | 11 | `PrivacyPage` (2), `TermsPage` (2), `SecurityPage` (2), `DpaPage` (2), `GrievancePage` (2), `AutomationFormPage` (2), `FacebookConnectPage` (2), `BranchFormPage` (2), `DepartmentsPage` (2), `DesignationsPage` (2), `LeadFormPage` (2) |
| `/app/*` routes with no nav destination | 51 | reached by deep link, in-page action or redirect only — each still needs a designed entry path |

**Design unit for the forecast: 118 distinct page widgets**, not 132 routes.
The 51 nav-less `/app/*` routes are the highest inventory risk: they have no
navigation affordance, so they are the easiest to miss in an IA-driven design pass.

## 5. Required state contract

approved-baseline §04 and §10 make exceptional conditions first-class. Every route inherits
the base state set for its surface family. A route is not "designed" until every listed state
has a named Figma variant at every applicable breakpoint.

| Surface family | Routes | Required states |
|---|---:|---|
| Input flow | 18 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · invalid · partial · submitting · retry · unsaved-changes · keyboard-open |
| Data operation | 42 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · no-results-after-filter · partial-page · bulk-selection · export-in-progress |
| Detail surface | 8 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · not-found · stale · related-empty |
| Entry & identity | 6 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · invalid-credentials · locked · expired-session · keyboard-open |
| Configuration | 23 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · invalid · saving · destructive-confirm |
| Content surface | 23 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · no-data-in-range · partial-data |
| Public embed | 1 | loading · skeleton · empty · error · offline · timeout · permission-denied · success · token-invalid · token-expired |
| Public & legal | 11 | loading · skeleton · empty · error · offline · timeout · permission-denied · success |

Applied to every route, additionally: **responsive** (desktop / tablet / mobile),
**text scale**, **long-content overflow**, **mobile keyboard-open**, and
**hidden vs disabled vs denied** permission treatment.

## 6. The ledger

| # | Route | Page widget | Surface family | Nav id | Anon | Owner | Adm-CRM | Adm-HR | Mgr-CRM | Mgr-HR | Usr-CRM | Usr-HR | Data contract (API services) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | `/splash` | SplashPage | Entry & identity | — | Y | Y | Y | Y | Y | Y | Y | Y | — |
| 2 | `/` | LandingPage | Public & legal | — | Y | ⇢ /app/org | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | — |
| 3 | `/login` | LoginPage | Entry & identity | — | Y | ⇢ /app/org | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | `auth_api`, `sso_api` |
| 4 | `/signup` | _(alias/redirect)_ | Entry & identity | — | Y | ⇢ /app/org | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | — |
| 5 | `/signup/wizard` | SignupWizardPage | Entry & identity | — | Y | ⇢ /app/org | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | `auth_api` |
| 6 | `/privacy` | PrivacyPage | Public & legal | — | Y | Y | Y | Y | Y | Y | Y | Y | — |
| 7 | `/terms` | TermsPage | Public & legal | — | Y | Y | Y | Y | Y | Y | Y | Y | — |
| 8 | `/security` | SecurityPage | Public & legal | — | Y | Y | Y | Y | Y | Y | Y | Y | — |
| 9 | `/dpa` | DpaPage | Public & legal | — | Y | Y | Y | Y | Y | Y | Y | Y | — |
| 10 | `/grievance` | GrievancePage | Public & legal | — | Y | Y | Y | Y | Y | Y | Y | Y | — |
| 11 | `/app/legal/privacy` | PrivacyPage | Public & legal | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | — |
| 12 | `/app/legal/terms` | TermsPage | Public & legal | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | — |
| 13 | `/app/legal/security` | SecurityPage | Public & legal | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | — |
| 14 | `/app/legal/dpa` | DpaPage | Public & legal | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | — |
| 15 | `/app/legal/grievance` | GrievancePage | Public & legal | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | — |
| 16 | `/app` | LeadInboxPage | Content surface | `leads` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api` |
| 17 | `/app/onboarding` | OnboardingTourPage | Entry & identity | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | `onboarding_api` |
| 18 | `/app/attendance` | PunchInOutPage | Data operation | `attendance` | ⇢ /login | ⇢ /app/org | Y | Y | Y | Y | Y | Y | `attendance_api` |
| 19 | `/app/attendance/history` | MyAttendancePage | Data operation | — | ⇢ /login | ⇢ /app/org | Y | Y | Y | Y | Y | Y | — |
| 20 | `/app/attendance/register` | AttendanceRegisterPage | Data operation | `attendance-register` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | `attendance_api`, `shift_api` |
| 21 | `/app/attendance/permissions` | AttendancePermissionsPage | Data operation | `attendance-permissions` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | `attendance_permissions_api`, `branch_api` |
| 22 | `/app/attendance/corrections` | MyCorrectionsHistoryPage | Data operation | — | ⇢ /login | ⇢ /app/attendance/corrections/queue | Y | Y | Y | Y | Y | Y | `attendance_api` |
| 23 | `/app/attendance/corrections/queue` | PendingCorrectionsQueuePage | Data operation | `corrections-queue` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/attendance/corrections | ⇢ /app/attendance/corrections | `attendance_api` |
| 24 | `/app/attendance/corrections/:id` | CorrectionDetailPage | Detail surface | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | `attendance_api` |
| 25 | `/app/leave` | _(alias/redirect)_ | Data operation | — | ⇢ /login | ⇢ /app/leave/queue | Y | Y | Y | Y | Y | Y | — |
| 26 | `/app/leave/balance` | LeaveBalancePage | Data operation | — | ⇢ /login | ⇢ /app/leave/queue | Y | Y | Y | Y | Y | Y | `leave_api` |
| 27 | `/app/leave/history` | LeaveHistoryPage | Data operation | `leave` | ⇢ /login | ⇢ /app/leave/queue | Y | Y | Y | Y | Y | Y | `leave_api` |
| 28 | `/app/leave/queue` | LeaveApprovalPage | Data operation | `leave-queue` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/leave/history | ⇢ /app/leave/history | `leave_api` |
| 29 | `/app/leave/balance-summary` | LeaveBalanceSummaryPage | Content surface | `leave-balances` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/leave/history | ⇢ /app/leave/history | `branch_api`, `leave_api` |
| 30 | `/app/leave/:id` | LeaveDetailPage | Detail surface | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | `leave_api` |
| 31 | `/app/holidays` | HolidayCalendarPage | Data operation | `holidays` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `branch_api`, `holiday_api` |
| 32 | `/app/my-payslips` | MyPayslipsPage | Data operation | `my-payslips` | ⇢ /login | ⇢ /app/org | Y | Y | Y | Y | Y | Y | `payslip_api` |
| 33 | `/app/dashboard` | DashboardPage | Content surface | `dashboard` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `dashboard_api`, `sync_health_api`, `task_api` |
| 34 | `/app/org` | OrgOverviewPage | Content surface | `org-overview` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | `dashboard_api` |
| 35 | `/app/hr-policy` | HrPolicyPage | Configuration | `hr-policy` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `config_api` |
| 36 | `/app/movement/my` | MyMovementPage | Data operation | `movement-my` | ⇢ /login | ⇢ /app/movement/queue | Y | Y | Y | Y | Y | Y | `movement_api` |
| 37 | `/app/movement/queue` | MovementQueuePage | Data operation | `movement-queue` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/movement/my | ⇢ /app/movement/my | `branch_api`, `movement_api` |
| 38 | `/app/movement/live` | MovementLivePage | Data operation | `movement-live` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/movement/my | ⇢ /app/movement/my | `branch_api`, `movement_api` |
| 39 | `/app/movement/history` | MovementHistoryPage | Data operation | `movement-reports` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/movement/my | ⇢ /app/movement/my | `branch_api`, `movement_api` |
| 40 | `/app/movement/settings` | MovementSettingsPage | Data operation | `movement-settings` | ⇢ /login | Y | Y | Y | ⇢ /app/movement/my | ⇢ /app/movement/my | ⇢ /app/movement/my | ⇢ /app/movement/my | `movement_api` |
| 41 | `/app/movement/:id` | MovementDetailPage | Detail surface | — | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | `attendance_api`, `movement_api` |
| 42 | `/app/leave-types` | LeaveTypesPage | Data operation | `leave-types` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `leave_type_api` |
| 43 | `/app/pipeline` | PipelinePage | Data operation | `pipeline` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api` |
| 44 | `/app/tasks` | TasksPage | Data operation | `tasks` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `task_api` |
| 45 | `/app/calls` | CallLogsPage | Data operation | `calls` | ⇢ /login | ⇢ /app/calls/sync-health | A¹ | ⇢ /app/attendance | A¹ | ⇢ /app/attendance | A¹ | ⇢ /app/attendance | `call_log_api`, `call_sync_api`, `customer_api`, `settings_api` |
| 46 | `/app/calls/sync-health` | SyncHealthPage | Data operation | `sync-health` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `sync_health_api` |
| 47 | `/app/calls/coaching-queue` | CoachingQueuePage | Data operation | `coaching-queue` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `call_log_api` |
| 48 | `/app/calls/report` | CallReportPage | Content surface | `call-report` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | W² | ⇢ /app/attendance | `call_log_api` |
| 49 | `/app/reports/source-performance` | SourcePerformancePage | Input flow | `source-performance` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `source_performance_api` |
| 50 | `/app/incentives` | IncentivesPage | Content surface | `incentives` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `incentive_api` |
| 51 | `/app/crm-performance` | CrmPerformancePage | Input flow | `crm-performance` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `crm_performance_api` |
| 52 | `/app/crm-performance/user/:id` | CrmUserPerformancePage | Input flow | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | — |
| 53 | `/app/erp-bills` | ErpBillsPage | Content surface | `erp-bills` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api`, `erp_api` |
| 54 | `/app/calling` | CallingPage | Content surface | `calling` | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | `calling_api` |
| 55 | `/app/reports/funnel` | FunnelReportPage | Content surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `funnel_api` |
| 56 | `/app/reports/crm` | CrmReportsPage | Content surface | `crm-reports` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | — |
| 57 | `/app/crm-settings` | CrmSettingsPage | Configuration | `crm-settings` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | — |
| 58 | `/app/reports/embed` | EmbedManagerPage | Content surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/reports/crm | ⇢ /app/attendance | ⇢ /app/reports/crm | ⇢ /app/attendance | `embed_api` |
| 59 | `/embed/:token` | EmbedViewPage | Public embed | — | Y | Y | Y | Y | Y | Y | Y | Y | `embed_api` |
| 60 | `/sso/callback` | SsoCallbackPage | Entry & identity | — | Y | Y | Y | Y | Y | Y | Y | Y | `sso_api` |
| 61 | `/app/reports/agent-productivity` | AgentProductivityReportPage | Content surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `agent_productivity_api` |
| 62 | `/app/reports/sla-breach` | SlaBreachReportPage | Content surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `sla_breach_api` |
| 63 | `/app/reports/schedules` | ReportSchedulesPage | Content surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `report_schedule_api`, `user_api` |
| 64 | `/app/reports/custom` | CustomReportsPage | Content surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `saved_report_api` |
| 65 | `/app/reports/daily-punch` | DailyPunchReportPage | Content surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `reports_api` |
| 66 | `/app/reports/working-hours` | WorkingHoursReportPage | Content surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `reports_api` |
| 67 | `/app/reports/leave-taken` | LeaveTakenReportPage | Content surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `reports_api` |
| 68 | `/app/reports/corrections` | CorrectionReportPage | Content surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `reports_api` |
| 69 | `/app/reports/overtime` | OvertimeReportPage | Content surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `reports_api` |
| 70 | `/app/reports` | ReportsPage | Content surface | `reports` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | — |
| 71 | `/app/whatsapp-broadcasts` | WhatsAppBroadcastPage | Configuration | `whatsapp-broadcasts` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | — |
| 72 | `/app/integrations` | IntegrationsPage | Configuration | `integrations` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | — |
| 73 | `/app/settings` | SettingsPage | Configuration | `settings` | ⇢ /login | Y | Y | Y | Y | Y | Y | Y | `notification_api`, `settings_api`, `user_api` |
| 74 | `/app/settings/custom-fields` | CustomFieldsPage | Configuration | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `custom_field_api` |
| 75 | `/app/settings/ai-agents` | AiAgentsPage | Configuration | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `ai_agent_api`, `whatsapp_template_api` |
| 76 | `/app/settings/security` | SecuritySettingsPage | Configuration | `security` | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `security_api` |
| 77 | `/app/settings/sso` | SsoConfigPage | Configuration | `sso` | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `sso_api` |
| 78 | `/app/settings/email-suppression` | EmailSuppressionPage | Data operation | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `email_suppression_api` |
| 79 | `/app/settings/whatsapp-templates` | TemplateManagementPage | Configuration | `whatsapp-templates` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `whatsapp_template_api` |
| 80 | `/app/settings/whatsapp-templates/new` | SubmitTemplatePage | Input flow | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `customer_api`, `upload_api`, `whatsapp_connect_api`, `whatsapp_template_api` |
| 81 | `/app/settings/automations` | WorkflowBuilderPage | Configuration | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `automation_api` |
| 82 | `/app/settings/automations/new` | AutomationFormPage | Input flow | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | — |
| 83 | `/app/settings/automations/runs` | AutomationRunsPage | Configuration | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | `automation_runs_api` |
| 84 | `/app/settings/automations/:id/edit` | AutomationFormPage | Input flow | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | — |
| 85 | `/app/settings/whatsapp-connect` | WhatsAppConnectPage | Configuration | `whatsapp-connect` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | — |
| 86 | `/app/settings/webhooks` | WebhookSubscriptionsPage | Configuration | — | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `webhook_api` |
| 87 | `/app/settings/webhook-deliveries` | WebhookDeliveriesPage | Data operation | — | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `webhook_api` |
| 88 | `/app/settings/audit-log` | AuditLogPage | Data operation | `audit-log` | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `audit_log_api` |
| 89 | `/app/settings/dpdp` | DpdpDsrPage | Configuration | `dpdp` | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `dpdp_api` |
| 90 | `/app/settings/data-export` | DataExportPage | Configuration | `data-export` | ⇢ /login | Y | Y | Y | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | ⇢ /app/settings | `dpdp_api` |
| 91 | `/app/social/facebook-connect` | FacebookConnectPage | Configuration | `facebook-connect` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `facebook_connect_api` |
| 92 | `/app/social/instagram-connect` | FacebookConnectPage | Configuration | `instagram-connect` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `facebook_connect_api` |
| 93 | `/app/social/inbox` | SocialInboxPage | Data operation | `social-inbox` | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `ai_agent_api`, `social_inbox_api` |
| 94 | `/app/social/instagram-inbox` | _(alias/redirect)_ | Data operation | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | — |
| 95 | `/app/social/google-sheets-connect` | GoogleSheetsConnectPage | Configuration | `google-sheets-connect` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `google_sheets_connect_api` |
| 96 | `/app/website-forms` | WebsiteFormsPage | Input flow | `website-forms` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `lead_forms_api` |
| 97 | `/app/lead-webhooks` | LeadWebhooksPage | Configuration | `lead-webhooks` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | ⇢ /app | ⇢ /app/attendance | `lead_webhooks_api` |
| 98 | `/app/webhooks` | WebhooksPage | Configuration | `connected-webhooks` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | — |
| 99 | `/app/settings/whatsapp-broadcasts` | _(alias/redirect)_ | Configuration | — | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | ⇢ /app/settings | ⇢ /app/attendance | — |
| 100 | `/app/billing` | BillingPage | Configuration | `billing` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `billing_api` |
| 101 | `/app/billing/wa-usage` | WaUsagePage | Content surface | `wa-usage` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `billing_api` |
| 102 | `/app/billing/usage` | UsagePage | Content surface | `usage` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `billing_api`, `sync_health_api` |
| 103 | `/app/branches` | BranchesPage | Data operation | `branches` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `branch_api` |
| 104 | `/app/branches/new` | BranchFormPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/branches | ⇢ /app/branches | ⇢ /app/branches | ⇢ /app/branches | `branch_api`, `geocoding_api`, `user_api` |
| 105 | `/app/assets` | AssetManagementPage | Data operation | `assets` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app/my-assets | ⇢ /app/my-assets | `asset_api` |
| 106 | `/app/my-assets` | MyAssetsPage | Data operation | `my-assets` | ⇢ /login | ⇢ /app/org | Y | Y | Y | Y | Y | Y | `asset_api` |
| 107 | `/app/branches/:id/edit` | BranchFormPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/branches | ⇢ /app/branches | ⇢ /app/branches | ⇢ /app/branches | `branch_api`, `geocoding_api`, `user_api` |
| 108 | `/app/branches/:id` | BranchDetailPage | Detail surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `branch_api` |
| 109 | `/app/users` | UsersPage | Data operation | `users` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `user_api` |
| 110 | `/app/users/new` | UserFormPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/users | ⇢ /app/users | ⇢ /app/users | ⇢ /app/users | `branch_api`, `department_api`, `designation_api`, `payroll_group_api`, `shift_api`, `user_api` |
| 111 | `/app/users/import` | EmployeeImportPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/users | ⇢ /app/users | ⇢ /app/users | ⇢ /app/users | `user_api` |
| 112 | `/app/users/:id` | UserDetailPage | Detail surface | — | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `attendance_api`, `compensation_api`, `document_api`, `leave_api`, `user_api` |
| 113 | `/app/departments` | DepartmentsPage | Data operation | `departments` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `branch_api`, `department_api` |
| 114 | `/app/departments/new` | DepartmentsPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/departments | ⇢ /app/departments | ⇢ /app/departments | ⇢ /app/departments | `branch_api`, `department_api` |
| 115 | `/app/designations` | DesignationsPage | Data operation | `designations` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `department_api`, `designation_api` |
| 116 | `/app/designations/new` | DesignationsPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/designations | ⇢ /app/designations | ⇢ /app/designations | ⇢ /app/designations | `department_api`, `designation_api` |
| 117 | `/app/shifts` | ShiftsPage | Data operation | `shifts` | ⇢ /login | Y | Y | Y | Y | Y | ⇢ /app | ⇢ /app | `shift_api` |
| 118 | `/app/shifts/new` | ShiftFormPage | Input flow | — | ⇢ /login | Y | Y | Y | ⇢ /app/shifts | ⇢ /app/shifts | ⇢ /app/shifts | ⇢ /app/shifts | `shift_api` |
| 119 | `/app/payroll/finalized` | FinalizedPayrollPage | Data operation | `finalized-payroll` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `payroll_run_api` |
| 120 | `/app/payroll` | PayrollOverviewPage + ProcessPayrollPage | Data operation | `payroll-overview` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `branch_api`, `payroll_group_api`, `payroll_run_api`, `payslip_api`, `user_api` |
| 121 | `/app/payroll-groups` | PayrollGroupsPage | Data operation | `payroll-groups` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `branch_api`, `payroll_group_api`, `user_api` |
| 122 | `/app/loan-advance` | LoanAdvancePage | Data operation | `loan-advance` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `loans_api`, `user_api` |
| 123 | `/app/arrears` | ArrearsPage | Data operation | `arrears` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `loans_api`, `user_api` |
| 124 | `/app/fnf` | FnfSettlementPage | Data operation | `fnf` | ⇢ /login | Y | Y | Y | ⇢ /app | ⇢ /app | ⇢ /app | ⇢ /app | `fnf_api`, `user_api` |
| 125 | `/app/import` | ImportWizardPage | Input flow | `import-leads` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | `import_api` |
| 126 | `/app/import/consent` | ConsentImportPage | Input flow | `consent-import` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | `import_api` |
| 127 | `/app/imports` | ImportHistoryPage | Data operation | `import-history` | ⇢ /login | Y | Y | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | ⇢ /app/attendance | `import_api` |
| 128 | `/app/leads/new` | LeadFormPage | Input flow | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api` |
| 129 | `/app/leads/:id/edit` | LeadFormPage | Input flow | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api` |
| 130 | `/app/leads/:id/conversation` | ConversationPage | Detail surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `ai_agent_api`, `customer_api`, `whatsapp_template_api` |
| 131 | `/app/leads/:id/consent` | ConsentManagerPage | Detail surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api`, `parental_consent_api` |
| 132 | `/app/leads/:id` | CustomerDetailPage | Detail surface | — | ⇢ /login | Y | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | Y | ⇢ /app/attendance | `customer_api` |

## 7. Fields still to be filled per route

The columns above are derived from code and are therefore trustworthy. The following
ledger fields required by approved-baseline §04 are **not** machine-derivable and remain
open work, to be completed per wave before its G5 gate:

feature owner · tenant context notes · per-route action list (buttons, bulk actions,
exports, uploads, destructive operations) · per-field validation rules · audit
expectations · Figma frame/version · component dependencies · implementation PR ·
test evidence · approval and cutover status.

The data-contract column names the API **service modules** each page imports; the exact
endpoint, request shape and permission per action still needs a per-route pass against
`backend/src/routes/`.
