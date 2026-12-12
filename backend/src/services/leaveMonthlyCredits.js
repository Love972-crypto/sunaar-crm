// Exactly-once monthly leave-assignment credits.
//
// The tenant/month advisory lock closes the assignment-vs-sweeper visibility
// race. The narrow ledger is the accounting fence: a balance changes only for
// rows newly inserted into leave_assignment_monthly_credits.

const MONTHLY_SOURCES = new Set(['sweeper', 'assignment_catchup']);

function accrualLockKey(tenantId, accrualMonth) {
  return `leave-monthly-accrual:${tenantId}:${accrualMonth}`;
}

async function lockAccrualMonth(db, tenantId, accrualMonth) {
  await db.query(
    'SELECT pg_advisory_xact_lock(hashtextextended($1, 0))',
    [accrualLockKey(tenantId, accrualMonth)]
  );
}

async function getTenantLocalMonth(db, tenantId) {
  const { rows } = await db.query(
    `SELECT to_char(
              (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date,
              'YYYY-MM-DD'
            ) AS today,
            to_char(
              date_trunc('month', now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date,
              'YYYY-MM-DD'
            ) AS month_start,
            to_char(
              (date_trunc('month', now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))
                + interval '1 month - 1 day')::date,
              'YYYY-MM-DD'
            ) AS month_end
       FROM anvatrix.tenants t
       LEFT JOIN LATERAL (
         SELECT timezone
           FROM anvatrix.branches
          WHERE tenant_id=t.id AND timezone IS NOT NULL
          ORDER BY (code='HQ') DESC, created_at ASC
          LIMIT 1
       ) b ON TRUE
      WHERE t.id=$1`,
    [tenantId]
  );
  return rows[0] || null;
}

async function findClaimedRun(db, tenantId, accrualMonth) {
  const { rows } = await db.query(
    `SELECT id, to_char(fy_start_date,'YYYY-MM-DD') AS fy_start_date
       FROM anvatrix.leave_accrual_runs
      WHERE tenant_id=$1 AND accrual_month=$2::date
      ORDER BY processed_at DESC
      LIMIT 1`,
    [tenantId, accrualMonth]
  );
  return rows[0] || null;
}

async function findClaimedRunsForRange(
  db,
  tenantId,
  { effectiveFrom, effectiveTo = null, throughMonth }
) {
  const { rows } = await db.query(
    `SELECT id, to_char(fy_start_date,'YYYY-MM-DD') AS fy_start_date,
            to_char(accrual_month,'YYYY-MM-DD') AS accrual_month
       FROM anvatrix.leave_accrual_runs
      WHERE tenant_id=$1
        AND accrual_month <= $4::date
        AND (accrual_month + interval '1 month - 1 day')::date >= $2::date
        AND ($3::date IS NULL OR accrual_month <= $3::date)
      ORDER BY accrual_month`,
    [tenantId, effectiveFrom, effectiveTo, throughMonth]
  );
  return rows;
}

async function postMonthlyCredits({
  db,
  tenantId,
  runId,
  fyStart,
  accrualMonth,
  source,
  postedByUserId = null,
  assignmentIds = null,
}) {
  if (!MONTHLY_SOURCES.has(source)) throw new Error('invalid_monthly_credit_source');
  const ids = assignmentIds == null ? null : [...new Set(assignmentIds)];
  if (ids != null && ids.length === 0) return { balanceRows: 0 };

  const result = await db.query(
    `WITH candidates AS (
       SELECT ela.id AS assignment_id, ela.user_id, ela.leave_type_id,
              ROUND(ela.entitlement_amount *
                ((LEAST(COALESCE(ela.effective_to, $3::date + interval '1 month - 1 day'),
                         COALESCE(u.date_of_leaving, $3::date + interval '1 month - 1 day'),
                         $3::date + interval '1 month - 1 day')::date
                  - GREATEST(ela.effective_from, COALESCE(u.date_of_joining, $3::date),
                             $3::date)::date + 1)::numeric
                 / date_part('day', ($3::date + interval '1 month - 1 day'))::numeric), 2) AS amount
         FROM anvatrix.employee_leave_assignments ela
         JOIN anvatrix.users u
           ON u.id=ela.user_id AND u.tenant_id=ela.tenant_id
         JOIN anvatrix.leave_types lt
           ON lt.id=ela.leave_type_id AND lt.tenant_id=ela.tenant_id
        WHERE ela.tenant_id=$1 AND ela.accrual_pattern='monthly'
          AND ela.cancelled_at IS NULL
          AND ($7::uuid[] IS NULL OR ela.id=ANY($7::uuid[]))
          AND ela.effective_from <= ($3::date + interval '1 month - 1 day')::date
          AND (ela.effective_to IS NULL OR ela.effective_to >= $3::date)
          AND u.is_active=TRUE AND u.role <> 'super_admin'
          AND (u.date_of_leaving IS NULL OR u.date_of_leaving >= $3::date)
          AND (u.date_of_joining IS NULL
               OR u.date_of_joining <= ($3::date + interval '1 month - 1 day')::date)
          AND lt.is_active=TRUE
     ), fresh AS (
       INSERT INTO anvatrix.leave_assignment_monthly_credits
         (tenant_id, assignment_id, accrual_run_id, user_id, leave_type_id,
          fy_start_date, accrual_month, credited_amount, source, posted_by_user_id)
       SELECT $1, c.assignment_id, $4, c.user_id, c.leave_type_id,
              $2::date, $3::date, c.amount, $5, $6
         FROM candidates c
        WHERE c.amount > 0
       ON CONFLICT (tenant_id, assignment_id, accrual_month) DO NOTHING
       RETURNING user_id, leave_type_id, fy_start_date, credited_amount
     ), totals AS (
       SELECT user_id, leave_type_id, fy_start_date,
              SUM(credited_amount)::numeric AS amount
         FROM fresh
        GROUP BY user_id, leave_type_id, fy_start_date
     )
     INSERT INTO anvatrix.leave_balances
       (tenant_id, user_id, leave_type_id, fy_start_date, accrued)
     SELECT $1, user_id, leave_type_id, fy_start_date, amount FROM totals
     ON CONFLICT (tenant_id, user_id, leave_type_id, fy_start_date)
     DO UPDATE SET accrued=anvatrix.leave_balances.accrued + EXCLUDED.accrued,
                   updated_at=now()
     RETURNING user_id`,
    [tenantId, fyStart, accrualMonth, runId, source, postedByUserId, ids]
  );
  return { balanceRows: result.rowCount };
}

async function listOpenCreditMonths(db, tenantId, assignmentId, fromMonth) {
  const { rows } = await db.query(
    `SELECT to_char(accrual_month,'YYYY-MM-DD') AS accrual_month
       FROM anvatrix.leave_assignment_monthly_credits
      WHERE tenant_id=$1 AND assignment_id=$2 AND reversed_at IS NULL
        AND accrual_month >= $3::date
      ORDER BY accrual_month`,
    [tenantId, assignmentId, fromMonth]
  );
  return rows.map((r) => r.accrual_month);
}

/** Snap a computed leave amount to the ledger's NUMERIC(_,2) precision. */
function round2(value) {
  return Math.round((Number(value) + Number.EPSILON) * 100) / 100;
}

async function reverseOpenMonthlyCredits({
  db,
  tenantId,
  assignmentId,
  fromMonth,
  reversedByUserId,
}) {
  const credits = (await db.query(
    `SELECT id, user_id, leave_type_id,
            to_char(fy_start_date,'YYYY-MM-DD') AS fy_start_date,
            credited_amount
       FROM anvatrix.leave_assignment_monthly_credits
      WHERE tenant_id=$1 AND assignment_id=$2 AND reversed_at IS NULL
        AND accrual_month >= $3::date
      ORDER BY accrual_month DESC
      FOR UPDATE`,
    [tenantId, assignmentId, fromMonth]
  )).rows;

  let reversedTotal = 0;
  let retainedTotal = 0;
  for (const credit of credits) {
    // eslint-disable-next-line no-await-in-loop
    const balance = (await db.query(
      `SELECT accrued, closing
         FROM anvatrix.leave_balances
        WHERE tenant_id=$1 AND user_id=$2 AND leave_type_id=$3
          AND fy_start_date=$4::date
        FOR UPDATE`,
      [tenantId, credit.user_id, credit.leave_type_id, credit.fy_start_date]
    )).rows[0];
    if (!balance) throw new Error('monthly_credit_balance_missing');

    const credited = Number(credit.credited_amount);
    // Every leave amount in this ledger is NUMERIC(_,2) - exact to two decimals. JS binary floats
    // are not: with credited=4 and 0.10 already consumed, `credited - reversible` is 4 - 3.9, which
    // evaluates to 0.10000000000000009. Postgres rounds that away on write, but the totals returned
    // to the caller are accumulated HERE, so the drift reached the API response verbatim. Snap every
    // derived amount back to the ledger's own precision.
    const reversible = round2(Math.min(
      credited,
      Math.max(0, Number(balance.accrued)),
      Math.max(0, Number(balance.closing))
    ));
    const retained = round2(Math.max(0, credited - reversible));
    if (reversible > 0) {
      // eslint-disable-next-line no-await-in-loop
      await db.query(
        `UPDATE anvatrix.leave_balances
            SET accrued=GREATEST(accrued - $1::numeric, 0), updated_at=now()
          WHERE tenant_id=$2 AND user_id=$3 AND leave_type_id=$4
            AND fy_start_date=$5::date`,
        [reversible, tenantId, credit.user_id, credit.leave_type_id, credit.fy_start_date]
      );
    }
    // eslint-disable-next-line no-await-in-loop
    await db.query(
      `UPDATE anvatrix.leave_assignment_monthly_credits
          SET reversed_amount=$1, retained_consumed_amount=$2,
              reversed_by_user_id=$3, reversed_at=now(),
              reversal_reason='future_assignment_cancelled'
        WHERE tenant_id=$4 AND id=$5 AND reversed_at IS NULL`,
      [reversible, retained, reversedByUserId, tenantId, credit.id]
    );
    reversedTotal = round2(reversedTotal + reversible);
    retainedTotal = round2(retainedTotal + retained);
  }
  return { rows: credits.length, reversedTotal, retainedTotal };
}

module.exports = {
  accrualLockKey,
  findClaimedRun,
  findClaimedRunsForRange,
  getTenantLocalMonth,
  listOpenCreditMonths,
  lockAccrualMonth,
  postMonthlyCredits,
  reverseOpenMonthlyCredits,
};
