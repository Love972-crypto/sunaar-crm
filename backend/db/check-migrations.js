// READ-ONLY: report which Day 33–35 migration objects exist on the live DB.
//   node db/check-migrations.js
//   node db/check-migrations.js --strict   # same report; non-zero when anything is missing
// No writes — just inspects information_schema / pg_catalog.
const { makeOwnerPool } = require('../src/db');

function summarizeMigrationRows(rows) {
  let missing = 0;
  let warnings = 0;
  for (const [, ok, severity = 'required'] of rows) {
    if (ok === null || ok === true) continue;
    if (severity === 'warning') warnings += 1;
    else missing += 1;
  }
  return { missing, warnings };
}

async function main() {
  const pool = makeOwnerPool();
  const c = await pool.connect();
  const rows = [];
  const tableExists = async (t) =>
    (await c.query(`SELECT to_regclass('anvatrix.${t}') IS NOT NULL AS x`)).rows[0].x;
  const colExists = async (t, col) =>
    (
      await c.query(
        `SELECT EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='anvatrix' AND table_name=$1 AND column_name=$2) AS x`,
        [t, col]
      )
    ).rows[0].x;
  const colsExist = async (table, columns) =>
    (
      await c.query(
        `SELECT count(*)::int = $3::int AS x
           FROM information_schema.columns
          WHERE table_schema=$1 AND table_name=$2 AND column_name=ANY($4::text[])`,
        ['anvatrix', table, columns.length, columns]
      )
    ).rows[0].x;
  const colTypeIs = async (t, col, type) =>
    (
      await c.query(
        `SELECT EXISTS (SELECT 1 FROM information_schema.columns
            WHERE table_schema='anvatrix' AND table_name=$1 AND column_name=$2
              AND data_type=$3) AS x`,
        [t, col, type]
      )
    ).rows[0].x;
  const columnContractIs = async ({ table, column, type, notNull, defaultNorm = '' }) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1
             FROM pg_attribute AS a
             JOIN pg_class AS rel ON rel.oid=a.attrelid
             JOIN pg_namespace AS ns ON ns.oid=rel.relnamespace
             LEFT JOIN pg_attrdef AS d
               ON d.adrelid=a.attrelid AND d.adnum=a.attnum
            WHERE ns.nspname='anvatrix' AND rel.relname=$1 AND a.attname=$2
              AND a.attnum>0 AND NOT a.attisdropped
              AND format_type(a.atttypid,a.atttypmod)=$3
              AND a.attnotnull=$4
              AND regexp_replace(
                    lower(COALESCE(pg_get_expr(d.adbin,d.adrelid),'')),
                    '[()[:space:]]+', '', 'g'
                  )=$5
         ) AS x`,
        [table, column, type, notNull, defaultNorm]
      )
    ).rows[0].x;
  const indexExists = async (i) =>
    (
      await c.query(
        `SELECT EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname='anvatrix' AND indexname=$1) AS x`,
        [i]
      )
    ).rows[0].x;
  const indexDefinitionIncludesAll = async (index, fragments) => {
    const result = await c.query(
      `SELECT indexdef FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname=$1`,
      [index]
    );
    const definition = String(result.rows[0]?.indexdef || '').toLowerCase();
    return fragments.every((fragment) => definition.includes(String(fragment).toLowerCase()));
  };
  const indexDefinitionIncludesAllExcludes = async (index, fragments, excluded) => {
    const result = await c.query(
      `SELECT indexdef FROM pg_indexes
        WHERE schemaname='anvatrix' AND indexname=$1`,
      [index]
    );
    const definition = String(result.rows[0]?.indexdef || '').toLowerCase();
    return fragments.every((fragment) => definition.includes(String(fragment).toLowerCase()))
      && excluded.every((fragment) => !definition.includes(String(fragment).toLowerCase()));
  };
  const indexContractIs = async ({ table, index, unique, keyColumns, predicateNorm }) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1
             FROM pg_class AS idx
             JOIN pg_index AS catalog ON catalog.indexrelid=idx.oid
             JOIN pg_am AS access_method ON access_method.oid=idx.relam
            WHERE idx.oid=to_regclass($2)
              AND catalog.indrelid=to_regclass($1)
              AND access_method.amname='btree'
              AND catalog.indisvalid
              AND catalog.indisready
              AND catalog.indisunique=$3
              AND catalog.indnkeyatts=cardinality($4::TEXT[])
              AND catalog.indnatts=cardinality($4::TEXT[])
              AND (SELECT array_agg(attribute.attname::TEXT ORDER BY key_column.ordinality)
                     FROM unnest(catalog.indkey::SMALLINT[]) WITH ORDINALITY
                       AS key_column(attnum, ordinality)
                     JOIN pg_attribute AS attribute
                       ON attribute.attrelid=catalog.indrelid
                      AND attribute.attnum=key_column.attnum
                    WHERE key_column.ordinality <= catalog.indnkeyatts)=$4::TEXT[]
              AND NOT EXISTS (
                SELECT 1
                  FROM unnest(
                    catalog.indkey::SMALLINT[],
                    catalog.indclass::OID[],
                    catalog.indcollation::OID[],
                    catalog.indoption::SMALLINT[]
                  ) WITH ORDINALITY AS index_key(
                    attnum, opclass_oid, collation_oid, option_bits, ordinality
                  )
                  JOIN pg_attribute AS attribute
                    ON attribute.attrelid=catalog.indrelid
                   AND attribute.attnum=index_key.attnum
                  JOIN pg_opclass AS opclass ON opclass.oid=index_key.opclass_oid
                 WHERE index_key.ordinality <= catalog.indnkeyatts
                   AND (
                     NOT opclass.opcdefault
                     OR index_key.collation_oid <> attribute.attcollation
                     OR index_key.option_bits <> 0
                   )
              )
              AND COALESCE(
                regexp_replace(
                  lower(pg_get_expr(catalog.indpred, catalog.indrelid)),
                  '[()[:space:]]+',
                  '',
                  'g'
                ),
                ''
              )=$5
         ) AS x`,
        [`anvatrix.${table}`, `anvatrix.${index}`, unique, keyColumns, predicateNorm]
      )
    ).rows[0].x;
  const constraintExists = async (table, constraint) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1 FROM pg_constraint
            WHERE conrelid=to_regclass($1) AND conname=$2
         ) AS x`,
        [`anvatrix.${table}`, constraint]
      )
    ).rows[0].x;
  const constraintDefIncludesAll = async (table, constraint, values) => {
    const result = await c.query(
      `SELECT pg_get_constraintdef(oid) AS def
         FROM pg_constraint
        WHERE conrelid=to_regclass($1) AND conname=$2`,
      [`anvatrix.${table}`, constraint]
    );
    const definition = result.rows[0]?.def || '';
    return values.every((value) => definition.includes(`'${value}'`));
  };
  const constraintDeleteActionIs = async (table, constraint, action) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1 FROM pg_constraint
            WHERE conrelid=to_regclass($1) AND conname=$2 AND confdeltype=$3
         ) AS x`,
        [`anvatrix.${table}`, constraint, action]
      )
    ).rows[0].x;
  const foreignKeyContractIs = async ({
    table,
    constraint,
    column,
    referencedTable,
    referencedColumn,
    deleteAction,
  }) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1
             FROM pg_constraint AS fk
            WHERE fk.conrelid=to_regclass($1)
              AND fk.conname=$2
              AND fk.contype='f'
              AND fk.confrelid=to_regclass($3)
              AND fk.confdeltype=$6
              AND fk.confupdtype='a'
              AND fk.confmatchtype='s'
              AND NOT fk.condeferrable
              AND NOT fk.condeferred
              AND fk.convalidated
              AND fk.conkey=ARRAY[(
                SELECT a.attnum FROM pg_attribute AS a
                 WHERE a.attrelid=fk.conrelid AND a.attname=$4 AND NOT a.attisdropped
              )]::SMALLINT[]
              AND fk.confkey=ARRAY[(
                SELECT a.attnum FROM pg_attribute AS a
                 WHERE a.attrelid=fk.confrelid AND a.attname=$5 AND NOT a.attisdropped
              )]::SMALLINT[]
         ) AS x`,
        [`anvatrix.${table}`, constraint, `anvatrix.${referencedTable}`,
          column, referencedColumn, deleteAction]
      )
    ).rows[0].x;
  const compositeForeignKeyContractIs = async ({
    table,
    constraint,
    columns,
    referencedTable,
    referencedColumns,
    deleteAction,
  }) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1
             FROM pg_constraint AS fk
            WHERE fk.conrelid=to_regclass($1)
              AND fk.conname=$2
              AND fk.contype='f'
              AND fk.confrelid=to_regclass($3)
              AND fk.confdeltype=$6
              AND fk.confupdtype='a'
              AND fk.confmatchtype='s'
              AND NOT fk.condeferrable
              AND NOT fk.condeferred
              AND fk.convalidated
              AND fk.conkey=ARRAY(
                SELECT attribute.attnum
                  FROM unnest($4::TEXT[]) WITH ORDINALITY
                    AS expected(column_name, ordinality)
                  JOIN pg_attribute AS attribute
                    ON attribute.attrelid=fk.conrelid
                   AND attribute.attname=expected.column_name
                   AND attribute.attnum>0
                   AND NOT attribute.attisdropped
                 ORDER BY expected.ordinality
              )::SMALLINT[]
              AND fk.confkey=ARRAY(
                SELECT attribute.attnum
                  FROM unnest($5::TEXT[]) WITH ORDINALITY
                    AS expected(column_name, ordinality)
                  JOIN pg_attribute AS attribute
                    ON attribute.attrelid=fk.confrelid
                   AND attribute.attname=expected.column_name
                   AND attribute.attnum>0
                   AND NOT attribute.attisdropped
                 ORDER BY expected.ordinality
              )::SMALLINT[]
         ) AS x`,
        [`anvatrix.${table}`, constraint, `anvatrix.${referencedTable}`,
          columns, referencedColumns, deleteAction]
      )
    ).rows[0].x;
  const uniqueConstraintLike = async (table, definitionPattern) =>
    (
      await c.query(
        `SELECT EXISTS (
           SELECT 1 FROM pg_constraint
            WHERE conrelid=to_regclass($1) AND contype='u'
              AND pg_get_constraintdef(oid) LIKE $2
         ) AS x`,
        [`anvatrix.${table}`, definitionPattern]
      )
    ).rows[0].x;

  try {
    rows.push(['── Call-log exact type protocol ──', null]);
    rows.push([
      'cons   call_logs exact Android types',
      await constraintDefIncludesAll('call_logs', 'call_logs_call_type_check', [
        'incoming', 'outgoing', 'missed', 'rejected', 'blocked', 'voicemail', 'unknown',
      ]),
    ]);

    rows.push(['── Day 34: GST invoice tables ──', null]);
    for (const t of ['gst_settings', 'invoice_counters', 'billing_invoices', 'invoice_line_items']) {
      rows.push([`table  ${t}`, await tableExists(t)]);
    }
    if (await tableExists('gst_settings')) {
      const n = (await c.query(`SELECT count(*)::int n FROM anvatrix.gst_settings WHERE scope='platform'`))
        .rows[0].n;
      rows.push(['seed   gst_settings platform (seller) row', n > 0]);
    } else {
      rows.push(['seed   gst_settings platform (seller) row', false]);
    }

    rows.push(['── Day 35: dunning columns ──', null]);
    for (const col of ['retry_count', 'past_due_since', 'dunning_stage']) {
      rows.push([`col    tenant_subscriptions.${col}`, await colExists('tenant_subscriptions', col)]);
    }

    rows.push(['── Day 33: case-insensitive unique indexes ──', null]);
    for (const i of [
      'ux_branches_tenant_lname',
      'ux_departments_branch_lname',
      'ux_designations_dept_lname',
      'ux_shifts_tenant_lname',
    ]) {
      rows.push([`index  ${i}`, await indexExists(i)]);
    }
    const def = (
      await c.query(
        `SELECT condeferrable FROM pg_constraint
          WHERE conrelid='anvatrix.users'::regclass AND contype='u'
            AND pg_get_constraintdef(oid) ILIKE '%emp_code%' LIMIT 1`
      )
    ).rows[0];
    rows.push([
      'cons   emp_code unique is IMMEDIATE',
      def ? !def.condeferrable : 'no emp_code unique found',
    ]);

    rows.push(['── RLS on the new tenant tables ──', null]);
    for (const t of ['billing_invoices', 'invoice_line_items']) {
      const exists = await tableExists(t);
      if (!exists) {
        rows.push([`rls    ${t}`, false]);
        continue;
      }
      const r = (
        await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${t}'::regclass`)
      ).rows[0];
      rows.push([`rls    ${t} row-level-security ON`, !!(r && r.relrowsecurity)]);
    }

    rows.push(['── Day 121: domain-event bus ──', null]);
    const deExists = await tableExists('domain_events');
    rows.push(['table  domain_events', deExists]);
    if (deExists) {
      rows.push(['index  ix_domain_events_pending', await indexExists('ix_domain_events_pending')]);
      rows.push(['index  ux_domain_events_dedupe', await indexExists('ux_domain_events_dedupe')]);
      const der = (
        await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.domain_events'::regclass`)
      ).rows[0];
      rows.push(['rls    domain_events row-level-security ON', !!(der && der.relrowsecurity)]);
    }

    rows.push(['── Day 123: automations rule store ──', null]);
    const autoExists = await tableExists('automations');
    rows.push(['table  automations', autoExists]);
    if (autoExists) {
      rows.push(['index  ix_automations_dispatch', await indexExists('ix_automations_dispatch')]);
      const ar = (
        await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.automations'::regclass`)
      ).rows[0];
      rows.push(['rls    automations row-level-security ON', !!(ar && ar.relrowsecurity)]);
    }
    rows.push(['col    domain_events.matched_rule_ids', await colExists('domain_events', 'matched_rule_ids')]);

    rows.push(['── Day 124: action execution ──', null]);
    const aalExists = await tableExists('automation_action_log');
    rows.push(['table  automation_action_log', aalExists]);
    if (aalExists) {
      rows.push(['index  ux_action_log_unit', await indexExists('ux_action_log_unit')]);
      const lr = (
        await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.automation_action_log'::regclass`)
      ).rows[0];
      rows.push(['rls    automation_action_log row-level-security ON', !!(lr && lr.relrowsecurity)]);
    }

    rows.push(['── Day 129: automation run history ──', null]);
    const arExists = await tableExists('automation_runs');
    rows.push(['table  automation_runs', arExists]);
    if (arExists) {
      rows.push(['index  ux_automation_runs_event', await indexExists('ux_automation_runs_event')]);
      rows.push(['index  ix_automation_runs_tenant_time', await indexExists('ix_automation_runs_tenant_time')]);
      // automation_runs is read on req.db (tenant_iso_) — without RLS this leaks run history cross-tenant.
      const arr = (
        await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.automation_runs'::regclass`)
      ).rows[0];
      rows.push(['rls    automation_runs row-level-security ON', !!(arr && arr.relrowsecurity)]);
    }

    rows.push(['── Day 141: DPDP request (DSR) register ──', null]);
    const dsrExists = await tableExists('dpdp_requests');
    rows.push(['table  dpdp_requests', dsrExists]);
    if (dsrExists) {
      rows.push(['index  ix_dpdp_requests_tenant_created', await indexExists('ix_dpdp_requests_tenant_created')]);
      rows.push(['index  ix_dpdp_requests_erasure_due', await indexExists('ix_dpdp_requests_erasure_due')]);
      // dpdp_requests carries principal PII + is read on req.db (tenant_iso_); without RLS it leaks cross-tenant.
      const dr = (
        await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.dpdp_requests'::regclass`)
      ).rows[0];
      rows.push(['rls    dpdp_requests row-level-security ON', !!(dr && dr.relrowsecurity)]);

      // D-339 — the tracked response deadline. Probed by DEFINITION, not existence:
      // the whole point is that the column must NOT assert a window of its own, so a
      // DEFAULT appearing here would silently re-create the 30-day claim that audit
      // class 290, D-304 and D-307 each removed.
      rows.push(['col    dpdp_requests.due_at is timestamptz', await colTypeIs('dpdp_requests', 'due_at', 'timestamp with time zone')]);
      const dueMeta = (
        await c.query(
          `SELECT is_nullable, column_default
             FROM information_schema.columns
            WHERE table_schema='anvatrix' AND table_name='dpdp_requests' AND column_name='due_at'`
        )
      ).rows[0];
      rows.push(['col    dpdp_requests.due_at NULLABLE (no window is promised)', dueMeta ? dueMeta.is_nullable === 'YES' : false]);
      rows.push(['col    dpdp_requests.due_at has NO default (the number is a business decision)', dueMeta ? dueMeta.column_default === null : false]);
      const dueChk = (
        await c.query(
          `SELECT pg_get_constraintdef(oid) AS def
             FROM pg_constraint
            WHERE conrelid = 'anvatrix.dpdp_requests'::regclass
              AND conname = 'dpdp_requests_due_after_created_chk'`
        )
      ).rows[0];
      rows.push(['check  due_at >= created_at', !!(dueChk && /due_at/.test(dueChk.def) && /created_at/.test(dueChk.def))]);
      rows.push(['index  ix_dpdp_requests_due_open (partial: open + has a deadline)', await indexExists('ix_dpdp_requests_due_open')]);
    }

    rows.push(['── 6-Sep-2026 (D-344): tenant audit log — the trail gets its own storage ──', null]);
    if (await tableExists('tenant_audit_log')) {
      // Probed by SHAPE, not existence. The point of this table is that the audit trail no
      // longer lives on domain_events, which the schema designates as purgeable — so the
      // probes assert the three properties that make that true and keep it true.
      const talRel = (await c.query("SELECT relkind, relrowsecurity FROM pg_class WHERE oid = 'anvatrix.tenant_audit_log'::regclass")).rows[0];
      rows.push(['rls    tenant_audit_log row-level-security ON', !!(talRel && talRel.relrowsecurity)]);
      rows.push(['part   tenant_audit_log is PARTITIONED (retention stays cheap to add later)', !!(talRel && talRel.relkind === 'p')]);
      rows.push(['part   tenant_audit_log_default exists (nothing is lost before a window is chosen)', await tableExists('tenant_audit_log_default')]);
      // The capture trigger is the reason no producer can bypass the trail. eventBus.insertEvent()
      // is not the only writer — timeTriggerSweeper.js INSERTs into domain_events directly.
      const talTrg = (
        await c.query(
          `SELECT tgenabled FROM pg_trigger
            WHERE tgrelid = 'anvatrix.domain_events'::regclass
              AND tgname = 'trg_domain_events_audit_capture' AND NOT tgisinternal`
        )
      ).rows[0];
      rows.push(['trig   domain_events → tenant_audit_log capture trigger present', !!talTrg]);
      rows.push(['trig   capture trigger ENABLED (not disabled in place)', !!(talTrg && talTrg.tgenabled !== 'D')]);
      // A retention window is a BUSINESS decision the owner has not made yet (Q-AUDIT). If one
      // ever appears, it belongs in config and a sweeper — never as a column default here.
      const talDefaults = (
        await c.query(
          `SELECT count(*)::int AS n FROM information_schema.columns
            WHERE table_schema='anvatrix' AND table_name='tenant_audit_log'
              AND (column_default ILIKE '%interval%'
                OR (column_default ILIKE 'now()%'
                    AND (column_default LIKE '%+%' OR column_default LIKE '%-%')))`
        )
      ).rows[0];
      rows.push(['col    tenant_audit_log has NO time-shifting default (no window is promised)', talDefaults ? talDefaults.n === 0 : false]);
      // ENABLE ROW LEVEL SECURITY is NOT recursive, and a parent policy applies only when the
      // scan is routed THROUGH the parent - a query naming a partition directly bypasses both.
      // rls.sql's comment ("a policy on the parent applies to every partition automatically")
      // is true only of the first case. Verified on the live catalogue: customer_communications_default
      // has carried relrowsecurity=false with zero policies since Day 71, and tenant_audit_log_default
      // inherited the same gap.
      // STRENGTHENED for D-357. Counting partitions with `NOT relrowsecurity` was too weak the
      // moment there were more than one: a partition passes that check with FORCE RLS on and ZERO
      // policies (which under FORCE denies anvatrix_app entirely), and passes it again carrying only
      // the platform_all_ policy while leaking every tenant to anyone who names it directly. So the
      // probe asks for the POLICIES, one per role that exists.
      const talParts = (
        await c.query(
          `SELECT count(*)::int AS n
             FROM pg_inherits i
             JOIN pg_class p ON p.oid = i.inhrelid
            WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
              AND (NOT p.relrowsecurity
                OR NOT p.relforcerowsecurity
                OR (EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_app')
                    AND NOT EXISTS (SELECT 1 FROM pg_policy pol
                                      JOIN pg_roles r ON r.oid = ANY (pol.polroles)
                                     WHERE pol.polrelid = p.oid AND r.rolname = 'anvatrix_app'))
                OR (EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_platform_app')
                    AND NOT EXISTS (SELECT 1 FROM pg_policy pol
                                      JOIN pg_roles r ON r.oid = ANY (pol.polroles)
                                     WHERE pol.polrelid = p.oid AND r.rolname = 'anvatrix_platform_app')))`
        )
      ).rows[0];
      rows.push(['rls    every tenant_audit_log PARTITION has RLS + BOTH role policies (not inherited)', talParts ? talParts.n === 0 : false]);
      // ...and WHAT THE TENANT POLICY SAYS. Existence is not isolation: a policy reading
      // USING (true) passes every check above while showing every tenant's rows to anyone who
      // names the partition directly. Schema-wide on purpose — anvatrix.apply_partition_rls()
      // writes the policy text for every partition, so one wrong edit there is wrong everywhere,
      // and customer_communications_default must be covered as well as the audit table.
      // coalesce, because a policy with no USING clause has a NULL qual, and NULL NOT LIKE ...
      // is NULL — the hole that would let exactly the worst case through uncounted.
      const partPredicates = (
        await c.query(
          `SELECT count(*)::int AS n
             FROM pg_inherits i
             JOIN pg_class p       ON p.oid = i.inhrelid
             JOIN pg_namespace ns  ON ns.oid = p.relnamespace AND ns.nspname = 'anvatrix'
             JOIN pg_policy pol    ON pol.polrelid = p.oid
             JOIN pg_roles r       ON r.oid = ANY (pol.polroles) AND r.rolname = 'anvatrix_app'
            WHERE coalesce(pg_get_expr(pol.polqual, pol.polrelid), '') NOT LIKE '%current_tenant_id%'
               OR coalesce(pg_get_expr(pol.polwithcheck, pol.polrelid), '') NOT LIKE '%current_tenant_id%'`
        )
      ).rows[0];
      rows.push(['rls    every PARTITION tenant policy filters on current_tenant_id() (not USING true)', partPredicates ? partPredicates.n === 0 : false]);
      for (const ix of ['ix_tal_tenant_time', 'ix_tal_tenant_actor', 'ix_tal_tenant_event', 'ix_tal_tenant_entity']) {
        rows.push([`index  ${ix}`, await indexExists(ix)]);
      }

      // PARKED — see db/pending/README.md and D-359. These probes assert a conversion that has NOT
      // run and whose migration is deliberately outside the chain. Asserted unconditionally they
      // reported 8 MISSING on every database, and migrate-all.js runs this file with --strict, so
      // `npm run migrate:all` failed at the end even though every migration had succeeded. A probe
      // must report what IS, not demand what was withheld: it now runs only once the conversion is
      // actually present, and stays silent before that.
      const talConverted = (
        await c.query(
          `SELECT count(*)::int AS n
             FROM pg_inherits i
             JOIN pg_class p ON p.oid = i.inhrelid
            WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
              AND p.relname <> 'tenant_audit_log_default'`
        )
      ).rows[0];
      if (talConverted && talConverted.n > 0) {
      rows.push(['── 7-Sep-2026 (D-357): audit retention — monthly partitions + the 400-day window ──', null]);
      // Bounds are parsed with split_part on the quote character, never a regular expression: a
      // regex written inside a JS template literal loses a backslash layer, and this codebase has
      // shipped dead checks that way. Splitting
      //   FOR VALUES FROM ('2026-06-01 00:00:00+00') TO ('2026-07-01 00:00:00+00')
      // on a single quote puts the lower bound in field 2 and the upper bound in field 4, and stays
      // correct if a future release appends an explicit ::timestamp with time zone cast to each
      // literal. The quote COUNT is what makes that true — a LIKE pattern spelling out the closing
      // quote-paren rejected the cast form when it was run against this server, and it also keeps
      // out DEFAULT, MINVALUE/MAXVALUE bounds and multi-column range keys, whose fields 2 and 4
      // would not be the two bounds.
      const RANGES_CTE = `WITH parts AS (
          SELECT c.relname AS part, pg_get_expr(c.relpartbound, c.oid) AS bound
            FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid
           WHERE i.inhparent = 'anvatrix.tenant_audit_log'::regclass
        ), ranges AS (
          SELECT part,
                 split_part(bound, '''', 2)::timestamptz AS lo,
                 split_part(bound, '''', 4)::timestamptz AS hi
            FROM parts
           WHERE bound LIKE 'FOR VALUES FROM (%'
             AND (length(bound) - length(replace(bound, '''', ''))) = 4
        )`;
      // The conversion has run at all: DEFAULT-only is the pre-D-357 shape.
      const talRanges = (await c.query(`${RANGES_CTE} SELECT count(*)::int AS n FROM ranges`)).rows[0];
      rows.push(['part   tenant_audit_log has monthly RANGE partitions (the conversion ran)', talRanges ? talRanges.n > 0 : false]);
      // A gap does not error, it silently routes that month into the DEFAULT partition forever —
      // where a DROP-based retention can never reach it, so the 400-day claim quietly becomes false.
      const talGaps = (
        await c.query(
          `${RANGES_CTE}
           SELECT count(*)::int AS n FROM ranges r
            WHERE r.hi < (SELECT max(x.hi) FROM ranges x)
              AND NOT EXISTS (SELECT 1 FROM ranges z WHERE z.lo = r.hi)`
        )
      ).rows[0];
      rows.push(['part   no month GAP between tenant_audit_log partitions', talGaps ? talGaps.n === 0 : false]);
      // Rows in the DEFAULT partition mean the horizon was exhausted: no error, no data loss, and
      // retention silently stops, because a DROP-based sweeper never touches the default. It also
      // turns every future partition creation into a full scan of it under ACCESS EXCLUSIVE.
      const talDefaultRows = (
        await c.query('SELECT NOT EXISTS (SELECT 1 FROM anvatrix.tenant_audit_log_default) AS x')
      ).rows[0];
      rows.push(['part   tenant_audit_log_default is EMPTY (retention can reach every row)', !!(talDefaultRows && talDefaultRows.x)]);
      // Future horizon. Fewer than 3 spare months means the next outage of the maintenance job
      // starts filling the default. Compared against now() rather than a truncated month so the
      // answer cannot shift with the reporting session TimeZone.
      const talAhead = (
        await c.query(`${RANGES_CTE} SELECT count(*)::int AS n FROM ranges WHERE lo > now()`)
      ).rows[0];
      rows.push(['part   at least 3 FUTURE monthly partitions exist (horizon not exhausted)', talAhead ? talAhead.n >= 3 : false]);
      // The maintenance + retention primitives the sweeper calls. Neither runtime role can do DDL,
      // so these are SECURITY DEFINER — which is exactly why the next probe matters more than this one.
      const talFns = (
        await c.query(
          `SELECT to_regprocedure('anvatrix.apply_partition_rls(regclass)') IS NOT NULL AS rls_fn,
                  to_regprocedure('anvatrix.tenant_audit_log_ensure_partitions(int, int)') IS NOT NULL AS ensure_fn,
                  to_regprocedure('anvatrix.tenant_audit_log_expired_partitions(int)') IS NOT NULL AS expired_fn,
                  to_regprocedure('anvatrix.tenant_audit_log_drop_expired(int, int)') IS NOT NULL AS drop_fn,
                  (SELECT bool_and(pr.prosecdef) FROM pg_proc pr
                    WHERE pr.oid IN (to_regprocedure('anvatrix.tenant_audit_log_ensure_partitions(int, int)'),
                                     to_regprocedure('anvatrix.tenant_audit_log_drop_expired(int, int)'))) AS secdef`
        )
      ).rows[0];
      rows.push(['func   apply_partition_rls() — one definition of the per-partition policies', !!(talFns && talFns.rls_fn)]);
      rows.push(['func   tenant_audit_log_ensure_partitions() — the horizon maintainer', !!(talFns && talFns.ensure_fn)]);
      rows.push(['func   tenant_audit_log_expired_partitions() — one definition of "expired"', !!(talFns && talFns.expired_fn)]);
      rows.push(['func   tenant_audit_log_drop_expired() — the 400-day DROP', !!(talFns && talFns.drop_fn)]);
      rows.push(['func   both partition-DDL functions are SECURITY DEFINER (no runtime role can do DDL)', !!(talFns && talFns.secdef === true)]);
      // THE ONE THAT MATTERS. CREATE FUNCTION grants EXECUTE to PUBLIC by default, and these two are
      // SECURITY DEFINER — so a missing REVOKE would hand the ordinary TENANT role a primitive that
      // drops audit partitions, running as the table owner. Probed as a privilege, not as the
      // presence of a REVOKE statement in a file.
      if (talFns && talFns.drop_fn) {
        const appRole = (
          await c.query("SELECT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anvatrix_app') AS x")
        ).rows[0];
        if (appRole && appRole.x) {
          const talPriv = (
            await c.query(
              `SELECT NOT has_function_privilege('anvatrix_app',
                        to_regprocedure('anvatrix.tenant_audit_log_drop_expired(int, int)'), 'EXECUTE') AS x`
            )
          ).rows[0];
          rows.push(['priv   anvatrix_app CANNOT execute tenant_audit_log_drop_expired()', !!(talPriv && talPriv.x)]);
        }
      }
    }

      }

    rows.push(['── Day 143: children\'s consent (parental) columns ──', null]);
    for (const col of ['guardian_name', 'guardian_email', 'parental_consent_verified_at']) {
      rows.push([`col    customers.${col}`, await colExists('customers', col)]);
    }

    rows.push(['── 22-Aug-2026: AI agents (BYO-LLM chatbots) ──', null]);
    for (const t of ['ai_agents', 'ai_agent_channels', 'ai_conversations', 'ai_reply_jobs', 'ai_usage_events', 'ai_knowledge_docs', 'ai_knowledge_chunks']) {
      const exists = await tableExists(t);
      if (!exists) { rows.push([`rls    ${t}`, false]); continue; }
      const r = (await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${t}'::regclass`)).rows[0];
      rows.push([`rls    ${t} row-level-security ON`, !!(r && r.relrowsecurity)]);
    }
    if (await tableExists('ai_knowledge_chunks')) {
      for (const col of ['kind', 'question', 'question_norm', 'answer']) {
        rows.push([`col    ai_knowledge_chunks.${col} (FAQ direct answers)`, await colExists('ai_knowledge_chunks', col)]);
      }
    }
    if (await tableExists('ai_agents')) {
      for (const col of ['faq_direct_answer', 'last_reply_at']) {
        rows.push([`col    ai_agents.${col}`, await colExists('ai_agents', col)]);
      }
    }
    if (await tableExists('ai_usage_events')) {
      for (const col of ['answer_source', 'tokens_cache_write']) {
        rows.push([`col    ai_usage_events.${col} (savings ledger)`, await colExists('ai_usage_events', col)]);
      }
    }
    if (await tableExists('ai_reply_jobs')) {
      rows.push(['col    ai_reply_jobs.reply_source', await colExists('ai_reply_jobs', 'reply_source')]);
      for (const col of ['captured', 'action']) {
        rows.push([`col    ai_reply_jobs.${col} (capture + actions)`, await colExists('ai_reply_jobs', col)]);
      }
    }
    if (await tableExists('ai_agents')) {
      for (const col of ['capture_fields', 'template_actions']) {
        rows.push([`col    ai_agents.${col}`, await colExists('ai_agents', col)]);
      }
    }
    if (await tableExists('ai_conversations')) {
      rows.push(['col    ai_conversations.captured', await colExists('ai_conversations', 'captured')]);
    }

    rows.push(['── Sprint 31-32: Payroll (salary structure + statutory) ──', null]);
    // Tenant-scoped → must have RLS ON (read on req.db). Platform-global reference tables → RLS OFF.
    for (const t of ['wage_components', 'salary_structures', 'salary_structure_components']) {
      const exists = await tableExists(t);
      if (!exists) { rows.push([`rls    ${t}`, false]); continue; }
      const r = (await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${t}'::regclass`)).rows[0];
      rows.push([`rls    ${t} row-level-security ON`, !!(r && r.relrowsecurity)]);
    }
    for (const t of ['state_minimum_wages', 'state_min_wage_refresh_runs', 'professional_tax_slabs']) {
      rows.push([`table  ${t} (platform-global)`, await tableExists(t)]);
    }
    if (await tableExists('state_minimum_wages')) {
      const n = (await c.query(`SELECT count(*)::int n FROM anvatrix.state_minimum_wages WHERE effective_to IS NULL`)).rows[0].n;
      rows.push(['seed   state_minimum_wages baseline rows', n > 0]);
    }
    if (await tableExists('professional_tax_slabs')) {
      const n = (await c.query(`SELECT count(*)::int n FROM anvatrix.professional_tax_slabs`)).rows[0].n;
      rows.push(['seed   professional_tax_slabs baseline rows', n > 0]);
    }

    rows.push(['── HRMS Phase 3: Payroll runs (groups + runs + lines + payslips) ──', null]);
    // ALL FOUR are tenant-scoped → must have RLS ON (read on req.db; OFF = a silent cross-tenant leak).
    for (const t of ['payroll_groups', 'payroll_runs', 'payroll_run_lines', 'payslips']) {
      const exists = await tableExists(t);
      if (!exists) { rows.push([`rls    ${t}`, false]); continue; }
      const r = (await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${t}'::regclass`)).rows[0];
      rows.push([`rls    ${t} row-level-security ON`, !!(r && r.relrowsecurity)]);
    }
    // The TWO open-run guards (Risk H-NULLBR-1) — the all-branch (branch_id IS NULL) index is the load-bearing one.
    rows.push(['index  uq_payroll_runs_open', await indexExists('uq_payroll_runs_open')]);
    rows.push(['index  uq_payroll_runs_open_allbranch', await indexExists('uq_payroll_runs_open_allbranch')]);
    // The two assignment FK columns (branches/users → payroll_groups, ON DELETE SET NULL).
    rows.push(['col    branches.payroll_group_id', await colExists('branches', 'payroll_group_id')]);
    rows.push(['col    users.payroll_group_id', await colExists('users', 'payroll_group_id')]);

    rows.push(['-- Payroll V2: canonical compensation + adjustments --', null]);
    for (const t of [
      'employee_compensation_versions',
      'payroll_run_adjustments',
      'payroll_run_adjustment_events',
    ]) {
      const exists = await tableExists(t);
      rows.push([`table  ${t}`, exists]);
      if (exists) {
        const rr = (await c.query(
          `SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${t}'::regclass`
        )).rows[0];
        rows.push([`rls    ${t} row-level-security ON`, !!(rr && rr.relrowsecurity)]);
      }
    }
    rows.push(['index  ux_employee_compensation_open',
      await indexExists('ux_employee_compensation_open')]);
    rows.push(['cons   employee compensation ranges do not overlap',
      await constraintExists('employee_compensation_versions', 'employee_compensation_no_overlap')]);
    rows.push(['cons   employee compensation tenant/user coherent',
      await constraintExists('employee_compensation_versions', 'employee_compensation_tenant_user_fk')]);
    rows.push(['cons   employee compensation tenant/group coherent',
      await constraintExists('employee_compensation_versions', 'employee_compensation_tenant_group_fk')]);
    rows.push(['index  ix_payroll_run_adjustments_run',
      await indexExists('ix_payroll_run_adjustments_run')]);
    rows.push(['cons   payroll adjustment tenant/run coherent',
      await constraintExists('payroll_run_adjustments', 'payroll_adjustment_tenant_run_fk')]);
    rows.push(['cons   payroll adjustment tenant/user coherent',
      await constraintExists('payroll_run_adjustments', 'payroll_adjustment_tenant_user_fk')]);
    rows.push(['index  ix_payroll_adjustment_events_run',
      await indexExists('ix_payroll_adjustment_events_run')]);
    rows.push(['cons   payroll adjustment event tenant/run coherent',
      await constraintExists('payroll_run_adjustment_events', 'payroll_adjustment_event_tenant_run_fk')]);
    rows.push(['cons   payroll adjustment event tenant/user coherent',
      await constraintExists('payroll_run_adjustment_events', 'payroll_adjustment_event_tenant_user_fk')]);
    for (const col of ['paid_leave_days', 'unpaid_days', 'paid_days']) {
      rows.push([`type   payroll_run_lines.${col} is numeric`,
        await colTypeIs('payroll_run_lines', col, 'numeric')]);
    }

    rows.push(['-- HRMS: leave foundation --', null]);
    for (const table of ['holidays', 'leave_types', 'leave_balances', 'leave_requests',
      'leave_accrual_runs']) {
      rows.push([`table  ${table}`, await tableExists(table)]);
    }
    const genderContract = (await c.query(
      `SELECT EXISTS (
         SELECT 1
           FROM information_schema.columns
          WHERE table_schema='anvatrix'
            AND table_name='users'
            AND column_name='gender'
            AND data_type='text'
            AND is_nullable='YES'
            AND column_default IS NULL
            AND is_generated='NEVER'
       ) AS x`
    )).rows[0].x;
    rows.push(['col    users.gender exact nullable plain text', genderContract]);
    rows.push(['col    leave_types.is_active exact boolean/not-null/default-true',
      await columnContractIs({
        table: 'leave_types', column: 'is_active', type: 'boolean',
        notNull: true, defaultNorm: 'true',
      })]);
    rows.push(['col    leave_types.accrual_every_n_present_days exact nullable integer',
      await columnContractIs({
        table: 'leave_types', column: 'accrual_every_n_present_days', type: 'integer',
        notNull: false, defaultNorm: '',
      })]);
    const earnedNContract = (await c.query(
      `SELECT EXISTS (
         SELECT 1 FROM pg_constraint c
          WHERE c.conrelid=to_regclass('anvatrix.leave_types')
            AND c.conname='chk_leave_types_earned_n'
            AND c.contype='c'
            AND c.convalidated
            AND regexp_replace(
                  lower(pg_get_constraintdef(c.oid)),
                  '[()[:space:]]+', '', 'g'
                )='checkaccrual_every_n_present_daysisnulloraccrual_every_n_present_days>0'
       ) AS x`
    )).rows[0].x;
    rows.push(['cons   chk_leave_types_earned_n exact validated positive-or-null check',
      earnedNContract]);
    const everyTenantHasCompoff = await tableExists('leave_types')
      ? (await c.query(
        `SELECT NOT EXISTS (
           SELECT 1
             FROM anvatrix.tenants AS tenant
            WHERE NOT EXISTS (
              SELECT 1
                FROM anvatrix.leave_types AS leave_type
               WHERE leave_type.tenant_id=tenant.id
                 AND leave_type.key='COMP_OFF'
            )
         ) AS x`
      )).rows[0].x
      : false;
    rows.push(['data   every tenant has the reserved COMP_OFF identity', everyTenantHasCompoff]);
    for (const [table, constraint] of [
      ['holidays', 'holidays_tenant_id_fkey'],
      ['leave_types', 'leave_types_tenant_id_fkey'],
      ['leave_balances', 'leave_balances_tenant_id_fkey'],
      ['leave_requests', 'leave_requests_tenant_id_fkey'],
    ]) {
      rows.push([`cons   ${constraint} exact validated tenant cascade`,
        await foreignKeyContractIs({
          table,
          constraint,
          column: 'tenant_id',
          referencedTable: 'tenants',
          referencedColumn: 'id',
          deleteAction: 'c',
        })]);
    }
    for (const [table, constraint] of [
      ['leave_requests', 'leave_requests_tenant_leave_type_fk'],
      ['leave_balances', 'leave_balances_tenant_leave_type_fk'],
      ['employee_leave_assignments', 'ela_tenant_leave_type_fk'],
      ['leave_assignment_monthly_credits', 'lamc_tenant_leave_type_fk'],
    ]) {
      rows.push([`cons   ${constraint} exact validated tenant/type restrict`,
        await compositeForeignKeyContractIs({
          table,
          constraint,
          columns: ['tenant_id', 'leave_type_id'],
          referencedTable: 'leave_types',
          referencedColumns: ['tenant_id', 'id'],
          deleteAction: 'r',
        })]);
    }
    for (const contract of [
      {
        index: 'uq_holidays_company', table: 'holidays', unique: true,
        keyColumns: ['tenant_id', 'date'], predicateNorm: 'branch_idisnull',
      },
      {
        index: 'uq_holidays_branch', table: 'holidays', unique: true,
        keyColumns: ['tenant_id', 'branch_id', 'date'], predicateNorm: 'branch_idisnotnull',
      },
      {
        index: 'ix_lr_user_status_date', table: 'leave_requests', unique: false,
        keyColumns: ['tenant_id', 'user_id', 'status', 'from_date'], predicateNorm: '',
      },
      {
        index: 'ix_lr_pending_approval', table: 'leave_requests', unique: false,
        keyColumns: ['tenant_id', 'status'], predicateNorm: "status='pending'::text",
      },
    ]) {
      rows.push([`index  ${contract.index} exact btree contract`,
        await indexContractIs(contract)]);
    }

    rows.push(['-- HRMS: effective-dated leave assignments --', null]);
    const elaExists = await tableExists('employee_leave_assignments');
    rows.push(['table  employee_leave_assignments', elaExists]);
    rows.push(['col    leave_types.default_entitlement_amount',
      await colExists('leave_types', 'default_entitlement_amount')]);
    rows.push(['col    leave_types.is_flexible_off',
      await colExists('leave_types', 'is_flexible_off')]);
    rows.push(['cons   earned leave type amount is exactly one',
      await constraintExists('leave_types', 'chk_leave_types_earned_entitlement')]);
    if (elaExists) {
      rows.push(['col    employee_leave_assignments.cancelled_at',
        await colExists('employee_leave_assignments', 'cancelled_at')]);
      rows.push(['index  ix_ela_user_effective', await indexExists('ix_ela_user_effective')]);
      rows.push(['cons   no overlapping leave assignments',
        await constraintExists('employee_leave_assignments', 'ex_employee_leave_assignment_dates')]);
      rows.push(['cons   no overlapping flexible-off assignments',
        await constraintExists(
          'employee_leave_assignments', 'ex_employee_flexible_off_assignment_dates'
        )]);
      rows.push(['cons   earned assignment amount is exactly one',
        await constraintExists('employee_leave_assignments', 'chk_ela_earned_entitlement')]);
      rows.push(['cons   leave assignment tenant/user coherent',
        await constraintExists('employee_leave_assignments', 'ela_tenant_user_fk')]);
      rows.push(['cons   leave assignment tenant/type coherent',
        await constraintExists('employee_leave_assignments', 'ela_tenant_leave_type_fk')]);
      const er = (await c.query(
        `SELECT relrowsecurity FROM pg_class
          WHERE oid = 'anvatrix.employee_leave_assignments'::regclass`
      )).rows[0];
      rows.push(['rls    employee_leave_assignments row-level-security ON',
        !!(er && er.relrowsecurity)]);
    }
    const lamcExists = await tableExists('leave_assignment_monthly_credits');
    rows.push(['table  leave_assignment_monthly_credits', lamcExists]);
    if (lamcExists) {
      rows.push(['index  ix_lamc_run', await indexExists('ix_lamc_run')]);
      rows.push(['cons   monthly credit tenant/assignment coherent',
        await constraintExists('leave_assignment_monthly_credits', 'lamc_tenant_assignment_fk')]);
      rows.push(['cons   monthly credit tenant/run coherent',
        await constraintExists('leave_assignment_monthly_credits', 'lamc_tenant_run_fk')]);
      const lr = (await c.query(
        `SELECT relrowsecurity FROM pg_class
          WHERE oid = 'anvatrix.leave_assignment_monthly_credits'::regclass`
      )).rows[0];
      rows.push(['rls    leave_assignment_monthly_credits row-level-security ON',
        !!(lr && lr.relrowsecurity)]);
    }

    rows.push(['── Attendance V2 (Slice A): safe auto-close / missing-punch-out ──', null]);
    // NOTE: missing_punch_out is a status VALUE (checked via the constraint below), not a column.
    for (const col of ['is_auto_closed', 'is_auto_generated', 'auto_close_reason']) {
      rows.push([`col    attendance_records.${col}`, await colExists('attendance_records', col)]);
    }
    {
      // The status CHECK must admit the new 'missing_punch_out' value (else the sweeper's UPDATE aborts).
      const cdef = (await c.query(
        `SELECT pg_get_constraintdef(oid) AS def FROM pg_constraint
          WHERE conrelid='anvatrix.attendance_records'::regclass
            AND conname='attendance_records_status_check' LIMIT 1`
      )).rows[0];
      rows.push(['cons   status CHECK admits missing_punch_out',
        !!(cdef && /missing_punch_out/.test(cdef.def))]);
    }

    rows.push(['── Roles cleanup: the FINAL 4-role model (2026-07-02) ──', null]);
    {
      // migrate-roles-4tier.sql rebuilds user_role without the dead labels; rows moved to 'manager'.
      const dead = (await c.query(
        `SELECT COUNT(*)::int AS n FROM pg_enum e JOIN pg_type t ON t.oid = e.enumtypid
          WHERE t.typname = 'user_role' AND t.typnamespace = 'anvatrix'::regnamespace
            AND e.enumlabel IN ('branch_manager', 'team_leader')`
      )).rows[0];
      rows.push(['enum   user_role has NO dead labels (branch_manager/team_leader)', dead.n === 0]);
      const stray = (await c.query(
        `SELECT COUNT(*)::int AS n FROM anvatrix.users WHERE role::text IN ('branch_manager', 'team_leader')`
      )).rows[0];
      rows.push(['data   no users row still carries a dead role', stray.n === 0]);
    }

    rows.push(['── SCIM 2.0 provisioning (Day 182) ──', null]);
    rows.push(['table  tenant_scim_config', (await c.query("SELECT to_regclass('anvatrix.tenant_scim_config') AS t")).rows[0].t != null]);
    rows.push(['col    users.scim_external_id', await colExists('users', 'scim_external_id')]);
    rows.push(['col    users.scim_managed', await colExists('users', 'scim_managed')]);

    rows.push(['── Tenant custom legal documents (Day 189) ──', null]);
    {
      const tdExists = (await c.query("SELECT to_regclass('anvatrix.tenant_documents') AS t")).rows[0].t != null;
      rows.push(['table  tenant_documents', tdExists]);
      if (tdExists) {
        rows.push(['index  ix_tenant_documents_tenant', await indexExists('ix_tenant_documents_tenant')]);
        // Tenant-scoped → must have RLS ON (read on req.db; OFF = a silent cross-tenant leak of DPA/contract pointers).
        const tdr = (await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.tenant_documents'::regclass`)).rows[0];
        rows.push(['rls    tenant_documents row-level-security ON', !!(tdr && tdr.relrowsecurity)]);
      }
    }

    rows.push(['── Day 203: query-perf audit ──', null]);
    // Extension: prod is the honest source (dev autosuspend resets counters). Warn-shaped:
    // a MISSING here on dev just means "run migrate-pg-stat-statements.sql on prod".
    // Guard on the VIEW being resolvable, not just the extension being registered: Neon preloads the
    // pg_stat_statements lib (so pg_extension lists it) while the VIEW is absent on dev → the bare
    // `SELECT count(*)` below would throw '42P01 relation does not exist' and abort the whole script
    // (nothing prints). to_regclass returns NULL when unresolvable, so this degrades to a clean MISSING.
    const pss = (await c.query(
      `SELECT (EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_stat_statements')
               AND to_regclass('pg_stat_statements') IS NOT NULL) AS x`
    )).rows[0].x;
    rows.push(['ext    pg_stat_statements installed', pss, 'warning']);
    const pgv = (await c.query(`SELECT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'vector') AS x`)).rows[0].x;
    rows.push(['ext    vector (pgvector) installed — AI knowledge semantic search', pgv, 'warning']);
    if (pss) {
      const st = (await c.query(
        `SELECT count(*)::int AS n FROM pg_stat_statements`
      )).rows[0];
      rows.push([`data   pg_stat_statements rows (${st.n}) — trust rankings after 48-72h on prod`, st.n > 0, 'warning']);
    }
    for (const ix of ['ix_cust_phone_trgm', 'ix_cust_email_norm_trgm', 'ix_csrc_customer_fk',
      'ix_tasks_customer_fk', 'ix_wabr_customer_fk', 'ix_call_logs_customer_fk',
      'ix_call_recordings_customer_fk', 'ix_dpdp_requests_customer_fk',
      'ix_wa_broadcast_recipients_claim']) {
      rows.push([`index  ${ix}`, await indexExists(ix)]);
    }

    rows.push(['── Meta social inbox: connection + durable inbox ──', null]);
    {
      const connectionExists = await tableExists('channel_connections');
      rows.push(['table  channel_connections', connectionExists]);
      if (connectionExists) {
        for (const col of ['id', 'tenant_id', 'platform', 'external_account_id', 'page_token_enc',
          'status', 'scopes', 'fb_page_id', 'fb_page_name', 'ig_business_id', 'ig_username',
          'subscribed_fields', 'capabilities', 'last_error', 'last_synced_at', 'connected_by',
          'created_at', 'updated_at']) {
          rows.push([`col    channel_connections.${col}`, await colExists('channel_connections', col)]);
        }
        rows.push(['index  ux_channel_conn_platform_account',
          await indexExists('ux_channel_conn_platform_account')]);
        rows.push(['index  ux_channel_conn_one_active_per_tenant_platform',
          await indexExists('ux_channel_conn_one_active_per_tenant_platform')]);
        const connectionRls = (await c.query(
          `SELECT relrowsecurity FROM pg_class
            WHERE oid = 'anvatrix.channel_connections'::regclass`
        )).rows[0];
        rows.push(['rls    channel_connections row-level-security ON',
          !!(connectionRls && connectionRls.relrowsecurity)]);
      }
      const oauthSessionsExists = await tableExists('facebook_oauth_sessions');
      rows.push(['table  facebook_oauth_sessions', oauthSessionsExists]);
      if (oauthSessionsExists) {
        rows.push(['cols   facebook_oauth_sessions runtime contract', await colsExist(
          'facebook_oauth_sessions',
          ['id', 'tenant_id', 'user_id', 'desired_page_id', 'pages_enc', 'status', 'expires_at',
            'created_at', 'updated_at'],
        )]);
        const oauthChecks = (await c.query(
          `SELECT
             (SELECT count(*)::int = 9 FROM information_schema.columns
               WHERE table_schema='anvatrix' AND table_name='facebook_oauth_sessions'
                 AND (
                   (column_name='id' AND data_type='text' AND is_nullable='NO') OR
                   (column_name='tenant_id' AND data_type='uuid' AND is_nullable='NO') OR
                   (column_name='user_id' AND data_type='uuid' AND is_nullable='NO') OR
                   (column_name='desired_page_id' AND data_type='text' AND is_nullable='YES') OR
                   (column_name='pages_enc' AND data_type='text' AND is_nullable='YES') OR
                   (column_name='status' AND data_type='text' AND is_nullable='NO'
                     AND column_default ILIKE '%started%') OR
                   (column_name='expires_at' AND data_type='timestamp with time zone'
                     AND is_nullable='NO') OR
                   (column_name='created_at' AND data_type='timestamp with time zone'
                     AND is_nullable='NO' AND column_default ILIKE '%now()%') OR
                   (column_name='updated_at' AND data_type='timestamp with time zone'
                     AND is_nullable='NO' AND column_default ILIKE '%now()%')
                 )) AS column_contract,
             EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid='anvatrix.facebook_oauth_sessions'::regclass AND contype='p'
                 AND pg_get_constraintdef(oid) ILIKE '%PRIMARY KEY (id)%') AS id_primary_key,
             EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid='anvatrix.facebook_oauth_sessions'::regclass AND contype='f'
                 AND confrelid='anvatrix.tenants'::regclass AND confdeltype='c'
                 AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (tenant_id)%') AS tenant_fk,
             EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid='anvatrix.facebook_oauth_sessions'::regclass AND contype='c'
                 AND pg_get_constraintdef(oid) ILIKE '%length(id)%') AS id_check,
             EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid='anvatrix.facebook_oauth_sessions'::regclass AND contype='c'
                 AND pg_get_constraintdef(oid) ILIKE '%status%started%ready%processing%') AS status_check,
             EXISTS (SELECT 1 FROM pg_indexes
               WHERE schemaname='anvatrix' AND indexname='ix_fb_oauth_sessions_expiry'
                 AND indexdef ILIKE '%USING btree (expires_at)%') AS expiry_index,
             EXISTS (SELECT 1 FROM pg_indexes
               WHERE schemaname='anvatrix' AND indexname='ix_fb_oauth_sessions_tenant_user'
                 AND indexdef ILIKE '%USING btree (tenant_id, user_id, status)%') AS tenant_user_index,
             COALESCE((SELECT relforcerowsecurity FROM pg_class
               WHERE oid='anvatrix.facebook_oauth_sessions'::regclass), FALSE) AS force_rls,
             EXISTS (SELECT 1 FROM pg_policies
               WHERE schemaname='anvatrix' AND tablename='facebook_oauth_sessions'
                 AND policyname='tenant_iso_facebook_oauth_sessions') AS tenant_policy,
             EXISTS (SELECT 1 FROM pg_policies
               WHERE schemaname='anvatrix' AND tablename='facebook_oauth_sessions'
                 AND policyname='platform_all_facebook_oauth_sessions') AS platform_policy,
             CASE WHEN to_regrole('anvatrix_app') IS NULL THEN FALSE ELSE
               has_table_privilege('anvatrix_app','anvatrix.facebook_oauth_sessions','SELECT') AND
               has_table_privilege('anvatrix_app','anvatrix.facebook_oauth_sessions','INSERT') AND
               has_table_privilege('anvatrix_app','anvatrix.facebook_oauth_sessions','UPDATE') AND
               has_table_privilege('anvatrix_app','anvatrix.facebook_oauth_sessions','DELETE')
             END AS app_crud,
             CASE WHEN to_regrole('anvatrix_platform_app') IS NULL THEN FALSE ELSE
               has_table_privilege('anvatrix_platform_app','anvatrix.facebook_oauth_sessions','SELECT') AND
               has_table_privilege('anvatrix_platform_app','anvatrix.facebook_oauth_sessions','INSERT') AND
               has_table_privilege('anvatrix_platform_app','anvatrix.facebook_oauth_sessions','UPDATE') AND
               has_table_privilege('anvatrix_platform_app','anvatrix.facebook_oauth_sessions','DELETE')
             END AS platform_crud`,
        )).rows[0];
        rows.push(['types  facebook_oauth_sessions column contract',
          !!oauthChecks.column_contract]);
        rows.push(['cons   facebook_oauth_sessions id primary key',
          !!oauthChecks.id_primary_key]);
        rows.push(['cons   facebook_oauth_sessions tenant cascade FK',
          !!oauthChecks.tenant_fk]);
        rows.push(['cons   facebook_oauth_sessions id length', !!oauthChecks.id_check]);
        rows.push(['cons   facebook_oauth_sessions status values', !!oauthChecks.status_check]);
        rows.push(['index  ix_fb_oauth_sessions_expiry definition',
          !!oauthChecks.expiry_index]);
        rows.push(['index  ix_fb_oauth_sessions_tenant_user definition',
          !!oauthChecks.tenant_user_index]);
        const oauthRls = (await c.query(
          `SELECT relrowsecurity FROM pg_class
            WHERE oid = 'anvatrix.facebook_oauth_sessions'::regclass`,
        )).rows[0];
        rows.push(['rls    facebook_oauth_sessions row-level-security ON',
          !!(oauthRls && oauthRls.relrowsecurity)]);
        rows.push(['rls    facebook_oauth_sessions FORCE RLS', !!oauthChecks.force_rls]);
        rows.push(['policy facebook_oauth_sessions tenant isolation',
          !!oauthChecks.tenant_policy]);
        rows.push(['policy facebook_oauth_sessions platform access',
          !!oauthChecks.platform_policy]);
        rows.push(['grant  facebook_oauth_sessions app CRUD', !!oauthChecks.app_crud]);
        rows.push(['grant  facebook_oauth_sessions platform CRUD',
          !!oauthChecks.platform_crud]);
      }
      const leadgenJobsExists = await tableExists('ai_inbound_jobs');
      rows.push(['table  ai_inbound_jobs', leadgenJobsExists]);
      if (leadgenJobsExists) {
        rows.push(['cols   ai_inbound_jobs ownership-frozen runtime contract', await colsExist(
          'ai_inbound_jobs',
          ['id', 'tenant_id', 'connection_id', 'platform', 'kind', 'external_id', 'page_id',
            'form_id', 'ad_id', 'status', 'attempts', 'next_attempt_at', 'last_error',
            'customer_id', 'created_at', 'updated_at'],
        )]);
        const leadgenChecks = (await c.query(
          `SELECT
             EXISTS (SELECT 1 FROM pg_constraint
               WHERE conrelid='anvatrix.ai_inbound_jobs'::regclass AND contype='f'
                 AND confrelid='anvatrix.channel_connections'::regclass AND confdeltype='c'
                 AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (connection_id)%')
               AS connection_fk,
             EXISTS (SELECT 1 FROM pg_indexes
               WHERE schemaname='anvatrix' AND indexname='ux_ai_jobs_platform_external'
                 AND indexdef ILIKE '%UNIQUE INDEX%USING btree (platform, external_id)%')
               AS delivery_unique,
             EXISTS (SELECT 1 FROM pg_indexes
               WHERE schemaname='anvatrix' AND indexname='ix_ai_jobs_claim'
                 AND indexdef ILIKE '%USING btree (status, next_attempt_at)%')
               AS claim_index,
             EXISTS (SELECT 1 FROM pg_indexes
               WHERE schemaname='anvatrix' AND indexname='ix_ai_jobs_connection'
                 AND indexdef ILIKE '%USING btree (connection_id)%'
                 AND indexdef ILIKE '%connection_id IS NOT NULL%')
               AS connection_index,
             COALESCE((SELECT relrowsecurity FROM pg_class
               WHERE oid='anvatrix.ai_inbound_jobs'::regclass), FALSE) AS rls_enabled`,
        )).rows[0];
        rows.push(['cons   ai_inbound_jobs connection cascade FK',
          !!leadgenChecks.connection_fk]);
        rows.push(['index  ux_ai_jobs_platform_external definition',
          !!leadgenChecks.delivery_unique]);
        rows.push(['index  ix_ai_jobs_claim definition', !!leadgenChecks.claim_index]);
        rows.push(['index  ix_ai_jobs_connection definition',
          !!leadgenChecks.connection_index]);
        rows.push(['rls    ai_inbound_jobs row-level-security ON',
          !!leadgenChecks.rls_enabled]);
      }
      const socialColumns = {
        social_inbound_events: ['id', 'tenant_id', 'connection_id', 'platform', 'event_kind',
          'external_event_id', 'account_external_id', 'actor_external_id',
          'recipient_external_id', 'external_thread_key', 'occurred_at', 'payload', 'status',
          'attempts', 'available_at', 'processing_started_at', 'processed_at', 'last_error',
          'created_at', 'updated_at'],
        social_identities: ['id', 'tenant_id', 'platform', 'external_user_id', 'display_name',
          'username', 'avatar_url', 'customer_id', 'metadata', 'first_seen_at', 'last_seen_at',
          'created_at', 'updated_at'],
        social_threads: ['id', 'tenant_id', 'platform', 'connection_id', 'identity_id',
          'customer_id', 'external_thread_key', 'channel_kind', 'subject', 'context', 'status',
          'unread_count', 'last_message_preview', 'last_message_at', 'created_at', 'updated_at'],
        social_messages: ['id', 'tenant_id', 'connection_id', 'thread_id', 'platform', 'external_message_id',
          'direction', 'message_type', 'body', 'sender_external_id', 'recipient_external_id',
          'parent_external_id', 'media', 'delivery_status', 'raw_payload', 'sent_by_user_id',
          'occurred_at', 'created_at', 'updated_at'],
        social_outbound_operations: ['id', 'tenant_id', 'thread_id', 'idempotency_key',
          'request_hash', 'action_kind', 'status', 'request_payload', 'provider_response',
          'external_message_id', 'response_code', 'response_body', 'sent_by_user_id', 'attempts',
          'sending_started_at', 'completed_at', 'materialized_at', 'materialize_attempts',
          'materialize_after', 'materialize_last_error', 'materialize_dead_at', 'last_error',
          'created_at', 'updated_at'],
      };
      for (const table of Object.keys(socialColumns)) {
        const exists = await tableExists(table);
        rows.push([`table  ${table}`, exists]);
        if (!exists) continue;
        rows.push([`cols   ${table} runtime contract`,
          await colsExist(table, socialColumns[table])]);
        const rls = (await c.query(
          `SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${table}'::regclass`
        )).rows[0];
        rows.push([`rls    ${table} row-level-security ON`, !!(rls && rls.relrowsecurity)]);
      }
      rows.push(['unique social inbound event dedupe key',
        await uniqueConstraintLike('social_inbound_events',
          'UNIQUE%tenant_id%platform%external_event_id%')]);
      rows.push(['unique social identity key',
        await uniqueConstraintLike('social_identities',
          'UNIQUE%tenant_id%platform%external_user_id%')]);
      rows.push(['unique social thread key',
        await uniqueConstraintLike('social_threads',
          'UNIQUE%tenant_id%platform%external_thread_key%')]);
      rows.push(['unique social message key',
        await uniqueConstraintLike('social_messages',
          'UNIQUE%tenant_id%platform%external_message_id%')]);
      rows.push(['unique social outbound idempotency key',
        await uniqueConstraintLike('social_outbound_operations',
          'UNIQUE%tenant_id%idempotency_key%')]);
      rows.push(['cons   social inbound disconnect uses SET NULL',
        await constraintDeleteActionIs('social_inbound_events',
          'social_inbound_events_connection_id_fkey', 'n')]);
      rows.push(['cons   social thread disconnect uses SET NULL',
        await constraintDeleteActionIs('social_threads',
          'social_threads_connection_id_fkey', 'n')]);
      rows.push(['cons   social message disconnect uses SET NULL',
        await constraintDeleteActionIs('social_messages',
          'social_messages_connection_id_fkey', 'n')]);
      rows.push(['index  ix_social_inbound_pending', await indexExists('ix_social_inbound_pending')]);
      rows.push(['index  ix_social_threads_inbox', await indexExists('ix_social_threads_inbox')]);
      rows.push(['index  ix_social_messages_thread_time',
        await indexExists('ix_social_messages_thread_time')]);
      rows.push(['index  ix_social_messages_connection',
        await indexExists('ix_social_messages_connection')]);
      rows.push(['index  ix_social_outbound_reconcile',
        await indexExists('ix_social_outbound_reconcile')]);

      const metaSpoolExists = await tableExists('meta_webhook_spool');
      rows.push(['table  meta_webhook_spool (encrypted platform queue)', metaSpoolExists]);
      if (metaSpoolExists) {
        const spoolColumnContract = (await c.query(
          `SELECT count(*)::int=17 AS ready
             FROM information_schema.columns
            WHERE table_schema='anvatrix' AND table_name='meta_webhook_spool' AND (
              (column_name='id' AND udt_name='uuid' AND is_nullable='NO'
                AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='gen_random_uuid()') OR
              (column_name IN ('body_sha256','payload_enc') AND udt_name='text'
                AND is_nullable='NO' AND column_default IS NULL) OR
              (column_name='route_refs' AND udt_name='_text' AND is_nullable='NO'
                AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='''{}''::text[]') OR
              (column_name='item_count' AND udt_name='int4' AND is_nullable='NO'
                AND column_default IS NULL) OR
              (column_name IN ('cursor','attempts') AND udt_name='int4' AND is_nullable='NO'
                AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='0') OR
              (column_name='status' AND udt_name='text' AND is_nullable='NO'
                AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='''pending''::text') OR
              (column_name IN ('available_at','received_at','last_received_at','updated_at')
                AND udt_name='timestamptz' AND is_nullable='NO'
                AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='now()') OR
              (column_name='delivery_count' AND udt_name='int4' AND is_nullable='NO'
                AND regexp_replace(COALESCE(column_default,''), '\\s+', '', 'g')='1') OR
              (column_name IN ('processing_started_at','completed_at')
                AND udt_name='timestamptz' AND is_nullable='YES' AND column_default IS NULL) OR
              (column_name='lease_token' AND udt_name='uuid' AND is_nullable='YES'
                AND column_default IS NULL) OR
              (column_name='last_error' AND udt_name='text' AND is_nullable='YES'
                AND column_default IS NULL)
            )`,
        )).rows[0]?.ready;
        rows.push(['cols   meta_webhook_spool exact runtime contract', !!spoolColumnContract]);
        rows.push(['cons   meta_webhook_spool content digest unique',
          await constraintExists('meta_webhook_spool', 'ux_meta_webhook_spool_content')]);
        rows.push(['cons   meta_webhook_spool primary key',
          await constraintExists('meta_webhook_spool', 'meta_webhook_spool_pkey')]);
        for (const constraint of [
          'meta_webhook_spool_body_sha256_check',
          'meta_webhook_spool_item_count_check',
          'meta_webhook_spool_cursor_nonnegative_check',
          'meta_webhook_spool_cursor_item_count_check',
          'meta_webhook_spool_status_check',
          'meta_webhook_spool_attempts_check',
          'meta_webhook_spool_delivery_count_check',
        ]) {
          rows.push([`cons   ${constraint}`, await constraintExists('meta_webhook_spool', constraint)]);
        }
        rows.push(['index  ix_meta_webhook_spool_claim exact worker predicate',
          await indexDefinitionIncludesAll('ix_meta_webhook_spool_claim', [
            '(status, available_at, processing_started_at, received_at)',
            'where', 'pending', 'processing', 'error',
          ])]);
        rows.push(['index  ix_meta_webhook_spool_terminal_cleanup exact retention predicate',
          await indexDefinitionIncludesAllExcludes('ix_meta_webhook_spool_terminal_cleanup', [
            '(status, completed_at, updated_at, id)', 'where', 'done',
          ], ['dead'])]);
        rows.push(['index  ix_meta_webhook_spool_route_refs exact GIN manifest',
          await indexDefinitionIncludesAll('ix_meta_webhook_spool_route_refs', [
            'using gin (route_refs)',
          ])]);
        const spoolSecurity = (await c.query(
          `SELECT NOT relrowsecurity AS rls_off,
             CASE WHEN to_regrole('anvatrix_platform_app') IS NULL THEN FALSE ELSE
               has_table_privilege('anvatrix_platform_app','anvatrix.meta_webhook_spool','SELECT') AND
               has_table_privilege('anvatrix_platform_app','anvatrix.meta_webhook_spool','INSERT') AND
               has_table_privilege('anvatrix_platform_app','anvatrix.meta_webhook_spool','UPDATE') AND
               has_table_privilege('anvatrix_platform_app','anvatrix.meta_webhook_spool','DELETE')
             END AS platform_crud,
             CASE WHEN to_regrole('anvatrix_app') IS NULL THEN TRUE ELSE
               NOT has_table_privilege('anvatrix_app','anvatrix.meta_webhook_spool','SELECT') AND
               NOT has_table_privilege('anvatrix_app','anvatrix.meta_webhook_spool','INSERT') AND
               NOT has_table_privilege('anvatrix_app','anvatrix.meta_webhook_spool','UPDATE') AND
               NOT has_table_privilege('anvatrix_app','anvatrix.meta_webhook_spool','DELETE')
             END AS tenant_denied,
             COALESCE((SELECT NOT EXISTS (
               SELECT 1 FROM aclexplode(COALESCE(pc.relacl,acldefault('r',pc.relowner))) acl
                WHERE acl.grantee=0
                  AND acl.privilege_type IN ('SELECT','INSERT','UPDATE','DELETE')
             ) FROM pg_class pc
                WHERE pc.oid='anvatrix.meta_webhook_spool'::regclass),FALSE) AS public_denied
           FROM pg_class WHERE oid='anvatrix.meta_webhook_spool'::regclass`,
        )).rows[0] || {};
        rows.push(['security meta_webhook_spool platform-global / RLS off',
          !!spoolSecurity.rls_off]);
        rows.push(['grant  meta_webhook_spool platform CRUD', !!spoolSecurity.platform_crud]);
        rows.push(['deny   meta_webhook_spool tenant-app access', !!spoolSecurity.tenant_denied]);
        rows.push(['deny   meta_webhook_spool PUBLIC access', !!spoolSecurity.public_denied]);
      }
    }

    rows.push(['-- Android mobile reliability foundation --', null]);
    for (const table of ['mobile_device_credentials', 'mobile_pipeline_health']) {
      const exists = await tableExists(table);
      rows.push([`table  ${table}`, exists]);
      if (exists) {
        const security = (await c.query(
          `SELECT relrowsecurity, relforcerowsecurity,
                  EXISTS (SELECT 1 FROM pg_policies
                    WHERE schemaname='anvatrix' AND tablename=$1
                      AND policyname=('tenant_iso_' || $1)
                      AND permissive='PERMISSIVE' AND cmd='ALL'
                      AND roles::text[]=ARRAY['anvatrix_app']::text[]
                      AND regexp_replace(lower(COALESCE(qual,'')),
                            '[()[:space:]\"]+','','g') IN (
                              'tenant_id=current_tenant_id',
                              'tenant_id=anvatrix.current_tenant_id'
                            )
                      AND regexp_replace(lower(COALESCE(with_check,'')),
                            '[()[:space:]\"]+','','g') IN (
                              'tenant_id=current_tenant_id',
                              'tenant_id=anvatrix.current_tenant_id'
                            )) AS tenant_policy,
                  EXISTS (SELECT 1 FROM pg_policies
                    WHERE schemaname='anvatrix' AND tablename=$1
                      AND policyname=('platform_all_' || $1)
                      AND permissive='PERMISSIVE' AND cmd='ALL'
                      AND roles::text[]=ARRAY['anvatrix_platform_app']::text[]
                      AND regexp_replace(lower(COALESCE(qual,'')),
                            '[()[:space:]\"]+','','g')='true'
                      AND regexp_replace(lower(COALESCE(with_check,'')),
                            '[()[:space:]\"]+','','g')='true') AS platform_policy,
                  CASE WHEN to_regrole('anvatrix_app') IS NULL THEN FALSE ELSE
                    has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'SELECT') AND
                    has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'INSERT') AND
                    has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'UPDATE') AND
                    has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'DELETE') AND
                    NOT has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'TRUNCATE') AND
                    NOT has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'REFERENCES') AND
                    NOT has_table_privilege('anvatrix_app', ('anvatrix.' || $1), 'TRIGGER')
                  END AS app_crud,
                  CASE WHEN to_regrole('anvatrix_platform_app') IS NULL THEN FALSE ELSE
                    has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'SELECT') AND
                    has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'INSERT') AND
                    has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'UPDATE') AND
                    has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'DELETE') AND
                    NOT has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'TRUNCATE') AND
                    NOT has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'REFERENCES') AND
                    NOT has_table_privilege('anvatrix_platform_app', ('anvatrix.' || $1), 'TRIGGER')
                  END AS platform_crud,
                  NOT EXISTS (
                    SELECT 1
                      FROM aclexplode(COALESCE(relacl,acldefault('r',relowner))) acl
                     WHERE acl.grantee=0
                       AND acl.privilege_type IN (
                         'SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER'
                       )
                  ) AS public_denied
             FROM pg_class WHERE oid=to_regclass('anvatrix.' || $1)`,
          [table]
        )).rows[0] || {};
        rows.push([`rls    ${table} row-level-security ON`, !!security.relrowsecurity]);
        rows.push([`rls    ${table} FORCE RLS`, !!security.relforcerowsecurity]);
        rows.push([`policy ${table} exact tenant isolation`, !!security.tenant_policy]);
        rows.push([`policy ${table} exact platform access`, !!security.platform_policy]);
        rows.push([`grant  ${table} exact tenant-app CRUD only`, !!security.app_crud]);
        rows.push([`grant  ${table} exact platform-app CRUD only`, !!security.platform_crud]);
        rows.push([`deny   ${table} PUBLIC table privileges`, !!security.public_denied]);
      }
    }
    rows.push(['cols   mobile_device_credentials exact runtime set', await colsExist(
      'mobile_device_credentials',
      ['id', 'tenant_id', 'user_id', 'device_install_id', 'platform', 'credential_hash',
        'previous_credential_hash', 'previous_valid_until', 'token_version', 'capabilities',
        'status', 'expires_at', 'last_used_at', 'credential_first_used_at',
        'previous_renew_streak', 'revoked_at', 'revoke_reason', 'app_version',
        'created_at', 'updated_at']
    )]);
    rows.push(['cols   mobile_pipeline_health exact runtime set', await colsExist(
      'mobile_pipeline_health',
      ['id', 'tenant_id', 'user_id', 'device_install_id', 'pipeline', 'heartbeat_at',
        'last_attempt_at', 'last_success_at', 'status_code', 'backlog_count',
        'oldest_pending_at', 'permission_state', 'battery_restricted', 'provider_state',
        'worker_stop_reason', 'token_expires_at', 'app_version', 'api_version',
        'boot_generation', 'platform', 'alert_state',
        'degraded_since', 'employee_alerted_at', 'manager_alerted_at', 'nudged_at',
        'created_at', 'updated_at']
    )]);
    const mobileColumnContracts = {
      mobile_device_credentials: [
        ['id', 'uuid', true, 'gen_random_uuid'],
        ['tenant_id', 'uuid', true, ''],
        ['user_id', 'uuid', true, ''],
        ['device_install_id', 'text', true, ''],
        ['platform', 'text', true, "'android'::text"],
        ['credential_hash', 'text', true, ''],
        ['previous_credential_hash', 'text', false, ''],
        ['previous_valid_until', 'timestamp with time zone', false, ''],
        ['token_version', 'integer', true, ''],
        ['capabilities', 'text[]', true, ''],
        ['status', 'text', true, "'active'::text"],
        ['expires_at', 'timestamp with time zone', true, "now+'180days'::interval"],
        ['last_used_at', 'timestamp with time zone', false, ''],
        ['credential_first_used_at', 'timestamp with time zone', false, ''],
        ['previous_renew_streak', 'integer', true, '0'],
        ['revoked_at', 'timestamp with time zone', false, ''],
        ['revoke_reason', 'text', false, ''],
        ['app_version', 'text', false, ''],
        ['created_at', 'timestamp with time zone', true, 'now'],
        ['updated_at', 'timestamp with time zone', true, 'now'],
      ],
      mobile_pipeline_health: [
        ['id', 'uuid', true, 'gen_random_uuid'],
        ['tenant_id', 'uuid', true, ''],
        ['user_id', 'uuid', true, ''],
        ['device_install_id', 'text', true, ''],
        ['pipeline', 'text', true, ''],
        ['heartbeat_at', 'timestamp with time zone', true, 'now'],
        ['last_attempt_at', 'timestamp with time zone', false, ''],
        ['last_success_at', 'timestamp with time zone', false, ''],
        ['status_code', 'text', true, "'healthy'::text"],
        ['backlog_count', 'integer', true, '0'],
        ['oldest_pending_at', 'timestamp with time zone', false, ''],
        ['permission_state', 'text', false, ''],
        ['battery_restricted', 'boolean', true, 'false'],
        ['provider_state', 'text', false, ''],
        ['worker_stop_reason', 'integer', false, ''],
        ['token_expires_at', 'timestamp with time zone', false, ''],
        ['app_version', 'text', false, ''],
        ['api_version', 'text', false, ''],
        ['boot_generation', 'bigint', false, ''],
        ['platform', 'text', true, "'android'::text"],
        ['alert_state', 'text', true, "'healthy'::text"],
        ['degraded_since', 'timestamp with time zone', false, ''],
        ['employee_alerted_at', 'timestamp with time zone', false, ''],
        ['manager_alerted_at', 'timestamp with time zone', false, ''],
        ['nudged_at', 'timestamp with time zone', false, ''],
        ['created_at', 'timestamp with time zone', true, 'now'],
        ['updated_at', 'timestamp with time zone', true, 'now'],
      ],
      call_logs: [
        ['device_call_id_v2', 'text', false, ''],
        ['legacy_device_call_id', 'text', false, ''],
      ],
      movement_sessions: [
        ['collector_state', 'text', false, "'collector_pending'::text"],
        ['collector_started_at', 'timestamp with time zone', false, ''],
        ['collector_last_heartbeat_at', 'timestamp with time zone', false, ''],
        ['collector_failure_code', 'text', false, ''],
        ['collector_device_install_id', 'text', false, ''],
      ],
    };
    for (const [table, contracts] of Object.entries(mobileColumnContracts)) {
      for (const [column, type, notNull, defaultNorm] of contracts) {
        rows.push([
          `column ${table}.${column} exact type/null/default`,
          await columnContractIs({ table, column, type, notNull, defaultNorm }),
        ]);
      }
    }
    for (const fk of [
      {
        table: 'mobile_device_credentials',
        constraint: 'mobile_device_credentials_tenant_id_fkey',
        column: 'tenant_id', referencedTable: 'tenants', referencedColumn: 'id', deleteAction: 'c',
      },
      {
        table: 'mobile_device_credentials',
        constraint: 'mobile_device_credentials_user_id_fkey',
        column: 'user_id', referencedTable: 'users', referencedColumn: 'id', deleteAction: 'c',
      },
      {
        table: 'mobile_pipeline_health',
        constraint: 'mobile_pipeline_health_tenant_id_fkey',
        column: 'tenant_id', referencedTable: 'tenants', referencedColumn: 'id', deleteAction: 'c',
      },
      {
        table: 'mobile_pipeline_health',
        constraint: 'mobile_pipeline_health_user_id_fkey',
        column: 'user_id', referencedTable: 'users', referencedColumn: 'id', deleteAction: 'c',
      },
    ]) {
      rows.push([
        `fk     ${fk.constraint} exact column/target/CASCADE`,
        await foreignKeyContractIs(fk),
      ]);
    }
    for (const [table, constraint] of [
      ['mobile_device_credentials', 'mobile_device_credentials_hash_check'],
      ['mobile_device_credentials', 'mobile_device_credentials_capabilities_check'],
      ['mobile_device_credentials', 'mobile_device_credentials_status_check'],
      ['mobile_device_credentials', 'mobile_device_credentials_user_device_key'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_pipeline_check'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_status_code_check'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_api_version_check'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_boot_generation_check'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_alert_state_check'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_alert_coherence_check'],
      ['mobile_pipeline_health', 'mobile_pipeline_health_user_device_pipeline_key'],
      ['call_logs', 'call_logs_device_call_id_v2_check'],
      ['call_logs', 'call_logs_legacy_device_call_id_check'],
      ['call_logs', 'call_logs_call_timing_range_check'],
      ['call_logs', 'call_logs_timing_source_check'],
      ['movement_sessions', 'movement_sessions_collector_state_check'],
      ['movement_sessions', 'movement_sessions_collector_failure_code_check'],
      ['movement_sessions', 'movement_sessions_collector_device_id_check'],
    ]) {
      const validated = (await c.query(
        `SELECT EXISTS (SELECT 1 FROM pg_constraint
          WHERE conrelid=to_regclass($1) AND conname=$2 AND convalidated) AS x`,
        [`anvatrix.${table}`, constraint]
      )).rows[0].x;
      rows.push([`cons   ${constraint} validated`, validated]);
    }
    for (const index of [
      'ix_mobile_device_credentials_active_expiry',
      'ix_mobile_pipeline_health_tenant_pipeline_seen',
      'ix_mobile_pipeline_health_tenant_user_seen',
      'ix_mobile_pipeline_health_call_alerts',
      'ux_call_logs_device_v2',
      'ix_call_logs_legacy_device_alias',
      'ix_movement_sessions_collector_health',
    ]) {
      rows.push([`index  ${index}`, await indexExists(index)]);
    }
    rows.push(['col    call_logs.device_call_id_v2', await colExists('call_logs', 'device_call_id_v2')]);
    rows.push(['col    call_logs.legacy_device_call_id', await colExists('call_logs', 'legacy_device_call_id')]);
    rows.push(['── Call hangup clock ──', null]);
    for (const col of ['started_at', 'ended_at', 'connected_at']) {
      rows.push([
        `col    call_logs.${col} timestamptz nullable`,
        await columnContractIs({
          table: 'call_logs',
          column: col,
          type: 'timestamp with time zone',
          notNull: false,
        }),
      ]);
    }
    rows.push([
      'col    call_logs.timing_source text nullable',
      await columnContractIs({
        table: 'call_logs',
        column: 'timing_source',
        type: 'text',
        notNull: false,
      }),
    ]);
    rows.push([
      'cons   call_logs_timing_source_check',
      await constraintDefIncludesAll('call_logs', 'call_logs_timing_source_check', [
        'phone_state',
        'call_log_inferred',
      ]),
    ]);
    rows.push([
      'cons   call_logs_call_timing_range_check',
      await constraintExists('call_logs', 'call_logs_call_timing_range_check'),
    ]);
    for (const col of ['collector_state', 'collector_started_at', 'collector_last_heartbeat_at',
      'collector_failure_code', 'collector_device_install_id']) {
      rows.push([`col    movement_sessions.${col}`, await colExists('movement_sessions', col)]);
    }
    const collectorContract = (await c.query(
      `SELECT
         COALESCE((
           SELECT pg_get_expr(d.adbin,d.adrelid) = '''collector_pending''::text'
             FROM pg_attribute a
             JOIN pg_attrdef d ON d.adrelid=a.attrelid AND d.adnum=a.attnum
            WHERE a.attrelid=to_regclass('anvatrix.movement_sessions')
              AND a.attname='collector_state' AND NOT a.attisdropped
         ),FALSE) AS default_ok,
         COALESCE((
           SELECT convalidated
                  AND pg_get_constraintdef(oid) LIKE '%collector_pending%'
                  AND pg_get_constraintdef(oid) LIKE '%running%'
                  AND pg_get_constraintdef(oid) LIKE '%degraded%'
                  AND pg_get_constraintdef(oid) LIKE '%failed%'
                  AND pg_get_constraintdef(oid) LIKE '%stopped%'
                  AND replace(pg_get_constraintdef(oid),'collector_pending','') NOT LIKE '%''pending''%'
             FROM pg_constraint
            WHERE conrelid=to_regclass('anvatrix.movement_sessions')
              AND conname='movement_sessions_collector_state_check'
         ),FALSE) AS states_ok`
    )).rows[0];
    rows.push(['default movement_sessions.collector_state = collector_pending',
      collectorContract.default_ok]);
    rows.push(['cons   movement collector exact lifecycle states', collectorContract.states_ok]);

    rows.push(['── GPStacking Phase 0: Movement tracking ──', null]);
    // ALL SEVEN are tenant-scoped GPS-PII → must have RLS ON (read on req.db; OFF = a silent cross-tenant leak).
    for (const t of ['movement_requests', 'movement_sessions', 'movement_points', 'movement_stops',
      'movement_activity_log', 'movement_access_log', 'movement_settings']) {
      const exists = await tableExists(t);
      if (!exists) { rows.push([`rls    ${t}`, false]); continue; }
      const r = (await c.query(`SELECT relrowsecurity FROM pg_class WHERE oid = 'anvatrix.${t}'::regclass`)).rows[0];
      rows.push([`rls    ${t} row-level-security ON`, !!(r && r.relrowsecurity)]);
    }
    // The load-bearing invariants: one-active-session-per-user + idempotent (partial-apply) point ingest.
    rows.push(['index  ux_movement_sessions_one_active', await indexExists('ux_movement_sessions_one_active')]);
    rows.push(['index  ux_movement_points_device', await indexExists('ux_movement_points_device')]);
    rows.push(['index  ix_movement_points_movement_cursor', await indexExists('ix_movement_points_movement_cursor')]);
    rows.push(['col    movement_sessions.effective_tracking_interval_s',
      await colExists('movement_sessions', 'effective_tracking_interval_s')]);
    rows.push(['col    movement_sessions.effective_batch_max_points',
      await colExists('movement_sessions', 'effective_batch_max_points')]);
    rows.push(['col    movement_sessions.route_segments',
      await colExists('movement_sessions', 'route_segments')]);
    rows.push(['col    movement_sessions.route_source_max_point_id',
      await colExists('movement_sessions', 'route_source_max_point_id')]);
    rows.push(['cons   movement session effective interval is 5..600',
      await constraintExists('movement_sessions', 'movement_sessions_effective_tracking_interval_check')]);
    rows.push(['cons   movement session effective batch cap is 1..100',
      await constraintExists('movement_sessions', 'movement_sessions_effective_batch_max_check')]);
    rows.push(['cons   movement session end is not before start',
      await constraintExists('movement_sessions', 'movement_sessions_end_after_start_check')]);
    {
      const defaults = (await c.query(
        `SELECT table_name, column_name, column_default
           FROM information_schema.columns
          WHERE table_schema='anvatrix'
            AND (table_name, column_name) IN (
              ('movement_settings','tracking_interval_s'),
              ('movement_sessions','effective_tracking_interval_s'),
              ('movement_sessions','effective_batch_max_points')
            )`
      )).rows;
      const defaultOf = (table, column) => defaults.find(
        (x) => x.table_name === table && x.column_name === column
      )?.column_default;
      rows.push(['default movement_settings.tracking_interval_s = 5',
        Number(defaultOf('movement_settings', 'tracking_interval_s')) === 5]);
      rows.push(['default movement_sessions.effective_tracking_interval_s = 5',
        Number(defaultOf('movement_sessions', 'effective_tracking_interval_s')) === 5]);
      rows.push(['default movement_sessions.effective_batch_max_points = 100',
        Number(defaultOf('movement_sessions', 'effective_batch_max_points')) === 100]);
    }

    rows.push(['── Conversion Details of a Won lead (20-Dec-2026) ──', null]);
    {
      const lcExists = await tableExists('lead_conversions');
      rows.push(['table  lead_conversions', lcExists]);
      if (lcExists) {
        rows.push(['cols   lead_conversions (all 18)', await colsExist('lead_conversions', [
          'id', 'tenant_id', 'customer_id', 'branch_id', 'showroom_name', 'conversion_type',
          'store_customer_id', 'customer_mobile', 'kitty_entries', 'kitty_amount',
          'kitty_enrolment_date', 'invoices', 'purchase_amount', 'bill_date', 'bill_url',
          'agent_id', 'recorded_by', 'created_at',
        ])]);
        rows.push(['type   lead_conversions.kitty_entries jsonb', await colTypeIs('lead_conversions', 'kitty_entries', 'jsonb')]);
        rows.push(['type   lead_conversions.invoices jsonb', await colTypeIs('lead_conversions', 'invoices', 'jsonb')]);
        rows.push(['type   lead_conversions.kitty_amount numeric', await colTypeIs('lead_conversions', 'kitty_amount', 'numeric')]);
        rows.push(['type   lead_conversions.purchase_amount numeric', await colTypeIs('lead_conversions', 'purchase_amount', 'numeric')]);
        rows.push(['type   lead_conversions.bill_date date', await colTypeIs('lead_conversions', 'bill_date', 'date')]);
        rows.push(['type   lead_conversions.kitty_enrolment_date date', await colTypeIs('lead_conversions', 'kitty_enrolment_date', 'date')]);
        rows.push(['check  lead_conversions_type_chk (kitty/purchase/both)',
          await constraintDefIncludesAll('lead_conversions', 'lead_conversions_type_chk', ['kitty', 'purchase', 'both'])]);
        rows.push(['check  lead_conversions_mobile_chk', await constraintExists('lead_conversions', 'lead_conversions_mobile_chk')]);
        rows.push(['check  lead_conversions_amounts_chk', await constraintExists('lead_conversions', 'lead_conversions_amounts_chk')]);
        // Deleting a company or a lead removes its conversions; deleting a branch must NOT.
        rows.push(['fk     lead_conversions.tenant_id ON DELETE CASCADE',
          await constraintDeleteActionIs('lead_conversions', 'lead_conversions_tenant_id_fkey', 'c')]);
        rows.push(['fk     lead_conversions.customer_id ON DELETE CASCADE',
          await constraintDeleteActionIs('lead_conversions', 'lead_conversions_customer_id_fkey', 'c')]);
        rows.push(['fk     lead_conversions.branch_id ON DELETE SET NULL',
          await constraintDeleteActionIs('lead_conversions', 'lead_conversions_branch_id_fkey', 'n')]);
        rows.push(['index  ix_lead_conversions_customer', await indexExists('ix_lead_conversions_customer')]);
        rows.push(['index  ix_lead_conversions_tenant_created', await indexExists('ix_lead_conversions_tenant_created')]);
        // Tenant sales data on req.db → RLS must be ON *and* FORCED, with the tenant policy present.
        const lcr = (await c.query(
          `SELECT relrowsecurity, relforcerowsecurity FROM pg_class WHERE oid = 'anvatrix.lead_conversions'::regclass`
        )).rows[0];
        rows.push(['rls    lead_conversions row-level-security ON + FORCED',
          !!(lcr && lcr.relrowsecurity && lcr.relforcerowsecurity)]);
        rows.push(['policy tenant_iso_lead_conversions', (await c.query(
          `SELECT EXISTS (SELECT 1 FROM pg_policies
                           WHERE schemaname = 'anvatrix' AND tablename = 'lead_conversions'
                             AND policyname = 'tenant_iso_lead_conversions') AS x`
        )).rows[0].x]);
      }
    }

    rows.push(['── ERP link + CRM-Lite calling (23-Dec-2026) ──', null]);
    {
      const erpTables = {
        erp_customers: ['tenant_id', 'erp_customer_key', 'branch_code', 'cust_id', 'name', 'mobile10',
          'birthday', 'anniversary', 'first_purchase_date', 'synced_at', 'do_not_contact'],
        erp_bills: ['tenant_id', 'erp_bill_key', 'branch_code', 'invoice_no', 'bill_date',
          'erp_customer_key', 'customer_name', 'mobile10', 'net_amount', 'is_sale', 'is_fully_returned',
          'match_status', 'matched_customer_id', 'matched_agent_id', 'conversion_id', 'decided_at',
          'locked_by', 'lock_reason', 'synced_at'],
        erp_kitty_accounts: ['tenant_id', 'account_key', 'branch_code', 'cust_id', 'customer_name',
          'mobile10', 'scheme_type', 'scheme_account_no', 'installment_amount', 'total_installments',
          'paid_installments', 'pending_installments', 'draw_date', 'last_payment_date',
          'is_actionable', 'synced_at'],
        erp_sync_state: ['tenant_id', 'bills_from', 'bills_synced_at', 'masters_synced_at',
          'tasks_built_for', 'last_error', 'last_error_at', 'counts', 'updated_at'],
        calling_duties: ['tenant_id', 'user_id', 'kind', 'created_at'],
        calling_tasks: ['id', 'tenant_id', 'kind', 'dedupe_key', 'due_date', 'customer_name', 'mobile10',
          'erp_customer_key', 'branch_code', 'detail', 'assigned_to_user_id', 'status', 'outcome',
          'note', 'completed_at', 'completed_by', 'created_at'],
      };
      for (const [table, cols] of Object.entries(erpTables)) {
        const exists = await tableExists(table);
        rows.push([`table  ${table}`, exists]);
        if (!exists) continue;
        rows.push([`cols   ${table} (all ${cols.length})`, await colsExist(table, cols)]);
        const sec = (await c.query(
          `SELECT relrowsecurity, relforcerowsecurity FROM pg_class WHERE oid = ('anvatrix.' || $1)::regclass`,
          [table]
        )).rows[0];
        rows.push([`rls    ${table} ON + FORCED`, !!(sec && sec.relrowsecurity && sec.relforcerowsecurity)]);
        rows.push([`policy tenant_iso_${table}`, (await c.query(
          `SELECT EXISTS (SELECT 1 FROM pg_policies
                           WHERE schemaname = 'anvatrix' AND tablename = $1
                             AND policyname = 'tenant_iso_' || $1) AS x`,
          [table]
        )).rows[0].x]);
      }
      if (await tableExists('erp_bills')) {
        rows.push(['check  erp_bills_status_chk', await constraintDefIncludesAll('erp_bills', 'erp_bills_status_chk',
          ['pending', 'before_start', 'credited', 'no_lead', 'no_call', 'old_customer', 'later_month', 'not_a_sale', 'no_customer', 'removed'])]);
        rows.push(['index  ix_erp_bills_status', await indexExists('ix_erp_bills_status')]);
        rows.push(['index  ix_erp_bills_mobile', await indexExists('ix_erp_bills_mobile')]);
      }
      if (await tableExists('erp_customers')) {
        rows.push(['index  ix_erp_customers_mobile', await indexExists('ix_erp_customers_mobile')]);
        rows.push(['index  ix_erp_customers_birthday', await indexExists('ix_erp_customers_birthday')]);
        rows.push(['index  ix_erp_customers_anniversary', await indexExists('ix_erp_customers_anniversary')]);
      }
      if (await tableExists('calling_tasks')) {
        rows.push(['uniq   calling_tasks_dedupe_uq', await constraintExists('calling_tasks', 'calling_tasks_dedupe_uq')]);
        rows.push(['check  calling_tasks_kind_chk', await constraintDefIncludesAll('calling_tasks', 'calling_tasks_kind_chk',
          ['thank_you', 'birthday', 'anniversary', 'kitty'])]);
        rows.push(['index  ix_calling_tasks_assignee', await indexExists('ix_calling_tasks_assignee')]);
      }
      if (await tableExists('calling_duties')) {
        rows.push(['check  calling_duties_kind_chk', await constraintDefIncludesAll('calling_duties', 'calling_duties_kind_chk',
          ['thank_you', 'celebration', 'kitty'])]);
      }
      if (await tableExists('lead_conversions')) {
        rows.push(['cols   lead_conversions source / erp_bill_key / void (5)', await colsExist('lead_conversions',
          ['source', 'erp_bill_key', 'voided_at', 'voided_by', 'void_reason'])]);
        rows.push(['check  lead_conversions_source_chk', await constraintDefIncludesAll('lead_conversions',
          'lead_conversions_source_chk', ['manual', 'erp'])]);
        rows.push(['index  ux_lead_conversions_erp_bill', await indexExists('ux_lead_conversions_erp_bill')]);
      }
    }

    const { missing, warnings } = summarizeMigrationRows(rows);
    console.log('\n  Anvatrix migration status (Day 33–35)\n  ' + '─'.repeat(58));
    for (const [name, ok, severity = 'required'] of rows) {
      if (ok === null) {
        console.log(`\n  ${name}`);
        continue;
      }
      const good = ok === true;
      const warning = !good && severity === 'warning';
      const mark = good ? 'OK' : warning ? 'WARNING' : ok === false ? 'MISSING' : String(ok);
      console.log(`   [${good ? 'x' : warning ? '!' : ' '}] ${name.padEnd(46)} ${mark}`);
    }
    console.log('\n  ' + '─'.repeat(58));
    console.log(`  ${missing === 0 ? 'All required migrations applied ✔' : missing + ' item(s) still MISSING'}`);
    if (warnings > 0) console.log(`  ${warnings} optional performance observation(s) need attention`);
    console.log('');
    if (missing > 0 && process.argv.includes('--strict')) process.exitCode = 1;
  } finally {
    c.release();
    await pool.end();
  }
}

if (require.main === module) {
  main().catch((error) => {
    console.error(`[check-migrations] failed${error?.code ? ` (${error.code})` : ''}: ${error.message}`);
    process.exitCode = 1;
  });
}

module.exports = { summarizeMigrationRows };
