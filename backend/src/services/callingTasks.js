// ============================================================================
// CRM-Lite calling — the daily calling list (23-Dec-2026, owner request).
// ============================================================================
// Three kinds of call, all built from the ERP mirror (services/erpLink.js keeps it fresh):
//
//   thank_you            every customer who BOUGHT yesterday (real sale, value above zero) —
//                        one call per customer, however many bills.
//   birthday/anniversary every ERP customer whose day is today (the "celebration" duty).
//   kitty                every customer with a running scheme account that has an instalment
//                        pending — the RSO app's own rule (min(draw, total) − paid, account
//                        active + open). One call per customer per month; two or more pending
//                        come first.
//
// One call per (kind, customer mobile, period): the dedupe key makes the build safe to run any
// number of times. Calls are shared out equally among the people who hold that duty
// (calling_duties); an admin can move any call by hand.
//
// Like erpLink.js every function takes the connection and pins tenant_id itself.
// ============================================================================

const { MAX_CUSTOMERS_PER_MOBILE } = require('./erpBillMatch');

const KINDS = Object.freeze(['thank_you', 'birthday', 'anniversary', 'kitty']);
// A duty covers one or two kinds: one person wishes both birthdays and anniversaries.
const DUTIES = Object.freeze({
  thank_you: ['thank_you'],
  celebration: ['birthday', 'anniversary'],
  kitty: ['kitty'],
});
const DUTY_OF = Object.freeze({ thank_you: 'thank_you', birthday: 'celebration', anniversary: 'celebration', kitty: 'kitty' });
const OUTCOMES = Object.freeze([
  'spoke', 'wished', 'will_pay', 'paid', 'no_answer', 'call_back', 'wrong_number', 'not_interested',
]);
// How far back a missed thank-you is still worth building (the server was off for a day or two).
const CATCH_UP_DAYS = 3;

// A number that can be rung and belongs to one household — not blank, not 9999999999, not the
// showroom's own phone sitting on hundreds of customers.
const USABLE_MOBILE_SQL = (col, tenantParam) => `${col} ~ '^[6-9][0-9]{9}$'
   AND ${col} !~ '^([0-9])\\1{9}$'
   AND (SELECT count(*) FROM anvatrix.erp_customers s
         WHERE s.tenant_id = ${tenantParam} AND s.mobile10 = ${col}) <= ${MAX_CUSTOMERS_PER_MOBILE}
   AND NOT EXISTS (SELECT 1 FROM anvatrix.erp_customers s
                    WHERE s.tenant_id = ${tenantParam} AND s.mobile10 = ${col} AND s.do_not_contact)`;

/**
 * Share calls out equally. tasks: ids in the order they should be handed out (most urgent
 * first); users: ids that hold the duty; load: Map(userId → calls they already have).
 * Each call goes to whoever has the fewest so far (ties: the order of `users`), so a person who
 * joined today catches up before anybody else gets more. → [{ id, userId }]
 */
function distribute(tasks, users, load = new Map()) {
  if (users.length === 0) return [];
  const count = new Map(users.map((u) => [u, load.get(u) || 0]));
  return tasks.map((id) => {
    let best = users[0];
    for (const u of users) if (count.get(u) < count.get(best)) best = u;
    count.set(best, count.get(best) + 1);
    return { id, userId: best };
  });
}

const addDays = (ymd, n) => {
  const d = new Date(Date.UTC(Number(ymd.slice(0, 4)), Number(ymd.slice(5, 7)) - 1, Number(ymd.slice(8, 10)) + n));
  return d.toISOString().slice(0, 10);
};
const isLeapYear = (y) => (y % 4 === 0 && y % 100 !== 0) || y % 400 === 0;

// The month-day pairs celebrated on `today`: a 29-Feb birthday is wished on 28-Feb in a year
// that has no 29th.
function celebrationDays(today) {
  const y = Number(today.slice(0, 4));
  const m = Number(today.slice(5, 7));
  const d = Number(today.slice(8, 10));
  const days = [[m, d]];
  if (m === 2 && d === 28 && !isLeapYear(y)) days.push([2, 29]);
  return days;
}

async function buildThankYou(db, tenantId, today) {
  let made = 0;
  for (let back = CATCH_UP_DAYS; back >= 1; back -= 1) {
    const billDay = addDays(today, -back);
    // eslint-disable-next-line no-await-in-loop
    const { rowCount } = await db.query(
      `INSERT INTO anvatrix.calling_tasks
         (tenant_id, kind, dedupe_key, due_date, customer_name, mobile10, erp_customer_key, branch_code, detail)
       SELECT $1, 'thank_you', 'ty:' || $2::text || ':' || g.mobile10, ($2::date + 1), g.customer_name, g.mobile10,
              g.erp_customer_key, g.branch_code,
              jsonb_build_object('bill_date', $2::text, 'amount', g.amount, 'bills', g.bills)
         FROM (SELECT b.mobile10,
                      (array_agg(b.customer_name ORDER BY b.net_amount DESC))[1] AS customer_name,
                      (array_agg(b.erp_customer_key ORDER BY b.net_amount DESC))[1] AS erp_customer_key,
                      (array_agg(b.branch_code ORDER BY b.net_amount DESC))[1] AS branch_code,
                      sum(b.net_amount) AS amount,
                      jsonb_agg(jsonb_build_object('number', b.invoice_no, 'amount', b.net_amount, 'showroom', b.branch_code)
                                ORDER BY b.net_amount DESC) AS bills
                 FROM anvatrix.erp_bills b
                WHERE b.tenant_id = $1 AND b.bill_date = $2::date
                  AND b.is_sale AND b.net_amount > 0 AND NOT b.is_fully_returned
                  AND b.mobile10 IS NOT NULL AND ${USABLE_MOBILE_SQL('b.mobile10', '$1')}
                GROUP BY b.mobile10) g
       ON CONFLICT (tenant_id, dedupe_key) DO NOTHING`,
      [tenantId, billDay]
    );
    made += rowCount;
  }
  return made;
}

async function buildCelebrations(db, tenantId, today) {
  let made = 0;
  for (const [kind, col, tag] of [['birthday', 'birthday', 'bd'], ['anniversary', 'anniversary', 'an']]) {
    for (const [m, d] of celebrationDays(today)) {
      // eslint-disable-next-line no-await-in-loop
      const { rowCount } = await db.query(
        `INSERT INTO anvatrix.calling_tasks
           (tenant_id, kind, dedupe_key, due_date, customer_name, mobile10, erp_customer_key, branch_code, detail)
         SELECT $1, '${kind}', '${tag}:' || $2::text || ':' || g.mobile10, $2::date, g.customer_name, g.mobile10,
                g.erp_customer_key, g.branch_code, jsonb_build_object('names', g.names)
           FROM (SELECT ec.mobile10,
                        (array_agg(ec.name ORDER BY ec.erp_customer_key))[1] AS customer_name,
                        (array_agg(ec.erp_customer_key ORDER BY ec.erp_customer_key))[1] AS erp_customer_key,
                        (array_agg(ec.branch_code ORDER BY ec.erp_customer_key))[1] AS branch_code,
                        jsonb_agg(DISTINCT ec.name) AS names
                   FROM anvatrix.erp_customers ec
                  WHERE ec.tenant_id = $1 AND ec.${col} IS NOT NULL
                    AND EXTRACT(MONTH FROM ec.${col}) = $3 AND EXTRACT(DAY FROM ec.${col}) = $4
                    AND ec.mobile10 IS NOT NULL AND ${USABLE_MOBILE_SQL('ec.mobile10', '$1')}
                  GROUP BY ec.mobile10) g
         ON CONFLICT (tenant_id, dedupe_key) DO NOTHING`,
        [tenantId, today, m, d]
      );
      made += rowCount;
    }
  }
  return made;
}

async function buildKitty(db, tenantId, today) {
  const month = today.slice(0, 7);
  const dueSql = `
    SELECT k.mobile10,
           (array_agg(k.customer_name ORDER BY k.pending_installments DESC, k.account_key))[1] AS customer_name,
           (array_agg(k.branch_code ORDER BY k.pending_installments DESC, k.account_key))[1] AS branch_code,
           max(k.pending_installments) AS pending,
           sum(k.pending_installments * COALESCE(k.installment_amount, 0)) AS amount,
           jsonb_agg(jsonb_build_object('scheme', k.scheme_type, 'account', k.scheme_account_no,
                                        'pending', k.pending_installments, 'installment', k.installment_amount,
                                        'showroom', k.branch_code)
                     ORDER BY k.pending_installments DESC, k.account_key) AS accounts
      FROM anvatrix.erp_kitty_accounts k
     WHERE k.tenant_id = $1 AND k.is_actionable AND k.pending_installments >= 1
       AND k.mobile10 IS NOT NULL AND ${USABLE_MOBILE_SQL('k.mobile10', '$1')}
     GROUP BY k.mobile10`;

  const ins = await db.query(
    `INSERT INTO anvatrix.calling_tasks
       (tenant_id, kind, dedupe_key, due_date, customer_name, mobile10, branch_code, detail)
     SELECT $1, 'kitty', 'kt:' || $2::text || ':' || g.mobile10, $3::date, g.customer_name, g.mobile10, g.branch_code,
            jsonb_build_object('pending', g.pending, 'amount', g.amount, 'accounts', g.accounts)
       FROM (${dueSql}) g
     ON CONFLICT (tenant_id, dedupe_key) DO NOTHING`,
    [tenantId, month, today]
  );
  // A call still to be made shows what is pending NOW, not what was pending when it was listed.
  await db.query(
    `UPDATE anvatrix.calling_tasks t
        SET detail = jsonb_build_object('pending', g.pending, 'amount', g.amount, 'accounts', g.accounts)
       FROM (${dueSql}) g
      WHERE t.tenant_id = $1 AND t.kind = 'kitty' AND t.status = 'pending'
        AND t.dedupe_key = 'kt:' || $2::text || ':' || g.mobile10
        AND (t.detail->>'pending')::int IS DISTINCT FROM g.pending`,
    [tenantId, month]
  );
  // Paid up since it was listed → nothing to ask for. Last month's unmade calls close too: this
  // month's list starts again from what is pending now.
  const closed = await db.query(
    `UPDATE anvatrix.calling_tasks t
        SET status = 'closed',
            outcome = CASE WHEN t.dedupe_key LIKE 'kt:' || $2::text || ':%' THEN 'paid' ELSE t.outcome END,
            completed_at = now()
      WHERE t.tenant_id = $1 AND t.kind = 'kitty' AND t.status = 'pending'
        AND (t.dedupe_key NOT LIKE 'kt:' || $2::text || ':%'
             OR NOT EXISTS (SELECT 1 FROM anvatrix.erp_kitty_accounts k
                             WHERE k.tenant_id = $1 AND k.mobile10 = t.mobile10
                               AND k.is_actionable AND k.pending_installments >= 1))`,
    [tenantId, month]
  );
  return { made: ins.rowCount, closed: closed.rowCount };
}

// Hand every unassigned pending call to somebody who holds its duty.
async function assignUnassigned(db, tenantId) {
  let assigned = 0;
  for (const [duty, kinds] of Object.entries(DUTIES)) {
    // eslint-disable-next-line no-await-in-loop
    const { rows: holders } = await db.query(
      `SELECT d.user_id
         FROM anvatrix.calling_duties d
         JOIN anvatrix.users u ON u.id = d.user_id AND u.tenant_id = d.tenant_id
        WHERE d.tenant_id = $1 AND d.kind = $2 AND u.is_active
        ORDER BY u.name, u.id`,
      [tenantId, duty]
    );
    if (holders.length === 0) continue;
    const users = holders.map((h) => h.user_id);
    // eslint-disable-next-line no-await-in-loop
    const { rows: todo } = await db.query(
      `SELECT id FROM anvatrix.calling_tasks
        WHERE tenant_id = $1 AND kind = ANY($2::text[]) AND status = 'pending' AND assigned_to_user_id IS NULL
        ORDER BY COALESCE((detail->>'pending')::int, 0) DESC, due_date, mobile10`,
      [tenantId, kinds]
    );
    if (todo.length === 0) continue;
    // eslint-disable-next-line no-await-in-loop
    const { rows: loads } = await db.query(
      `SELECT assigned_to_user_id AS user_id, count(*)::int AS n
         FROM anvatrix.calling_tasks
        WHERE tenant_id = $1 AND kind = ANY($2::text[]) AND status = 'pending' AND assigned_to_user_id = ANY($3::uuid[])
        GROUP BY 1`,
      [tenantId, kinds, users]
    );
    const plan = distribute(todo.map((t) => t.id), users, new Map(loads.map((l) => [l.user_id, l.n])));
    for (let i = 0; i < plan.length; i += 2000) {
      const part = plan.slice(i, i + 2000);
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `UPDATE anvatrix.calling_tasks t
            SET assigned_to_user_id = x.user_id
           FROM unnest($2::uuid[], $3::uuid[]) AS x(id, user_id)
          WHERE t.tenant_id = $1 AND t.id = x.id AND t.assigned_to_user_id IS NULL`,
        [tenantId, part.map((p) => p.id), part.map((p) => p.userId)]
      );
    }
    assigned += plan.length;
  }
  return assigned;
}

// The whole daily build for one company's calendar day.
async function buildDay(db, tenantId, today) {
  const thankYou = await buildThankYou(db, tenantId, today);
  const celebrations = await buildCelebrations(db, tenantId, today);
  const kitty = await buildKitty(db, tenantId, today);
  const assigned = await assignUnassigned(db, tenantId);
  await db.query(
    `UPDATE anvatrix.erp_sync_state SET tasks_built_for = $2::date, updated_at = now() WHERE tenant_id = $1`,
    [tenantId, today]
  );
  return { thank_you: thankYou, celebrations, kitty: kitty.made, kitty_closed: kitty.closed, assigned };
}

module.exports = {
  KINDS, DUTIES, DUTY_OF, OUTCOMES, distribute, celebrationDays,
  buildThankYou, buildCelebrations, buildKitty, assignUnassigned, buildDay,
};
