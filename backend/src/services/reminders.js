// Task-reminder scheduling (apptask Day 17 · §7.5/§7.8).
//
// schedule / reschedule / cancel write rows into anvatrix.task_reminders. Callers
// pass the REQUEST's tenant transaction client (req.db) so these writes commit
// ATOMICALLY with the task mutation (tenantContext COMMITs on a <500 finish,
// ROLLBACKs on a 5xx). tenant_id is passed explicitly: RLS scopes READS, but the
// column is NOT NULL and the WITH CHECK policy rejects a mismatched tenant.
//
// Resilience: reminder scheduling is a SECONDARY side-effect and must never break
// the user's primary task write. Each public op runs inside a SAVEPOINT, so:
//   • a missing task_reminders table (the feature deployed but the Day-17 migration
//     not run yet → SQLSTATE 42P01) is downgraded to a one-line warning and the
//     task write still commits;
//   • any OTHER error rolls back ONLY the reminder work and re-throws, so a real
//     bug still surfaces (and, inside the request txn, rolls the task back too —
//     the atomic behaviour the design intends).
// MUST be called within a transaction (req.db / withTenant) — SAVEPOINT requires one.
//
// Two reminder kinds per task (enum anvatrix.reminder_kind):
//   'early' — a lead-time nudge that fires REMINDER_LEAD_MINUTES before due_at
//             (the §7.8 `task.due_1h` notification; default 60 min).
//   'due'   — fires AT due_at (the §7.8 `task.due_now` notification).
// (Named 'early', not 'lead', to avoid confusion with a sales "lead" / lifecycle
// stage — in this CRM "lead" is overloaded. 'early' == lead-time/advance.)
//
// Idempotent: the partial-unique index uq_task_reminders_live (task_id, kind)
// WHERE status='pending' + ON CONFLICT … DO NOTHING means re-scheduling the same
// task can never create a duplicate live reminder.
const { config } = require('../config');
const logger = require('../logger');

const LEAD_MINUTES = config.reminders.leadMinutes;
const TERMINAL = new Set(['completed', 'cancelled']);

// Run a reminder op inside a SAVEPOINT so a failure can't poison the caller's task
// transaction. Missing table (42P01) → warn + skip; anything else → rethrow.
async function guarded(db, label, fn) {
  try {
    await db.query('SAVEPOINT anv_reminders');
    await fn();
    await db.query('RELEASE SAVEPOINT anv_reminders');
  } catch (e) {
    await db.query('ROLLBACK TO SAVEPOINT anv_reminders').catch(() => {});
    if (e && e.code === '42P01') {
      logger.warn(
        `[reminders] anvatrix.task_reminders missing — skipped ${label}. Run the Day-17 migration (npm run migrate && npm run migrate:rls).`
      );
      return;
    }
    throw e;
  }
}

// Insert the pending reminders for `task`. No-op when the task can't have any
// (no due date, unassigned, terminal, or already past due). `task` must carry
// id, tenant_id, assigned_to_user_id, due_at, status — exactly the columns a
// task INSERT/UPDATE `RETURNING *` provides.
async function scheduleRaw(db, task) {
  if (!task || !task.due_at || !task.assigned_to_user_id) return;
  if (TERMINAL.has(task.status)) return;

  const due = new Date(task.due_at);
  const now = Date.now();
  if (Number.isNaN(due.getTime()) || due.getTime() <= now) return; // past/invalid due → nothing to schedule

  const earlyFire = new Date(due.getTime() - LEAD_MINUTES * 60_000);
  const rows = [];
  // Only an 'early' nudge with a POSITIVE lead that is still in the future. The
  // `LEAD_MINUTES > 0` guard means leadMinutes=0 ("no advance nudge") never inserts
  // an 'early' row with fire_at == due — which would otherwise double-fire next to
  // the 'due' row (identical fire_at, dedup can't catch a same-tick tie).
  if (LEAD_MINUTES > 0 && earlyFire.getTime() > now) rows.push(['early', earlyFire]);
  rows.push(['due', due]);

  for (const [kind, fireAt] of rows) {
    await db.query(
      `INSERT INTO anvatrix.task_reminders
         (tenant_id, task_id, user_id, kind, fire_at, due_at_snapshot)
       VALUES ($1, $2, $3, $4, $5, $6)
       ON CONFLICT (task_id, kind) WHERE status = 'pending' DO NOTHING`,
      [task.tenant_id, task.id, task.assigned_to_user_id, kind, fireAt, due]
    );
  }
}

// Cancel all LIVE (pending) reminders for a task. Idempotent; soft (keeps the
// sent/cancelled history rows for audit, and they fall out of the hot index).
async function cancelRaw(db, taskId) {
  await db.query(
    `UPDATE anvatrix.task_reminders
        SET status = 'cancelled'
      WHERE task_id = $1 AND status = 'pending'`,
    [taskId]
  );
}

// ── public, SAVEPOINT-guarded entry points ──────────────────────────────────
function schedule(db, task) {
  return guarded(db, 'schedule', () => scheduleRaw(db, task));
}

function cancel(db, taskId) {
  return guarded(db, 'cancel', () => cancelRaw(db, taskId));
}

// due_at / assignee / (re)open changed → drop the old pending rows and rebuild
// from the task's current state (one savepoint around both).
function reschedule(db, task) {
  return guarded(db, 'reschedule', async () => {
    await cancelRaw(db, task.id);
    await scheduleRaw(db, task);
  });
}

module.exports = { schedule, reschedule, cancel, LEAD_MINUTES };
