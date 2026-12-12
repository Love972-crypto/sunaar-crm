// ============================================================================
// Anvatrix AI CRM — image uploads (brand logo + profile avatar)  (Day-30 · §7.8)
// ============================================================================
//   POST /v1/uploads/presign  → a presigned PUT URL so the client uploads the image
//                               DIRECTLY to R2 (bytes never touch our server), plus the
//                               final public URL to save back via settings / profile PATCH.
//
// Two purposes: `logo` (workspace brand asset → admin-tier) and `avatar` (the caller's own
// profile photo → any member). Keys are tenant-scoped; we only ever hand out an upload URL
// for an image content-type. Storing the returned public_url is done by the existing
// PATCH /v1/settings (logo_url) and PATCH /auth/me (avatar_url), each guarded so the saved
// URL must live under our own public bucket.

const express = require('express');
const crypto = require('crypto');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const r2 = require('../services/r2');

const router = express.Router();

// Allowed content-types → file extension. (No SVG: it can carry scripts; raster only.)
const EXT = {
  'image/png': 'png', 'image/jpeg': 'jpg', 'image/webp': 'webp',
  'application/pdf': 'pdf', 'video/mp4': 'mp4',
};
const IMAGE_TYPES = ['image/png', 'image/jpeg', 'image/webp'];
// What each purpose may upload: logos/avatars are images only; a WhatsApp template media header
// (Slice B) also accepts a PDF document or an MP4 video.
const ALLOWED_TYPES = {
  logo: IMAGE_TYPES,
  avatar: IMAGE_TYPES,
  // Meta's Resumable Upload rejects WebP — template samples are JPG/PNG/PDF/MP4 only.
  template_media: ['image/jpeg', 'image/png', 'application/pdf', 'video/mp4'],
  // A per-message media override a SENDER uploads from the conversation fill sheet (same types).
  template_send_media: ['image/jpeg', 'image/png', 'application/pdf', 'video/mp4'],
};
const ADMIN_ROLES = new Set(['super_admin', 'admin']);
// Brand-wide / workspace assets are admin-tier; an avatar is the caller's own profile photo.
const ADMIN_PURPOSES = new Set(['logo', 'template_media']);

const presignSchema = z
  .object({
    purpose: z.enum(['logo', 'avatar', 'template_media', 'template_send_media']),
    content_type: z.string(), // validated per-purpose against ALLOWED_TYPES below
  })
  .strict();

// ── POST /v1/uploads/presign ────────────────────────────────────────────────────
router.post('/presign', authRequired, tenantContext, async (req, res, next) => {
  const parsed = presignSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { purpose, content_type: contentType } = parsed.data;

  // Content-type must be one this purpose accepts (the schema only checks it's a string).
  if (!ALLOWED_TYPES[purpose].includes(contentType)) {
    return res.status(400).json({ error: 'unsupported_media_type' });
  }
  // Workspace logo + template media are brand-wide assets → admin-tier; an avatar is the caller's own.
  if (ADMIN_PURPOSES.has(purpose) && !ADMIN_ROLES.has(req.auth.role)) {
    return res.status(403).json({ error: 'forbidden' });
  }
  if (!r2.isConfigured() || !r2.publicConfigured()) {
    return res.status(503).json({ error: 'storage_unconfigured' });
  }

  try {
    const ext = EXT[contentType];
    const id = crypto.randomUUID();
    // avatars are per-user; the logo is one workspace asset. Unguessable UUID filename.
    const scope = purpose === 'avatar' ? req.auth.userId : 'workspace';
    const key = `tenant/${req.auth.tenantId}/${purpose}/${scope}/${id}.${ext}`;
    const uploadUrl = await r2.presignPublicPut({ key, contentType, expiresIn: 600 });
    return res.json({
      upload_url: uploadUrl,
      public_url: r2.publicUrl(key),
      key,
      content_type: contentType,
    });
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
