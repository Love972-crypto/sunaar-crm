# Anvatrix AI CRM - Role Base & Hierarchy Contract

This document defines the target role hierarchy, reporting chain, branch/team scope,
and page visibility for Anvatrix AI CRM + HRMS.

It is the planning source for aligning:

- signup owner creation
- employee/user creation
- reporting manager selection
- navigation visibility
- router guards
- backend `requireRole` gates
- row-level data scope
- page action buttons

Code is still the live source until implementation is completed. Any mismatch in
this file should be treated as an implementation backlog item, not ignored.

---

## 1. Role Model

### 1.1 Tenant Roles

| Order | Business role | Recommended technical key | Purpose |
|---:|---|---|---|
| 1 | Super Admin | `super_admin` | Tenant owner created from signup. Owns the company workspace. |
| 2 | Admin | `admin` | Admin under Super Admin. Same operational rights as Super Admin, but only for selected branches. |
| 3 | Manager / Branch Manager | `manager` target, `branch_manager` current legacy key | Branch-level manager. One branch scope. Reports to Admin. |
| 4 | Team Leader | `team_leader` | Team-level supervisor inside one branch. Reports to Manager. |
| 5 | User | `user` | Employee/agent. Self and assigned-work scope only. Reports to Team Leader. |

### 1.2 Platform Roles

These are not tenant company roles. They are for Anvatrix internal platform/admin
operations only:

- `platform_owner`
- `platform_admin`
- `platform_support`
- `platform_billing`

They must never appear in tenant employee role dropdowns.

### 1.3 Manager Key Decision

Current code/database contains both `branch_manager` and `manager`.

Target rule:

- The business label should be `Manager`.
- Do not show both `Branch Manager` and `Manager` as separate user choices.
- Pick one implementation path:
  - Safe path: keep technical key `branch_manager`, display it as `Manager`.
  - Clean path: migrate `branch_manager` rows to `manager`, then update backend/router/nav guards.

Until migration is done, `branch_manager` should be treated as the live Manager role.

---

## 2. Reporting Hierarchy

The reporting tree is strict:

```text
Super Admin
  -> Admin
       -> Manager
            -> Team Leader
                 -> User
```

### 2.1 Reporting Rules

| Role | Reports to | Required scope match |
|---|---|---|
| `super_admin` | none | Full tenant owner. |
| `admin` | `super_admin` | Admin branch-access list must be within the same tenant. |
| `manager` / `branch_manager` | `admin` | Manager branch must be one of Admin's allowed branches. |
| `team_leader` | `manager` / `branch_manager` | Same branch required. |
| `user` | `team_leader` | Same branch required. |

### 2.2 Reporting Manager Field

`users.reporting_to_user_id` should follow these rules:

- Super Admin: must be null.
- Admin: must point to a Super Admin.
- Manager: must point to an Admin.
- Team Leader: must point to a Manager.
- User: must point to a Team Leader.
- No one can report to themselves.
- No reporting cycle is allowed.
- Reporting manager must be active.
- Reporting manager must belong to the same tenant.
- Branch-scoped roles must report within valid branch scope.

### 2.3 Branch Scope Rules

| Role | Branch access |
|---|---|
| Super Admin | All branches. |
| Admin | Selected branches. Can be one branch, many branches, or all branches if explicitly granted. |
| Manager | Exactly one branch. |
| Team Leader | Exactly one branch. |
| User | Exactly one branch or assigned profile branch. |

Important implementation gap: current user model has only `branch_id`; Admin needs
selected-branches access. Add a table like:

```text
user_branch_access
- id
- tenant_id
- user_id
- branch_id
- created_at
```

Admin's data scope should come from `user_branch_access`. Manager/Team Leader/User
can continue using `users.branch_id`.

### 2.4 Team Scope Rules

Team scope is based on reporting tree:

- Manager sees employees where:
  - employee is in manager branch, and
  - employee reports directly/indirectly under that Manager.
- Team Leader sees:
  - direct Users reporting to them.
- User sees:
  - only self data and own assigned CRM work.

For performance, recursive reporting queries can be implemented with a CTE and
cached where needed.

---

## 3. Employment Type vs Role

Employment type is not the same as role.

| Employment type | Meaning | HRMS/Payroll |
|---|---|---|
| Employee | Regular staff member. | Attendance, leave, payroll, payslip, shift, manager chain apply. |
| Partner / Associate | External or non-employee collaborator. | No punch, no payroll, no leave/payslip unless explicitly enabled later. |

Target rule:

- Role controls access.
- Employment type controls HR/payroll participation.
- Partner/Associate should not be counted in employee attendance/payroll by default.

---

## 4. Data Scope Contract

Every page must combine role permission + data scope.

| Scope | Roles | Meaning |
|---|---|---|
| Tenant scope | Super Admin | Entire company tenant. |
| Selected-branch scope | Admin | Only assigned branches. |
| Branch scope | Manager | One branch. |
| Team scope | Team Leader | Direct team only. |
| Self scope | User | Own records only. |

No page should show data outside this scope, even if navigation is hidden. Backend
must enforce the same scope.

---

## 5. Module Access Summary

Legend:

- `ALL`: all tenant data
- `BRANCHES`: selected branches
- `BRANCH`: one branch
- `TEAM`: reporting team
- `SELF`: only current user
- `NO`: hidden/blocked

| Module | Super Admin | Admin | Manager | Team Leader | User |
|---|---|---|---|---|---|
| CRM Dashboard | ALL | BRANCHES | BRANCH | TEAM | SELF/assigned |
| Leads | ALL | BRANCHES | BRANCH | TEAM | SELF/assigned |
| Pipeline | ALL | BRANCHES | BRANCH | TEAM | SELF/assigned |
| Tasks | ALL | BRANCHES | BRANCH | TEAM | SELF/assigned |
| Customer detail | ALL | BRANCHES | BRANCH | TEAM | SELF/assigned |
| WhatsApp conversation | ALL | BRANCHES | BRANCH | TEAM | SELF/assigned |
| Own call logs | NO | SELF | SELF | SELF | SELF |
| Call sync health | ALL | BRANCHES | BRANCH | TEAM | NO |
| Coaching queue | ALL | BRANCHES | BRANCH | TEAM | NO |
| Call report | ALL | BRANCHES | BRANCH | TEAM | NO |
| CRM reports hub | ALL | BRANCHES | BRANCH | TEAM | NO |
| Integration setup | ALL | BRANCHES/admin-owned | NO | NO | NO |
| Organisation overview | ALL | BRANCHES | BRANCH | TEAM | NO |
| My attendance | NO | SELF | SELF | SELF | SELF |
| My leave | NO | SELF | SELF | SELF | SELF |
| My payslips | NO | SELF | SELF | SELF | SELF |
| Branch today | ALL | BRANCHES | BRANCH | TEAM | NO |
| Attendance register | ALL | BRANCHES | BRANCH | TEAM read | NO |
| Attendance corrections queue | ALL | BRANCHES | BRANCH | TEAM | NO |
| Leave approval queue | ALL | BRANCHES | BRANCH | TEAM | NO |
| Users / Employees | ALL | BRANCHES | BRANCH | TEAM read | NO |
| Branches | ALL | BRANCHES | BRANCH read | NO | NO |
| Departments | ALL | BRANCHES | BRANCH read | NO | NO |
| Designations | ALL | BRANCHES | BRANCH read | NO | NO |
| Shifts | ALL | BRANCHES | BRANCH read | NO | NO |
| Holidays | ALL | BRANCHES | BRANCH read | TEAM read | SELF read via own calendar |
| Attendance permissions | ALL | BRANCHES | BRANCH | NO | NO |
| HR Policy | ALL | BRANCHES if branch policy exists, else NO | NO | NO | NO |
| HR reports | ALL | BRANCHES | BRANCH | TEAM | SELF-only reports |
| Process Payroll | ALL | BRANCHES | NO | NO | NO |
| Finalized Payroll | ALL | BRANCHES | NO | NO | SELF payslips only |
| Payroll Groups | ALL | BRANCHES | NO | NO | NO |
| Salary Structures | ALL | BRANCHES | NO | NO | NO |
| Wage Components | ALL | BRANCHES | BRANCH read | NO | NO |
| Statutory | ALL | BRANCHES | BRANCH read | NO | NO |
| Loan & Advance | ALL | BRANCHES | NO | NO | NO |
| Arrears | ALL | BRANCHES | NO | NO | NO |
| Full & Final | ALL | BRANCHES | NO | NO | NO |
| Billing | ALL | optional for Admin if allowed | NO | NO | NO |
| Settings | Own + allowed admin sections | Own + allowed admin sections | Own profile only | Own profile only | Own profile only |
| Imports | ALL | BRANCHES | NO | NO | NO |
| Audit / DPDP / Webhooks / Automations | ALL | BRANCHES/admin-owned | NO | NO | NO |

---

## 6. Page Visibility by App Hub

### 6.1 CRM Hub

Show only when `is_crm_user = true`, except Super Admin can always access owner CRM
oversight.

| Page | Super Admin | Admin | Manager | Team Leader | User |
|---|---|---|---|---|---|
| Dashboard | yes | yes | yes | yes | yes, own/assigned only |
| Leads | yes | yes | yes | yes | yes, own/assigned only |
| Pipeline | yes | yes | yes | yes | yes, own/assigned only |
| Tasks | yes | yes | yes | yes | yes, own/assigned only |
| Call logs | no | yes, own device | yes, own device | yes, own device | yes, own device |
| Sync health | yes | yes | yes | team | no |
| Coaching | yes | yes | yes | team | no |
| Call report | yes | yes | yes | team | no |
| CRM reports | yes | yes | yes | yes | no |
| Funnel report | yes | yes | optional branch version | no | no |
| Source performance | yes | yes | optional branch version | no | no |

### 6.2 Organisation Hub

| Section | Super Admin | Admin | Manager | Team Leader | User |
|---|---|---|---|---|---|
| Overview | yes | yes | yes | team version | no |
| Me | no | yes | yes | yes | yes |
| Team | yes | yes | yes | limited team | no |
| Employees | yes | yes | yes | read direct team only | no |
| Payroll | yes | yes | no | no | no |
| HR Config | yes | yes | read branch config | no | no |
| Reports | yes | yes | yes | team reports | own reports only |

### 6.3 Account / Admin Hub

| Page | Super Admin | Admin | Manager | Team Leader | User |
|---|---|---|---|---|---|
| Billing | yes | optional delegated | no | no | no |
| Settings | yes | yes | own profile | own profile | own profile |
| Imports | yes | yes, scoped | no | no | no |
| Integrations | yes | yes, scoped/config only | no | no | no |
| Data export / DPDP / Audit | yes | yes, scoped | no | no | no |

---

## 7. User Creation and Role Assignment

### 7.1 Signup

- Public signup creates:
  - tenant
  - first branch if collected
  - first user as `super_admin`
- Super Admin has no reporting manager.
- Super Admin should not appear in employee attendance/payroll lists unless explicitly
  marked as an employee later.

### 7.2 Who Can Create Whom

| Creator | Can create | Scope |
|---|---|---|
| Super Admin | Admin, Manager, Team Leader, User | Any branch. |
| Admin | Manager, Team Leader, User | Only assigned branches. |
| Manager | Team Leader, User | Own branch only, if employee-management delegation is enabled. |
| Team Leader | User request/invite only if enabled | Own team only; default should be no direct create. |
| User | none | None. |

### 7.3 Role Assignment Rules

- Only Super Admin can grant `admin`.
- Admin cannot edit or deactivate Super Admin.
- Admin cannot create users outside assigned branches.
- Manager cannot create/edit Admins or other Managers unless explicitly delegated.
- Team Leader cannot edit roles.
- User cannot edit role/branch/reporting manager.
- Changing role, branch, or active status must revoke sessions.

Current implementation gap:

- Backend `ASSIGNABLE_ROLES` currently allows only `admin`, `branch_manager`, `user`.
- Add `team_leader`.
- Add either `manager` or keep `branch_manager` as the single Manager key.

---

## 8. Backend Enforcement Rules

Every protected API must implement three checks:

1. Role gate: can this role enter the endpoint?
2. Scope gate: can this user see/change this row?
3. Action gate: can this user perform this operation?

### 8.1 Required Scope Helpers

Create a central scope helper that returns:

```text
role_scope = tenant | selected_branches | branch | team | self
branch_ids = allowed branches
team_user_ids = allowed reporting-tree users
```

All modules should consume this helper instead of hand-writing role checks page by page.

### 8.2 Access Rules

- Super Admin: no branch predicate.
- Admin: `row.branch_id IN admin_allowed_branch_ids`.
- Manager: `row.branch_id = current_user.branch_id`.
- Team Leader: row owner/employee is in `team_user_ids`.
- User: row owner/employee is current user, or CRM row assigned to current user.

### 8.3 Sensitive Modules

These should stay Super Admin/Admin only unless explicitly delegated:

- Billing
- Integrations
- Webhooks
- Automations
- Audit log
- DPDP/data export
- Payroll finalize/pay
- Salary structures
- Loan/advance
- Arrears
- Full & Final
- HR Policy tenant-wide settings

---

## 9. Frontend Enforcement Rules

Every page must align:

1. Navigation visibility
2. Router redirect guard
3. Page action buttons
4. Backend endpoint permissions

Do not show a page or button if the backend will reject it.

### 9.1 Super Admin Navigation

Super Admin should not see personal employee self-service pages by default:

- hide `Me`
- hide `My attendance`
- hide `My payslips`
- hide own call logs

Super Admin should see oversight pages:

- Organisation overview
- Team attendance
- Users/employees
- Payroll/admin reports
- Settings/admin config

### 9.2 Admin Navigation

Admin sees almost all company operations but scoped to selected branches:

- CRM
- Organisation overview
- Team
- Employees
- Payroll
- HR Config
- Reports
- Integrations/settings/imports where allowed

### 9.3 Manager Navigation

Manager should see branch/team operations only:

- CRM branch/team work
- Team attendance
- Leave approvals
- Corrections
- Employee list for branch/team
- Branch reports
- Own self-service

Manager should not see tenant-wide admin pages:

- Billing
- Integrations
- Payroll finalization/payroll groups
- HR policy tenant-wide settings
- Audit/DPDP/webhook admin

### 9.4 Team Leader Navigation

Team Leader should see:

- CRM team work
- assigned leads/tasks/pipeline
- team leave approval if approver
- team attendance summary if needed
- own self-service

Team Leader should not see:

- branch config
- payroll admin
- imports
- integrations
- users CRUD
- tenant settings

### 9.5 User Navigation

User should see:

- own CRM assigned work if `is_crm_user = true`
- own attendance
- own leave
- own corrections
- own payslips
- own profile/settings

User should not see:

- organisation overview
- team pages
- employees/users list
- branch config
- payroll admin
- reports for others
- settings/admin modules

---

## 10. Implementation Backlog

### Critical RBAC Gaps

1. Add selected-branch access for Admin.
2. Decide single Manager technical key:
   - keep `branch_manager` with display label `Manager`, or
   - migrate to `manager`.
3. Enable `team_leader` as assignable.
4. Add central hierarchy validator for `reporting_to_user_id`.
5. Add team-scope backend helper using reporting tree.
6. Align nav visibility with this document.
7. Align router guards with this document.
8. Align page action buttons with this document.
9. Align backend endpoints with this document.
10. Add tests for every role:
    - nav visible/hidden
    - router deep-link redirect
    - backend 403/404 scope
    - page action button hidden/visible

### Current Code Notes

- DB enum already includes:
  - `super_admin`
  - `admin`
  - `branch_manager`
  - `manager`
  - `team_leader`
  - `user`
- Backend user assignment currently does not fully activate `manager` and
  `team_leader`.
- Current `admin` scope is mostly tenant-wide; target requires selected branches.
- Current `branch_manager` is the live branch manager role in many guards.
- Current `users.reporting_to_user_id` exists and should become the reporting
  hierarchy backbone.

---

## 11. Golden Rule

Never decide access from role name alone.

Access = role + branch scope + reporting tree + employment type + CRM flag.

If a user cannot act on a page, do not show the page. If a user can act only on
some rows, show only those rows. If backend would reject it, frontend must hide
or redirect it before the user reaches a dead end.
