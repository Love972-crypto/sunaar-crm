'use strict';

// Read-only, strict schema/security gate for the shared Meta integration.
// Unlike the broad historical migration report, this command checks only the
// Meta runtime contract and always exits non-zero when any requirement is absent.

const { makeOwnerPool } = require('../src/db');

const CRUD = Object.freeze(['DELETE', 'INSERT', 'SELECT', 'UPDATE']);
const TENANT_TABLES = Object.freeze([
  'channel_connections',
  'facebook_oauth_sessions',
  'ai_inbound_jobs',
  'social_inbound_events',
  'social_identities',
  'social_threads',
  'social_messages',
  'social_outbound_operations',
]);
const SPOOL_TABLE = 'meta_webhook_spool';
const ALL_TABLES = Object.freeze([...TENANT_TABLES, SPOOL_TABLE]);

// [column name, PostgreSQL udt_name, nullable]
const COLUMN_SPECS = Object.freeze({
  channel_connections: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['platform', 'text', false],
    ['external_account_id', 'text', false], ['page_token_enc', 'text', true],
    ['fb_page_id', 'text', true], ['fb_page_name', 'text', true], ['waba_id', 'text', true],
    ['phone_number_id', 'text', true], ['ig_business_id', 'text', true],
    ['ig_username', 'text', true], ['status', 'text', false], ['scopes', 'jsonb', false],
    ['subscribed_fields', 'jsonb', false], ['capabilities', 'jsonb', false],
    ['last_error', 'text', true], ['last_synced_at', 'timestamptz', true],
    ['connected_by', 'uuid', true], ['created_at', 'timestamptz', false],
    ['updated_at', 'timestamptz', false],
  ],
  facebook_oauth_sessions: [
    ['id', 'text', false], ['tenant_id', 'uuid', false], ['user_id', 'uuid', false],
    ['desired_page_id', 'text', true], ['pages_enc', 'text', true], ['status', 'text', false],
    ['expires_at', 'timestamptz', false], ['created_at', 'timestamptz', false],
    ['updated_at', 'timestamptz', false],
  ],
  ai_inbound_jobs: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['connection_id', 'uuid', true],
    ['platform', 'text', false], ['kind', 'text', false], ['external_id', 'text', false],
    ['page_id', 'text', true], ['form_id', 'text', true], ['ad_id', 'text', true],
    ['status', 'text', false], ['attempts', 'int4', false],
    ['next_attempt_at', 'timestamptz', false], ['last_error', 'text', true],
    ['customer_id', 'uuid', true], ['created_at', 'timestamptz', false],
    ['updated_at', 'timestamptz', false],
  ],
  social_inbound_events: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['connection_id', 'uuid', true],
    ['platform', 'text', false], ['event_kind', 'text', false],
    ['external_event_id', 'text', false], ['account_external_id', 'text', false],
    ['actor_external_id', 'text', true], ['recipient_external_id', 'text', true],
    ['external_thread_key', 'text', false], ['occurred_at', 'timestamptz', false],
    ['payload', 'jsonb', false], ['status', 'text', false], ['attempts', 'int4', false],
    ['available_at', 'timestamptz', false], ['processing_started_at', 'timestamptz', true],
    ['processed_at', 'timestamptz', true], ['last_error', 'text', true],
    ['created_at', 'timestamptz', false], ['updated_at', 'timestamptz', false],
  ],
  social_identities: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['platform', 'text', false],
    ['external_user_id', 'text', false], ['display_name', 'text', true],
    ['username', 'text', true], ['avatar_url', 'text', true], ['customer_id', 'uuid', true],
    ['metadata', 'jsonb', false], ['first_seen_at', 'timestamptz', false],
    ['last_seen_at', 'timestamptz', false], ['created_at', 'timestamptz', false],
    ['updated_at', 'timestamptz', false],
  ],
  social_threads: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['platform', 'text', false],
    ['connection_id', 'uuid', true], ['identity_id', 'uuid', true], ['customer_id', 'uuid', true],
    ['external_thread_key', 'text', false], ['channel_kind', 'text', false],
    ['subject', 'text', true], ['context', 'jsonb', false], ['status', 'text', false],
    ['unread_count', 'int4', false], ['last_message_preview', 'text', true],
    ['last_message_at', 'timestamptz', false], ['created_at', 'timestamptz', false],
    ['updated_at', 'timestamptz', false],
  ],
  social_messages: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['thread_id', 'uuid', false],
    ['platform', 'text', false], ['external_message_id', 'text', false],
    ['direction', 'text', false], ['message_type', 'text', false], ['body', 'text', true],
    ['sender_external_id', 'text', true], ['recipient_external_id', 'text', true],
    ['parent_external_id', 'text', true], ['media', 'jsonb', false],
    ['delivery_status', 'text', false], ['raw_payload', 'jsonb', false],
    ['sent_by_user_id', 'uuid', true], ['occurred_at', 'timestamptz', false],
    ['created_at', 'timestamptz', false], ['updated_at', 'timestamptz', false],
  ],
  social_outbound_operations: [
    ['id', 'uuid', false], ['tenant_id', 'uuid', false], ['thread_id', 'uuid', false],
    ['idempotency_key', 'text', false], ['request_hash', 'text', false],
    ['action_kind', 'text', false], ['status', 'text', false], ['request_payload', 'jsonb', false],
    ['provider_response', 'jsonb', true], ['external_message_id', 'text', true],
    ['response_code', 'int4', true], ['response_body', 'jsonb', true],
    ['sent_by_user_id', 'uuid', true], ['attempts', 'int4', false],
    ['sending_started_at', 'timestamptz', false], ['completed_at', 'timestamptz', true],
    ['materialized_at', 'timestamptz', true], ['materialize_attempts', 'int4', false],
    ['materialize_after', 'timestamptz', false], ['materialize_last_error', 'text', true],
    ['materialize_dead_at', 'timestamptz', true], ['last_error', 'text', true],
    ['created_at', 'timestamptz', false], ['updated_at', 'timestamptz', false],
  ],
  meta_webhook_spool: [
    ['id', 'uuid', false], ['body_sha256', 'text', false], ['payload_enc', 'text', false],
    ['route_refs', '_text', false], ['item_count', 'int4', false], ['cursor', 'int4', false],
    ['status', 'text', false], ['attempts', 'int4', false],
    ['available_at', 'timestamptz', false], ['processing_started_at', 'timestamptz', true],
    ['lease_token', 'uuid', true], ['last_error', 'text', true],
    ['received_at', 'timestamptz', false], ['last_received_at', 'timestamptz', false],
    ['delivery_count', 'int4', false], ['completed_at', 'timestamptz', true],
    ['updated_at', 'timestamptz', false],
  ],
});

function normalizeSql(value) {
  return String(value || '').toLowerCase().replace(/"/g, '').replace(/\s+/g, ' ').trim();
}

function canonicalExpression(value) {
  let result = normalizeSql(value).replace(/\s+/g, '');
  let changed = true;
  while (changed && result.startsWith('(') && result.endsWith(')')) {
    changed = false;
    let depth = 0;
    let enclosesAll = true;
    for (let i = 0; i < result.length; i += 1) {
      if (result[i] === '(') depth += 1;
      if (result[i] === ')') depth -= 1;
      if (depth === 0 && i < result.length - 1) {
        enclosesAll = false;
        break;
      }
    }
    if (enclosesAll) {
      result = result.slice(1, -1);
      changed = true;
    }
  }
  return result;
}

function roleList(value) {
  if (Array.isArray(value)) return value.map(String).sort();
  return String(value || '').replace(/^\{|\}$/g, '').split(',').map((x) => x.trim())
    .filter(Boolean).sort();
}

function exactPolicySet(policies, table) {
  const rows = policies.filter((policy) => policy.tablename === table);
  if (rows.length !== 2) return false;
  const tenant = rows.find((row) => row.policyname === `tenant_iso_${table}`);
  const platform = rows.find((row) => row.policyname === `platform_all_${table}`);
  const tenantExpr = 'tenant_id=anvatrix.current_tenant_id()';
  return Boolean(tenant && platform)
    && String(tenant.permissive).toUpperCase() === 'PERMISSIVE'
    && String(tenant.cmd).toUpperCase() === 'ALL'
    && roleList(tenant.roles).join(',') === 'anvatrix_app'
    && canonicalExpression(tenant.qual) === tenantExpr
    && canonicalExpression(tenant.with_check) === tenantExpr
    && String(platform.permissive).toUpperCase() === 'PERMISSIVE'
    && String(platform.cmd).toUpperCase() === 'ALL'
    && roleList(platform.roles).join(',') === 'anvatrix_platform_app'
    && canonicalExpression(platform.qual) === 'true'
    && canonicalExpression(platform.with_check) === 'true';
}

function exactPrivileges(privileges, table, grantee, expected = CRUD) {
  const rows = privileges.filter((row) => row.table_name === table && row.grantee === grantee);
  if (rows.some((row) => String(row.is_grantable || '').toUpperCase() === 'YES')) return false;
  const actual = [...new Set(rows
    .map((row) => String(row.privilege_type).toUpperCase()))].sort();
  return actual.join(',') === [...expected].sort().join(',');
}

function noUnexpectedPrivileges(privileges, columnPrivileges, table, allowedGrantees) {
  const allowed = new Set(allowedGrantees.filter(Boolean));
  return privileges
    .filter((row) => row.table_name === table)
    .every((row) => allowed.has(row.grantee))
    && !columnPrivileges.some((row) => row.table_name === table);
}

function tableRefMatches(actual, expected) {
  const value = String(actual || '');
  return value === expected || value === expected.replace(/^anvatrix\./, '')
    || value.endsWith(`.${expected.replace(/^anvatrix\./, '')}`);
}

function constraintMatches(rows, table, rule) {
  return rows.some((row) => {
    if (row.table_name !== table || (rule.type && row.contype !== rule.type)) return false;
    if (rule.name && row.conname !== rule.name) return false;
    if (rule.deleteAction && row.confdeltype !== rule.deleteAction) return false;
    if (rule.refTable && !tableRefMatches(row.confrel, rule.refTable)) return false;
    const def = normalizeSql(row.definition);
    return (rule.includes || []).every((fragment) => def.includes(normalizeSql(fragment)));
  });
}

const CONSTRAINT_RULES = Object.freeze([
  ['channel_connections', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['channel_connections', 'tenant foreign key', { type: 'f', refTable: 'anvatrix.tenants', includes: ['foreign key (tenant_id)'] }],
  ['channel_connections', 'platform values', { type: 'c', includes: ['platform', 'whatsapp', 'facebook', 'instagram'] }],
  ['channel_connections', 'status values', { type: 'c', includes: ['status', 'active', 'revoked', 'token_expired', 'error'] }],
  ['facebook_oauth_sessions', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['facebook_oauth_sessions', 'tenant cascade foreign key', { type: 'f', refTable: 'anvatrix.tenants', deleteAction: 'c', includes: ['foreign key (tenant_id)'] }],
  ['facebook_oauth_sessions', 'id length check', { type: 'c', includes: ['length(id)', '16', '128'] }],
  ['facebook_oauth_sessions', 'processing status check', { type: 'c', includes: ['status', 'started', 'ready', 'processing'] }],
  ['ai_inbound_jobs', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['ai_inbound_jobs', 'tenant foreign key', { type: 'f', refTable: 'anvatrix.tenants', includes: ['foreign key (tenant_id)'] }],
  ['ai_inbound_jobs', 'connection cascade foreign key', { type: 'f', refTable: 'anvatrix.channel_connections', deleteAction: 'c', includes: ['foreign key (connection_id)'] }],
  ['ai_inbound_jobs', 'platform values', { type: 'c', includes: ['platform', 'facebook', 'instagram', 'whatsapp'] }],
  ['ai_inbound_jobs', 'kind values', { type: 'c', includes: ['kind', 'leadgen', 'message', 'comment'] }],
  ['ai_inbound_jobs', 'status values', { type: 'c', includes: ['status', 'pending', 'processing', 'done', 'error', 'dead'] }],
  ['social_inbound_events', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['social_inbound_events', 'tenant foreign key', { type: 'f', refTable: 'anvatrix.tenants', includes: ['foreign key (tenant_id)'] }],
  ['social_inbound_events', 'dedupe unique', { type: 'u', includes: ['unique (tenant_id, platform, external_event_id)'] }],
  ['social_inbound_events', 'connection SET NULL', { type: 'f', refTable: 'anvatrix.channel_connections', deleteAction: 'n', includes: ['foreign key (connection_id)'] }],
  ['social_inbound_events', 'event status values', { type: 'c', includes: ['status', 'pending', 'processing', 'processed', 'failed', 'dead'] }],
  ['social_identities', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['social_identities', 'tenant foreign key', { type: 'f', refTable: 'anvatrix.tenants', includes: ['foreign key (tenant_id)'] }],
  ['social_identities', 'identity unique', { type: 'u', includes: ['unique (tenant_id, platform, external_user_id)'] }],
  ['social_threads', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['social_threads', 'tenant foreign key', { type: 'f', refTable: 'anvatrix.tenants', includes: ['foreign key (tenant_id)'] }],
  ['social_threads', 'thread unique', { type: 'u', includes: ['unique (tenant_id, platform, external_thread_key)'] }],
  ['social_threads', 'connection SET NULL', { type: 'f', refTable: 'anvatrix.channel_connections', deleteAction: 'n', includes: ['foreign key (connection_id)'] }],
  ['social_threads', 'channel kinds', { type: 'c', includes: ['channel_kind', 'dm', 'comment', 'mention', 'story_reply'] }],
  ['social_messages', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['social_messages', 'tenant foreign key', { type: 'f', refTable: 'anvatrix.tenants', includes: ['foreign key (tenant_id)'] }],
  ['social_messages', 'message unique', { type: 'u', includes: ['unique (tenant_id, platform, external_message_id)'] }],
  ['social_messages', 'thread cascade foreign key', { type: 'f', refTable: 'anvatrix.social_threads', deleteAction: 'c', includes: ['foreign key (thread_id)'] }],
  ['social_messages', 'message types include story reply', { type: 'c', includes: ['message_type', 'text', 'comment', 'reaction', 'mention', 'story_reply', 'media', 'system'] }],
  ['social_outbound_operations', 'primary key', { type: 'p', includes: ['primary key (id)'] }],
  ['social_outbound_operations', 'tenant cascade foreign key', { type: 'f', refTable: 'anvatrix.tenants', deleteAction: 'c', includes: ['foreign key (tenant_id)'] }],
  ['social_outbound_operations', 'idempotency unique', { type: 'u', includes: ['unique (tenant_id, idempotency_key)'] }],
  ['social_outbound_operations', 'thread cascade foreign key', { type: 'f', refTable: 'anvatrix.social_threads', deleteAction: 'c', includes: ['foreign key (thread_id)'] }],
  ['social_outbound_operations', 'action values', { type: 'c', includes: ['action_kind', 'reply', 'like'] }],
  ['social_outbound_operations', 'terminal status values', { type: 'c', includes: ['status', 'sending', 'sent', 'rejected', 'uncertain'] }],
  ['meta_webhook_spool', 'primary key', { type: 'p', name: 'meta_webhook_spool_pkey', includes: ['primary key (id)'] }],
  ['meta_webhook_spool', 'content digest unique', { type: 'u', name: 'ux_meta_webhook_spool_content', includes: ['unique (body_sha256)'] }],
  ['meta_webhook_spool', 'digest format', { type: 'c', name: 'meta_webhook_spool_body_sha256_check', includes: ['body_sha256', '64'] }],
  ['meta_webhook_spool', 'positive item count', { type: 'c', name: 'meta_webhook_spool_item_count_check', includes: ['item_count > 0'] }],
  ['meta_webhook_spool', 'nonnegative cursor', { type: 'c', name: 'meta_webhook_spool_cursor_nonnegative_check', includes: ['cursor >= 0'] }],
  ['meta_webhook_spool', 'bounded cursor', { type: 'c', name: 'meta_webhook_spool_cursor_item_count_check', includes: ['cursor <= item_count'] }],
  ['meta_webhook_spool', 'status values', { type: 'c', name: 'meta_webhook_spool_status_check', includes: ['pending', 'processing', 'error', 'done', 'dead'] }],
  ['meta_webhook_spool', 'nonnegative attempts', { type: 'c', name: 'meta_webhook_spool_attempts_check', includes: ['attempts >= 0'] }],
  ['meta_webhook_spool', 'positive delivery count', { type: 'c', name: 'meta_webhook_spool_delivery_count_check', includes: ['delivery_count >= 1'] }],
]);

const INDEX_RULES = Object.freeze([
  ['channel_connections', 'ux_channel_conn_platform_account', ['unique index', '(platform, external_account_id)']],
  ['channel_connections', 'ix_channel_conn_tenant_platform', ['(tenant_id, platform)']],
  ['channel_connections', 'ux_channel_conn_one_active_per_tenant_platform', ['unique index', '(tenant_id, platform)', 'where', 'status', 'active']],
  ['facebook_oauth_sessions', 'ix_fb_oauth_sessions_expiry', ['(expires_at)']],
  ['facebook_oauth_sessions', 'ix_fb_oauth_sessions_tenant_user', ['(tenant_id, user_id, status)']],
  ['ai_inbound_jobs', 'ux_ai_jobs_platform_external', ['unique index', '(platform, external_id)']],
  ['ai_inbound_jobs', 'ix_ai_jobs_claim', ['(status, next_attempt_at)']],
  ['ai_inbound_jobs', 'ix_ai_jobs_connection', ['(connection_id)', 'where', 'connection_id is not null']],
  ['social_inbound_events', 'ix_social_inbound_pending', ['(status, available_at, created_at)', 'where', 'pending', 'processing']],
  ['social_inbound_events', 'ix_social_inbound_tenant_time', ['(tenant_id, created_at desc)']],
  ['social_identities', 'ix_social_identities_customer', ['(tenant_id, customer_id)', 'where', 'customer_id is not null']],
  ['social_threads', 'ix_social_threads_inbox', ['(tenant_id, status, last_message_at desc, id desc)']],
  ['social_threads', 'ix_social_threads_unread', ['(tenant_id, unread_count, last_message_at desc)', 'where', 'unread_count > 0']],
  ['social_messages', 'ix_social_messages_thread_time', ['(tenant_id, thread_id, occurred_at desc, id desc)']],
  ['social_outbound_operations', 'ix_social_outbound_reconcile', ['(materialize_after, completed_at, id)', 'status', 'sent', 'action_kind', 'reply', 'materialized_at is null', 'materialize_dead_at is null']],
  ['meta_webhook_spool', 'ix_meta_webhook_spool_claim', ['(status, available_at, processing_started_at, received_at)', 'where', 'pending', 'processing', 'error']],
  ['meta_webhook_spool', 'ix_meta_webhook_spool_terminal_cleanup', ['(status, completed_at, updated_at, id)', 'where', 'done']],
  ['meta_webhook_spool', 'ix_meta_webhook_spool_route_refs', ['using gin (route_refs)']],
]);

async function loadSnapshot(client) {
  // A checked-out pg Client accepts one active query at a time. Keep these
  // metadata reads sequential so the checker remains compatible with pg 9.
  const tables = await client.query(
    `SELECT wanted.table_name, COALESCE(cls.relrowsecurity, false) AS rls_enabled,
            COALESCE(cls.relforcerowsecurity, false) AS rls_forced,
            cls.oid IS NOT NULL AS exists, owner_role.rolname AS table_owner
       FROM unnest($1::text[]) AS wanted(table_name)
       LEFT JOIN pg_class cls ON cls.relname=wanted.table_name
         AND cls.relnamespace=to_regnamespace('anvatrix')
       LEFT JOIN pg_roles owner_role ON owner_role.oid=cls.relowner`, [ALL_TABLES],
  );
  const columns = await client.query(
    `SELECT table_name, column_name, udt_name, is_nullable, column_default
       FROM information_schema.columns
      WHERE table_schema='anvatrix' AND table_name=ANY($1::text[])`, [ALL_TABLES],
  );
  const policies = await client.query(
    `SELECT tablename, policyname, permissive, roles, cmd, qual, with_check
       FROM pg_policies
      WHERE schemaname='anvatrix' AND tablename=ANY($1::text[])`, [ALL_TABLES],
  );
  const privileges = await client.query(
    `SELECT table_name, grantee, privilege_type, is_grantable
       FROM information_schema.table_privileges
      WHERE table_schema='anvatrix' AND table_name=ANY($1::text[])`, [ALL_TABLES],
  );
  const columnPrivileges = await client.query(
    `SELECT cls.relname AS table_name, att.attname AS column_name, att.attacl::text AS acl
       FROM pg_attribute att
       JOIN pg_class cls ON cls.oid=att.attrelid
      WHERE cls.relnamespace=to_regnamespace('anvatrix')
        AND cls.relname=ANY($1::text[])
        AND att.attnum > 0 AND NOT att.attisdropped AND att.attacl IS NOT NULL`, [ALL_TABLES],
  );
  const indexes = await client.query(
    `SELECT tablename AS table_name, indexname, indexdef
       FROM pg_indexes
      WHERE schemaname='anvatrix' AND tablename=ANY($1::text[])`, [ALL_TABLES],
  );
  const constraints = await client.query(
    `SELECT cls.relname AS table_name, con.conname, con.contype,
            pg_get_constraintdef(con.oid) AS definition, con.confdeltype,
            CASE WHEN con.confrelid=0 THEN NULL ELSE con.confrelid::regclass::text END AS confrel
       FROM pg_constraint con
       JOIN pg_class cls ON cls.oid=con.conrelid
      WHERE cls.relnamespace=to_regnamespace('anvatrix')
        AND cls.relname=ANY($1::text[])`, [ALL_TABLES],
  );
  const roles = await client.query(
    `SELECT rolname, rolsuper, rolbypassrls, rolinherit FROM pg_roles
      WHERE rolname IN ('anvatrix_app','anvatrix_platform_app')`,
  );
  const roleMemberships = await client.query(
    `SELECT member_role.rolname AS member_role, granted_role.rolname AS granted_role
       FROM pg_auth_members membership
       JOIN pg_roles member_role ON member_role.oid=membership.member
       JOIN pg_roles granted_role ON granted_role.oid=membership.roleid
      WHERE member_role.rolname=ANY($1::text[]) OR granted_role.rolname=ANY($1::text[])`,
    [['anvatrix_app', 'anvatrix_platform_app']],
  );
  return {
    tables: tables.rows,
    columns: columns.rows,
    policies: policies.rows,
    privileges: privileges.rows,
    columnPrivileges: columnPrivileges.rows,
    indexes: indexes.rows,
    constraints: constraints.rows,
    roles: roles.rows,
    roleMemberships: roleMemberships.rows,
  };
}

function evaluateSnapshot(snapshot) {
  const checks = [];
  const add = (name, ok, failure) => checks.push({ name, ok: Boolean(ok), failure });
  const tableByName = new Map(snapshot.tables.map((row) => [row.table_name, row]));
  const roles = new Set(snapshot.roles.map((row) => row.rolname));

  add('database role anvatrix_app exists', roles.has('anvatrix_app'),
    'Create the tenant runtime role before applying RLS.');
  add('database role anvatrix_platform_app exists', roles.has('anvatrix_platform_app'),
    'Create the platform worker role before applying RLS.');
  for (const roleName of ['anvatrix_app', 'anvatrix_platform_app']) {
    const role = snapshot.roles.find((row) => row.rolname === roleName);
    add(`database role ${roleName} is NOSUPERUSER + NOBYPASSRLS + NOINHERIT`,
      role && role.rolsuper === false && role.rolbypassrls === false && role.rolinherit === false,
      `${roleName} must not bypass RLS, inherit another role, or be superuser.`);
  }
  add('database runtime roles have no membership edges',
    (snapshot.roleMemberships || []).length === 0,
    'Remove every role grant to or from anvatrix_app/anvatrix_platform_app; runtime role switching defeats the isolation contract.');

  for (const table of ALL_TABLES) {
    const metadata = tableByName.get(table);
    add(`table anvatrix.${table}`, metadata?.exists,
      `Apply the owner-run migration that creates anvatrix.${table}.`);
    const actualColumns = new Map(snapshot.columns
      .filter((row) => row.table_name === table).map((row) => [row.column_name, row]));
    const mismatches = (COLUMN_SPECS[table] || []).filter(([name, udt, nullable]) => {
      const actual = actualColumns.get(name);
      return !actual || actual.udt_name !== udt
        || (actual.is_nullable === 'YES') !== nullable;
    }).map(([name]) => name);
    add(`columns anvatrix.${table} match runtime contract`, metadata?.exists && mismatches.length === 0,
      mismatches.length ? `Missing or incompatible columns: ${mismatches.join(', ')}.`
        : 'The table is missing.');
  }

  for (const [table, label, rule] of CONSTRAINT_RULES) {
    add(`constraint ${table}: ${label}`, constraintMatches(snapshot.constraints, table, rule),
      `Rerun the owner migration for ${table}; its ${label} invariant is absent or incompatible.`);
  }

  for (const [table, indexName, fragments] of INDEX_RULES) {
    const index = snapshot.indexes.find((row) => row.table_name === table
      && row.indexname === indexName);
    const definition = normalizeSql(index?.indexdef);
    add(`index ${indexName}`, Boolean(index)
      && fragments.every((fragment) => definition.includes(normalizeSql(fragment))),
    `Index ${indexName} is missing or has an incompatible definition.`);
  }

  for (const table of TENANT_TABLES) {
    const metadata = tableByName.get(table);
    add(`security ${table}: ENABLE + FORCE RLS`, metadata?.rls_enabled && metadata?.rls_forced,
      `Run npm run migrate:rls; ${table} must have both ENABLE and FORCE ROW LEVEL SECURITY.`);
    add(`security ${table}: exact two-policy set`, exactPolicySet(snapshot.policies, table),
      `Expected only tenant_iso_${table} and platform_all_${table} with the canonical role predicates.`);
    add(`grant ${table}: anvatrix_app exact CRUD`,
      exactPrivileges(snapshot.privileges, table, 'anvatrix_app'),
      'The tenant role must have exactly SELECT, INSERT, UPDATE, and DELETE.');
    add(`grant ${table}: anvatrix_platform_app exact CRUD`,
      exactPrivileges(snapshot.privileges, table, 'anvatrix_platform_app'),
      'The platform role must have exactly SELECT, INSERT, UPDATE, and DELETE.');
    add(`grant ${table}: PUBLIC denied`, exactPrivileges(snapshot.privileges, table, 'PUBLIC', []),
      'PUBLIC must not have table privileges.');
    add(`grant ${table}: no unexpected or column-level grants`, noUnexpectedPrivileges(
      snapshot.privileges,
      snapshot.columnPrivileges || [],
      table,
      ['anvatrix_app', 'anvatrix_platform_app', metadata?.table_owner],
    ), 'Only the table owner and two runtime roles may have table privileges; column ACLs are forbidden.');
  }

  const spool = tableByName.get(SPOOL_TABLE);
  add('security meta_webhook_spool: RLS disabled',
    spool?.exists && !spool.rls_enabled && !spool.rls_forced,
    'The encrypted mixed-tenant spool is platform-global and must not use tenant RLS.');
  add('security meta_webhook_spool: no policies',
    snapshot.policies.every((row) => row.tablename !== SPOOL_TABLE),
    'The platform-only spool must not retain tenant or other RLS policies.');
  add('grant meta_webhook_spool: anvatrix_platform_app exact CRUD',
    exactPrivileges(snapshot.privileges, SPOOL_TABLE, 'anvatrix_platform_app'),
    'The platform role must have exactly SELECT, INSERT, UPDATE, and DELETE on the spool.');
  add('grant meta_webhook_spool: anvatrix_app denied',
    exactPrivileges(snapshot.privileges, SPOOL_TABLE, 'anvatrix_app', []),
    'The tenant runtime role must have no spool privileges.');
  add('grant meta_webhook_spool: PUBLIC denied',
    exactPrivileges(snapshot.privileges, SPOOL_TABLE, 'PUBLIC', []),
    'PUBLIC must have no spool privileges.');
  add('grant meta_webhook_spool: platform-only, no column ACLs', noUnexpectedPrivileges(
    snapshot.privileges,
    snapshot.columnPrivileges || [],
    SPOOL_TABLE,
    ['anvatrix_platform_app', spool?.table_owner],
  ), 'Only the table owner and platform role may access the spool; column ACLs are forbidden.');

  return { ok: checks.every((check) => check.ok), checks };
}

function formatReport(result) {
  const lines = ['Meta migration + database-security check'];
  for (const check of result.checks) {
    lines.push(`  ${check.ok ? '[PASS]' : '[FAIL]'} ${check.name}`);
    if (!check.ok) lines.push(`         ${check.failure}`);
  }
  lines.push(`${result.ok ? 'PASS' : 'FAIL'}: ${result.checks.filter((x) => x.ok).length}/${result.checks.length} checks passed.`);
  return lines.join('\n');
}

async function runMetaMigrationCheck({ pool = makeOwnerPool() } = {}) {
  const client = await pool.connect();
  try {
    return evaluateSnapshot(await loadSnapshot(client));
  } finally {
    client.release();
    await pool.end();
  }
}

async function main() {
  const unknown = process.argv.slice(2).filter((arg) => arg !== '--strict');
  if (unknown.length) throw new Error(`unknown argument: ${unknown[0]}`);
  const result = await runMetaMigrationCheck();
  console.log(`\n${formatReport(result)}\n`);
  if (!result.ok) process.exitCode = 1;
}

if (require.main === module) {
  main().catch((error) => {
    console.error(`Meta migration check could not complete${error?.code ? ` (${error.code})` : ''}.`);
    process.exitCode = 1;
  });
}

module.exports = {
  ALL_TABLES,
  COLUMN_SPECS,
  CRUD,
  TENANT_TABLES,
  canonicalExpression,
  evaluateSnapshot,
  exactPolicySet,
  exactPrivileges,
  noUnexpectedPrivileges,
  formatReport,
  loadSnapshot,
  runMetaMigrationCheck,
};
