'use strict';
// ============================================================================
// "This lead is being worked on" — automatic lifecycle promotion (27-Aug-2026).
//
// WHY THIS EXISTS: the Lead Inbox now groups leads by lifecycle stage, so the tabs are only useful
// if a lead actually LEAVES the Lead bucket once somebody starts working it. Relying on the team to
// move every lead by hand does not survive contact with a real day — the live book had 164 leads and
// every single one was still at 'lead', because nothing in the product ever moved them.
//
// WHAT COUNTS AS WORK: a real, outbound, human touch on that specific lead —
//   • a call logged against the customer,
//   • an outbound WhatsApp message a human sent,
//   • a task created for the lead.
//
// The V2 device call-sync BATCH does not call this. That path is contractually one round-trip per
// batch (test/callSyncV2Batch.unit.test.js), so its promotion is folded into the customer UPDATE
// the batch already performs, in routes/calls.js. It applies the same 'lead'-only rule; the only
// difference is that it writes no transition row, because a static batch statement cannot probe
// for the Day-18 history columns first.
// Deliberately NOT counted: opening the lead, an inbound message, an AI auto-reply, or an import.
// Looking at a lead is not working it, and an automated reply is not a person picking it up.
//
// WHY NOT first_contacted_at: that column is stamped `now()` at CREATION (routes/customers.js) to
// start the SLA dwell clock, so every lead is "contacted" from birth. It answers a different
// question and cannot carry this one.
//
// SAFETY: this only ever moves 'lead' -> 'opportunity'. It can never touch a lead somebody already
// classified (opportunity/customer/won/lost), can never move a lead BACKWARD, and is idempotent —
// the second call is a no-op because the WHERE no longer matches. It mirrors what a manual move
// through PATCH /v1/customers/:id does: fresh dwell clock, re-armed SLA, and one appended history
// row, so the audit trail cannot tell the two apart except by the reason string.
//
// It must NEVER break its caller: logging a call or sending a message has to succeed even if this
// bookkeeping fails, so every path is wrapped and failures are warned, not thrown.
// ============================================================================
const logger = require('../logger');

/** The only stage this promotes FROM, and the one it promotes TO. */
const FROM_STAGE = 'lead';
const TO_STAGE = 'opportunity';

// Reasons are stored on the history row so a human reading the timeline can see WHY a lead moved
// without anyone having pressed a button. Keep them short and readable — they surface in the UI.
const REASONS = {
  call: 'Auto: first call logged',
  whatsapp: 'Auto: first WhatsApp message sent',
  task: 'Auto: first task created',
};

let _historyCols = false;
/**
 * Day-18 added from_lifecycle/to_lifecycle to customer_stage_transitions. Positive-only probe (the
 * repository's standard) so a server running this code before the migration still promotes the
 * lead — it just skips the history row rather than throwing.
 */
async function historyColumnsReady(db) {
  if (_historyCols === true) return true;
  try {
    const { rows } = await db.query(
      `SELECT COUNT(*)::int AS n FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'customer_stage_transitions'
          AND column_name IN ('from_lifecycle', 'to_lifecycle')`,
    );
    _historyCols = Number(rows[0].n) === 2;
  } catch { _historyCols = false; }
  return _historyCols;
}

/**
 * Promote a lead to 'opportunity' because real work just happened on it.
 *
 * @param {object} db        a queryable already bound to the tenant (the caller's transaction)
 * @param {object} opts
 * @param {string} opts.tenantId
 * @param {string} opts.customerId
 * @param {'call'|'whatsapp'|'task'} opts.trigger  what the work was
 * @param {string} [opts.actorId]  the user who did it, for the history row
 * @returns {Promise<boolean>} true only when THIS call performed the move
 */
async function markLeadWorked(db, { tenantId, customerId, trigger, actorId = null } = {}) {
  if (!db || !tenantId || !customerId) return false;
  try {
    // One statement decides and moves: the stage guard lives in the WHERE, so two concurrent
    // triggers on the same lead cannot both "win" and write two history rows.
    const { rows } = await db.query(
      `UPDATE anvatrix.customers
          SET lifecycle_stage = $3,
              stage_entered_at = now(),
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2
          AND lifecycle_stage = $4
          AND deleted_at IS NULL
      RETURNING stage_entered_at AS entered_at`,
      [tenantId, customerId, TO_STAGE, FROM_STAGE],
    );
    if (rows.length === 0) return false; // already worked, or already classified — nothing to do

    if (await historyColumnsReady(db)) {
      // duration_ms is deliberately left NULL: the UPDATE above already overwrote the previous
      // stage_entered_at, so the true dwell time is no longer available to measure honestly. A
      // wrong number in an audit trail is worse than an absent one.
      await db.query(
        `INSERT INTO anvatrix.customer_stage_transitions
           (tenant_id, customer_id, from_lifecycle, to_lifecycle, duration_ms, changed_by, reason)
         VALUES ($1, $2, $3, $4, NULL, $5, $6)`,
        [tenantId, customerId, FROM_STAGE, TO_STAGE, actorId,
          REASONS[trigger] || 'Auto: first activity'],
      );
    }
    return true;
  } catch (e) {
    // Bookkeeping must never fail the call/message/task that triggered it.
    logger.warn(
      { err: e.message, customerId, trigger },
      '[lead-work-state] could not promote the lead off the New bucket',
    );
    return false;
  }
}

module.exports = { markLeadWorked, FROM_STAGE, TO_STAGE, REASONS };
