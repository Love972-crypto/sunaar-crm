# Platform, identity, account and governance — functional audit

Review date: 22 September 2026. This report records repository behavior and redesign requirements. It is not a visual specification or a legal/security certification. Source paths are relative to the repository; line numbers are evidence anchors at this review snapshot. The accompanying inventory records source hashes.

## Application architecture and boundaries

Flutter is the Android and responsive Web client. `app/lib/main.dart:119` initializes runtime configuration, guarded Firebase, restored session, cookie choice and saved theme before rendering. Provider owns the shared state and API wrappers; GoRouter owns route redirects; Dio owns authenticated requests. Pages independently wrap themselves in `AppShell`, so replacing one root shell widget is not sufficient to migrate every page.

Express mounts API and public endpoints in `backend/src/server.js`. Postgres transaction/RLS context, authentication, role checks, plan entitlements and resource scope are separate layers. A hidden button is not a security boundary. `backend/src/middleware/tenantContext.js` commits tenant transactions before sending a successful response; `backend/src/middleware/scope.js` distinguishes tenant-wide, branch and own-resource access. Preserve these layers while reorganizing navigation.

The application also includes Android native call/movement services, FCM, an SSE realtime connection, offline mutations, file upload/download helpers, server-rendered authentication pages, email, PDF and generated external HTML. These surfaces need separate ownership in the redesign; they cannot all inherit Flutter theme values.

The inventory discovers 470 Dart source files, 251 backend JavaScript files, 76 backend route files, 31 job files, 77 Android files and 13 Web files. These are discovery counts, not a statement that every line or external service was runtime tested. There are 492 literal API-declaration candidates and 123 overlay-call candidates; dynamic handlers, wrapper calls and third-party native interiors need manual verification.

## Authentication — `authentication`

**Journey:** boot/session restore → login or signup wizard → credential/OTP validation → persisted session → mandatory role home. SSO uses workspace ID → external identity provider → one-time callback code exchange. Forgotten password starts in a Flutter dialog but email verification and password reset complete through server-rendered pages.

Evidence: `app/lib/pages/login_page.dart:124`, `app/lib/pages/auth/forgot_password_dialog.dart:66`, `app/lib/pages/sso_callback_page.dart:37`, `app/lib/pages/signup_wizard_page.dart:206`, `app/lib/services/auth_api.dart`, `backend/src/routes/auth.js:613`, `backend/src/routes/auth.js:702`, `app/lib/core/home_route.dart`.

- Empty credentials, wrong credentials, unverified email, network failure and rate limiting are distinct states. Password reveal, autofill, keyboard submit and double-submit prevention remain functional requirements.
- `/signup` redirects to `/signup/wizard`. The old `SignupPage` is an unrouted remnant, not an extra live registration screen (`app/lib/core/router.dart:835`).
- Signup has company details → admin details with email OTP → industry → plan → review/consent/provision. Company information includes state/employee band and grievance contact; industry choices and plan codes come from the real backend schema.
- Changing the verified email invalidates its OTP verification. OTP invalid, expired, too many attempts, resend too soon and daily/hourly limits cannot collapse into one generic error.
- Terms/authority acknowledgments are mandatory; marketing opt-in remains separate and default off. Legal links preserve the wizard state. Provisioning is single-flight and returns an authenticated session.
- Returning users enter Organisation for `super_admin` and Attendance for the other roles. Pre-login notification deep links are deliberately quarantined then discarded on login; authenticated notification taps may navigate to the permitted destination (`app/lib/main.dart:268`, `app/lib/state/app_state.dart`). A redesign must not silently change this into arbitrary post-login deep-link replay.
- Server email-reset responses avoid revealing whether an account exists. Email scanners must not consume verification/reset links merely by loading the GET page; preserve the confirmation POST and CSP handling.

**Redesign deliverables:** auth shell; password/email/OTP controls; workspace/industry/plan choices; clear review step; consent layout; external redirect/callback states; reset/verify email and browser pages; dirty-exit confirmation; accessible keyboard and focus behavior. Preserve error codes and backend validation. No real accounts were created during this review.

## First run — `onboarding`

Evidence: `app/lib/pages/app/onboarding_tour_page.dart:63`, `app/lib/services/onboarding_api.dart`, `backend/src/routes/onboarding.js:48`.

The four steps are Welcome → Team → Leads → All set. A completed tour redirects to `/app`. The initial progress read has an eight-second bound; an error allows the tour rather than blocking a new account. Skip, finish or Back on the first step mark completion best effort and enter the app. Progress writes are supplementary, not authorization gates. The historical `wa_template` progress key is still used for seeing the last step; changing the label does not authorize renaming the data contract.

Design onboarding as a real, skippable flow with actionable destinations and preserved route permissions. Do not present a backend progress write as proof that a team member was invited or a lead was created. Test resumed session, already-completed, failed progress read/write and small-screen Back behavior.

## Settings and shared chrome — `settings`

Evidence: `app/lib/pages/app/settings_page.dart:186`, `:305`, `:436`, `:484`, `:1253`, `:1348`; `app/lib/services/settings_api.dart`; `app/lib/state/theme_controller.dart:27`; `app/lib/widgets/branding_card.dart`; `app/lib/widgets/tenant_documents_card.dart`.

The normal Settings body includes workspace, administrator-only branding, personal profile, Android movement readiness where applicable, organisation details, notification preferences, grievance details, administrator-only tenant documents and legal links. DPA re-acceptance appears when the backend says it is needed. Workspace/grievance fields are read-only for non-admins.

The `focus=device-sync` and `focus=recording-disclosure` query variants are a different CRM-only workspace with recording disclosure, supported device-sync UI and administrator office-SIM controls. Preserve these variants and their source-aware Back navigation. They must stay usable while the calls wave and account wave ship at different times.

- Profile and workspace saves have separate errors and authorization. A partial organisation lookup failure must not blank all usable Settings data.
- Notification preferences include channel/category choices and quiet times. OS push denial is a separate state; an app toggle cannot grant an Android/browser permission. Test push has no-device/registration/failure states.
- Tenant branding is plan-entitled: logo/color/domain configuration and DNS verification are not universal user preferences. Preserve the enterprise entitlement, same-tenant state and server validation. Do not let arbitrary tenant colors defeat contrast in the new semantic color system; specify their allowed slots and fallback.
- Tenant documents use private presign → direct storage upload → API confirmation, with expiring download URLs and delete behavior. The direct PUT must not receive application bearer credentials.
- The saved theme controller can decode `system`, but the user has selected two design appearances, Light and Dark. A System preference, if retained, only selects one of these; it is not a third appearance. There is no AI appearance mode. Preserve AI features elsewhere.

Global notification bell, badge, notification list/mark-read, account menu/logout, connectivity banner, pending-sync count, toast, cookie banner, blocking loader and session-expiry messages belong to shared chrome. `main.dart:658` installs root overlays; module content cannot automatically recolor them. Theme ownership must be explicit for dialogs, drawers, menus and toasts.

## Governance — `governance`

Evidence: `app/lib/pages/app/security_settings_page.dart:92`, `app/lib/pages/app/sso_config_page.dart:105`, `app/lib/pages/app/audit_log_page.dart:150`, `app/lib/pages/app/dpdp_dsr_page.dart:1163`, `app/lib/pages/app/data_export_page.dart:105`; backend routes `security.js:15`, `ssoConfig.js:13`, `auditLog.js:112`, `dpdpRequests.js:117`, `dpdpRequests.js:271`, `dpdpExport.js:62`.

| Surface | Actual behavior to retain | Required special states |
|---|---|---|
| Security | Admin IP allowlist; optional session timeout 15–480 minutes; users can read their timeout policy | Invalid IP/CIDR, own-IP lockout rejection, unknown current IP, saving/failure |
| SSO | Admin SAML configuration; supported default roles; complete valid identity-provider configuration before enabling | Disabled, incomplete/certificate validation, save failure, external login/callback failure |
| Audit | Durable tenant audit ledger, not the disposable event queue; filter and CSV export | System/deleted actor remains visible, cursor paging, export pending/failure, inaccessible entity link |
| Data-subject requests | Access/correction/erasure; subject identifier required; admin-only create/update | Pending, in progress, completed, rejected, terminal-status conflict, failed request |
| Tenant data export | Admin creates an idempotent asynchronous encrypted archive export | Pending, processing, completed, failed, expiring download URL, request already active |

An erasure request moved to `in_progress` is an operational approval consumed by a background job when linked to a customer (`backend/src/routes/dpdpRequests.js:267`, `backend/src/jobs/erasureSweeper.js:34`). It must be explained and deliberately confirmed; it is not an innocuous status label. A completed/rejected request cannot change terminal status, but note-only patches remain permitted. Do not claim the whole record is immutable.

The audit log left-joins actors so deleted users and system events remain visible. It uses a stable `(occurred_at,id)` cursor; do not invent exact page counts. Export uses the matching filters and spreadsheet-formula protection. Tenant-export completion and email delivery are separate outcomes.

SCIM configuration/token APIs and platform tenant entitlements exist on the backend; no SCIM screen was found under `app/lib`. These are API/operator-only scope unless a separate feature is explicitly approved. Do not manufacture new UI routes simply because a backend handler exists.

## Session, network, notification and native lifecycle

`ApiClient` injects current auth, single-flights token refresh and retries once. A transient refresh error retains the session; a definite invalid refresh clears it through `clearSafely`. Refresh hydrates the current role/CRM/branch user record, so permission changes must reach active navigation. Pinned call/recording requests must keep their originating credentials across account changes (`app/lib/services/api_client.dart:57`).

`AppState.clearSafely` fences native movement before clearing session (`app/lib/state/app_state.dart:138`). Call background token and permission state are cleared; FCM registration is reset. Root realtime starts/stops with authentication and obtains a fresh token on reconnect (`app/lib/main.dart:286`). A redesign must preserve logout sequencing rather than only changing the route to Login.

FCM boot failures do not prevent app launch. Foreground notifications refresh the badge and show a toast; background `call_sync_nudge` wakes the native worker without opening UI. SSE notifications can invalidate records while a form is open: preserve dirty local input and surface conflicts instead of silently replacing it.

Only explicitly queueable idempotent mutations are persisted after transport failures. The queue is a bounded FIFO; connectivity is transport availability, not proof of API reachability. Successful replay removes an item; transient failures retain the tail; most permanent 4xx responses drop the item. Queued is not confirmed success (`app/lib/services/offline_queue.dart:143`, `app/lib/state/connectivity_controller.dart:45`).

### Findings that require engineering decisions before dependent rollout

1. **R-01 — Queue/session boundary.** Queue entries persist copied headers and lack tenant/user owner fields (`offline_queue.dart:18`, `api_client.dart:189`). Replay uses the shared client whose request interceptor applies the current session token. No production call to `OfflineQueue.clear()` was found. Static evidence indicates a shared-device account-switch hazard. Reproduce with fake transport/test accounts, bind queue entries to their originating tenant/user, prevent wrong-session drain and define logout retention/discard UX. Do not silently erase pending work as the entire solution. Runtime exploitability was not tested.
2. **R-02 — Pending-result visibility.** Queue overflow drops oldest beyond 50 and permanent 4xx replay removes entries (`offline_queue.dart:101`, `:173`). A pending-count decrease alone cannot tell the user which punch was rejected. Design pending/confirmed/rejected outcomes and a recovery trail; determine storage/retention with engineering. Existing tests explicitly preserve the current drop contract, so changing it is a deliberate functional fix.
3. **R-03 — Keyboard-only idle activity.** The session guard listens to pointer activity and app resume (`session_idle_guard.dart:118`). No keyboard activity handler was found. Existing two tests cover idle expiry and disarmed policy, not a person typing continuously. Add that scenario before applying the new accessible keyboard workflow.
4. **R-04 — Generic 403 handling.** Notification unread refresh clears the session on both 401 and 403 (`app/lib/state/notifications_controller.dart`). Distinguish auth/session failure from resource/plan/tenant restrictions before redesigning global error states; reproduction and intended policy remain open.

These are findings, not fixes performed by this report. The UI project must neither hide them nor silently preserve unsafe behavior as a design invariant.

## Verification and limits

Executed five existing Flutter suites: offline queue, session idle guard, governance router, contextual Back navigation and OAuth URL cleanup. **32 tests passed** on 22 September 2026. The queue suite uses mocked preferences and fake Dio, so it proves its described persistence/replay cases, not account ownership or actual network/native operation.

No DB migration, live API write, SSO login, real export/erasure, push send, user invitation or deployment was performed. Backend handlers and tests were read as evidence. Android killed-app/reboot/permission/OEM behavior, real browser keyboard/zoom, SaaS callbacks, storage email delivery and production telemetry remain explicit implementation/release verification tasks.
