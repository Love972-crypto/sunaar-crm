'use strict';

const express = require('express');
const { z } = require('zod');

const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const { renderAssetLabels } = require('../services/assetLabels');

const router = express.Router();
const ADMIN = requireRole('super_admin', 'admin');
const bodySchema = z.object({
  asset_ids: z.array(z.string().uuid()).min(1).max(200),
}).strict();

router.post('/labels.pdf', authRequired, tenantContext, ADMIN, async (req, res, next) => {
  const parsed = bodySchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const ids = [...new Set(parsed.data.asset_ids)];
  try {
    const ready = await req.db.query("SELECT to_regclass('anvatrix.asset_records') AS t");
    if (!ready.rows[0] || ready.rows[0].t == null) {
      return res.status(503).json({ error: 'not_migrated' });
    }
    const { rows } = await req.db.query(
      `SELECT ar.id, ar.asset_code, at.name AS asset_type_name, at.tracking_mode
         FROM anvatrix.asset_records ar
         JOIN anvatrix.asset_types at
           ON at.id = ar.asset_type_id AND at.tenant_id = ar.tenant_id
        WHERE ar.tenant_id = $1 AND ar.id = ANY($2::uuid[])
        ORDER BY array_position($2::uuid[], ar.id)`,
      [req.auth.tenantId, ids]
    );
    if (rows.length !== ids.length) return res.status(404).json({ error: 'asset_not_found' });
    if (rows.some((row) => row.tracking_mode !== 'serialized')) {
      return res.status(400).json({ error: 'labels_serialized_only' });
    }
    const tenant = await req.db.query('SELECT name FROM anvatrix.tenants WHERE id = $1', [req.auth.tenantId]);
    const pdf = await renderAssetLabels({
      companyName: tenant.rows[0] && tenant.rows[0].name,
      assets: rows,
    });
    res.setHeader('Content-Type', 'application/pdf');
    res.setHeader('Content-Disposition', 'attachment; filename="asset-labels.pdf"');
    res.setHeader('Cache-Control', 'private, no-store');
    return res.send(pdf);
  } catch (error) {
    return next(error);
  }
});

module.exports = router;
