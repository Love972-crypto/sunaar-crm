'use strict';
// ============================================================================
// Lead auto-assignment router (Day 111). Canonical rules: docs/leadassign.md.
//
// Picks an agent for a NEW lead:
//   0. OWNER'S SOURCE RULE (20-Dec-2026): if the workspace says "leads from <source> go to these
//      people" (tenants.settings.lead_source_routing) and at least one of them is still an active
//      CRM user, the lead goes to one of THEM — fewest leads today first, then the order the owner
//      listed them in. It is an explicit owner instruction, so attendance / leave / "Receives new
//      leads" are NOT consulted. No rule for the source (or nobody usable) → the steps below run
//      exactly as before.
//   1. lead.city → that city's branch
//   2. no/blank city OR no match → admin-configured "Default Lead Branch"
//      (tenants.settings.default_lead_branch_id), else the is_default (Head Office) branch
//   3. among that branch's active CRM users who are NOT on approved leave and whose
//      users.receives_leads is ON (a manager, an accountant or the owner can hold a CRM login
//      without ever being handed a lead — Users → "Receives new leads"):
//      · anyone punched in today → today's leads go to them, FEWEST-FIRST (so three tele-callers
//        on the floor split the day evenly between themselves)
//      · nobody punched in → the whole active team shares them, fewest-first (this is the case
//        that used to dump every lead on the first super admin)
//      Tie-break: earliest punch-in, then the oldest account.
//   4. nobody eligible at all → the branch manager
//   5. last resort (never leave a lead unowned) → the tenant's first super_admin
//
// Runs on the sweeper's adminPool client (anvatrix_platform_app / platform_all_), so EVERY query
// carries an explicit WHERE tenant_id = $1 — the slaSweeper.js discipline. Never throws on missing
// data; returns { branchId, agentId } (agentId null only if the tenant has zero active users).
// ============================================================================
const logger = require('../logger');

// city → branch; else Default Lead Branch setting; else is_default (Head Office).
async function resolveBranch(db, tenantId, city) {
  if (city && city.trim()) {
    const { rows } = await db.query(
      `SELECT id FROM anvatrix.branches
        WHERE tenant_id = $1 AND is_active = TRUE
          AND city IS NOT NULL AND lower(city) = lower($2)
        ORDER BY created_at ASC LIMIT 1`,
      [tenantId, city.trim()],
    );
    if (rows[0]) return rows[0].id;
  }
  // tenants is RLS-FREE → MUST filter by id explicitly.
  const def = await db.query(
    `SELECT (settings ->> 'default_lead_branch_id') AS dflt FROM anvatrix.tenants WHERE id = $1`,
    [tenantId],
  );
  const configured = def.rows[0] && def.rows[0].dflt;
  if (configured) {
    const ok = await db.query(
      `SELECT id FROM anvatrix.branches WHERE tenant_id = $1 AND id = $2::uuid AND is_active = TRUE`,
      [tenantId, configured],
    );
    if (ok.rows[0]) return ok.rows[0].id;
  }
  const head = await db.query(
    `SELECT id FROM anvatrix.branches WHERE tenant_id = $1 AND is_default = TRUE LIMIT 1`,
    [tenantId],
  );
  return head.rows[0] ? head.rows[0].id : null;
}

// On-duty agent in the branch: punched in today + not on approved leave + active CRM user.
// Fewest leads-today, tie-break earliest punch-in. Null if none on duty.
async function pickOnDutyAgent(db, tenantId, branchId) {
  if (!branchId) return null;
  // Bucket by the BRANCH-IST day, not UTC CURRENT_DATE. attendance_date is stamped
  // in branch-local time and leave dates are IST calendar dates; the pools set no
  // session TZ, so bare CURRENT_DATE is UTC and — during 00:00–05:30 IST — is the
  // PREVIOUS IST day, missing today's punch-ins (leads wrongly cascade past on-duty
  // agents) and mis-aligning the on-leave window + the fairness counter.
  const { rows } = await db.query(
    `WITH bt AS (
       SELECT (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date AS today,
              COALESCE(b.timezone,'Asia/Kolkata') AS tz
         FROM anvatrix.branches b WHERE b.id = $2 AND b.tenant_id = $1
     )
     SELECT u.id
       FROM anvatrix.users u
       JOIN anvatrix.attendance_records ar
         ON ar.tenant_id = $1 AND ar.user_id = u.id
        AND ar.attendance_date = (SELECT today FROM bt) AND ar.punch_in_at IS NOT NULL
      WHERE u.tenant_id = $1 AND u.branch_id = $2
        AND u.is_active = TRUE AND u.is_crm_user = TRUE
        AND NOT EXISTS (
          SELECT 1 FROM anvatrix.leave_requests lr
           WHERE lr.tenant_id = $1 AND lr.user_id = u.id AND lr.status = 'approved'
             AND (SELECT today FROM bt) BETWEEN lr.from_date AND lr.to_date)
      ORDER BY (
        SELECT count(*) FROM anvatrix.customers c
         WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id
           AND (c.created_at AT TIME ZONE (SELECT tz FROM bt))::date = (SELECT today FROM bt)
      ) ASC, ar.punch_in_at ASC
      LIMIT 1`,
    [tenantId, branchId],
  );
  return rows[0] ? rows[0].id : null;
}

// Fair-share picker. ONE query: today's branch load, every eligible agent's load, and the derived
// share — so the decision is atomic and needs no configuration to keep working as a team grows.
async function pickFairShareAgent(db, tenantId, branchId) {
  if (!branchId) return null;
  const { rows } = await db.query(
    `WITH bt AS (
       SELECT (now() AT TIME ZONE COALESCE(b.timezone,'Asia/Kolkata'))::date AS today,
              COALESCE(b.timezone,'Asia/Kolkata') AS tz
         FROM anvatrix.branches b WHERE b.id = $2 AND b.tenant_id = $1
     ),
     eligible AS (
       SELECT u.id, u.created_at,
              (SELECT ar.punch_in_at
                 FROM anvatrix.attendance_records ar
                WHERE ar.tenant_id = $1 AND ar.user_id = u.id
                  AND ar.attendance_date = (SELECT today FROM bt)
                  AND ar.punch_in_at IS NOT NULL
                LIMIT 1) AS punched_in_at,
              (SELECT COUNT(*) FROM anvatrix.customers c
                WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id AND c.deleted_at IS NULL
                  AND (c.created_at AT TIME ZONE (SELECT tz FROM bt))::date = (SELECT today FROM bt)
              )::int AS load_today
         FROM anvatrix.users u
        WHERE u.tenant_id = $1 AND u.branch_id = $2
          AND u.is_active = TRUE AND u.is_crm_user = TRUE
          AND u.receives_leads = TRUE
          AND NOT EXISTS (
            SELECT 1 FROM anvatrix.leave_requests lr
             WHERE lr.tenant_id = $1 AND lr.user_id = u.id AND lr.status = 'approved'
               AND (SELECT today FROM bt) BETWEEN lr.from_date AND lr.to_date)
     )
     SELECT e.id
       FROM eligible e
      ORDER BY
        -- Somebody on the floor? Then only the floor is in the running. Nobody? Everyone is.
        (CASE WHEN EXISTS (SELECT 1 FROM eligible x WHERE x.punched_in_at IS NOT NULL)
                   AND e.punched_in_at IS NULL THEN 1 ELSE 0 END) ASC,
        e.load_today ASC,
        e.punched_in_at ASC NULLS LAST,
        e.created_at ASC
      LIMIT 1`,
    [tenantId, branchId],
  );
  return rows[0] ? rows[0].id : null;
}

// The branch's manager, if set + active.
async function branchManager(db, tenantId, branchId) {
  if (!branchId) return null;
  const { rows } = await db.query(
    `SELECT b.manager_user_id AS mgr
       FROM anvatrix.branches b
       JOIN anvatrix.users u ON u.id = b.manager_user_id AND u.tenant_id = $1 AND u.is_active = TRUE
      WHERE b.tenant_id = $1 AND b.id = $2 AND b.manager_user_id IS NOT NULL`,
    [tenantId, branchId],
  );
  return rows[0] ? rows[0].mgr : null;
}

// Last-resort owner so a lead is NEVER unassigned: the tenant's first super_admin.
async function firstSuperAdmin(db, tenantId) {
  const { rows } = await db.query(
    `SELECT id FROM anvatrix.users
      WHERE tenant_id = $1 AND is_active = TRUE AND role = 'super_admin'
      ORDER BY created_at ASC LIMIT 1`,
    [tenantId],
  );
  return rows[0] ? rows[0].id : null;
}

// The inbound sources an owner can write a routing rule for (the customer_sources.source tag each
// ingest path stamps). Order = the order the settings screen lists them in.
const ROUTABLE_SOURCES = [
  { key: 'web_form', label: 'Website form' },
  { key: 'webhook', label: 'Website / app webhook' },
  { key: 'fb_lead_ads', label: 'Facebook & Instagram lead ads' },
  { key: 'whatsapp_inbound', label: 'WhatsApp (new number)' },
  { key: 'google_sheets', label: 'Google Sheets' },
];
const ROUTABLE_SOURCE_KEYS = new Set(ROUTABLE_SOURCES.map((s) => s.key));
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Step 0 — the owner's source rule. Returns { agentId, branchId } or null (no rule / nobody usable).
async function pickBySourceRule(db, tenantId, source) {
  if (!source || !ROUTABLE_SOURCE_KEYS.has(source)) return null;
  // tenants is RLS-FREE → MUST filter by id explicitly.
  const rule = await db.query(
    `SELECT settings -> 'lead_source_routing' -> $2::text AS ids FROM anvatrix.tenants WHERE id = $1`,
    [tenantId, source],
  );
  const raw = rule.rows[0] && rule.rows[0].ids;
  const ids = Array.isArray(raw) ? raw.filter((v) => typeof v === 'string' && UUID_RE.test(v)) : [];
  if (!ids.length) return null;
  const { rows } = await db.query(
    `SELECT u.id, u.branch_id
       FROM anvatrix.users u
       LEFT JOIN anvatrix.branches b ON b.id = u.branch_id AND b.tenant_id = u.tenant_id
      WHERE u.tenant_id = $1 AND u.id = ANY($2::uuid[])
        AND u.is_active = TRUE AND u.is_crm_user = TRUE
      ORDER BY (
        SELECT COUNT(*) FROM anvatrix.customers c
         WHERE c.tenant_id = $1 AND c.assigned_agent_id = u.id AND c.deleted_at IS NULL
           AND (c.created_at AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
               = (now() AT TIME ZONE COALESCE(b.timezone, 'Asia/Kolkata'))::date
      ) ASC, array_position($2::uuid[], u.id) ASC
      LIMIT 1`,
    [tenantId, ids],
  );
  return rows[0] ? { agentId: rows[0].id, branchId: rows[0].branch_id || null } : null;
}

// Resolve the branch + agent for a new lead. Guaranteed non-null agent unless the tenant has no
// active users at all (then null → caller leaves it unassigned + logs).
// `source` is the inbound source tag (see ROUTABLE_SOURCES); omit it and step 0 is skipped.
async function assignLead(db, { tenantId, city = null, source = null }) {
  const ruled = await pickBySourceRule(db, tenantId, source);
  if (ruled) {
    // The lead sits in its owner's branch (so that branch's manager sees it); an owner with no
    // branch falls back to the normal city / default-branch resolution.
    const ruledBranch = ruled.branchId || (await resolveBranch(db, tenantId, city));
    return { branchId: ruledBranch, agentId: ruled.agentId };
  }
  const branchId = await resolveBranch(db, tenantId, city);
  let agentId = await pickFairShareAgent(db, tenantId, branchId);
  if (!agentId) agentId = await branchManager(db, tenantId, branchId);
  if (!agentId) agentId = await firstSuperAdmin(db, tenantId);
  if (!agentId) {
    logger.warn({ tenantId }, '[leadRouter] no assignable agent — lead will be unassigned');
  }
  return { branchId, agentId };
}

module.exports = {
  assignLead, resolveBranch, pickFairShareAgent, pickOnDutyAgent, branchManager, firstSuperAdmin,
  pickBySourceRule, ROUTABLE_SOURCES,
};
