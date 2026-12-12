'use strict';

// ============================================================================
// Rule engine (Day 123 · §6.2/§7.11) — the matcher the dispatcher's consume() calls. Given a
// claimed domain_events row, it (1) builds the JSONLogic DATA CONTEXT, (2) loads the tenant's
// ENABLED rules for that event_type, (3) evaluates each rule's conditions, and returns the
// matched automation ids in deterministic priority order. ACTION EXECUTION is Day 124 — this
// only matches + reports which rules fired (the dispatcher records them on matched_rule_ids).
//
// Runs on the dispatcher's adminPool claim client (anvatrix_platform_app / platform_all_), so
// EVERY query carries an explicit WHERE tenant_id = $1 — the slaSweeper/leadRouter discipline.
// Never throws into the claim loop: a bad rule yields no-match (jsonLogic.evaluate is total).

const logger = require('../logger');
const { evaluate } = require('./jsonLogic');

// CONTEXT ENRICHMENT — the blueprint's canonical rule references {var:source} and {var:score},
// but the emitted payloads do NOT carry score (customers.score_current is in no payload) and only
// some carry source. So for entity-typed events we re-fetch the LIVE entity and merge it under the
// payload. score_current is aliased to `score` so {var:"score"} matches the §7.11 example verbatim.
// A missing column → the var is simply absent → jsonLogic resolves it to null → no-match (never throws).
async function enrich(client, event) {
  const base = event.payload && typeof event.payload === 'object' ? { ...event.payload } : {};
  try {
    if (event.entity_type === 'customer' && event.entity_id) {
      const { rows } = await client.query(
        `SELECT lifecycle_stage, temperature, score_current AS score, assigned_agent_id,
                branch_id, city, do_not_contact, tags, stage_id
           FROM anvatrix.customers
          WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
        [event.tenant_id, event.entity_id]
      );
      // enriched (current entity truth) overlays the payload snapshot; event-only keys
      // (kind/from/to/source) that the SELECT doesn't return are preserved from the payload.
      if (rows[0]) return { ...base, ...rows[0] };
    } else if (event.entity_type === 'task' && event.entity_id) {
      const { rows } = await client.query(
        `SELECT status, type, assigned_to_user_id, customer_id, due_at
           FROM anvatrix.tasks
          WHERE tenant_id = $1 AND id = $2`,
        [event.tenant_id, event.entity_id]
      );
      if (rows[0]) return { ...base, ...rows[0] };
    }
  } catch (e) {
    // Enrichment is best-effort — fall back to the raw payload (a re-fetch hiccup must not
    // dead-letter the event). Conditions that need an enriched field simply won't match.
    logger.warn({ err: e.message, eventId: event.id }, '[ruleEngine] enrich failed — using raw payload');
  }
  return base;
}

// Load the tenant's ENABLED rules for this event_type, deterministically ordered. The
// ix_automations_dispatch partial index backs this exact (tenant_id, trigger->>'event_type')
// WHERE enabled lookup. ORDER BY is the CONTRACT Day-124 executes actions in.
async function loadRules(client, tenantId, eventType) {
  const { rows } = await client.query(
    `SELECT id, name, trigger, actions, priority
       FROM anvatrix.automations
      WHERE tenant_id = $1 AND enabled = TRUE AND (trigger->>'event_type') = $2
      ORDER BY priority ASC, created_at ASC, id ASC`,
    [tenantId, eventType]
  );
  return rows;
}

// Match a claimed event against the tenant's rules. Returns { matched, context } where `matched`
// is [{ id, name, actions }] in deterministic priority order (the order Day-124 executes actions).
// Total: never throws (a malformed/oversized rule yields no-match via jsonLogic.evaluate).
async function matchRules(client, event) {
  const rules = await loadRules(client, event.tenant_id, event.event_type);
  if (rules.length === 0) return { matched: [], context: null };

  const context = await enrich(client, event);
  const matched = [];
  for (const rule of rules) {
    const conditions = rule.trigger && typeof rule.trigger === 'object' ? rule.trigger.conditions : null;
    // No conditions ⇒ the trigger fires on every event of this type. evaluate() is total.
    if (evaluate(conditions, context)) matched.push({ id: rule.id, name: rule.name, actions: rule.actions });
  }
  return { matched, context };
}

module.exports = { matchRules, enrich, loadRules };
