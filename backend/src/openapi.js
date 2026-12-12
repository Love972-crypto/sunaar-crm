// ============================================================================
// Anvatrix AI CRM — OpenAPI 3.1 spec, generated from Zod  (apptask Day 10 · T4)
// ============================================================================
// buildOpenApiDocument() returns the full OpenAPI 3.1 document for the Sprint-2
// CRM resource API (/v1/customers + /v1/tasks). It's produced with
// @asteasolutions/zod-to-openapi so the request bodies stay in lock-step with the
// Zod validators the routes actually enforce.
//
// HOW TO REGENERATE THE STATIC ARTIFACT:
//   npm run openapi      → writes docs/openapi.json
//
// DRIFT NOTE (logged in decisions/sprint-2-notes.md): the request schemas below
// MIRROR the inline validators in routes/customers.js + routes/tasks.js rather than
// importing them, so the routes stay untouched (zero risk to live endpoints). The
// trade-off is manual sync — a Sprint-3 cleanup can extract shared schemas into
// src/schemas/ and import them in BOTH places to kill the duplication.

const { z } = require('zod');
const {
  OpenAPIRegistry,
  OpenApiGeneratorV31,
  extendZodWithOpenApi,
} = require('@asteasolutions/zod-to-openapi');

extendZodWithOpenApi(z);

// Mirrors of the route-level enums (§6.1 / §6.2 / §7.5).
const LIFECYCLE = ['lead', 'opportunity', 'customer', 'won', 'lost'];
const TEMPERATURE = ['cold', 'warm', 'hot'];
const TASK_TYPES = ['call', 'meeting', 'whatsapp', 'email', 'sms', 'site_visit', 'demo', 'other'];
const TASK_STATUS = ['pending', 'in_progress', 'completed', 'cancelled'];
const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

function buildOpenApiDocument() {
  const registry = new OpenAPIRegistry();

  registry.registerComponent('securitySchemes', 'bearerAuth', {
    type: 'http',
    scheme: 'bearer',
    bearerFormat: 'JWT',
    description: 'Tenant access token from POST /auth/login (15-minute TTL).',
  });

  // ── shared/response schemas ────────────────────────────────────────────────
  const ErrorResponse = registry.register(
    'Error',
    z
      .object({
        error: z.string().openapi({ example: 'not_found' }),
        details: z.any().optional(),
      })
      .openapi('Error')
  );

  // Loose representation of a customer row (RETURNING * from the DB). Documents the
  // fields the UI relies on; the row carries more audit/consent columns besides.
  const Customer = registry.register(
    'Customer',
    z
      .object({
        id: z.string().uuid(),
        tenant_id: z.string().uuid(),
        name: z.string(),
        phone_e164: z.string().nullable().optional(),
        email: z.string().nullable().optional(),
        lifecycle_stage: z.enum(LIFECYCLE),
        temperature: z.enum(TEMPERATURE).nullable().optional(),
        assigned_agent_id: z.string().uuid().nullable().optional(),
        branch_id: z.string().uuid().nullable().optional(),
        pipeline_id: z.string().uuid().nullable().optional(),
        stage_id: z.string().uuid().nullable().optional(),
        stage_entered_at: z.string().datetime().nullable().optional(),
        city: z.string().nullable().optional(),
        tags: z.array(z.string()).optional(),
        score_current: z.number().int().optional(),
        won_at: z.string().datetime().nullable().optional(),
        lost_at: z.string().datetime().nullable().optional(),
        next_follow_up_at: z.string().datetime().nullable().optional(),
        created_at: z.string().datetime(),
        updated_at: z.string().datetime(),
        deleted_at: z.string().datetime().nullable().optional(),
      })
      .openapi('Customer')
  );

  const Task = registry.register(
    'Task',
    z
      .object({
        id: z.string().uuid(),
        tenant_id: z.string().uuid(),
        customer_id: z.string().uuid().nullable().optional(),
        customer_name: z.string().nullable().optional(),
        assigned_to_user_id: z.string().uuid().nullable().optional(),
        title: z.string(),
        type: z.enum(TASK_TYPES).nullable().optional(),
        status: z.enum(TASK_STATUS),
        description: z.string().nullable().optional(),
        due_at: z.string().datetime().nullable().optional(),
        completed_at: z.string().datetime().nullable().optional(),
        created_by: z.string().uuid().nullable().optional(),
        created_at: z.string().datetime(),
      })
      .openapi('Task')
  );

  const StageTransition = registry.register(
    'StageTransition',
    z
      .object({
        id: z.union([z.string(), z.number()]),
        tenant_id: z.string().uuid(),
        customer_id: z.string().uuid(),
        from_stage_id: z.string().uuid().nullable(),
        to_stage_id: z.string().uuid().nullable(),
        duration_ms: z.number().nullable(),
        changed_by: z.string().uuid().nullable(),
        reason: z.string().nullable(),
        changed_at: z.string().datetime(),
      })
      .openapi('StageTransition')
  );

  // ── request schemas (mirror routes/customers.js + routes/tasks.js) ───────────
  const Source = z.object({
    source: z.string().min(1).max(60).default('manual'),
    source_subtype: z.string().max(60).optional(),
    campaign_id: z.string().max(120).optional(),
    utm_source: z.string().max(120).optional(),
    utm_medium: z.string().max(120).optional(),
    utm_campaign: z.string().max(120).optional(),
    referrer_url: z.string().max(2048).optional(),
    captured_at: z.coerce.date().optional(),
    metadata: z.record(z.any()).optional(),
  });

  const CustomerCreate = registry.register(
    'CustomerCreate',
    z
      .object({
        name: z.string().trim().min(1).max(200).openapi({ example: 'Asha Sharma' }),
        first_name: z.string().max(120).optional(),
        last_name: z.string().max(120).optional(),
        phone: z.string().max(40).optional().openapi({ example: '9811122233' }),
        email: z.string().max(320).optional(),
        assigned_agent_id: z.string().uuid().optional(),
        branch_id: z.string().uuid().optional(),
        lifecycle_stage: z.enum(LIFECYCLE).default('lead'),
        temperature: z.enum(TEMPERATURE).optional(),
        pipeline_id: z.string().uuid().optional(),
        stage_id: z.string().uuid().optional(),
        tags: z.array(z.string().min(1)).max(50).optional(),
        notes: z.string().max(5000).optional(),
        city: z.string().max(120).optional().openapi({ example: 'Delhi' }),
        state: z.string().max(120).optional(),
        pincode: z.string().max(20).optional(),
        country: z.string().max(80).optional(),
        language_pref: z.string().max(10).optional(),
        gender: z.string().max(20).optional(),
        dob: z.string().regex(ISO_DATE).optional(),
        doa: z.string().regex(ISO_DATE).optional(),
        next_follow_up_at: z.coerce.date().optional(),
        custom_fields: z.record(z.any()).optional(),
        consent_whatsapp_promo: z.boolean().optional(),
        consent_sms_promo: z.boolean().optional(),
        consent_email_promo: z.boolean().optional(),
        consent_call: z.boolean().optional(),
        do_not_contact: z.boolean().optional(),
        consent_source: z.string().max(120).optional(),
        source: Source.optional(),
      })
      .openapi('CustomerCreate')
  );

  const CustomerPatch = registry.register(
    'CustomerPatch',
    z
      .object({
        name: z.string().trim().min(1).max(200),
        first_name: z.string().max(120).nullable(),
        last_name: z.string().max(120).nullable(),
        phone: z.string().max(40).nullable(),
        email: z.string().max(320).nullable(),
        assigned_agent_id: z.string().uuid().nullable(),
        branch_id: z.string().uuid().nullable(),
        lifecycle_stage: z.enum(LIFECYCLE),
        temperature: z.enum(TEMPERATURE).nullable(),
        pipeline_id: z.string().uuid().nullable(),
        stage_id: z.string().uuid().nullable(),
        tags: z.array(z.string().min(1)).max(50),
        notes: z.string().max(5000).nullable(),
        city: z.string().max(120).nullable(),
        state: z.string().max(120).nullable(),
        pincode: z.string().max(20).nullable(),
        country: z.string().max(80).nullable(),
        language_pref: z.string().max(10).nullable(),
        gender: z.string().max(20).nullable(),
        next_follow_up_at: z.coerce.date().nullable(),
        score_current: z.number().int(),
        deal_value: z.number().nonnegative().nullable(),
        custom_fields: z.record(z.any()),
        consent_whatsapp_promo: z.boolean(),
        consent_sms_promo: z.boolean(),
        consent_email_promo: z.boolean(),
        consent_call: z.boolean(),
        do_not_contact: z.boolean(),
      })
      .partial()
      .openapi('CustomerPatch')
  );

  const StageMove = registry.register(
    'StageMove',
    z
      .object({
        to_stage_id: z.string().uuid(),
        reason: z.string().max(500).optional().openapi({ example: 'Qualified on the call' }),
        lifecycle_stage: z.enum(LIFECYCLE).optional(),
      })
      .openapi('StageMove')
  );

  const TaskCreate = registry.register(
    'TaskCreate',
    z
      .object({
        title: z.string().trim().min(1).max(200).openapi({ example: 'Follow up call' }),
        type: z.enum(TASK_TYPES).optional(),
        description: z.string().max(5000).optional(),
        due_at: z.coerce.date().optional(),
        assigned_to_user_id: z.string().uuid().optional(),
        status: z.enum(TASK_STATUS).optional(),
      })
      .openapi('TaskCreate')
  );

  const TaskPatch = registry.register(
    'TaskPatch',
    z
      .object({
        title: z.string().trim().min(1).max(200),
        type: z.enum(TASK_TYPES).nullable(),
        description: z.string().max(5000).nullable(),
        due_at: z.coerce.date().nullable(),
        status: z.enum(TASK_STATUS),
        assigned_to_user_id: z.string().uuid().nullable(),
      })
      .partial()
      .openapi('TaskPatch')
  );

  // ── reusable parameter + response pieces ─────────────────────────────────────
  // zod-to-openapi wants request headers as a ZodObject (each key → a header param),
  // not a raw OpenAPI parameter map.
  const idemHeaders = z.object({
    'Idempotency-Key': z
      .string()
      .min(8)
      .max(255)
      .optional()
      .openapi({ description: 'Optional. A retry with the same key replays the cached response (§7.12.1).' }),
  });
  const json = (schema) => ({ content: { 'application/json': { schema } } });
  const errResp = (description) => ({ description, ...json(ErrorResponse) });

  // ── /v1/customers ────────────────────────────────────────────────────────────
  registry.registerPath({
    method: 'post',
    path: '/v1/customers',
    tags: ['Customers'],
    summary: 'Create a customer/lead (idempotent, dedup-aware)',
    description:
      'Normalizes phone/email, runs dedup (§7.3). A hard/strong match re-engages the existing record (200, `deduped:true`); otherwise inserts a new lead (201).',
    request: {
      headers: idemHeaders,
      body: { content: { 'application/json': { schema: CustomerCreate } } },
    },
    responses: {
      201: { description: 'Created', ...json(z.object({ customer: Customer, deduped: z.boolean() })) },
      200: { description: 'Deduped / re-engaged existing record', ...json(z.object({ customer: Customer, deduped: z.boolean() })) },
      400: errResp('invalid_body / invalid_phone / invalid_email'),
      401: errResp('missing_token / invalid_token'),
      422: errResp('idempotency_key_reused_with_different_body'),
    },
  });

  registry.registerPath({
    method: 'get',
    path: '/v1/customers',
    tags: ['Customers'],
    summary: 'List customers (filtered, paginated, RBAC-scoped)',
    request: {
      query: z.object({
        stage: z.enum(LIFECYCLE).optional(),
        assigned_to: z.string().optional().openapi({ description: "a user UUID or the literal 'me'" }),
        search: z.string().min(1).max(120).optional(),
        page: z.coerce.number().int().min(1).default(1),
        limit: z.coerce.number().int().min(1).max(100).default(25),
      }),
    },
    responses: {
      200: {
        description: 'A page of customers',
        ...json(
          z.object({
            data: z.array(Customer),
            page: z.number().int(),
            limit: z.number().int(),
            total: z.number().int(),
          })
        ),
      },
      400: errResp('invalid_query / invalid_assigned_to'),
      401: errResp('unauthenticated'),
    },
  });

  registry.registerPath({
    method: 'get',
    path: '/v1/customers/{id}',
    tags: ['Customers'],
    summary: '360° customer profile (customer + sources + stage history + tasks)',
    request: { params: z.object({ id: z.string().uuid() }) },
    responses: {
      200: {
        description: 'Full profile',
        ...json(
          z.object({
            customer: Customer,
            sources: z.array(z.record(z.any())),
            stage_transitions: z.array(StageTransition),
            tasks: z.array(Task),
            recent_communications: z.array(z.record(z.any())),
          })
        ),
      },
      404: errResp('not_found (absent, soft-deleted, or out of RBAC scope)'),
    },
  });

  registry.registerPath({
    method: 'patch',
    path: '/v1/customers/{id}',
    tags: ['Customers'],
    summary: 'Partial update (whitelisted columns)',
    request: {
      params: z.object({ id: z.string().uuid() }),
      body: { content: { 'application/json': { schema: CustomerPatch } } },
    },
    responses: {
      200: { description: 'Updated', ...json(z.object({ customer: Customer })) },
      400: errResp('invalid_body / empty_patch / invalid_phone / invalid_email'),
      404: errResp('not_found'),
      409: errResp('duplicate (phone already exists for this tenant)'),
    },
  });

  registry.registerPath({
    method: 'delete',
    path: '/v1/customers/{id}',
    tags: ['Customers'],
    summary: 'Soft delete (deleted_at = now())',
    request: { params: z.object({ id: z.string().uuid() }) },
    responses: {
      200: { description: 'Soft-deleted', ...json(z.object({ ok: z.boolean(), id: z.string().uuid() })) },
      404: errResp('not_found'),
    },
  });

  // ── /v1/customers/{id}/stage ───────────────────────────────────────────────--
  registry.registerPath({
    method: 'post',
    path: '/v1/customers/{id}/stage',
    tags: ['Customers'],
    summary: 'Atomic pipeline-stage move (writes history + updates customer)',
    description:
      'Appends an immutable customer_stage_transitions row (from→to, dwell, who, why) and updates the customer in one transaction. A won/lost target stage also flips lifecycle_stage + stamps won_at/lost_at.',
    request: {
      params: z.object({ id: z.string().uuid() }),
      headers: idemHeaders,
      body: { content: { 'application/json': { schema: StageMove } } },
    },
    responses: {
      200: {
        description: 'Moved (changed:true) or already-in-stage no-op (changed:false)',
        ...json(z.object({ customer: Customer, changed: z.boolean() })),
      },
      400: errResp('invalid_body / invalid_stage'),
      404: errResp('not_found'),
    },
  });

  // ── /v1/customers/{id}/tasks ───────────────────────────────────────────────--
  registry.registerPath({
    method: 'post',
    path: '/v1/customers/{id}/tasks',
    tags: ['Tasks'],
    summary: 'Create a follow-up task on a customer',
    description:
      "Assignee defaults to explicit > customer's owner > the creator — never NULL, so the task always lands in someone's list.",
    request: {
      params: z.object({ id: z.string().uuid() }),
      headers: idemHeaders,
      body: { content: { 'application/json': { schema: TaskCreate } } },
    },
    responses: {
      201: { description: 'Task created', ...json(z.object({ task: Task })) },
      400: errResp('invalid_body'),
      404: errResp('not_found (customer absent / out of scope)'),
    },
  });

  // ── /v1/tasks ────────────────────────────────────────────────────────────────
  registry.registerPath({
    method: 'get',
    path: '/v1/tasks',
    tags: ['Tasks'],
    summary: 'List tasks (RBAC-scoped; due windows computed in IST)',
    request: {
      query: z.object({
        assigned_to: z.string().optional().openapi({ description: "a user UUID or 'me'" }),
        status: z.enum(TASK_STATUS).optional(),
        due: z.enum(['today', 'overdue', 'upcoming', 'week']).optional(),
        q: z.string().trim().max(120).optional(),
        type: z.enum(TASK_TYPES).optional(),
        due_from: z.string().regex(ISO_DATE).optional(),
        due_to: z.string().regex(ISO_DATE).optional(),
        customer_id: z.string().uuid().optional(),
        page: z.coerce.number().int().min(1).default(1),
        limit: z.coerce.number().int().min(1).max(100).default(25),
      }),
    },
    responses: {
      200: {
        description: 'A page of tasks',
        ...json(
          z.object({
            data: z.array(Task),
            page: z.number().int(),
            limit: z.number().int(),
            total: z.number().int(),
            filter_options: z.object({
              leads: z.array(
                z.object({ id: z.string().uuid(), name: z.string() })
              ),
            }),
          })
        ),
      },
      400: errResp('invalid_query / invalid_assigned_to'),
    },
  });

  registry.registerPath({
    method: 'patch',
    path: '/v1/tasks/{id}',
    tags: ['Tasks'],
    summary: 'Update / complete a task',
    description:
      "Setting status='completed' stamps completed_at; moving to any other status clears it.",
    request: {
      params: z.object({ id: z.string().uuid() }),
      body: { content: { 'application/json': { schema: TaskPatch } } },
    },
    responses: {
      200: { description: 'Updated', ...json(z.object({ task: Task })) },
      400: errResp('invalid_body / empty_patch'),
      404: errResp('not_found'),
    },
  });

  // ── Auth (token acquisition — every /v1 call needs the access token) ──────────
  const LoginBody = registry.register('LoginBody', z.object({
    email: z.string().email(),
    password: z.string().min(1),
    tenant: z.string().min(1).openapi({ description: 'tenant slug' }),
  }).openapi('LoginBody'));
  const TokenPair = registry.register('TokenPair', z.object({
    access_token: z.string().openapi({ description: 'Bearer token, ~15-minute TTL' }),
    refresh_token: z.string().openapi({ description: 'rotates on each refresh (§7.12.1)' }),
  }).openapi('TokenPair'));
  registry.registerPath({
    method: 'post', path: '/auth/login', tags: ['Auth'],
    summary: 'Exchange credentials for an access + refresh token',
    request: { body: { content: { 'application/json': { schema: LoginBody } } } },
    responses: {
      200: { description: 'Authenticated', ...json(TokenPair) },
      400: errResp('invalid_body'),
      401: errResp('invalid_credentials'),
    },
    security: [],
  });
  registry.registerPath({
    method: 'post', path: '/auth/refresh', tags: ['Auth'],
    summary: 'Rotate the refresh token for a fresh access token',
    description: 'Sliding-expiry session (D184). Reusing a rotated refresh token revokes the chain.',
    request: { body: { content: { 'application/json': { schema: z.object({ refresh_token: z.string() }) } } } },
    responses: {
      200: { description: 'Rotated', ...json(TokenPair) },
      401: errResp('invalid_or_reused_token'),
    },
    security: [],
  });

  // ── PUBLIC lead ingestion (the integrator-facing surface — no session, own auth) ──
  registry.registerPath({
    method: 'post', path: '/v1/public/lead-forms/{token}', tags: ['Ingestion'],
    summary: 'Submit a website form → creates a lead',
    description:
      'PUBLIC (no bearer). The per-form token in the path authorizes it; posted from the tenant\'s own site origin. ' +
      'Rate-limited per IP; optionally Turnstile-gated.',
    request: {
      params: z.object({ token: z.string() }),
      body: { content: { 'application/json': { schema: z.object({
        name: z.string(), phone: z.string().optional(), email: z.string().optional(),
        message: z.string().optional(),
      }) } } },
    },
    responses: {
      200: { description: 'Accepted', ...json(z.object({ ok: z.boolean() })) },
      400: errResp('invalid_body'), 404: errResp('unknown_or_disabled_form'), 429: errResp('rate_limited'),
    },
    security: [],
  });
  registry.registerPath({
    method: 'post', path: '/v1/public/lead-webhooks/{token}', tags: ['Ingestion'],
    summary: 'Inbound lead webhook (Zapier / landing page / any tool)',
    description:
      'PUBLIC (no bearer). Authorized by the per-webhook token in the path AND an HMAC signature over the raw body ' +
      '(header `X-Anvatrix-Signature`). Maps the arbitrary JSON payload to a lead via the webhook\'s field map.',
    request: {
      params: z.object({ token: z.string() }),
      headers: z.object({ 'X-Anvatrix-Signature': z.string().openapi({ description: 'HMAC-SHA256 of the raw body' }) }),
      body: { content: { 'application/json': { schema: z.record(z.any()) } } },
    },
    responses: {
      200: { description: 'Accepted', ...json(z.object({ ok: z.boolean() })) },
      401: errResp('bad_signature'), 404: errResp('unknown_or_disabled_webhook'), 429: errResp('rate_limited'),
    },
    security: [],
  });

  // ── Outbound tenant webhooks — the DELIVERY contract an integrator verifies ────
  registry.registerPath({
    method: 'get', path: '/v1/webhook-deliveries', tags: ['Webhooks'],
    summary: 'Delivery ledger for your outbound webhook subscriptions',
    description:
      'Each delivery POSTs your endpoint with header `Anvatrix-Signature: t=<unix>,v1=<hex>` where v1 = ' +
      'HMAC-SHA256(`<t>.<raw body>`, your subscription secret). Verify t within a ~5-minute skew window, then the MAC. ' +
      'Retries follow an exponential backoff ladder before a delivery is marked dead.',
    request: { query: z.object({
      page: z.coerce.number().int().min(1).default(1),
      limit: z.coerce.number().int().min(1).max(100).default(25),
    }) },
    responses: {
      200: { description: 'A page of deliveries', ...json(z.object({
        data: z.array(z.object({
          id: z.string().uuid(), event_type: z.string(), status: z.string(),
          attempts: z.number().int(), response_status: z.number().int().nullable(),
          created_at: z.string().datetime(),
        })),
        page: z.number().int(), limit: z.number().int(), total: z.number().int(),
      })) },
      401: errResp('unauthenticated'), 403: errResp('forbidden'),
    },
  });

  const generator = new OpenApiGeneratorV31(registry.definitions);
  return generator.generateDocument({
    openapi: '3.1.0',
    info: {
      title: 'Anvatrix AI CRM API',
      version: '1.0.0',
      description:
        'Anvatrix AI CRM — the V1.0 INTEGRATOR-facing API surface. Tenant-scoped via RLS + RBAC. ' +
        'Authenticated /v1 routes require a Bearer access token from POST /auth/login (sliding refresh via /auth/refresh). ' +
        'This reference deliberately documents the endpoints a customer or integration partner uses — auth, ' +
        'customers, tasks, public lead ingestion, and the outbound-webhook delivery contract. Platform/admin, SCIM, ' +
        'white-label, silo, and internal job surfaces are intentionally NOT published here.',
    },
    servers: [
      { url: 'https://crmapi.anvatrix.org', description: 'Production' },
      { url: 'http://localhost:3000', description: 'Local dev' },
    ],
    security: [{ bearerAuth: [] }],
    tags: [
      { name: 'Auth', description: 'Token acquisition + rotation.' },
      { name: 'Customers', description: 'Leads/customers — unified model (a lead is a customer at lifecycle_stage=lead).' },
      { name: 'Tasks', description: 'Follow-up tasks/reminders, optionally tied to a customer.' },
      { name: 'Ingestion', description: 'PUBLIC inbound lead capture (website forms + signed webhooks).' },
      { name: 'Webhooks', description: 'Outbound event delivery + the HMAC signature verification contract.' },
    ],
  });
}

module.exports = { buildOpenApiDocument };
