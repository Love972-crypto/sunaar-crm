// Keeps customers.next_follow_up_at equal to the lead's NEXT open follow-up (20-Dec-2026).
//
// In this CRM a follow-up is a task that hangs off a lead. The column existed but nothing
// maintained it, so the "Next follow-up" line on the lead stayed blank however many follow-ups
// were planned. After any task write that can move the answer (create, new due time, done,
// cancelled, reopened) the caller runs this in the SAME transaction as the task write:
//
//   next_follow_up_at = the earliest due_at among the lead's open (pending / in progress) tasks,
//                       or NULL when it has none.
//
// "Open" deliberately includes an overdue task: a follow-up that was missed is still the next
// thing to do for that lead, and showing its (past) date is what tells the agent it is late.
//
// The task tables are the source of truth from the first task onward, so a date that was typed
// in or imported for a lead is replaced once that lead gets a task. Nothing else reads this
// column to make a decision (no filter, report, sweeper or automation), so this only changes
// what the lead's own page shows.
//
// Must be called with the transaction's client (req.db / withTenant client). tenant_id is passed
// explicitly: RLS scopes reads, the explicit filter keeps the statement index-friendly.
async function syncNextFollowUp(db, tenantId, customerId) {
  if (!tenantId || !customerId) return;
  await db.query(
    `UPDATE anvatrix.customers c
        SET next_follow_up_at = (
              SELECT min(t.due_at)
                FROM anvatrix.tasks t
               WHERE t.tenant_id = $1
                 AND t.customer_id = $2
                 AND t.status IN ('pending', 'in_progress')
                 AND t.due_at IS NOT NULL)
      WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL`,
    [tenantId, customerId]
  );
}

module.exports = { syncNextFollowUp };
