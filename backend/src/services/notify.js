// Request-time notification dispatcher (Day 59) — for route handlers that fire a
// notification synchronously inside their per-request RLS transaction (req.db). Mirrors
// the background sweepers' contract (durable in-app row + post-commit best-effort FCM) but
// adapted to the request lifecycle:
//
//   • The in-app `notifications` rows are INSERTed on req.db INSIDE the handler, so they
//     COMMIT ATOMICALLY with the state transition (a throw rolls them back too). They carry
//     tenant_id = req.auth.tenantId so the FORCE-RLS WITH CHECK passes.
//   • The FCM push is registered via req.afterCommit (see middleware/tenantContext.js) so it
//     runs ONLY AFTER a successful COMMIT, on adminPool (req.db is released by then). It is
//     soft-fail (a dead FCM never rolls back the decision) and self-suppressing (the actor
//     gets the durable row but not a phone ping for their own action).
//
// Quiet hours APPLY to correction events (approval-workflow, not time-critical shift nudges)
// — pushAllowed is called WITHOUT ignoreQuietHours.
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const { pushAllowed } = require('./notifyPrefs');
const { eventMeta } = require('./eventTypes');
const logger = require('../logger');

// The ONLY two correction event_type strings (frozen in decisions/correction-flow.md). The
// Flutter side (_iconFor + the mute catalogue) must mirror these verbatim. Outcome
// (applied vs rejected) is carried in payload.final_status, NOT a third event type.
const CORRECTION_EVENTS = {
  requested: 'attendance.correction_requested', // → branch/company admins
  decided: 'attendance.correction_decided', // → the employee
};

// Recipients of a NEW correction request: the managers of the snapshot branch PLUS
// every tenant-wide admin/super_admin (they legitimately act at tier-1 across all branches).
// Runs on req.db (RLS-scoped to the tenant). NEVER `deleted_at` — users use `is_active`.
async function branchAdminRecipients(db, branchId) {
  const r = await db.query(
    `SELECT id FROM anvatrix.users
      WHERE is_active
        AND ( (role = 'manager' AND branch_id = $1) OR role IN ('admin','super_admin') )`,
    [branchId]
  );
  return r.rows.map((x) => x.id);
}

// Display meta for a correction notification body (employee name + the YYYY-MM-DD date).
// On req.db inside the txn; the row's record/user FKs are immutable so this is race-free.
async function correctionMeta(db, correctionId) {
  const r = await db.query(
    `SELECT u.name AS employee_name,
            to_char(ar.attendance_date,'YYYY-MM-DD') AS attendance_date
       FROM anvatrix.attendance_corrections c
       JOIN anvatrix.attendance_records ar ON ar.id = c.attendance_record_id
       JOIN anvatrix.users u ON u.id = c.requested_by_user_id
      WHERE c.id = $1`,
    [correctionId]
  );
  return r.rows[0] || {};
}

// Recipients of a branch_approved correction (tier-2): admins/super_admins only — company
// tier is intentionally cross-branch (NO branch filter).
async function companyAdminRecipients(db) {
  const r = await db.query(
    `SELECT id FROM anvatrix.users WHERE is_active AND role IN ('admin','super_admin')`
  );
  return r.rows.map((x) => x.id);
}

// ── Shared request-time dispatch core (Day 107 · §7.8) ───────────────────────────────
// The ONE place the "durable in-app row + post-commit gated FCM" contract lives. Writes the
// notifications rows on req.db INSIDE the handler's RLS txn (so they COMMIT atomically with the
// state change and roll back with it), then registers a best-effort FCM push on req.afterCommit
// (post-COMMIT, adminPool, self-suppressed for the actor, dead-token pruned). `priority` and the
// quiet-hours critical-override are derived from the frozen event catalogue (eventTypes.js) so a
// caller can never get them wrong — for every pre-107 caller the catalogue priority is HIGH and
// bypassesQuietHours is false, so existing behaviour is byte-identical.
//
// REQUEST-CONTEXT ONLY. The background sweepers (sla/reminder/attendanceReminder) own their own
// adminPool + BEGIN/COMMIT + SKIP-LOCKED claim lifecycle and must NOT call this — a guard throws
// if req.db / req.afterCommit are absent so a sweeper can never accidentally route through here.
async function dispatch(req, { recipients, eventType, title, body, deepLink, payload }) {
  if (!req || !req.db || !Array.isArray(req.afterCommit)) {
    throw new Error('notify.dispatch is request-context only (needs req.db + req.afterCommit)');
  }
  const tenantId = req.auth.tenantId;
  const actorId = req.auth.userId;
  const ids = [...new Set((recipients || []).filter(Boolean))];
  if (ids.length === 0) return;
  const meta = eventMeta(eventType);

  // Durable in-app rows — ONE multi-row INSERT (rows differ only by user_id). Priority comes
  // from the catalogue (HIGH for every pre-107 caller → unchanged).
  await req.db.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
     SELECT $1, uid, $2, $3, $4, $5, $6, $8
       FROM unnest($7::uuid[]) AS uid`,
    [tenantId, eventType, title, body, deepLink, payload || {}, ids, meta.priority]
  );

  // Post-commit best-effort FCM. req.db is gone here — adminPool only, always AND tenant_id.
  req.afterCommit.push(async () => {
    // Don't push to the actor for their own action (keep the durable row for the audit trail).
    const pushIds = ids.filter((id) => id !== actorId);
    if (pushIds.length === 0) return;

    const allowed = [];
    for (const uid of pushIds) {
      // eslint-disable-next-line no-await-in-loop
      if (await pushAllowed(adminPool, tenantId, uid, eventType, { ignoreQuietHours: meta.bypassesQuietHours })) {
        allowed.push(uid);
      }
    }
    if (allowed.length === 0) return;

    const tk = await adminPool.query(
      `SELECT fcm_token FROM anvatrix.device_tokens
        WHERE tenant_id = $1 AND user_id = ANY($2::uuid[]) AND is_active = TRUE`,
      [tenantId, allowed]
    );
    const tokens = tk.rows.map((x) => x.fcm_token);
    if (tokens.length === 0) return;

    const result = await sendToTokens({
      tokens,
      title,
      body,
      data: { type: eventType, deep_link: deepLink },
    });
    if (result.dead && result.dead.length > 0) {
      await adminPool.query(
        `UPDATE anvatrix.device_tokens SET is_active = FALSE
          WHERE tenant_id = $1 AND fcm_token = ANY($2::text[])`,
        [tenantId, result.dead]
      );
    }
    logger.info(
      { eventType, recipients: allowed.length, tokens: tokens.length, sent: result.success, failed: result.failure },
      '[notify] push sent'
    );
  });
}

/// Write the in-app rows (in-txn) + schedule the post-commit push. Call AFTER the CAS that
/// produced the transition (only when it actually changed a row). A no-op on empty recipients.
/// Thin wrapper over the shared dispatch core — kept as a named export so the correction routes
/// (and their tests) read unchanged.
async function notifyCorrection(req, opts) {
  return dispatch(req, opts);
}

// ── Leave (Sprint 13, Day 62) — PARALLEL to the correction exports. notifyCorrection +
// correctionMeta are left untouched (correctionMeta is bound to the attendance_corrections
// tables; reusing it for leave would throw + risk the Day-60 regression suite). Two frozen
// event strings in a clean `leave.` namespace; outcome carried in payload.final_status. ──
const LEAVE_EVENTS = {
  requested: 'leave.leave_requested', // → the manager/approver
  decided: 'leave.leave_decided', // → the employee (final_status: approved/rejected/cancelled/withdrawn)
};

// A leave request's approver recipients, resolved via the routing fallback so a request ALWAYS
// surfaces to someone: the requester's reporting manager (if active) → else the branch manager
// (a BARE UUID, no FK — verify it's an active user) → else ALL admins/super_admins. On req.db
// (RLS-scoped). The GET /requests queue mirrors this same chain so notify ⟷ queue never diverge.
async function leaveManagerRecipients(db, leaveRequestId) {
  const r = await db.query(
    `SELECT u.reporting_to_user_id, b.manager_user_id
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.users u ON u.id = lr.user_id
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id
      WHERE lr.id = $1`,
    [leaveRequestId]
  );
  const row = r.rows[0];
  if (!row) return [];
  if (row.reporting_to_user_id) {
    const m = await db.query('SELECT 1 FROM anvatrix.users WHERE id = $1 AND is_active', [row.reporting_to_user_id]);
    if (m.rows.length) return [row.reporting_to_user_id];
  }
  if (row.manager_user_id) {
    const bm = await db.query('SELECT 1 FROM anvatrix.users WHERE id = $1 AND is_active', [row.manager_user_id]);
    if (bm.rows.length) return [row.manager_user_id];
  }
  const admins = await db.query("SELECT id FROM anvatrix.users WHERE is_active AND role IN ('admin','super_admin')");
  return admins.rows.map((x) => x.id);
}

// Display meta for a leave notification body (employee name + the date range).
async function leaveMeta(db, leaveRequestId) {
  const r = await db.query(
    `SELECT u.name AS employee_name,
            to_char(lr.from_date,'YYYY-MM-DD') AS from_date,
            to_char(lr.to_date,'YYYY-MM-DD') AS to_date
       FROM anvatrix.leave_requests lr
       JOIN anvatrix.users u ON u.id = lr.user_id
      WHERE lr.id = $1`,
    [leaveRequestId]
  );
  return r.rows[0] || {};
}

// Identical contract to notifyCorrection (in-app rows in-txn + post-commit best-effort FCM +
// self-suppress) — kept SEPARATE so the correction path is never touched. Call AFTER the CAS.
async function notifyLeave(req, opts) {
  return dispatch(req, opts);
}

// ── Coaching (Sprint 20, Day 99) — PARALLEL to correction/leave, kept SEPARATE so those
// paths are never touched. ONE frozen event string (Flutter _iconFor + the mute catalogue
// must mirror it verbatim). This is event #18 beyond the §7.8 17-event taxonomy; the Day-107
// centralized dispatcher must enumerate it (see the TODO at the manager-feedback route). ──
const COACHING_EVENTS = {
  feedback: 'call.coaching_feedback', // → the call's agent, when a manager adds review feedback
};

// Identical contract to notifyLeave (in-app row in-txn + post-commit best-effort FCM +
// self-suppress). The SOLE recipient is the call's agent; the manager-feedback route only
// calls this when the reviewer is NOT the agent, so the self-suppress never fires in practice
// but is kept for parity. Reuses the existing 'anvatrix_default' channel via sendToTokens.
async function notifyCoaching(req, opts) {
  return dispatch(req, opts);
}

// ── Lead assignment (Sprint 22, Day 107) — the ONE new §7.8 producer wired this day, the
// proof event for the centralized dispatcher. PARALLEL to correction/leave/coaching; those
// paths are untouched. The SOLE recipient is the NEW assignee; dispatch's self-suppress keeps
// the durable in-app row but skips the push when an agent assigns a lead to THEMSELVES. The
// `lead` deep-link host already routes anvatrix://lead/<id> → /app/leads/<id> (core/deep_link.dart),
// so no new client route is needed. event_type 'lead.assigned' matches §7.8 verbatim. ──
const LEAD_EVENTS = {
  assigned: 'lead.assigned', // → the newly-assigned agent (fires only on a real assignee change)
};

// `customer` is the patched row (PATCH /v1/customers/:id RETURNING *) — used for the body name
// and the deep link. The caller fires this ONLY when the assignee actually changed to a different
// non-null user, AFTER the committed UPDATE (see the customers.js PATCH wiring + the tenantContext
// commit-on-4xx note), and SAVEPOINT-isolates it so a notify hiccup can't roll back the assignment.
// Bulk re-assignment: ONE notification saying how many, never one per lead.
async function notifyLeadsAssigned(req, { recipient, count }) {
  if (!recipient || !count) return undefined;
  return dispatch(req, {
    recipients: [recipient],
    eventType: LEAD_EVENTS.assigned,
    title: count === 1 ? 'New lead assigned' : `${count} leads assigned`,
    body: count === 1
      ? 'A lead has been assigned to you'
      : `${count} leads have been assigned to you`,
    deepLink: 'anvatrix://leads',
    payload: { count },
  });
}

async function notifyLeadAssigned(req, { recipients, customer }) {
  const who = (customer && customer.name) || 'A lead';
  return dispatch(req, {
    recipients,
    eventType: LEAD_EVENTS.assigned,
    title: 'New lead assigned',
    body: `${who} has been assigned to you`,
    deepLink: `anvatrix://lead/${customer.id}`,
    payload: { customer_id: customer.id },
  });
}

// ── Movement tracking (GPStacking Phase 1) — PARALLEL to leave/correction, kept SEPARATE so those
// paths are never touched. Two frozen event strings in a clean `movement.` namespace; the outcome
// (approved/rejected/cancelled) rides in payload.final_status, NOT a third event type. The Flutter
// mirror (_iconFor + the mute catalogue) must enumerate these verbatim. ──
const MOVEMENT_EVENTS = {
  requested: 'movement.movement_requested', // → the approver
  decided: 'movement.movement_decided', // → the employee (final_status: approved/rejected/cancelled)
};

// A movement request's approver recipients, resolved via the SAME routing fallback as leave so a
// request ALWAYS surfaces to someone: the requester's reporting manager (if active) → else the SNAPSHOT
// branch's manager (bare UUID, verify active) → else ALL admins/super_admins. On req.db (RLS-scoped).
// Uses mr.branch_id (the request-time snapshot) so notify ⟷ the /requests queue never diverge.
async function movementApproverRecipients(db, movementRequestId) {
  const r = await db.query(
    `SELECT u.reporting_to_user_id, b.manager_user_id
       FROM anvatrix.movement_requests mr
       JOIN anvatrix.users u ON u.id = mr.requested_by_user_id
       LEFT JOIN anvatrix.branches b ON b.id = mr.branch_id
      WHERE mr.id = $1`,
    [movementRequestId]
  );
  const row = r.rows[0];
  if (!row) return [];
  if (row.reporting_to_user_id) {
    const m = await db.query('SELECT 1 FROM anvatrix.users WHERE id = $1 AND is_active', [row.reporting_to_user_id]);
    if (m.rows.length) return [row.reporting_to_user_id];
  }
  if (row.manager_user_id) {
    const bm = await db.query('SELECT 1 FROM anvatrix.users WHERE id = $1 AND is_active', [row.manager_user_id]);
    if (bm.rows.length) return [row.manager_user_id];
  }
  const admins = await db.query("SELECT id FROM anvatrix.users WHERE is_active AND role IN ('admin','super_admin')");
  return admins.rows.map((x) => x.id);
}

// Display meta for a movement notification body (employee name + the trip purpose).
async function movementMeta(db, movementRequestId) {
  const r = await db.query(
    `SELECT u.name AS employee_name, mr.purpose
       FROM anvatrix.movement_requests mr
       JOIN anvatrix.users u ON u.id = mr.requested_by_user_id
      WHERE mr.id = $1`,
    [movementRequestId]
  );
  return r.rows[0] || {};
}

// Identical contract to notifyLeave (in-app rows in-txn + post-commit best-effort FCM + self-suppress).
async function notifyMovement(req, opts) {
  return dispatch(req, opts);
}

module.exports = {
  dispatch,
  CORRECTION_EVENTS,
  branchAdminRecipients,
  companyAdminRecipients,
  correctionMeta,
  notifyCorrection,
  LEAVE_EVENTS,
  leaveManagerRecipients,
  leaveMeta,
  notifyLeave,
  COACHING_EVENTS,
  notifyCoaching,
  LEAD_EVENTS,
  notifyLeadAssigned,
  notifyLeadsAssigned,
  MOVEMENT_EVENTS,
  movementApproverRecipients,
  movementMeta,
  notifyMovement,
};
