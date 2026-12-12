'use strict';
// Day 176 — custom (saved) lead reports CRUD + run (admin). Tenant-scoped on req.db (RLS). Definitions
// are validated against the column catalog (customReportQuery.validateDefinition); runs build the SQL
// via buildLeadQuery (server-controlled exprs + parameterised values — no user SQL). Whole-tenant.
const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { catalog, validateDefinition, buildLeadQuery } = require('../services/customReportQuery');

const router = express.Router();
const adminOnly = [authRequired, tenantContext, requireRole('super_admin', 'admin')];

const filterSchema = z.object({ column: z.string(), op: z.string(), value: z.any() }).strict();
const defSchema = z
  .object({
    columns: z.array(z.string()).max(12).optional().default([]),
    filters: z.array(filterSchema).max(12).optional().default([]),
    group_by: z.string().nullish(),
  })
  .strict();
const createSchema = defSchema.extend({ name: z.string().trim().min(1).max(120) });

function shape(r) {
  return {
    id: r.id,
    name: r.name,
    entity: r.entity,
    columns: r.columns || [],
    filters: r.filters || [],
    group_by: r.group_by,
    created_at: r.created_at,
  };
}

// The column catalog the frontend builder renders (no SQL exprs).
router.get('/catalog', ...adminOnly, (req, res) => res.json({ entity: 'leads', columns: catalog() }));

router.get('/', ...adminOnly, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT * FROM anvatrix.saved_reports WHERE tenant_id = $1 ORDER BY created_at DESC`,
      [req.auth.tenantId]
    );
    return res.json({ reports: rows.map(shape) });
  } catch (e) {
    return next(e);
  }
});

router.post('/', ...adminOnly, async (req, res, next) => {
  const p = createSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  const v = validateDefinition(p.data);
  if (v.error) return res.status(400).json({ error: v.error });
  try {
    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.saved_reports (tenant_id, name, entity, columns, filters, group_by, created_by)
       VALUES ($1, $2, 'leads', $3, $4, $5, $6) RETURNING *`,
      [req.auth.tenantId, p.data.name, v.columns, JSON.stringify(v.filters), v.groupBy, req.auth.userId]
    );
    return res.status(201).json({ report: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

// Ad-hoc run — preview a definition BEFORE saving (the builder's "Run" button).
router.post('/run', ...adminOnly, async (req, res, next) => {
  const built = buildLeadQuery(req.body, req.auth.tenantId);
  if (built.error) return res.status(400).json({ error: built.error });
  try {
    const { rows } = await req.db.query(built.sql, built.params);
    return res.json({ columns: built.columns, rows, grouped: built.grouped });
  } catch (e) {
    return next(e);
  }
});

router.patch('/:id', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  const p = createSchema.partial().safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  try {
    const cur = await req.db.query(`SELECT * FROM anvatrix.saved_reports WHERE tenant_id = $1 AND id = $2`, [
      req.auth.tenantId,
      idP.data,
    ]);
    if (cur.rows.length === 0) return res.status(404).json({ error: 'not_found' });
    const c = cur.rows[0];
    // Merge the patch over the stored definition, then re-validate the WHOLE thing against the catalog.
    const merged = {
      name: p.data.name ?? c.name,
      columns: p.data.columns ?? c.columns,
      filters: p.data.filters ?? c.filters,
      group_by: p.data.group_by !== undefined ? p.data.group_by : c.group_by,
    };
    // A name-only patch must NOT re-validate the (possibly catalog-drifted) stored definition — else a
    // report could never be renamed/repaired after a future catalog change. Only re-validate when the
    // patch actually touches the definition.
    const touchesDef =
      p.data.columns !== undefined || p.data.filters !== undefined || p.data.group_by !== undefined;
    let v = { columns: c.columns, filters: c.filters, groupBy: c.group_by };
    if (touchesDef) {
      v = validateDefinition(merged);
      if (v.error) return res.status(400).json({ error: v.error });
    }
    const { rows } = await req.db.query(
      `UPDATE anvatrix.saved_reports SET name = $3, columns = $4, filters = $5, group_by = $6, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 RETURNING *`,
      [req.auth.tenantId, idP.data, merged.name, v.columns, JSON.stringify(v.filters), v.groupBy]
    );
    return res.json({ report: shape(rows[0]) });
  } catch (e) {
    return next(e);
  }
});

router.delete('/:id', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const { rowCount } = await req.db.query(`DELETE FROM anvatrix.saved_reports WHERE tenant_id = $1 AND id = $2`, [
      req.auth.tenantId,
      idP.data,
    ]);
    if (rowCount === 0) return res.status(404).json({ error: 'not_found' });
    return res.status(204).end();
  } catch (e) {
    return next(e);
  }
});

// Run a SAVED report by id.
router.post('/:id/run', ...adminOnly, async (req, res, next) => {
  const idP = z.string().uuid().safeParse(req.params.id);
  if (!idP.success) return res.status(400).json({ error: 'invalid_id' });
  try {
    const cur = await req.db.query(
      `SELECT columns, filters, group_by FROM anvatrix.saved_reports WHERE tenant_id = $1 AND id = $2`,
      [req.auth.tenantId, idP.data]
    );
    if (cur.rows.length === 0) return res.status(404).json({ error: 'not_found' });
    const c = cur.rows[0];
    const built = buildLeadQuery({ columns: c.columns, filters: c.filters, group_by: c.group_by }, req.auth.tenantId);
    if (built.error) return res.status(400).json({ error: built.error });
    const { rows } = await req.db.query(built.sql, built.params);
    return res.json({ columns: built.columns, rows, grouped: built.grouped });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
