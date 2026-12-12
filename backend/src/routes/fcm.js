const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');
const fcm = require('../firebase');
const { authRequired } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');

const router = express.Router();

// Is FCM configured & initializable? Safe to call unauthenticated — never sends.
router.get('/status', (req, res) => {
  try {
    fcm.init();
    res.json({ ok: true, enabled: true });
  } catch (e) {
    res.json({ ok: true, enabled: false, reason: e.message });
  }
});

// device_id and platform are NOT NULL in anvatrix.device_tokens (§6.2).
const registerSchema = z.object({
  fcm_token: z.string().min(1),
  device_id: z.string().min(1),
  platform: z.enum(['android', 'ios', 'web']),
  app_version: z.string().optional(),
  locale: z.string().optional(),
  timezone: z.string().optional(),
});

// Register / refresh this device's FCM token for the authenticated user.
router.post('/register', authRequired, tenantContext, async (req, res, next) => {
  const parsed = registerSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const { fcm_token, device_id, platform, app_version, locale, timezone } = parsed.data;
  try {
    await req.db.query(
      `INSERT INTO anvatrix.device_tokens
         (tenant_id, user_id, fcm_token, device_id, platform, app_version, locale, timezone, last_seen_at, is_active)
       VALUES ($1, $2, $3, $4, $5, $6, $7, $8, now(), TRUE)
       ON CONFLICT (fcm_token) DO UPDATE SET
         tenant_id = EXCLUDED.tenant_id,
         user_id = EXCLUDED.user_id,
         device_id = EXCLUDED.device_id,
         platform = EXCLUDED.platform,
         app_version = EXCLUDED.app_version,
         locale = EXCLUDED.locale,
         timezone = EXCLUDED.timezone,
         last_seen_at = now(),
         is_active = TRUE`,
      [
        req.auth.tenantId,
        req.auth.userId,
        fcm_token,
        device_id,
        platform,
        app_version || null,
        locale || 'en',
        timezone || 'Asia/Kolkata',
      ]
    );
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

const testSendSchema = z.object({
  title: z.string().min(1).default('Anvatrix test'),
  body: z.string().min(1).default('Push notifications are working.'),
});

// Per-user cap on the self-test push — it only ever targets the caller's OWN devices
// (WHERE user_id = caller), so it's not a privilege escalation, but bound it so the button
// can't self-spam / burn FCM quota. Keyed by user, like the geocode limiter.
const testSendLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 6,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId || 'anon',
  message: { error: 'too_many_requests' },
});

// Send a test push to the caller's OWN active devices, so ANY signed-in user can verify push
// works on their device — the in-app bell always works regardless, so this is the only way to
// confirm the OS push pipeline + this device's token registration end-to-end.
router.post(
  '/test-send',
  authRequired,
  testSendLimiter,
  tenantContext,
  async (req, res, next) => {
    const parsed = testSendSchema.safeParse(req.body || {});
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    try {
      const { rows } = await req.db.query(
        `SELECT fcm_token FROM anvatrix.device_tokens
          WHERE user_id = $1 AND is_active = TRUE`,
        [req.auth.userId]
      );
      const tokens = rows.map((r) => r.fcm_token);
      if (tokens.length === 0) return res.json({ ok: true, sent: 0, note: 'no active devices' });

      const result = await fcm.sendToTokens({
        tokens,
        title: parsed.data.title,
        body: parsed.data.body,
        data: { kind: 'test' },
      });

      if (result.dead.length > 0) {
        await req.db.query(
          `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
          [result.dead]
        );
      }
      res.json({ ok: true, sent: result.success, failed: result.failure, pruned: result.dead.length });
    } catch (e) {
      next(e);
    }
  }
);

module.exports = router;
