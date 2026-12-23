import 'package:flutter/foundation.dart' show kIsWeb, ValueKey;
import 'package:go_router/go_router.dart';

import 'home_route.dart';
import '../models/branch.dart';
import '../models/customer.dart';
import '../services/customer_api.dart' show WhatsappWindow;
import '../services/facebook_connect_api.dart' show MetaConnectionTarget;
import '../pages/app/branch_detail_page.dart';
import '../pages/app/branch_form_page.dart';
import '../pages/app/branches_page.dart';
import '../pages/app/asset_management_page.dart';
import '../pages/app/my_assets_page.dart';
import '../pages/app/app_shell.dart';
import '../pages/app/consent_import_page.dart';
import '../pages/app/consent_manager_page.dart';
import '../pages/app/conversation_page.dart';
import '../pages/app/customer_detail_page.dart';
import '../pages/app/dashboard_page.dart';
import '../pages/app/employee_import_page.dart';
import '../pages/app/departments_page.dart';
import '../pages/app/designations_page.dart';
import '../pages/app/shift_form_page.dart';
import '../pages/app/shifts_page.dart';
import '../pages/app/import_history_page.dart';
import '../pages/app/import_wizard_page.dart';
import '../pages/app/lead_form_page.dart';
import '../pages/app/lead_inbox_page.dart';
import '../pages/app/onboarding_tour_page.dart';
import '../pages/app/punch_in_out_page.dart';
import '../pages/app/my_attendance_page.dart';
import '../pages/app/correction_detail_page.dart';
import '../pages/app/my_corrections_history_page.dart';
import '../pages/app/pending_corrections_queue_page.dart';
import '../pages/app/attendance_register_page.dart';
import '../pages/app/attendance_permissions_page.dart';
import '../pages/app/hr_policy_page.dart';
import '../pages/app/leave_types_page.dart';
import '../pages/app/reports_page.dart';
import '../pages/app/reports/daily_punch_report_page.dart';
import '../pages/app/reports/working_hours_report_page.dart';
import '../pages/app/reports/leave_taken_report_page.dart';
import '../pages/app/reports/correction_report_page.dart';
import '../pages/app/reports/overtime_report_page.dart';
import '../pages/app/org_overview_page.dart';
import '../pages/app/process_payroll_page.dart';
import '../pages/app/payroll_overview_page.dart';
import '../pages/app/finalized_payroll_page.dart';
import '../pages/app/payroll_groups_page.dart';
import '../pages/app/loan_advance_page.dart';
import '../pages/app/arrears_page.dart';
import '../pages/app/fnf_settlement_page.dart';
import '../pages/app/my_payslips_page.dart';
import '../pages/app/call_logs_page.dart';
import '../pages/app/call_report_page.dart';
import '../pages/app/incentives_page.dart';
import '../pages/app/crm_performance_page.dart';
import '../pages/app/erp_bills_page.dart';
import '../pages/app/calling_page.dart';
import '../pages/app/source_performance_page.dart';
import '../pages/app/funnel_report_page.dart';
import '../pages/app/crm_reports_page.dart';
import '../pages/app/crm_settings_page.dart';
import '../pages/app/embed_manager_page.dart';
import '../pages/embed_view_page.dart';
import '../pages/sso_callback_page.dart';
import '../pages/app/agent_productivity_report_page.dart';
import '../pages/app/sla_breach_report_page.dart';
import '../pages/app/report_schedules_page.dart';
import '../pages/app/custom_reports_page.dart';
import '../pages/app/security_settings_page.dart';
import '../pages/app/sso_config_page.dart';
import '../pages/app/sync_health_page.dart';
import '../pages/app/coaching_queue_page.dart';
import '../pages/app/leave_balance_page.dart';
import '../pages/app/leave_history_page.dart';
import '../pages/app/leave_approval_page.dart';
import '../pages/app/leave_detail_page.dart';
import '../pages/app/leave_balance_summary_page.dart';
import '../pages/app/my_movement_page.dart';
import '../pages/app/movement_queue_page.dart';
import '../pages/app/movement_detail_page.dart';
import '../pages/app/movement_live_page.dart';
import '../pages/app/movement_history_page.dart';
import '../pages/app/movement_settings_page.dart';
import '../pages/app/holiday_calendar_page.dart';
import '../pages/app/pipeline_page.dart';
import '../pages/app/settings_page.dart';
import '../pages/app/workflow_builder_page.dart';
import '../pages/app/automation_runs_page.dart';
import '../services/automation_api.dart';
import '../pages/app/custom_fields_page.dart';
import '../pages/app/ai_agents_page.dart';
import '../pages/app/email_suppression_page.dart';
import '../pages/app/template_management_page.dart';
import '../pages/app/submit_template_page.dart';
import '../pages/app/billing_page.dart';
import '../pages/app/usage_page.dart';
import '../pages/app/wa_usage_page.dart';
import '../pages/app/tasks_page.dart';
import '../pages/app/user_detail_page.dart';
import '../pages/app/user_form_page.dart';
import '../pages/app/users_page.dart';
import '../pages/app/integrations_page.dart';
import '../pages/app/whatsapp_broadcast_page.dart';
import '../pages/app/whatsapp_connect_page.dart';
import '../pages/app/facebook_connect_page.dart';
import '../pages/app/social_inbox_page.dart';
import '../pages/app/google_sheets_connect_page.dart';
import '../pages/app/website_forms_page.dart';
import '../pages/app/lead_webhooks_page.dart';
import '../pages/app/webhook_subscriptions_page.dart';
import '../pages/app/webhook_deliveries_page.dart';
import '../pages/app/webhooks_page.dart';
import '../pages/app/audit_log_page.dart';
import '../pages/app/dpdp_dsr_page.dart';
import '../pages/app/data_export_page.dart';
import '../pages/landing/landing_page.dart';
import '../pages/legal/dpa_page.dart';
import '../pages/legal/grievance_page.dart';
import '../pages/legal/privacy_page.dart';
import '../pages/legal/security_page.dart';
import '../pages/legal/terms_page.dart';
import '../pages/login_page.dart';
import '../pages/signup_wizard_page.dart';
import '../pages/splash_page.dart';
import '../state/app_state.dart';

// CRM destinations are centralized here so the route guard cannot drift behind
// the CRM group's role-aware navigation. `/app/reports` and its attendance/HR
// children are deliberately absent: only the sales-report roots belong here.
const _crmSurfaceRoots = <String>{
  '/app/dashboard',
  '/app/pipeline',
  '/app/tasks',
  '/app/leads',
  '/app/calls',
  '/app/reports/source-performance',
  '/app/incentives',
  '/app/crm-performance',
  '/app/erp-bills',
  '/app/reports/funnel',
  '/app/reports/crm',
  '/app/reports/embed',
  '/app/reports/agent-productivity',
  '/app/reports/sla-breach',
  '/app/reports/schedules',
  '/app/reports/custom',
  '/app/crm-settings',
  '/app/import',
  '/app/imports',
  '/app/settings/custom-fields',
  '/app/settings/automations',
  '/app/settings/email-suppression',
  '/app/settings/whatsapp-templates',
  '/app/settings/ai-agents',
  '/app/social/inbox',
  '/app/social/instagram-inbox',
  // 28-Aug-2026 (decision D-008, Q-005): the lead-source and customer-messaging
  // surfaces join the CRM boundary. Before this, an HR-only admin could connect
  // Facebook/Instagram/WhatsApp/Sheets lead sources, publish website forms and
  // incoming lead webhooks, and broadcast to customers — while unable to open a
  // single lead, customer, conversation or template.
  '/app/whatsapp-broadcasts',
  '/app/settings/whatsapp-broadcasts',
  '/app/settings/whatsapp-connect',
  '/app/social/facebook-connect',
  '/app/social/instagram-connect',
  '/app/social/google-sheets-connect',
  '/app/website-forms',
  '/app/lead-webhooks',
};

// Deliberately NOT in the set above, and why:
//   /app/settings/webhooks, /app/settings/webhook-deliveries
//     Outbound events span asset (17), customer (8), user (3), task (2) and
//     attendance (2) domains — see eventBus.DOMAIN_EVENT_TYPES. Gating them would
//     take a workforce capability away from HR-only admins.
//   /app/webhooks, /app/integrations
//     Mixed hubs: they list CRM connectors alongside generic developer/data ones.
//     The hub stays reachable and filters its own CRM cards per is_crm_user, so a
//     non-CRM admin never sees a card that would bounce them.

/// Whether [path] is a CRM-only authenticated destination.
///
/// [path] is expected to be GoRouter's matched location (without query text).
/// Segment-boundary matching prevents lookalike paths such as `/app/callsheet`
/// from inheriting the call-log policy.
bool isCrmSurfacePath(String path) {
  if (path == '/app') return true; // the Leads inbox
  return _crmSurfaceRoots.any(
    (root) => path == root || path.startsWith('$root/'),
  );
}

/// Returns the HR home for a non-owner HR-only account attempting a CRM route.
/// CRM-enabled accounts and the owner keep their normal role-specific access.
String? crmSurfaceRedirect({
  required String path,
  required bool isCrmUser,
  required String role,
}) {
  if (isCrmUser || role == 'super_admin' || !isCrmSurfacePath(path)) {
    return null;
  }
  return homeRouteFor(isCrmUser: false, role: role);
}

// HR-module destinations the OWNER can choose to hide from their own app (the
// workspace setting `hr_hidden_for_owner`, see `AppState.ownerHrHidden`). This
// mirrors the `isHrModule` navigation flag in app_shell.dart so a stale
// bookmark / typed URL cannot reopen a screen whose menu entry is hidden.
//
// Deliberately NOT here: Live Tracking (`/app/movement`), Assets
// (`/app/assets`), and the people directory the CRM depends on
// (`/app/users`, `/app/branches`, `/app/departments`, `/app/designations`).
const _hrModuleRoots = <String>{
  '/app/org',
  '/app/attendance',
  '/app/leave',
  '/app/leave-types',
  '/app/holidays',
  '/app/shifts',
  '/app/hr-policy',
  '/app/my-payslips',
  '/app/payroll',
  '/app/payroll-groups',
  '/app/loan-advance',
  '/app/arrears',
  '/app/fnf',
  // HR reports only — the sales reports under `/app/reports/…` are CRM
  // surfaces (see `_crmSurfaceRoots`) and stay reachable.
  '/app/reports/daily-punch',
  '/app/reports/working-hours',
  '/app/reports/leave-taken',
  '/app/reports/corrections',
  '/app/reports/overtime',
};

/// Whether [path] belongs to the HR module (attendance, leave, payroll, HR
/// configuration and HR reports). Segment-boundary matched, like
/// [isCrmSurfacePath]. `/app/reports` itself is the HR reports hub.
bool isHrModulePath(String path) {
  if (path == '/app/reports') return true;
  return _hrModuleRoots.any(
    (root) => path == root || path.startsWith('$root/'),
  );
}

/// Sends the owner to the CRM dashboard when they open an HR-module route
/// while their "hide the HR section" preference is on. Returns null for every
/// other role, and for the owner when the preference is off — so existing
/// behaviour is unchanged unless the owner opted in.
String? ownerHrRedirect({
  required String path,
  required String role,
  required bool hrHidden,
}) {
  if (!hrHidden || role != 'super_admin' || !isHrModulePath(path)) return null;
  return '/app/dashboard';
}

/// Builds the app router with an auth-aware redirect guard (Frontend-blueprint
/// §9). Public marketing site at `/`, auth screens at `/login` / `/signup`, and
/// the authenticated app at `/app` (more feature routes layer on from here).
///
/// [appState] drives the guard AND is the router's `refreshListenable`, so the
/// guard re-runs whenever the session changes (login, logout, failed refresh).
GoRouter createAppRouter(AppState appState) {
  return GoRouter(
    // Cold start lands on the animated splash (the branded colour-wipe), which
    // then routes on. Deep links (a specific URL on web) skip it. The redirect
    // below lets '/splash' through untouched.
    initialLocation: '/splash',
    refreshListenable: appState,
    redirect: (context, state) {
      final loggedIn = appState.isAuthenticated;
      final loc = state.matchedLocation;

      // The signup wizard owns its OWN post-provision navigation. While an UN-authed
      // user is on it, `setSession()` (called by _provision on success) would trip the
      // `atAuth → /app` rule below and eject the still-running page mid-flight, racing
      // the wizard's explicit context.go('/app'). Bypass the guard for that case only.
      // Scoped to `!loggedIn` so an already-signed-in user is still bounced off the
      // wizard (no regression), and exact-matched so a future `/signup/wizard-*` route
      // can't accidentally inherit the bypass.
      if (loc == '/signup/wizard' && !loggedIn) return null;

      final atAuth = loc == '/login' || loc.startsWith('/signup');
      final atApp = loc == '/app' || loc.startsWith('/app/');

      if (loggedIn && loc == '/') {
        return homeRouteFor(
          isCrmUser: appState.currentUser?.isCrmUser ?? false,
          role: appState.currentUser?.role ?? '',
          hrHidden: appState.ownerHrHidden,
        );
      }

      // The mobile/native app has NO marketing landing — '/' is just the login
      // page (or the app when signed in). This makes the landing unreachable from
      // ANY path on mobile (logo tap, a stray link, back gesture). Web keeps it.
      if (!kIsWeb && loc == '/') {
        return loggedIn
            ? homeRouteFor(
                isCrmUser: appState.currentUser?.isCrmUser ?? false,
                role: appState.currentUser?.role ?? '',
                hrHidden: appState.ownerHrHidden,
              )
            : '/login';
      }

      // Not signed in but heading into the app → bounce to login.
      if (!loggedIn && atApp) return '/login';

      // Navigation hides CRM leaves from HR-only accounts; enforce the same
      // boundary for every deep link before any narrower role guard runs. This
      // includes call oversight and sales reports, while leaving HR reports at
      // `/app/reports[/daily-punch|working-hours|leave-taken|corrections|overtime]`
      // available to their existing manager tier. The owner is intentionally
      // exempt even when is_crm_user is false.
      if (loggedIn) {
        final redirect = crmSurfaceRedirect(
          path: loc,
          isCrmUser: appState.currentUser?.isCrmUser ?? false,
          role: appState.currentUser?.role ?? '',
        );
        if (redirect != null) return redirect;

        // Owner opted to hide the HR section: keep typed URLs / stale bookmarks
        // out of the hidden screens too. Runs before the narrower owner rules
        // below (which point at HR pages such as `/app/org`).
        final hrRedirect = ownerHrRedirect(
          path: loc,
          role: appState.currentUser?.role ?? '',
          hrHidden: appState.ownerHrHidden,
        );
        if (hrRedirect != null) return hrRedirect;

        // CRM-focused controls reuse the canonical Settings editor, but remain
        // CRM-only even though their matched path is the general /app/settings.
        final focus = state.uri.queryParameters['focus'];
        if (loc == '/app/settings' &&
            const {'recording-disclosure', 'device-sync'}.contains(focus) &&
            !(appState.currentUser?.isCrmUser ?? false) &&
            appState.currentUser?.role != 'super_admin') {
          return homeRouteFor(
            isCrmUser: false,
            role: appState.currentUser?.role ?? '',
          );
        }
      }

      // Asset custody has two deliberately separate surfaces: tenant/branch
      // oversight for administrators and managers, and employee-own
      // self-service. Keep the same boundary at deep-link level that the
      // server applies to every asset query and mutation.
      if (loggedIn && loc == '/app/assets') {
        final role = appState.currentUser?.role ?? '';
        if (role == 'user') return '/app/my-assets';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
        if (role == 'manager' &&
            state.uri.queryParameters['workspace'] == 'types') {
          return '/app/assets?workspace=register';
        }
      }
      if (loggedIn && loc == '/app/my-assets') {
        final role = appState.currentUser?.role ?? '';
        if (role == 'super_admin') {
          return appState.ownerHrHidden ? '/app/assets' : '/app/org';
        }
        if (!const {'admin', 'manager', 'user'}.contains(role)) return '/app';
      }

      // Branch management is manager-tier (read) / admin (write). Role-gate the
      // routes so an agent can't deep-link / URL-bar onto an admin-only screen even
      // though the nav tile is hidden (defense-in-depth; the backend also 403s).
      if (loggedIn && loc.startsWith('/app/branches')) {
        final role = appState.currentUser?.role ?? '';
        const readRoles = {'super_admin', 'admin', 'manager'};
        const writeRoles = {'super_admin', 'admin'};
        final isWrite = loc.endsWith('/new') || loc.endsWith('/edit');
        if (isWrite && !writeRoles.contains(role)) return '/app/branches';
        if (!readRoles.contains(role)) return '/app';
      }
      // User management is the same tier — manager reads, admin invites/edits.
      if (loggedIn && loc.startsWith('/app/users')) {
        final role = appState.currentUser?.role ?? '';
        const readRoles = {'super_admin', 'admin', 'manager'};
        const writeRoles = {'super_admin', 'admin'};
        final isWrite =
            loc.endsWith('/new') ||
            loc.endsWith('/edit') ||
            loc.endsWith('/import');
        if (isWrite && !writeRoles.contains(role)) return '/app/users';
        if (!readRoles.contains(role)) return '/app';
      }
      // Departments — same tier (manager reads, admin writes).
      if (loggedIn && loc.startsWith('/app/departments')) {
        final role = appState.currentUser?.role ?? '';
        const readRoles = {'super_admin', 'admin', 'manager'};
        const writeRoles = {'super_admin', 'admin'};
        final isWrite = loc.endsWith('/new') || loc.endsWith('/edit');
        if (isWrite && !writeRoles.contains(role)) return '/app/departments';
        if (!readRoles.contains(role)) return '/app';
      }
      // Designations — same tier (manager reads, admin writes).
      if (loggedIn && loc.startsWith('/app/designations')) {
        final role = appState.currentUser?.role ?? '';
        const readRoles = {'super_admin', 'admin', 'manager'};
        const writeRoles = {'super_admin', 'admin'};
        final isWrite = loc.endsWith('/new') || loc.endsWith('/edit');
        if (isWrite && !writeRoles.contains(role)) return '/app/designations';
        if (!readRoles.contains(role)) return '/app';
      }
      // Shifts — same tier (manager reads, admin writes).
      if (loggedIn && loc.startsWith('/app/shifts')) {
        final role = appState.currentUser?.role ?? '';
        const readRoles = {'super_admin', 'admin', 'manager'};
        const writeRoles = {'super_admin', 'admin'};
        final isWrite = loc.endsWith('/new') || loc.endsWith('/edit');
        if (isWrite && !writeRoles.contains(role)) return '/app/shifts';
        if (!readRoles.contains(role)) return '/app';
      }
      // Billing — admin-tier only (read + write).
      if (loggedIn && loc.startsWith('/app/billing')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) return '/app';
      }
      // Bulk consent import (Day 78 T2) — admin-only (compliance-sensitive; backend also 403s).
      if (loggedIn &&
          (loc == '/app/import' ||
              loc == '/app/imports' ||
              loc == '/app/import/consent')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return homeRouteFor(
            isCrmUser: appState.currentUser?.isCrmUser ?? false,
            role: role,
            hrHidden: appState.ownerHrHidden,
          );
        }
      }
      // Custom fields — admin-only config. Defense-in-depth: bounce a plain employee who
      // deep-links the URL to settings (the nav tile is admin-gated; the backend also 403s).
      if (loggedIn && loc.startsWith('/app/settings/custom-fields')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // AI agents — admin-only config (22-Aug-2026); same defense-in-depth as custom fields.
      if (loggedIn && loc.startsWith('/app/settings/ai-agents')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      if (loggedIn && loc.startsWith('/app/crm-settings')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return homeRouteFor(
            isCrmUser: appState.currentUser?.isCrmUser ?? false,
            role: role,
            hrHidden: appState.ownerHrHidden,
          );
        }
      }
      // Security settings (Day 183/184) — admin-only IP allowlist + session timeout.
      if (loggedIn && loc.startsWith('/app/settings/security')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // SSO config (Day 181) — admin-only.
      if (loggedIn && loc.startsWith('/app/settings/sso')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // WhatsApp templates — admin-only config (§7.6, Day 73).
      if (loggedIn && loc.startsWith('/app/settings/whatsapp-templates')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // Workflow automations — admin-only config (Day 126). Same defense-in-depth as the other
      // settings sub-routes: bounce a non-admin deep-link back to settings (the nav tile is hidden
      // and the backend requireRole also 403s).
      if (loggedIn && loc.startsWith('/app/settings/automations')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // Email suppression (Day 106 T5) — admin-only. Defense-in-depth: bounce a non-admin deep-link
      // back to settings (the nav tile is admin-gated; the backend requireRole also 403s).
      if (loggedIn && loc.startsWith('/app/settings/email-suppression')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // Outbound webhooks (Day 137 subscriptions / Day 136 deliveries) + audit log (Day 139) —
      // admin-only settings sub-routes. Same defense-in-depth: bounce a non-admin deep-link back
      // to settings (the nav tiles are admin-gated; the backend requireRole also 403s).
      if (loggedIn &&
          (loc.startsWith('/app/settings/webhooks') ||
              loc.startsWith('/app/settings/webhook-deliveries') ||
              loc.startsWith('/app/settings/audit-log'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // DPDP privacy portal (Day 141-146) — admin-only config.
      if (loggedIn &&
          (loc.startsWith('/app/settings/dpdp') ||
              loc.startsWith('/app/settings/data-export'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // Payroll runs (Phase-3 Day 11) — Process Payroll (`/app/payroll`) + the
      // Finalized history (`/app/payroll/finalized`) are admin-tier (compensation is
      // owner/admin sensitive; a paid run is irreversible). ONE startsWith covers both
      // the run register and its `/finalized` sub-route. Defense-in-depth: bounce a
      // non-admin deep-link home (the nav tiles are admin-gated; the backend 403s).
      if (loggedIn &&
          (loc == '/app/payroll' || loc.startsWith('/app/payroll/'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Payroll Groups (Phase-3 Day 11) — admin-tier (the per-branch rule sets that
      // drive every run; bulk-assign is an in-page action here, not its own route).
      if (loggedIn && loc.startsWith('/app/payroll-groups')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Loan & Advance (Phase-4 Build-2 Day 7) — admin-tier. Records the employee
      // loans/advances the payroll engine recovers in installments (compensation is
      // owner/admin sensitive; the recovery ledger debits at the irreversible `pay`
      // hop). manager reads the list read-only IN-PAGE, but the route is
      // admin-tier so a non-admin deep-link is bounced home (the nav tile is hidden;
      // the backend writes 403). A distinct '/app/loan-advance' literal (no ':id'
      // conflict; startsWith covers any future '/app/loan-advance/:id' detail).
      if (loggedIn && loc.startsWith('/app/loan-advance')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Arrears (Phase-4 Build-2 Day 7) — admin-tier. Back-pay the run pays through a
      // typed earnings line; same compensation sensitivity as Loan & Advance. Bounce a
      // non-admin deep-link home (the nav tile is hidden; the backend 403s).
      if (loggedIn && loc.startsWith('/app/arrears')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Full-&-Final (Phase-4 Build-2 Day 8) — admin-tier. Exit settlement: its OWN
      // immutable draft→finalized→paid artifact (the document an exiting employee is
      // most likely to contest). Reached from a Payroll tile AND per-employee from the
      // Employee 360 / offboarding. Bounce a non-admin deep-link home (the nav tile is
      // hidden; the backend 403s). A distinct '/app/fnf' literal; startsWith covers any
      // future '/app/fnf/:id' detail or per-employee '/app/fnf?employee=' deep link.
      if (loggedIn && loc.startsWith('/app/fnf')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // My Payslips (Phase-3 Day 11) — self-service for EVERY employee (no role gate);
      // each user reads only their OWN payslips (the backend scopes by the bearer).
      // Integration hub (social/data/developer connectors) — admin-only, same tier as the
      // individual connect pages it links to.
      if (loggedIn && loc.startsWith('/app/integrations')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // WhatsApp connect (Cloud API creds) — admin-only config (§7.6). Same defense-in-depth as
      // the other settings sub-routes: bounce a non-admin deep-link back to settings.
      if (loggedIn && loc.startsWith('/app/settings/whatsapp-connect')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // Connect Facebook (social lead sources, Day 111+) — admin-only, mirrors the WhatsApp
      // guards. Bounce a non-admin deep-link to the app home (the nav tile is already hidden).
      if (loggedIn &&
          (loc.startsWith('/app/social/facebook-connect') ||
              loc.startsWith('/app/social/instagram-connect'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Connect Google Sheets (lead source, Day 116) — admin-only, same guard as Connect Facebook.
      if (loggedIn && loc.startsWith('/app/social/google-sheets-connect')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Website Forms (lead source embed, Day 113) — admin-only, same guard as Connect Facebook.
      if (loggedIn && loc.startsWith('/app/website-forms')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Incoming Webhooks (lead source, Day 118) — admin-only, same guard.
      if (loggedIn && loc.startsWith('/app/lead-webhooks')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Unified Webhooks hub (incoming + outgoing) — admin-only, same guard.
      if (loggedIn && loc.startsWith('/app/webhooks')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Incentives — open to every signed-in role since 21-Dec-2026 (owner request): the
      // owner/admin get the whole workspace, everyone else only their own incentive. The
      // server decides which (GET /v1/incentives `scope`), so there is no role guard here.
      // Showroom bills (23-Dec-2026) — owner/admin only: every bill of the showroom billing and
      // whose account it went on (the /v1/erp routes are super_admin/admin).
      if (loggedIn && loc.startsWith('/app/erp-bills')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Calling (23-Dec-2026) — no role guard: owner/admin see everybody's calls, anybody else
      // only the calls given to them (the server scopes it), or an empty desk.
      // Source Performance report (Day 119) — owner/admin only (whole-tenant strategic view).
      if (loggedIn && loc.startsWith('/app/reports/source-performance')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Funnel report (Day 171) — owner/admin only (whole-tenant strategic view), like
      // source-performance. Guarded ABOVE the generic '/app/reports/' manager-tier rule so it
      // returns first and is never widened. (The '/app/reports/crm' hub is wider — see below.)
      if (loggedIn && loc.startsWith('/app/reports/funnel')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Scheduled reports (Day 177) — admin-only CRUD page (the /v1/report-schedules route is
      // super_admin/admin). Guarded ABOVE the generic '/app/reports/' rule so it returns first.
      if (loggedIn && loc.startsWith('/app/reports/schedules')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Custom reports builder (Day 176) — admin-only (the /v1/saved-reports route is super_admin/admin).
      if (loggedIn && loc.startsWith('/app/reports/custom')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // CRM Reports hub (Day 171) — the card landing. Visible to anyone who can open at least one
      // card: super_admin/admin + manager (for the
      // Call report card). Guarded ABOVE the generic '/app/reports/' rule (narrower, manager-tier)
      // so a manager reaches the hub instead of bouncing to '/app'.
      if (loggedIn && loc.startsWith('/app/reports/crm')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
      }
      // Embed dashboards manager (Day 179) — admin-only (it configures PUBLIC, login-less data exposure).
      // Guarded ABOVE the generic '/app/reports/' manager-tier rule so a manager can't reach it.
      if (loggedIn && loc.startsWith('/app/reports/embed')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/reports/crm';
        }
      }
      // WhatsApp bulk send - admin-only. It can message many customers, so it stays at owner/admin tier.
      if (loggedIn &&
          (loc.startsWith('/app/whatsapp-broadcasts') ||
              loc.startsWith('/app/settings/whatsapp-broadcasts'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/settings';
        }
      }
      // The old branch-today roster page was removed from the app UI. Keep stale
      // deep links out of the 404 screen: manager-tier users land on the Org
      // overview; plain employees return to their punch page.
      if (loggedIn && loc.startsWith('/app/attendance/branch-today')) {
        final role = appState.currentUser?.role ?? '';
        return const {'super_admin', 'admin', 'manager'}.contains(role)
            ? '/app/org'
            : '/app/attendance';
      }
      // Attendance Register / muster (Phase-2 Day 3) is manager-tier — the all-team matrix.
      // Manager-tier guard: bounce a plain employee back to their punch page
      // (the nav tile is already hidden; the backend /register endpoint also 403s).
      // MUST precede the generic '/app/attendance' owner-bounce rule below so the literal
      // sub-route is matched first (go-router redirect is sequential, not longest-prefix).
      if (loggedIn && loc.startsWith('/app/attendance/register')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/attendance';
        }
      }
      // Attendance Permissions matrix (Phase-4 Day 1) — manager-tier (admin sees all branches;
      // manager is backend force-scoped to their own branch). A distinct '/app/attendance/...'
      // literal; declared/guarded BEFORE the generic '/app/attendance' owner-bounce and the
      // corrections ':id' deep link so go_router's ordered match never mistakes it for a detail id.
      // Bounce a plain employee to their punch page (the nav tile is hidden; the backend also 403s).
      if (loggedIn && loc.startsWith('/app/attendance/permissions')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/attendance';
        }
      }
      // HR Policy screen (Phase-4 Day 2) — tenant-level policy toggles, admin-only (a fat-finger
      // cap/window write affects the whole tenant). Bounce a non-admin deep-link home (the nav tile
      // is admin-gated; the backend config endpoint also 403s).
      if (loggedIn && loc.startsWith('/app/hr-policy')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app';
        }
      }
      // Leave Types (Leave Policy) — the tenant leave catalogue. Manager-tier READ (the page
      // hides all write affordances for a manager; the backend 403s writes); user-tier bounced.
      if (loggedIn && loc.startsWith('/app/leave-types')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
      }
      // Reports landing (Phase-4 Day 6) — the HR/attendance reports hub, manager-tier (admin sees
      // all branches; manager is backend force-scoped to their own branch, like the register).
      // A distinct '/app/reports' literal AND its Day-6 sub-reports ('/app/reports/daily-punch',
      // '/app/reports/working-hours', '/app/reports/leave-taken', '/app/reports/corrections',
      // '/app/reports/overtime'). The Source Performance report ('/app/reports/source-performance',
      // owner/admin) is guarded ABOVE this with its own narrower tier, so it returns first and is
      // never widened by this rule. Bounce a plain employee home (the nav tile is hidden) for both
      // the landing and any deep-link into a report surface.
      if (loggedIn &&
          (loc == '/app/reports' || loc.startsWith('/app/reports/'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
      }
      // Org / HR overview (Phase-2 Day 5) is manager-tier — its data endpoint
      // GET /v1/dashboard/hr is gated requireRole('super_admin','admin','manager')
      // server-side. A non-manager HR-only employee who deep-links / URL-bars '/app/org'
      // would 403 and be stranded on the overview's error screen, so bounce them to their
      // punch page (the nav tile is already hidden; mirrors homeRouteFor's manager-tier rule).
      if (loggedIn && loc == '/app/org') {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/attendance';
        }
      }
      // The correction QUEUE is admin/manager-tier. A plain employee who deep-links it is
      // bounced to their OWN correction list (NOT the punch page) — they still belong there.
      if (loggedIn && loc.startsWith('/app/attendance/corrections/queue')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/attendance/corrections';
        }
      }
      // The leave approval QUEUE is approver-tier. Use the SUPERSET that matches the leave
      // `decide` endpoint — NOT the narrower
      // corrections set — else a reporting manager can't reach their own queue.
      if (loggedIn && loc.startsWith('/app/leave/queue')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/leave/history';
        }
      }
      // The leave-balance-summary REPORT is admin/manager-tier (not the broader approver set).
      if (loggedIn && loc.startsWith('/app/leave/balance-summary')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/leave/history';
        }
      }
      // Movement manager surfaces (GPStacking) — approvals queue, the live board, and reports are
      // manager-tier (match the movement decide / live / reports endpoints). A plain user is bounced to
      // their own movement list. (`/app/movement/my` + `/:id` stay open per their own rules.)
      if (loggedIn &&
          (loc.startsWith('/app/movement/queue') ||
              loc.startsWith('/app/movement/live') ||
              loc.startsWith('/app/movement/history'))) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app/movement/my';
        }
      }
      // Movement settings are ADMIN-only (a tenant-wide config write).
      if (loggedIn && loc.startsWith('/app/movement/settings')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin'}.contains(role)) {
          return '/app/movement/my';
        }
      }
      // super_admin is NEVER tracked → no personal "My Movement". Bounce the owner to the approvals
      // queue (their real movement surface), mirroring /app/attendance → /app/org and /app/calls →
      // sync-health. Also catches the detail page's back-fallback (`/app/movement/my`) for an owner
      // who reviewed a trip as an approver.
      if (loggedIn && loc == '/app/movement/my') {
        final role = appState.currentUser?.role ?? '';
        if (role == 'super_admin') return '/app/movement/queue';
      }
      // The owner manages people and approvals; personal "Me" destinations are
      // deliberately absent from their navigation and guarded against stale
      // bookmarks/deep links as well.
      if (loggedIn && (appState.currentUser?.role ?? '') == 'super_admin') {
        if (loc == '/app/attendance/corrections') {
          return '/app/attendance/corrections/queue';
        }
        if (loc == '/app/leave' ||
            loc == '/app/leave/history' ||
            loc == '/app/leave/balance') {
          return '/app/leave/queue';
        }
        if (loc == '/app/my-payslips') return '/app/org';
      }
      // Holidays — org config (like Branches/Shifts), admin/manager-tier. A plain employee
      // who deep-links it goes to the app root (they read holidays on their own calendar).
      if (loggedIn && loc.startsWith('/app/holidays')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
      }
      // The super_admin is the OWNER: they manage attendance, they don't punch.
      // The branch roster page is gone, so attendance deep-links land on the Org overview.
      if (loggedIn &&
          (loc == '/app/attendance' || loc == '/app/attendance/history') &&
          (appState.currentUser?.role ?? '') == 'super_admin') {
        return '/app/org';
      }
      // Day 93 — the admin "Call sync activity" view is manager-tier. Defense-in-depth: bounce a
      // plain agent who deep-links the URL back to the app root (the nav tile is already hidden).
      // Checked BEFORE the exact-match '/app/calls' rule below so the sub-route isn't mis-gated.
      if (loggedIn && loc.startsWith('/app/calls/sync-health')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
      }
      // Day 99 — coaching queue is manager-tier too; bounce a plain agent home (clean redirect,
      // not a raw 403 page). Checked BEFORE the exact-match '/app/calls' rule below.
      if (loggedIn && loc.startsWith('/app/calls/coaching-queue')) {
        final role = appState.currentUser?.role ?? '';
        if (!const {'super_admin', 'admin', 'manager'}.contains(role)) {
          return '/app';
        }
      }
      // Call report gate. Manager-tier everywhere; a plain agent ('user') gets it on WEB only
      // (owner rule 22-Jul-2026: "user ko web par report dikhe, sirf uska data") — the server
      // self-scopes every agent aggregate/row, and on Android the agent already has the richer
      // on-device Call-logs page. Checked BEFORE the exact-match '/app/calls' rules below so
      // the sub-route isn't mis-gated.
      if (loggedIn && loc.startsWith('/app/calls/report')) {
        final role = appState.currentUser?.role ?? '';
        final allowed =
            const {'super_admin', 'admin', 'manager'}.contains(role) ||
            (kIsWeb && role == 'user');
        if (!allowed) {
          return '/app';
        }
      }
      // The super_admin is the OWNER — they are never call-tracked (mirrors attendance,
      // 2026-06-11). The own-device Call-logs tile is already hidden; this guards a typed URL /
      // stale deep link, bouncing them to the Sync-health oversight view they actually own.
      // Checked before the web-only device guard so the owner retains their CRM oversight route.
      if (loggedIn &&
          loc == '/app/calls' &&
          (appState.currentUser?.role ?? '') == 'super_admin') {
        return '/app/calls/sync-health';
      }
      // Own-device Call logs is the Android APP only (it reads the phone's call log via a
      // MethodChannel). On web, CRM employees bounce home; manager oversight sub-routes remain web.
      if (loggedIn && loc == '/app/calls' && kIsWeb) {
        return '/app';
      }
      // Already signed in on an auth screen returns to the predictable role
      // home: Organisation for super_admin, Punch In for everyone else.
      if (loggedIn && atAuth) {
        return homeRouteFor(
          isCrmUser: appState.currentUser?.isCrmUser ?? false,
          role: appState.currentUser?.role ?? '',
          hrHidden: appState.ownerHrHidden,
        );
      }
      return null;
    },
    routes: [
      GoRoute(path: '/splash', builder: (context, state) => const SplashPage()),
      GoRoute(path: '/', builder: (context, state) => const LandingPage()),
      GoRoute(path: '/login', builder: (context, state) => const LoginPage()),
      // /signup is now just an entry point to the multi-step wizard — the old standalone
      // SignupPage collected name/email/password and then DISCARDED them (it only navigated
      // to the wizard, which re-asked for everything). Redirect straight to the wizard so the
      // user enters their details exactly once (in Step 2 - Contact).
      GoRoute(path: '/signup', redirect: (context, state) => '/signup/wizard'),
      GoRoute(
        path: '/signup/wizard',
        builder: (context, state) => const SignupWizardPage(),
      ),
      GoRoute(
        path: '/privacy',
        builder: (context, state) => const PrivacyPage(),
      ),
      GoRoute(path: '/terms', builder: (context, state) => const TermsPage()),
      GoRoute(
        path: '/security',
        builder: (context, state) => const SecurityPage(),
      ),
      GoRoute(path: '/dpa', builder: (context, state) => const DpaPage()),
      GoRoute(
        path: '/grievance',
        builder: (context, state) => const GrievancePage(),
      ),
      GoRoute(
        path: '/app/legal/privacy',
        builder: (context, state) => const AppShell(
          activeNav: 'settings',
          title: 'Privacy Policy',
          showBack: true,
          child: PrivacyPage(),
        ),
      ),
      GoRoute(
        path: '/app/legal/terms',
        builder: (context, state) => const AppShell(
          activeNav: 'settings',
          title: 'Terms of Service',
          showBack: true,
          child: TermsPage(),
        ),
      ),
      GoRoute(
        path: '/app/legal/security',
        builder: (context, state) => const AppShell(
          activeNav: 'settings',
          title: 'Security',
          showBack: true,
          child: SecurityPage(),
        ),
      ),
      GoRoute(
        path: '/app/legal/dpa',
        builder: (context, state) => const AppShell(
          activeNav: 'settings',
          title: 'Data Processing Agreement',
          showBack: true,
          child: DpaPage(),
        ),
      ),
      GoRoute(
        path: '/app/legal/grievance',
        builder: (context, state) => const AppShell(
          activeNav: 'settings',
          title: 'Grievance Redressal',
          showBack: true,
          child: GrievancePage(),
        ),
      ),
      // `?call_state=never_called|not_connected&assigned_to=<user>` (21-Dec-2026) opens the inbox
      // on the leads behind a CRM dashboard's "not connected" numbers. The key makes a different
      // link a fresh page, so the filter always matches the address.
      GoRoute(
        path: '/app',
        builder: (context, state) {
          final callState = state.uri.queryParameters['call_state'];
          final assignedTo = state.uri.queryParameters['assigned_to'];
          return LeadInboxPage(
            key: ValueKey('lead-inbox-${callState ?? ''}-${assignedTo ?? ''}'),
            initialCallState: callState,
            initialAssignedTo: assignedTo,
          );
        },
      ),
      // First-run welcome tour (Day 40). Reached once via the wizard's post-provision
      // go('/app/onboarding'); falls under `atApp` so the guard already lets a logged-in
      // user through and bounces an unauthenticated deep-link to /login. No special guard.
      GoRoute(
        path: '/app/onboarding',
        builder: (context, state) => const OnboardingTourPage(),
      ),
      GoRoute(
        path: '/app/attendance',
        builder: (context, state) => const PunchInOutPage(),
      ),
      GoRoute(
        path: '/app/attendance/history',
        builder: (context, state) => const MyAttendancePage(),
      ),
      // Attendance Register / muster (Phase-2 Day 3) — manager-tier (guard above).
      // A distinct literal; declared before the corrections
      // ':id' deep link so go_router's ordered match never mistakes it for a detail id.
      GoRoute(
        path: '/app/attendance/register',
        builder: (context, state) => const AttendanceRegisterPage(),
      ),
      // Attendance Permissions matrix (Phase-4 Day 1) — manager-tier (guard above). A distinct
      // '/app/attendance/...' literal declared BEFORE the corrections ':id' deep link so
      // go_router's ordered match never mistakes 'permissions' for a correction detail id.
      GoRoute(
        path: '/app/attendance/permissions',
        builder: (context, state) => const AttendancePermissionsPage(),
      ),
      // Corrections — literal routes BEFORE any ':id' (go_router matches in order).
      // The employee's own list is open to all roles; the admin queue is role-guarded above.
      GoRoute(
        path: '/app/attendance/corrections',
        builder: (context, state) => const MyCorrectionsHistoryPage(),
      ),
      GoRoute(
        path: '/app/attendance/corrections/queue',
        builder: (context, state) => const PendingCorrectionsQueuePage(),
      ),
      // Deep-link target for correction notifications (Day 59). Declared AFTER the literal
      // '/queue' so go_router matches that first. Role-OPEN — the page itself gates the
      // Approve/Reject actions by role + status; an out-of-scope id 404s in the page.
      GoRoute(
        path: '/app/attendance/corrections/:id',
        builder: (context, state) =>
            CorrectionDetailPage(id: state.pathParameters['id']!),
      ),
      // Leave (Day 63) — literal routes BEFORE ':id'. `/app/leave` redirects to the employee
      // hub; `/queue` is role-guarded above; `:id` is the notification deep-link target
      // (role-open — the page gates actions by role + 404s an out-of-scope id).
      GoRoute(
        path: '/app/leave',
        // Preserve the query (e.g. the contextual-back `?source=` tag) — a
        // bare-string redirect silently strips it.
        redirect: (context, state) {
          final q = state.uri.query;
          return q.isEmpty ? '/app/leave/history' : '/app/leave/history?$q';
        },
      ),
      GoRoute(
        path: '/app/leave/balance',
        builder: (context, state) => const LeaveBalancePage(),
      ),
      GoRoute(
        path: '/app/leave/history',
        builder: (context, state) => const LeaveHistoryPage(),
      ),
      GoRoute(
        path: '/app/leave/queue',
        builder: (context, state) => const LeaveApprovalPage(),
      ),
      GoRoute(
        path: '/app/leave/balance-summary',
        builder: (context, state) => const LeaveBalanceSummaryPage(),
      ),
      GoRoute(
        path: '/app/leave/:id',
        builder: (context, state) =>
            LeaveDetailPage(id: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/app/holidays',
        builder: (context, state) => const HolidayCalendarPage(),
      ),
      // My Payslips (Phase-3 Day 11) — self-service for every employee (no guard;
      // each user reads only their OWN payslips, scoped server-side by the bearer).
      GoRoute(
        path: '/app/my-payslips',
        builder: (context, state) => const MyPayslipsPage(),
      ),
      GoRoute(
        path: '/app/dashboard',
        builder: (context, state) => const DashboardPage(),
      ),
      // HR / Org overview (Phase-2 Day 5) — a SEPARATE surface from the team-WIP CRM
      // dashboard (does NOT touch /app/dashboard). The post-auth landing for an HR-only
      // employee (see homeRouteFor); the page + backend gate the data by role.
      GoRoute(
        path: '/app/org',
        builder: (context, state) => const OrgOverviewPage(),
      ),
      // HR Policy screen (Phase-4 Day 2) — tenant-level policy toggles (admin-only; guard above).
      GoRoute(
        path: '/app/hr-policy',
        builder: (context, state) => const HrPolicyPage(),
      ),
      // Movement — literal routes BEFORE `:id` (go_router matches in DECLARED order). `/queue` is
      // manager-guarded above; `/my` is open to every logged-in employee (the nav hides it from the
      // owner). `:id` (Phase 2) is the notification deep-link + card target — role-OPEN (the page gates
      // actions by role/status; the backend 404s an out-of-scope id), so no guard here.
      GoRoute(
        path: '/app/movement/my',
        builder: (context, state) => const MyMovementPage(),
      ),
      GoRoute(
        path: '/app/movement/queue',
        builder: (context, state) => const MovementQueuePage(),
      ),
      GoRoute(
        path: '/app/movement/live',
        builder: (context, state) => const MovementLivePage(),
      ),
      GoRoute(
        path: '/app/movement/history',
        builder: (context, state) => const MovementHistoryPage(),
      ),
      GoRoute(
        path: '/app/movement/settings',
        builder: (context, state) => const MovementSettingsPage(),
      ),
      GoRoute(
        path: '/app/movement/:id',
        builder: (context, state) =>
            MovementDetailPage(id: state.pathParameters['id']!),
      ),
      // Leave Types (Leave Policy) — tenant leave catalogue (manager read; guard above).
      GoRoute(
        path: '/app/leave-types',
        builder: (context, state) => const LeaveTypesPage(),
      ),
      GoRoute(
        path: '/app/pipeline',
        builder: (context, state) => const PipelinePage(),
      ),
      GoRoute(
        path: '/app/tasks',
        builder: (context, state) => const TasksPage(),
      ),
      GoRoute(
        path: '/app/calls',
        builder: (context, state) => const CallLogsPage(),
      ),
      GoRoute(
        path: '/app/calls/sync-health',
        builder: (context, state) => const SyncHealthPage(),
      ),
      // Day 99 — manager Coaching review queue (role-gated by the redirect guard above).
      GoRoute(
        path: '/app/calls/coaching-queue',
        builder: (context, state) => const CoachingQueuePage(),
      ),
      GoRoute(
        path: '/app/calls/report',
        builder: (context, state) => const CallReportPage(),
      ),
      GoRoute(
        path: '/app/reports/source-performance',
        builder: (context, state) => const SourcePerformancePage(),
      ),
      // Incentives (20-Dec-2026) — owner/admin (guarded above).
      GoRoute(
        path: '/app/incentives',
        builder: (context, state) => const IncentivesPage(),
      ),
      // Team performance (21-Dec-2026, owner request) — open to every signed-in role: the
      // owner/admin get the leaderboard and the daily report for the whole team, everyone else
      // their own dashboard. The server decides (`scope`, and 403 on someone else's dashboard).
      GoRoute(
        path: '/app/crm-performance',
        builder: (context, state) => const CrmPerformancePage(),
      ),
      GoRoute(
        path: '/app/crm-performance/user/:id',
        builder: (context, state) => CrmUserPerformancePage(
          userId: state.pathParameters['id']!,
          date: state.uri.queryParameters['date'],
        ),
      ),
      // Showroom bills (23-Dec-2026, owner request) — owner/admin (guarded above).
      GoRoute(
        path: '/app/erp-bills',
        builder: (context, state) => const ErpBillsPage(),
      ),
      // Calling (23-Dec-2026, owner request) — the CRM-Lite desk: thank-you, birthday /
      // anniversary and kitty-instalment calls.
      GoRoute(
        path: '/app/calling',
        builder: (context, state) => const CallingPage(),
      ),
      // Funnel report (Day 171) — owner/admin (guarded above). Declared before the bare '/app/reports'.
      GoRoute(
        path: '/app/reports/funnel',
        builder: (context, state) => const FunnelReportPage(),
      ),
      // CRM/sales Reports hub (Day 171) — card grid gathering the sales reports. Manager-tier
      // (guarded by the '/app/reports/' rule above); each card is role-filtered inside the page.
      GoRoute(
        path: '/app/reports/crm',
        builder: (context, state) => const CrmReportsPage(),
      ),
      GoRoute(
        path: '/app/crm-settings',
        builder: (context, state) => const CrmSettingsPage(),
      ),
      // Embed manager (Day 179, admin — guarded above). And the PUBLIC, login-less embed view: '/embed/:token'
      // sits outside '/app/' so the auth guard never bounces an external visitor to login.
      GoRoute(
        path: '/app/reports/embed',
        builder: (context, state) => const EmbedManagerPage(),
      ),
      GoRoute(
        path: '/embed/:token',
        builder: (context, state) =>
            EmbedViewPage(token: state.pathParameters['token'] ?? ''),
      ),
      // Day 181 — SAML SSO landing (public: the visitor is mid-login, no session yet). Outside '/app/'.
      GoRoute(
        path: '/sso/callback',
        builder: (context, state) =>
            SsoCallbackPage(code: state.uri.queryParameters['code'] ?? ''),
      ),
      // Agent productivity (Day 172) — manager-tier (covered by the generic '/app/reports/' guard;
      // branch-scoped server-side). Reached from the Reports hub.
      GoRoute(
        path: '/app/reports/agent-productivity',
        builder: (context, state) => const AgentProductivityReportPage(),
      ),
      // SLA breach (Day 174) — manager-tier (generic '/app/reports/' guard; branch-scoped server-side).
      GoRoute(
        path: '/app/reports/sla-breach',
        builder: (context, state) => const SlaBreachReportPage(),
      ),
      // Scheduled reports management (Day 177) — admin (guarded above).
      GoRoute(
        path: '/app/reports/schedules',
        builder: (context, state) => const ReportSchedulesPage(),
      ),
      // Custom reports builder (Day 176) — admin (guarded above).
      GoRoute(
        path: '/app/reports/custom',
        builder: (context, state) => const CustomReportsPage(),
      ),
      // Reports sub-surfaces (Phase-4 Day 6) — the five named HR reports the landing card grid
      // (reports_page.dart) navigates to via context.go('/app/reports/<surface>'). Declared BEFORE
      // the bare '/app/reports' literal so go_router's ordered match resolves each specific surface
      // first; all are manager-tier (guarded above by the '/app/reports/' redirect rule).
      GoRoute(
        path: '/app/reports/daily-punch',
        builder: (context, state) => const DailyPunchReportPage(),
      ),
      GoRoute(
        path: '/app/reports/working-hours',
        builder: (context, state) => const WorkingHoursReportPage(),
      ),
      GoRoute(
        path: '/app/reports/leave-taken',
        builder: (context, state) => const LeaveTakenReportPage(),
      ),
      GoRoute(
        path: '/app/reports/corrections',
        builder: (context, state) => const CorrectionReportPage(),
      ),
      GoRoute(
        path: '/app/reports/overtime',
        builder: (context, state) => const OvertimeReportPage(),
      ),
      // Reports landing (Phase-4 Day 6) — the HR/attendance reports hub (card grid). Manager-tier
      // (guard above). Declared AFTER the more-specific '/app/reports/source-performance' literal so
      // go_router's ordered match resolves that owner/admin report first.
      GoRoute(
        path: '/app/reports',
        builder: (context, state) => const ReportsPage(),
      ),
      GoRoute(
        path: '/app/whatsapp-broadcasts',
        builder: (context, state) => const WhatsAppBroadcastPage(),
      ),
      GoRoute(
        path: '/app/integrations',
        builder: (context, state) => const IntegrationsPage(),
      ),
      GoRoute(
        path: '/app/settings',
        builder: (context, state) =>
            SettingsPage(focus: state.uri.queryParameters['focus']),
      ),
      GoRoute(
        path: '/app/settings/custom-fields',
        builder: (context, state) => const CustomFieldsPage(),
      ),
      GoRoute(
        path: '/app/settings/ai-agents',
        builder: (context, state) => const AiAgentsPage(),
      ),
      GoRoute(
        path: '/app/settings/security',
        builder: (context, state) => const SecuritySettingsPage(),
      ),
      GoRoute(
        path: '/app/settings/sso',
        builder: (context, state) => const SsoConfigPage(),
      ),
      GoRoute(
        path: '/app/settings/email-suppression',
        builder: (context, state) => const EmailSuppressionPage(),
      ),
      GoRoute(
        path: '/app/settings/whatsapp-templates',
        builder: (context, state) => const TemplateManagementPage(),
      ),
      GoRoute(
        path: '/app/settings/whatsapp-templates/new',
        builder: (context, state) => const SubmitTemplatePage(),
      ),
      // Day 126 — workflow automation builder. `/new` declared before `/:id/edit` (distinct segment
      // counts, but order-safe). Edit carries the rule via `extra`; AutomationFormPage hydrates from
      // the list when `extra` is lost (deep-link/refresh) since there is no GET /:id.
      GoRoute(
        path: '/app/settings/automations',
        builder: (context, state) => const WorkflowBuilderPage(),
      ),
      GoRoute(
        path: '/app/settings/automations/new',
        // Day 127 — a starter template arrives via `extra` (a DISTINCT AutomationTemplate type, so it
        // can never be mistaken for the Automation that /:id/edit carries). Seed → CREATE-mode prefill.
        builder: (context, state) => AutomationFormPage(
          seed: state.extra is AutomationTemplate
              ? state.extra as AutomationTemplate
              : null,
        ),
      ),
      // Day 129 — automation activity (ops dashboard). Distinct 1-segment child (≠ /new, ≠ /:id/edit
      // which is 2 segments), already admin-gated by the /app/settings/automations guard above.
      GoRoute(
        path: '/app/settings/automations/runs',
        builder: (context, state) => const AutomationRunsPage(),
      ),
      GoRoute(
        path: '/app/settings/automations/:id/edit',
        builder: (context, state) => AutomationFormPage(
          initial: state.extra is Automation ? state.extra as Automation : null,
          automationId: state.pathParameters['id'],
        ),
      ),
      GoRoute(
        path: '/app/settings/whatsapp-connect',
        builder: (context, state) => const WhatsAppConnectPage(),
      ),
      // Day 137/136 — outbound webhook subscriptions + the delivery ledger (the Deliveries link
      // passes ?webhook=<id> to scope the list to one subscription).
      GoRoute(
        path: '/app/settings/webhooks',
        builder: (context, state) => const WebhookSubscriptionsPage(),
      ),
      GoRoute(
        path: '/app/settings/webhook-deliveries',
        builder: (context, state) => WebhookDeliveriesPage(
          webhookId: state.uri.queryParameters['webhook'],
        ),
      ),
      // Day 139 — tenant audit log.
      GoRoute(
        path: '/app/settings/audit-log',
        builder: (context, state) {
          final user = appState.currentUser;
          final hasCrmSettings =
              user?.role == 'super_admin' ||
              ((user?.isCrmUser ?? false) && user?.role == 'admin');
          final fromCrm =
              state.uri.queryParameters['source'] == 'crm' && hasCrmSettings;
          return AuditLogPage(
            activeNav: fromCrm ? 'crm-settings' : 'audit-log',
          );
        },
      ),
      // Day 141/146 — DPDP DSR register + data export (admin-only; covered by guard above).
      GoRoute(
        path: '/app/settings/dpdp',
        builder: (context, state) => const DpdpDsrPage(),
      ),
      GoRoute(
        path: '/app/settings/data-export',
        builder: (context, state) => const DataExportPage(),
      ),
      GoRoute(
        path: '/app/social/facebook-connect',
        builder: (context, state) => FacebookConnectPage(
          oauthResultId: state.uri.queryParameters['fb_oauth'],
          oauthError: state.uri.queryParameters['fb_oauth_error'],
        ),
      ),
      GoRoute(
        path: '/app/social/instagram-connect',
        builder: (context, state) => FacebookConnectPage(
          target: MetaConnectionTarget.instagram,
          oauthResultId: state.uri.queryParameters['ig_oauth'],
          oauthError: state.uri.queryParameters['ig_oauth_error'],
        ),
      ),
      GoRoute(
        path: '/app/social/inbox',
        builder: (context, state) => SocialInboxPage(
          initialPlatform: state.uri.queryParameters['platform'],
        ),
      ),
      GoRoute(
        path: '/app/social/instagram-inbox',
        redirect: (context, state) => '/app/social/inbox?platform=instagram',
      ),
      GoRoute(
        path: '/app/social/google-sheets-connect',
        builder: (context, state) => const GoogleSheetsConnectPage(),
      ),
      GoRoute(
        path: '/app/website-forms',
        builder: (context, state) => const WebsiteFormsPage(),
      ),
      GoRoute(
        path: '/app/lead-webhooks',
        builder: (context, state) => const LeadWebhooksPage(),
      ),
      GoRoute(
        path: '/app/webhooks',
        builder: (context, state) => WebhooksPage(
          initialOutgoing: state.uri.queryParameters['tab'] == 'outgoing',
        ),
      ),
      GoRoute(
        path: '/app/settings/whatsapp-broadcasts',
        redirect: (context, state) => '/app/whatsapp-broadcasts',
      ),
      GoRoute(
        path: '/app/billing',
        builder: (context, state) => const BillingPage(),
      ),
      GoRoute(
        // Day 77 — WhatsApp usage & cost (admin-tier; covered by the /app/billing guard above).
        path: '/app/billing/wa-usage',
        builder: (context, state) => const WaUsagePage(),
      ),
      GoRoute(
        // Day 202 — live plan-cap consumption (admin-tier; same /app/billing guard).
        path: '/app/billing/usage',
        builder: (context, state) => const UsagePage(),
      ),
      GoRoute(
        path: '/app/branches',
        builder: (context, state) => const BranchesPage(),
      ),
      GoRoute(
        path: '/app/branches/new',
        builder: (context, state) => const BranchFormPage(),
      ),
      GoRoute(
        path: '/app/assets',
        builder: (context, state) => AssetManagementPage(
          workspace: state.uri.queryParameters['workspace'],
          assetId: state.uri.queryParameters['asset'],
          requestId: state.uri.queryParameters['request'],
          recoveryId: state.uri.queryParameters['recovery'],
          typeId: state.uri.queryParameters['type'],
        ),
      ),
      GoRoute(
        path: '/app/my-assets',
        builder: (context, state) => MyAssetsPage(
          assignmentId: state.uri.queryParameters['assignment'],
          requestId: state.uri.queryParameters['request'],
          recoveryId: state.uri.queryParameters['recovery'],
        ),
      ),
      GoRoute(
        path: '/app/branches/:id/edit',
        builder: (context, state) => BranchFormPage(
          branchId: state.pathParameters['id'],
          initial: state.extra is Branch ? state.extra as Branch : null,
        ),
      ),
      GoRoute(
        path: '/app/branches/:id',
        builder: (context, state) =>
            BranchDetailPage(id: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/app/users',
        builder: (context, state) => const UsersPage(),
      ),
      GoRoute(
        path: '/app/users/new',
        builder: (context, state) => const UserFormPage(),
      ),
      GoRoute(
        path: '/app/users/import',
        builder: (context, state) => const EmployeeImportPage(),
      ),
      GoRoute(
        path: '/app/users/:id',
        builder: (context, state) =>
            UserDetailPage(id: state.pathParameters['id']!),
      ),
      GoRoute(
        path: '/app/departments',
        builder: (context, state) => const DepartmentsPage(),
      ),
      // The form is a dialog/bottom sheet, never a page (`D-371`), so this
      // route mounts the LIST and opens the sheet over it — the screen behind
      // it that its frames require. Both `/new` paths survive as real routes,
      // so no programme record changes.
      GoRoute(
        path: '/app/departments/new',
        builder: (context, state) => const DepartmentsPage(openAdd: true),
      ),
      GoRoute(
        path: '/app/designations',
        builder: (context, state) => const DesignationsPage(),
      ),
      GoRoute(
        path: '/app/designations/new',
        builder: (context, state) => const DesignationsPage(openAdd: true),
      ),
      GoRoute(
        path: '/app/shifts',
        builder: (context, state) => const ShiftsPage(),
      ),
      GoRoute(
        path: '/app/shifts/new',
        builder: (context, state) => const ShiftFormPage(),
      ),
      // Payroll (Phase-3 Day 11) — admin-tier (guards above). The Finalized history
      // ('/app/payroll/finalized') is a distinct literal declared BEFORE the run
      // register so go_router's ordered match resolves it first (no ':id' conflict
      // today, but order-safe for any future '/app/payroll/:id' deep link).
      GoRoute(
        path: '/app/payroll/finalized',
        builder: (context, state) => const FinalizedPayrollPage(),
      ),
      GoRoute(
        // `?workspace=overview` opens the Payroll Hub Overview (home); bare
        // `/app/payroll` keeps opening Run Payroll so the deep link is preserved.
        path: '/app/payroll',
        builder: (context, state) {
          final ws = state.uri.queryParameters['workspace'];
          return (ws == 'overview' || ws == 'setup')
              ? PayrollOverviewPage(workspace: ws!)
              : const ProcessPayrollPage();
        },
      ),
      GoRoute(
        path: '/app/payroll-groups',
        builder: (context, state) => const PayrollGroupsPage(),
      ),
      // Loan & Advance (Phase-4 Build-2 Day 7) — admin-tier (guard above). The list
      // whose Outstanding reconciles to what each run actually deducted.
      GoRoute(
        path: '/app/loan-advance',
        builder: (context, state) => const LoanAdvancePage(),
      ),
      // Arrears (Phase-4 Build-2 Day 7) — admin-tier (guard above). Back-pay the run
      // pays through a typed earnings line.
      GoRoute(
        path: '/app/arrears',
        builder: (context, state) => const ArrearsPage(),
      ),
      // Full-&-Final (Phase-4 Build-2 Day 8) — admin-tier (guard above). Reached from
      // the Payroll tile (full list) AND per-employee from the Employee 360 /
      // offboarding via ?employee=<userId> (pre-scopes the create flow). Its own
      // immutable draft→finalized→paid artifact.
      GoRoute(
        path: '/app/fnf',
        builder: (context, state) => FnfSettlementPage(
          employeeId: state.uri.queryParameters['employee'],
        ),
      ),
      GoRoute(
        path: '/app/import',
        builder: (context, state) => ImportWizardPage(
          backFallback: state.uri.queryParameters['source'] == 'crm-settings'
              ? '/app/crm-settings'
              : null,
        ),
      ),
      GoRoute(
        // Day 78 T2 — bulk consent import (admin-only; covered by the guard above).
        path: '/app/import/consent',
        builder: (context, state) => const ConsentImportPage(),
      ),
      GoRoute(
        path: '/app/imports',
        builder: (context, state) {
          final user = appState.currentUser;
          final hasCrmSettings =
              user?.role == 'super_admin' ||
              ((user?.isCrmUser ?? false) && user?.role == 'admin');
          final fromCrmSettings =
              state.uri.queryParameters['source'] == 'crm-settings' &&
              hasCrmSettings;
          return ImportHistoryPage(
            source: fromCrmSettings ? 'crm-settings' : null,
          );
        },
      ),
      GoRoute(
        path: '/app/leads/new',
        builder: (context, state) => const LeadFormPage(),
      ),
      GoRoute(
        path: '/app/leads/:id/edit',
        builder: (context, state) => LeadFormPage(
          customerId: state.pathParameters['id'],
          initial: state.extra is Customer ? state.extra as Customer : null,
        ),
      ),
      // Declared BEFORE '/app/leads/:id' so go_router (ordered match) routes the conversation
      // sub-path here, not to the detail page. context.push targets the root navigator → full-screen.
      GoRoute(
        path: '/app/leads/:id/conversation',
        builder: (context, state) => ConversationPage(
          id: state.pathParameters['id']!,
          name: state.uri.queryParameters['name'] ?? '',
          initialWindow: state.extra is WhatsappWindow
              ? state.extra as WhatsappWindow
              : null,
        ),
      ),
      // Day-78 consent manager. Declared BEFORE '/app/leads/:id' so go_router (ordered match)
      // routes the consent sub-path here, not to the detail page. Full-screen via context.push.
      GoRoute(
        path: '/app/leads/:id/consent',
        builder: (context, state) => ConsentManagerPage(
          id: state.pathParameters['id']!,
          name: state.uri.queryParameters['name'] ?? '',
        ),
      ),
      GoRoute(
        path: '/app/leads/:id',
        builder: (context, state) => CustomerDetailPage(
          id: state.pathParameters['id']!,
          // Day 99 — a coaching-feedback deep link (?tab=calls) opens straight on the Calls tab.
          initialTabIndex: state.uri.queryParameters['tab'] == 'calls'
              ? CustomerDetailPage.callsTabIndex
              : 0,
        ),
      ),
    ],
  );
}
