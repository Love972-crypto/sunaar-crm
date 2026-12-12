'use strict';

// Employee deactivation is an access-control action and must never wait on, or
// be rejected by, asset clearance. This helper therefore performs the advisory
// lookup behind a savepoint and always returns a stable, non-blocking warning.

const WARNING_CODE = 'outstanding_return_required_assets';
const OPEN_ASSIGNMENT_STATUSES = Object.freeze([
  'pending_acknowledgement',
  'active',
  'return_pending',
  'replacement_pending',
]);

function warning(count = 0, checkCompleted = true) {
  return {
    code: WARNING_CODE,
    count: Math.max(0, Number(count) || 0),
    blocking: false,
    check_completed: checkCompleted,
  };
}

async function releaseQuietly(db) {
  try { await db.query('RELEASE SAVEPOINT user_asset_deactivation_warning'); } catch (_) { /* noop */ }
}

async function rollbackQuietly(db) {
  try { await db.query('ROLLBACK TO SAVEPOINT user_asset_deactivation_warning'); } catch (_) { /* noop */ }
  await releaseQuietly(db);
}

async function getDeactivationAssetWarning(db, tenantId, employeeId) {
  let savepointCreated = false;
  try {
    await db.query('SAVEPOINT user_asset_deactivation_warning');
    savepointCreated = true;

    const readiness = await db.query(
      `SELECT to_regclass('anvatrix.asset_assignments') AS assignments,
              to_regclass('anvatrix.asset_records') AS records,
              to_regclass('anvatrix.asset_types') AS types`,
    );
    const ready = readiness.rows[0] || {};
    if (!ready.assignments || !ready.records || !ready.types) {
      await releaseQuietly(db);
      return warning(0, false);
    }

    const { rows } = await db.query(
      `SELECT count(*)::int AS count
         FROM anvatrix.asset_assignments aa
         JOIN anvatrix.asset_records ar
           ON ar.tenant_id=aa.tenant_id AND ar.id=aa.asset_record_id
         JOIN anvatrix.asset_types at
           ON at.tenant_id=ar.tenant_id AND at.id=ar.asset_type_id
         LEFT JOIN anvatrix.asset_schema_versions sv
           ON sv.tenant_id=aa.tenant_id AND sv.id=aa.schema_version_id
        WHERE aa.tenant_id=$1 AND aa.employee_id=$2
          AND COALESCE(NULLIF(sv.type_config->>'return_policy',''), at.return_policy)='required'
          AND aa.status=ANY($3::text[])`,
      [tenantId, employeeId, OPEN_ASSIGNMENT_STATUSES],
    );
    await releaseQuietly(db);
    return warning(rows[0] && rows[0].count, true);
  } catch (_) {
    if (savepointCreated) await rollbackQuietly(db);
    return warning(0, false);
  }
}

module.exports = {
  WARNING_CODE,
  OPEN_ASSIGNMENT_STATUSES,
  getDeactivationAssetWarning,
};
