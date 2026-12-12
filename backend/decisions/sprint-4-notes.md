# Sprint 4 — review & retrospective (apptask Day 20, T5)

**Theme:** Pipeline + Tasks + SLA + Notifications, then a UX-polish pass.
**Status (2026-05-31):** code COMPLETE and TEST-GREEN. "Fully functional" on the
running app is gated only on the manual steps in §4 (a backend restart + Vipin's
on-device check). Nothing here touches the real `anvatrix` tenant.

---

## 1. What Sprint 4 delivered
- **Day 15–16 — Pipeline board:** 5 lifecycle columns, drag-to-move (mouse + touch),
  optimistic move with rollback, per-column independent load, counts.
- **Day 17 — Tasks + reminders/FCM:** task add/complete; DB-backed reminder
  scheduler (in-process sweeper, no Redis); Flutter FCM register + tap deep-link.
- **Day 18 — Stage rules + SLA:** backward-move-needs-a-reason rule; per-stage SLA;
  in-process `slaSweeper` (agent + admin notify, dedupe flag, FCM after commit);
  client reason-prompt on a backward drag.
- **Notification Center:** topbar bell + badge + side-sheet panel; `/v1/notifications`
  routes (per-user, paginated, mark-read).
- **Day 19 — Polish:** stage-aging chips (green<1d / amber 1–3d / red>3d); pipeline
  filters (anchored popover desktop / bottom sheet mobile; assignee + date presets
  + a centred custom date-range picker via `calendar_date_picker2`; source); richer
  empty states; equal-height "lane" columns; **branded color-wipe loader** (page
  loads + every user-awaited action, with 120ms show-delay / 350ms min-show).

## 2. Test coverage (Day 20 T1 + T2 are satisfied by these — no redundant test added)
- **T1 (E2E journey) is covered across:** `sprint2.test.js` (create → assign → move
  stage [open→won, dwell + lifecycle] → add+complete task → soft-delete) **+**
  `slaSweeper.test.js` (breach → notify agent+admin + stamp `sla_alert_at`; fresh →
  not alerted; **reset on stage change** = the "resolved" leg).
- **T2 (dedup within window) is covered by:** `slaSweeper.test.js` "dedupe: a second
  tick does not re-notify" **+** `reminders.test.js` "schedule() is idempotent — no
  duplicate live reminder" **+** `lead-ingest.test.js` (lead dedup tiers).
- **Totals:** backend **117/117** green (22 suites), Flutter **64** green
  (incl. pipeline equal-height, filters popover/apply, branded-loader, aging-chip,
  stage-event BIGINT-string parse, hide-0-score). `flutter analyze` 0, `build web` OK.
- (A single chained E2E test was intentionally NOT added — it would duplicate the
  above; the pieces' composition is already exercised by sprint2 + slaSweeper.)

## 3. Hard-won lessons this sprint (also in docs/UI-UX-STANDARDS.md)
- node-pg serialises BIGINT as a STRING → `as num?` crashes the parse (the
  "Could not load this lead" bug). Parse such fields tolerantly.
- Don't hand-roll UI a good pub package does better; check pub FIRST (Vipin's rule).
- Desktop ≠ bottom sheet → anchored popover; compact centred dialog > full-screen.
- A loading skeleton in a height-bounded non-scroll parent overflows on short windows.
- To verify a layout behind auth, a throwaway `matchesGoldenFile` render + Read the PNG.
- Optimistic ops must NOT show a blocking loader; fast ops must not flash one.

## 4. PENDING — Vipin's hand (per feedback-risk-caution; do before calling Sprint 4 "live")
1. **RESTART the backend** (`cd backend && npm start`) so the running server loads:
   the Day-18 `slaSweeper` + `/v1/notifications` routes + the Day-19 filter
   query-params (`created_from/to`, `source`) + re-detects `sla_alert_at`.
   (Migrations for `task_reminders` + `sla_alert_at`/`from_lifecycle`/`to_lifecycle`
   were already run earlier — columns confirmed to exist.)
2. **Rebuild the Flutter app fresh** (`flutter run`; web Ctrl+Shift+R) for all the
   Day-19 UX (loaders, filters, lanes, date picker).
3. **T3 — manual test on a real Android phone:** drag-drop responsiveness across the
   5 columns; FCM push delivery + tap deep-link. (Needs `app/.env` `FCM_VAPID_KEY`
   only for WEB push; Android works without it.)
4. **T4 — bug-fix buffer:** if the on-device test surfaces issues, list the top 3 and
   they get fixed next.

## 5. EOD verdict
Sprint 4 is **code-complete and validated by the automated suites**. Pipeline,
tasks, SLA and notifications are functionally done. Mark Sprint 4 "fully functional"
after step 4.1 (backend restart) + 4.3 (on-device check) pass.
