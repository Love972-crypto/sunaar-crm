'use strict';

// Asset custody/recovery integration for Full & Final settlements.
// Money allocation is pure; the small DB helpers keep FnF route wiring readable.

const { round2 } = require('./statutory/money');

const ELIGIBLE_RECOVERY_STATUSES = Object.freeze(['approved', 'partially_applied']);

function money(value) {
  return Math.max(0, round2(Number(value) || 0));
}

function moneyString(value) {
  return money(value).toFixed(2);
}

function normalizeRecoveries(rows) {
  return (rows || [])
    .map((row) => ({
      recovery_id: String(row.recovery_id || row.id),
      outstanding_amount: money(row.outstanding_amount),
      revision: Number(row.revision) || 0,
    }))
    .filter((row) => row.recovery_id && row.outstanding_amount > 0)
    .sort((a, b) => a.recovery_id.localeCompare(b.recovery_id));
}

/**
 * Apply approved asset recoveries only to the non-negative settlement remainder.
 * Every eligible recovery is snapshotted, including rows allocated zero, so a later
 * recovery edit is detectable before finalization and unapplied debt stays visible.
 */
function applyAssetRecoveries(result, recoveryRows) {
  const normalized = normalizeRecoveries(recoveryRows);
  let remaining = money(result && result.net_settled);
  let appliedTotal = 0;
  const applications = [];

  for (const recovery of normalized) {
    const amount = money(Math.min(recovery.outstanding_amount, remaining));
    applications.push({
      recovery_id: recovery.recovery_id,
      amount: moneyString(amount),
      outstanding_amount: moneyString(recovery.outstanding_amount),
      revision: recovery.revision,
    });
    appliedTotal = money(appliedTotal + amount);
    remaining = money(remaining - amount);
  }

  const base = result || {};
  const recoveryApplied = { ...(base.recovery_applied || {}), assets: applications };
  const recoveries = Array.isArray(base.recoveries) ? [...base.recoveries] : [];
  const oldAssetIndex = recoveries.findIndex((line) => line && line.key === 'asset_recovery');
  const assetLine = { key: 'asset_recovery', label: 'Asset recovery', amount: appliedTotal };
  if (oldAssetIndex >= 0) recoveries[oldAssetIndex] = assetLine;
  else recoveries.push(assetLine);

  return {
    ...base,
    recoveries,
    recoveries_total: money((Number(base.recoveries_total) || 0) + appliedTotal),
    net_settled: remaining,
    asset_recovery: appliedTotal,
    asset_recovery_rolled_forward: money(
      normalized.reduce((sum, row) => sum + row.outstanding_amount, 0) - appliedTotal,
    ),
    recovery_applied: recoveryApplied,
  };
}

async function tablesReady(db) {
  const { rows } = await db.query(
    "SELECT to_regclass('anvatrix.asset_assignments') AS assignments, "
      + "to_regclass('anvatrix.asset_recoveries') AS recoveries, "
      + "to_regclass('anvatrix.asset_recovery_applications') AS applications",
  );
  const row = rows[0] || {};
  return row.assignments != null && row.recoveries != null && row.applications != null;
}

async function loadEligibleRecoveries(db, tenantId, employeeId) {
  if (!(await tablesReady(db))) return [];
  const { rows } = await db.query(
    `SELECT id AS recovery_id, outstanding_amount, revision
       FROM anvatrix.asset_recoveries
      WHERE tenant_id = $1 AND employee_id = $2
        AND status = ANY($3::text[]) AND outstanding_amount > 0
      ORDER BY created_at, id`,
    [tenantId, employeeId, ELIGIBLE_RECOVERY_STATUSES],
  );
  return rows;
}

async function augmentComputedResult(db, tenantId, employeeId, result) {
  const recoveries = await loadEligibleRecoveries(db, tenantId, employeeId);
  return applyAssetRecoveries(result, recoveries);
}

function comparableSnapshot(items) {
  return (items || [])
    .map((item) => ({
      recovery_id: String(item.recovery_id || ''),
      outstanding_amount: moneyString(item.outstanding_amount),
      revision: Number(item.revision) || 0,
    }))
    .sort((a, b) => a.recovery_id.localeCompare(b.recovery_id));
}

async function snapshotIsCurrent(db, tenantId, employeeId, recoveryApplied) {
  if (!(await tablesReady(db))) return true;
  const frozen = comparableSnapshot(recoveryApplied && recoveryApplied.assets);
  const live = comparableSnapshot(await loadEligibleRecoveries(db, tenantId, employeeId));
  return JSON.stringify(frozen) === JSON.stringify(live);
}

/**
 * Required-return custody blocks finalization until it is physically resolved.
 * Loss/write-off closures additionally require an approved/settled recovery or a
 * recorded waiver. Optional and non-returnable types never enter this query.
 */
async function outstandingClearance(db, tenantId, employeeId) {
  if (!(await tablesReady(db))) return [];
  const { rows } = await db.query(
    `SELECT a.id AS assignment_id, a.status, a.closure_reason,
            r.asset_code, t.name AS asset_type
       FROM anvatrix.asset_assignments a
       JOIN anvatrix.asset_records r
         ON r.id = a.asset_record_id AND r.tenant_id = a.tenant_id
       JOIN anvatrix.asset_types t
         ON t.id = r.asset_type_id AND t.tenant_id = r.tenant_id
       LEFT JOIN anvatrix.asset_schema_versions sv
         ON sv.id = a.schema_version_id AND sv.tenant_id = a.tenant_id
      WHERE a.tenant_id = $1 AND a.employee_id = $2
        AND COALESCE(NULLIF(sv.type_config->>'return_policy', ''), t.return_policy) = 'required'
        AND (
          a.status <> 'closed'
          OR (
            a.closure_reason IN ('lost', 'written_off')
            AND NOT EXISTS (
              SELECT 1 FROM anvatrix.asset_recoveries ar
               WHERE ar.tenant_id = a.tenant_id
                 AND ar.assignment_id = a.id
                 AND ar.status IN ('approved','partially_applied','settled','waived')
            )
          )
        )
      ORDER BY a.created_at, a.id
      LIMIT 200`,
    [tenantId, employeeId],
  );
  return rows;
}

async function applyPaidRecoveries(db, tenantId, settlementId, appliedBy) {
  if (!(await tablesReady(db))) return;
  const { rows } = await db.query(
    `SELECT user_id, recovery_applied
       FROM anvatrix.fnf_settlements
      WHERE tenant_id = $1 AND id = $2`,
    [tenantId, settlementId],
  );
  const settlement = rows[0];
  if (!settlement) return;
  const assets = (settlement.recovery_applied && settlement.recovery_applied.assets) || [];

  for (const frozen of assets) {
    if (!frozen.recovery_id || !(money(frozen.amount) > 0)) continue;
    const liveResult = await db.query(
      `SELECT outstanding_amount, status
         FROM anvatrix.asset_recoveries
        WHERE tenant_id = $1 AND id = $2 AND employee_id = $3
        FOR UPDATE`,
      [tenantId, frozen.recovery_id, settlement.user_id],
    );
    const live = liveResult.rows[0];
    if (!live || !['approved', 'partially_applied'].includes(live.status)) continue;
    const amount = money(Math.min(frozen.amount, live.outstanding_amount));
    if (!(amount > 0)) continue;

    const inserted = await db.query(
      `INSERT INTO anvatrix.asset_recovery_applications
         (tenant_id, recovery_id, fnf_settlement_id, amount, idempotency_key, applied_by)
       VALUES ($1,$2,$3,$4,$5,$6)
       ON CONFLICT (tenant_id, recovery_id, fnf_settlement_id) DO NOTHING
       RETURNING id`,
      [tenantId, frozen.recovery_id, settlementId, amount,
        `fnf:${settlementId}:${frozen.recovery_id}`, appliedBy],
    );
    if (inserted.rowCount === 0) continue;

    await db.query(
      `UPDATE anvatrix.asset_recoveries
          SET outstanding_amount = GREATEST(0, outstanding_amount - $3),
              status = CASE
                WHEN GREATEST(0, outstanding_amount - $3) = 0 THEN 'settled'
                ELSE 'partially_applied'
              END,
              revision = revision + 1,
              updated_at = now()
        WHERE tenant_id = $1 AND id = $2`,
      [tenantId, frozen.recovery_id, amount],
    );
  }
}

module.exports = {
  ELIGIBLE_RECOVERY_STATUSES,
  applyAssetRecoveries,
  tablesReady,
  loadEligibleRecoveries,
  augmentComputedResult,
  snapshotIsCurrent,
  outstandingClearance,
  applyPaidRecoveries,
};
