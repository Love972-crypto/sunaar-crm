'use strict';
// ============================================================================
// Shared Meta App webhook (Day 111 · Phase 3) — mounted at /v1/webhooks/meta. PUBLIC, NO JWT:
// Meta delivers ALL tenants' Facebook/Instagram events to this ONE app-level callback URL (no
// tenant id in the path — docs/META-SHARED-APP-DECISION.md). Secured by HMAC over the RAW body.
// Facebook requires META_APP_SECRET; Instagram accepts that shared secret or the separate
// Instagram Business Login app secret. The tenant is resolved FROM entry[].id via
// channel_connections (FB Page id / Instagram professional-account id).
//
// ACK-then-process (day-plan-review C3): this handler verifies, resolves, and durably enqueues before
// acknowledging. leadgenSweeper performs the second Graph fetch + dedup/route/create; the social
// event sweeper materializes DMs/comments/mentions/reactions into the tenant inbox. Both run out of
// band so Meta's acknowledgement path never holds a Graph call or long database transaction.
// ============================================================================
const express = require('express');
const rateLimit = require('express-rate-limit');
const crypto = require('node:crypto');
const { config } = require('../config');
const { adminPool } = require('../db');
const logger = require('../logger');
const { verifyMetaSignature } = require('../services/whatsapp');
const channelConnections = require('../services/channelConnections');
const metaWebhookIngest = require('../services/metaWebhookIngest');
const metaWebhookSpool = require('../services/metaWebhookSpool');
const whatsappAccountSignals = require('../services/whatsappAccountSignals');

const router = express.Router();

// The production server mounts this exact-path gate before its global JSON
// parser. The body remains a byte Buffer through HMAC verification, so invalid
// signed traffic never spends JSON parse/normalization or touches routing/DB.
// Direct-router tests remain compatible with the handler's defensive HMAC check.
const rawMetaJson = express.raw({ type: 'application/json', limit: '1mb' });
const invalidSignatureLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 30,
  standardHeaders: true,
  legacyHeaders: false,
  handler: (_req, res) => res.status(429).json({ error: 'invalid_signature_rate_limited' }),
});

function rejectInvalidSignature(req, res) {
  return invalidSignatureLimiter(req, res, () => {
    logger.warn('[meta-webhook] invalid signature - rejected');
    return res.status(401).json({ error: 'invalid_signature' });
  });
}

function metaSignatureCandidates(rawBody, signature, meta = config.meta || {}) {
  const sharedSecret = typeof meta.appSecret === 'string' && meta.appSecret
    ? meta.appSecret
    : null;
  const instagramSecret = typeof meta.instagramAppSecret === 'string'
    && meta.instagramAppSecret
    ? meta.instagramAppSecret
    : null;
  return {
    configured: !!(sharedSecret || instagramSecret),
    sharedConfigured: !!sharedSecret,
    instagramConfigured: !!instagramSecret,
    shared: !!sharedSecret && verifyMetaSignature(rawBody, signature, sharedSecret),
    instagram: !!instagramSecret
      && verifyMetaSignature(rawBody, signature, instagramSecret),
  };
}

function isInstagramWebhookPayload(payload) {
  return String(payload && payload.object || '').toLowerCase() === 'instagram';
}

function metaSignatureAuthorizesPayload(candidates, payload) {
  return candidates.shared || (isInstagramWebhookPayload(payload) && candidates.instagram);
}

function metaSignatureCredentialForPayload(candidates, payload) {
  if (!metaSignatureAuthorizesPayload(candidates, payload)) return null;
  // Deterministic precedence matters if a deployment accidentally configures
  // identical secrets: never promote a shared-app signature into the direct
  // Instagram auth domain.
  return candidates.shared
    ? metaWebhookIngest.SHARED_META_SIGNATURE_CREDENTIAL
    : metaWebhookIngest.INSTAGRAM_BUSINESS_SIGNATURE_CREDENTIAL;
}

function metaWebhookConfiguredForPayload(candidates, payload) {
  return isInstagramWebhookPayload(payload)
    ? candidates.sharedConfigured || candidates.instagramConfigured
    : candidates.sharedConfigured;
}

function hmacJsonGate(req, res, next) {
  return rawMetaJson(req, res, (parseError) => {
    // Webhook paths intentionally bypass the coarse global IP limiter. Count
    // raw-parser failures (including >1 MB/chunked abuse) in the same bounded
    // invalid-attempt bucket, then preserve Express's normal 4xx error envelope.
    if (parseError) {
      return invalidSignatureLimiter(req, res, () => next(parseError));
    }
    const rawBody = Buffer.isBuffer(req.body) ? req.body : req.rawBody;
    const signature = req.get('X-Hub-Signature-256') || req.get('x-hub-signature-256');
    const candidates = Buffer.isBuffer(rawBody)
      ? metaSignatureCandidates(rawBody, signature)
      : { configured: true, shared: false, instagram: false };
    if (!candidates.configured) {
      return res.status(503).json({ error: 'meta_not_configured' });
    }
    // Verify against the bounded set of trusted secrets before parsing attacker-controlled JSON.
    if (!candidates.shared && !candidates.instagram) {
      return rejectInvalidSignature(req, res);
    }
    req.rawBody = rawBody;
    try {
      req.body = JSON.parse(rawBody.toString('utf8'));
    } catch (_error) {
      return res.status(400).json({ error: 'invalid_json' });
    }
    // The direct Instagram app secret is intentionally not a second Facebook
    // secret. A Page delivery is accepted only when the shared Meta secret won.
    if (!metaSignatureAuthorizesPayload(candidates, req.body)) {
      return rejectInvalidSignature(req, res);
    }
    req.metaSignatureVerified = true;
    req.metaSignatureCredential = metaSignatureCredentialForPayload(candidates, req.body);
    return next();
  });
}

// The inline path and overflow worker share services/metaWebhookIngest so tenant
// resolution and the downstream lead/social uniqueness boundaries cannot drift.
function stableEventId(platform, accountId, kind, raw) {
  const digest = crypto.createHash('sha256').update(JSON.stringify(raw || {})).digest('hex');
  return `${platform}:${accountId}:${kind}:${digest}`;
}

function providerTimeMs(value) {
  const n = Number(value);
  if (Number.isFinite(n) && n > 0) return n < 100000000000 ? n * 1000 : n;
  if (typeof value === 'string' && value.trim()) {
    const parsed = Date.parse(value);
    if (Number.isFinite(parsed) && parsed > 0) return parsed;
  }
  return null;
}

function firstProviderTimestamp(...values) {
  return values.find((value) => providerTimeMs(value) != null) ?? null;
}

function isoTime(value) {
  const ms = providerTimeMs(value);
  return ms == null ? new Date().toISOString() : new Date(ms).toISOString();
}

function attachmentsOf(message) {
  const list = message && Array.isArray(message.attachments) ? message.attachments : [];
  return list.map((item) => ({
    type: item && item.type ? String(item.type) : 'unknown',
    url: item && item.payload && item.payload.url ? String(item.payload.url) : null,
    title: item && item.title ? String(item.title) : null,
  }));
}

function parseMessagingEntry(entry, platform, accountId, out) {
  const messaging = entry && Array.isArray(entry.messaging) ? entry.messaging : [];
  for (const raw of messaging) {
    if (!raw || typeof raw !== 'object') continue;
    const actorId = raw.sender && raw.sender.id != null ? String(raw.sender.id) : null;
    const recipientId = raw.recipient && raw.recipient.id != null ? String(raw.recipient.id) : null;
    const message = raw.message && typeof raw.message === 'object' ? raw.message : null;
    const messageEdit = raw.message_edit && typeof raw.message_edit === 'object'
      ? raw.message_edit
      : null;
    const isEcho = !!(message && message.is_echo);
    const direction = isEcho || actorId === accountId ? 'outbound' : 'inbound';
    const identityId = direction === 'inbound' ? actorId : recipientId;
    if (!identityId) continue;
    const providerTimestamp = firstProviderTimestamp(raw.timestamp);

    // Instagram delivers edits and deletions as mutations of an existing mid.
    // Give the mutation its own queue id, then let the sweeper update the original
    // message without creating another unread row or retaining deleted content.
    if (messageEdit && messageEdit.mid) {
      const targetId = String(messageEdit.mid);
      const editVersion = messageEdit.num_edit != null
        ? String(messageEdit.num_edit)
        : String(raw.timestamp || 'unknown');
      out.push({
        platform, accountId, kind: 'message', messageType: 'system', channelKind: 'dm', direction,
        externalEventId: `edit:${targetId}:${editVersion}`,
        threadKey: `dm:${identityId}`,
        actorId, recipientId, identityId, actorName: null,
        body: messageEdit.text == null ? null : String(messageEdit.text),
        parentExternalId: targetId,
        media: [], occurredAt: isoTime(providerTimestamp),
        providerTimestampPresent: providerTimestamp != null, messagingSurface: true,
        messageMutation: 'edit', mutationTargetId: targetId,
        mutationVersion: messageEdit.num_edit == null ? null : Number(messageEdit.num_edit),
        context: {}, raw,
      });
      continue;
    }
    if (message && message.is_deleted === true && message.mid) {
      const targetId = String(message.mid);
      out.push({
        platform, accountId, kind: 'message', messageType: 'system', channelKind: 'dm', direction,
        externalEventId: `delete:${targetId}:${raw.timestamp || 'unknown'}`,
        threadKey: `dm:${identityId}`,
        actorId, recipientId, identityId, actorName: null,
        body: null, parentExternalId: targetId, media: [],
        occurredAt: isoTime(providerTimestamp),
        providerTimestampPresent: providerTimestamp != null, messagingSurface: true,
        messageMutation: 'delete', mutationTargetId: targetId,
        context: {}, raw,
      });
      continue;
    }

    let kind = 'message';
    let messageType = 'text';
    let body = message && message.text != null ? String(message.text) : null;
    let externalId = message && message.mid ? String(message.mid) : null;
    const channelKind = 'dm';
    let parentExternalId = null;
    const media = attachmentsOf(message);
    const isStoryMention = media.some((item) => item.type === 'story_mention');

    if (message && message.reply_to) {
      parentExternalId = message.reply_to.mid ? String(message.reply_to.mid) : null;
      if (message.reply_to.story || message.reply_to.story_id || message.reply_to.id) {
        messageType = 'story_reply';
      }
    }
    if (isStoryMention) {
      kind = 'mention';
      messageType = 'mention';
      if (!body) body = 'Story mention';
    }
    if (media.length && !body && messageType === 'text') messageType = 'media';
    if (raw.postback) {
      kind = 'postback';
      messageType = 'postback';
      externalId = raw.postback.mid ? String(raw.postback.mid) : null;
      body = raw.postback.title || raw.postback.payload || null;
    } else if (raw.reaction) {
      kind = 'reaction';
      messageType = 'reaction';
      externalId = raw.reaction.mid
        ? `${raw.reaction.mid}:${actorId || ''}:${raw.reaction.action || ''}:${raw.timestamp || ''}`
        : null;
      body = raw.reaction.reaction || raw.reaction.action || null;
      parentExternalId = raw.reaction.mid ? String(raw.reaction.mid) : null;
    } else if (raw.delivery) {
      kind = 'delivery';
      messageType = 'delivery';
      const mids = Array.isArray(raw.delivery.mids) ? raw.delivery.mids.map(String) : [];
      externalId = mids.length ? `delivery:${mids.join(',')}` : null;
      body = null;
    } else if (raw.read) {
      kind = 'read';
      messageType = 'read';
      externalId = raw.read.mid ? `read:${raw.read.mid}` : `read:${raw.read.watermark || raw.timestamp || ''}`;
      body = null;
    } else if (raw.referral) {
      kind = 'message';
      messageType = 'system';
      externalId = stableEventId(platform, accountId, 'referral', raw);
      body = raw.referral.ref || raw.referral.source || raw.referral.type || 'Messaging referral';
    } else if (raw.optin) {
      // "Notify me" / one-time notification requests. A real customer action, worth showing — but
      // the customer did not write anything, so it is not something to answer.
      kind = 'message';
      messageType = 'system';
      externalId = stableEventId(platform, accountId, 'optin', raw);
      body = `Opt-in: ${raw.optin.type || 'notification'}`;
    } else if (isEcho) {
      kind = 'echo';
    } else if (!message) {
      // An unrecognised messaging field. Inheriting the 'text' default turned these into blank
      // customer messages that the agent then answered. Anything we cannot read is 'system':
      // recorded, visible, never replied to — including fields Meta has not shipped yet.
      logger.warn({ platform, accountId, fields: Object.keys(raw || {}) }, '[meta-webhook] unhandled messaging field — stored as system');
      kind = 'message';
      messageType = 'system';
      externalId = externalId || stableEventId(platform, accountId, 'unknown', raw);
      body = null;
    }

    out.push({
      platform, accountId, kind, messageType, channelKind, direction,
      externalEventId: externalId || stableEventId(platform, accountId, kind, raw),
      // Messenger activities for one identity belong to one continuous conversation. Story
      // replies/mentions, postbacks, reactions and receipts remain message types inside that DM.
      threadKey: `dm:${identityId}`,
      actorId, recipientId, identityId, actorName: null,
      body: body == null ? null : String(body), parentExternalId, media,
      occurredAt: isoTime(providerTimestamp),
      providerTimestampPresent: providerTimestamp != null,
      messagingSurface: true,
      context: {
        story_id: message && message.reply_to
          ? (message.reply_to.story && message.reply_to.story.id)
            || message.reply_to.story_id || null
          : null,
      },
      raw,
    });
  }
}

function parseFacebookChange(accountId, change, out, entryTimestamp = null) {
  if (!change || !change.value) return;
  const value = change.value;
  const field = String(change.field || '').toLowerCase();
  const item = String(value.item || '').toLowerCase();
  const actor = value.from && value.from.id != null
    ? value.from
    : value.sender_id != null ? { id: value.sender_id, name: value.sender_name } : null;
  const actorId = actor && actor.id != null ? String(actor.id) : null;
  const direction = actorId === accountId ? 'outbound' : 'inbound';

  if (field === 'mention') {
    const commentId = value.comment_id != null ? String(value.comment_id) : null;
    const root = value.post_id || value.parent_id || value.item_id || value.id || commentId;
    if (!root || !actorId) return;
    const providerTimestamp = firstProviderTimestamp(
      value.created_time, value.timestamp, entryTimestamp,
    );
    out.push({
      platform: 'facebook', accountId, kind: 'mention', messageType: 'mention',
      channelKind: 'mention', direction,
      externalEventId: commentId
        || stableEventId('facebook', accountId, 'mention', change),
      threadKey: `mention:${root}:${actorId}`,
      actorId, recipientId: accountId, identityId: actorId,
      actorName: actor.name ? String(actor.name) : null,
      body: value.message == null
        ? (value.text == null ? null : String(value.text))
        : String(value.message),
      parentExternalId: value.parent_id ? String(value.parent_id) : null,
      media: [],
      occurredAt: isoTime(providerTimestamp),
      providerTimestampPresent: providerTimestamp != null,
      context: {
        post_id: value.post_id || null,
        comment_id: commentId,
        reply_supported: !!commentId,
      },
      raw: change,
    });
    return;
  }

  if (field !== 'feed') return;

  // A reaction to a comment can carry both item='reaction' AND comment_id.
  // Classify reactions before the broad comment fallback or those deliveries
  // become fake comments and outbound Page likes can create self threads.
  if (item === 'reaction' || value.reaction_type) {
    const target = value.comment_id || value.parent_id || value.post_id || value.item_id;
    if (!target || !actorId) return;
    const root = value.post_id || value.parent_id || value.item_id || target;
    const id = value.reaction_id
      || `${target}:${actorId}:${value.verb || 'add'}:${value.reaction_type || 'like'}:${value.created_time || ''}`;
    const providerTimestamp = firstProviderTimestamp(
      value.created_time, value.timestamp, entryTimestamp,
    );
    out.push({
      platform: 'facebook', accountId, kind: 'reaction', messageType: 'reaction',
      channelKind: 'comment', direction, externalEventId: String(id),
      threadKey: `comment:${root}:${actorId}`, actorId, recipientId: accountId, identityId: actorId,
      actorName: actor.name ? String(actor.name) : null,
      body: String(value.reaction_type || value.verb || 'like'),
      parentExternalId: String(target), media: [], occurredAt: isoTime(providerTimestamp),
      providerTimestampPresent: providerTimestamp != null,
      context: {
        post_id: value.post_id || null,
        comment_id: value.comment_id || null,
        verb: value.verb || null,
      },
      raw: change,
    });
    return;
  }

  if (item === 'comment' || value.comment_id) {
    const externalId = value.comment_id != null ? String(value.comment_id) : null;
    const root = value.post_id || value.parent_id || externalId;
    if (!root || !actorId) return;
    const providerTimestamp = firstProviderTimestamp(
      value.created_time, value.timestamp, entryTimestamp,
    );
    out.push({
      platform: 'facebook', accountId, kind: 'comment', messageType: 'comment',
      channelKind: 'comment', direction,
      externalEventId: externalId || stableEventId('facebook', accountId, 'comment', change),
      threadKey: `comment:${root}:${actorId}`, actorId, recipientId: accountId, identityId: actorId,
      actorName: actor.name ? String(actor.name) : null,
      body: value.message == null ? null : String(value.message),
      parentExternalId: value.parent_id ? String(value.parent_id) : null, media: [],
      occurredAt: isoTime(providerTimestamp),
      providerTimestampPresent: providerTimestamp != null,
      context: { post_id: value.post_id || null, verb: value.verb || null }, raw: change,
    });
    return;
  }
}

function parseInstagramChangeValue(accountId, field, value, change, out, entryTimestamp = null) {
  if (!value || typeof value !== 'object') return;
  if (!['comments', 'live_comments', 'mentions'].includes(field)) return;
  const actor = value.from || {};
  const actorIdRaw = actor.id ?? value.user_id ?? value.from_id ?? null;
  const actorId = actorIdRaw != null ? String(actorIdRaw) : null;
  const kind = field === 'mentions' ? 'mention' : 'comment';
  const externalId = value.id || value.comment_id;
  const root = (value.media && value.media.id) || value.media_id || value.parent_id || externalId;
  if (!root) return;
  const eventId = externalId
    ? String(externalId)
    : stableEventId('instagram', accountId, kind, change);
  // Meta's current official comment example carries from.username without
  // from.id. Never drop that valid comment and never promote a mutable/recycled
  // username to a durable provider identity. The worker hydrates the comment
  // node by id; this event-local key is the lossless fallback when it cannot.
  const identityId = actorId || `provisional:${kind}:${eventId}`;
  const identityProvisional = !actorId;
  const actorUsername = actor.username ?? value.username ?? null;
  const providerTimestamp = firstProviderTimestamp(
    value.timestamp, value.created_time, entryTimestamp,
  );
  out.push({
    platform: 'instagram', accountId, kind, messageType: kind,
    channelKind: kind === 'mention' ? 'mention' : 'comment',
    direction: value.is_self === true || actorId === accountId ? 'outbound' : 'inbound',
    externalEventId: eventId,
    threadKey: `${kind === 'mention' ? 'mention' : 'comment'}:${root}:${identityId}`,
    actorId, recipientId: accountId, identityId,
    actorName: actorUsername || actor.name || null,
    actorUsername,
    body: value.text == null ? null : String(value.text),
    parentExternalId: value.parent_id ? String(value.parent_id) : null, media: [],
    occurredAt: isoTime(providerTimestamp),
    providerTimestampPresent: providerTimestamp != null,
    context: {
      media_id: (value.media && value.media.id) || value.media_id || null,
      media_product_type: value.media && value.media.media_product_type
        ? String(value.media.media_product_type)
        : null,
      live: field === 'live_comments',
      // Public mentions need the Mentioned Comment contract; the ordinary
      // comment-reply endpoint is only advertised for owned comment threads.
      reply_supported: kind === 'comment',
      actor_identity_provisional: identityProvisional,
      actor_hydration_id: identityProvisional && externalId ? String(externalId) : null,
      thread_root: String(root),
    },
    raw: change,
  });
}

function parseInstagramChange(accountId, change, out, entryTimestamp = null) {
  if (!change || change.value == null) return;
  const field = String(change.field || '').toLowerCase();
  const values = Array.isArray(change.value) ? change.value : [change.value];
  for (const value of values) {
    parseInstagramChangeValue(accountId, field, value, change, out, entryTimestamp);
  }
}

function parseSocialEvents(payload) {
  const out = [];
  if (!payload || typeof payload !== 'object') return out;
  const platform = String(payload.object || '').toLowerCase() === 'instagram'
    ? 'instagram'
    : 'facebook';
  for (const entry of Array.isArray(payload.entry) ? payload.entry : []) {
    if (!entry || entry.id == null) continue;
    const accountId = String(entry.id);
    const entryTimestamp = firstProviderTimestamp(entry.time);
    parseMessagingEntry(entry, platform, accountId, out);
    const changes = Array.isArray(entry.changes) ? [...entry.changes] : [];
    // Current Instagram webhook deliveries may carry comments/mentions directly
    // as entry.field + entry.value; older/page-shaped deliveries use changes[].
    if (platform === 'instagram' && entry.field && entry.value != null) {
      changes.push({ field: entry.field, value: entry.value });
    }
    for (const change of changes) {
      if (platform === 'instagram') {
        parseInstagramChange(accountId, change, out, entryTimestamp);
      } else {
        parseFacebookChange(accountId, change, out, entryTimestamp);
      }
    }
  }
  return out;
}

// Pull leadgen events out of a Meta `page` webhook payload → [{ pageId, leadgenId, formId, adId,
// createdTime }]. Never throws (a garbage/mixed payload must not 500 the public webhook).
function parseLeadgen(payload) {
  const out = [];
  if (!payload || typeof payload !== 'object') return out;
  // A delivery signed by the separate Instagram app secret may process only
  // `object=instagram`. Never reinterpret such a payload's arbitrary changes
  // as Facebook Lead Ads work. Missing object remains compatible with older
  // Page fixtures/provider envelopes; an explicit non-Page object is rejected.
  if (payload.object != null && String(payload.object).toLowerCase() !== 'page') return out;
  const entries = Array.isArray(payload.entry) ? payload.entry : [];
  for (const entry of entries) {
    const pageId = entry && entry.id != null ? String(entry.id) : null;
    const changes = entry && Array.isArray(entry.changes) ? entry.changes : [];
    for (const ch of changes) {
      if (!ch || ch.field !== 'leadgen') continue;
      const v = ch.value || {};
      out.push({
        pageId: v.page_id != null ? String(v.page_id) : pageId,
        leadgenId: v.leadgen_id != null ? String(v.leadgen_id) : null,
        formId: v.form_id != null ? String(v.form_id) : null,
        adId: v.ad_id != null ? String(v.ad_id) : null,
        createdTime: v.created_time != null ? Number(v.created_time) : null,
      });
    }
  }
  return out;
}

function parseInstagramEvents(payload) {
  if (!payload || payload.object !== 'instagram' || !Array.isArray(payload.entry)) return [];
  const out = [];
  for (const entry of payload.entry) {
    const accountId = entry && entry.id != null ? String(entry.id) : null;
    for (const item of Array.isArray(entry && entry.messaging) ? entry.messaging : []) {
      const message = item && item.message;
      if (!message || !message.mid) continue;
      out.push({ accountId, externalId: String(message.mid), type: 'message', senderId: item.sender && String(item.sender.id), recipientId: item.recipient && String(item.recipient.id), text: message.text || null, mediaId: null, parentId: null, payload: item });
    }
    const changes = Array.isArray(entry && entry.changes) ? [...entry.changes] : [];
    if (entry && entry.field && entry.value != null) {
      changes.push({ field: entry.field, value: entry.value });
    }
    for (const change of changes) {
      if (!change || !['comments', 'live_comments', 'mentions'].includes(change.field)) continue;
      const v = change.value || {};
      const id = v.id || v.comment_id || v.media_id;
      if (!id) continue;
      const senderIdRaw = v.from && v.from.id != null
        ? v.from.id
        : v.user_id ?? v.from_id ?? null;
      out.push({ accountId, externalId: String(id), type: change.field === 'mentions' ? 'mention' : 'comment', senderId: senderIdRaw == null ? null : String(senderIdRaw), recipientId: accountId, text: v.text || null, mediaId: v.media && v.media.id ? String(v.media.id) : (v.media_id ? String(v.media_id) : null), parentId: v.parent_id ? String(v.parent_id) : null, payload: change });
    }
  }
  return out;
}

// GET /v1/webhooks/meta — Meta subscription verification. Checked against the single env
// META_VERIFY_TOKEN (the owner pastes the same token in Meta App → Webhooks config).
router.get('/', (req, res) => {
  const verifyToken = config.meta && config.meta.verifyToken;
  if (!verifyToken) return res.status(404).json({ error: 'not_configured' });
  const mode = req.query['hub.mode'];
  const token = req.query['hub.verify_token'];
  const challenge = req.query['hub.challenge'];
  if (mode === 'subscribe' && token === verifyToken && challenge != null) {
    return res.status(200).type('text/plain').send(String(challenge));
  }
  return res.status(403).json({ error: 'invalid_verify_token' });
});

// POST /v1/webhooks/meta — inbound Facebook/Instagram events (shared app). HMAC-verify, resolve the
// tenant from the account id, durably enqueue, then acknowledge; slow materialization stays off-path.
router.post('/', async (req, res) => {
  const signature = req.get('X-Hub-Signature-256') || req.get('x-hub-signature-256');
  const candidates = metaSignatureCandidates(req.rawBody, signature);
  if (!metaWebhookConfiguredForPayload(candidates, req.body)) {
    // Refuse an unverified delivery instead of acknowledging and silently losing it.
    return res.status(503).json({ error: 'meta_not_configured' });
  }
  // Observability: log EVERY delivery attempt up front so a real lead is never invisible (the prior
  // code only logged the "unlinked Page — dropped" branch — a successful enqueue produced no line,
  // making it impossible to tell "Meta didn't deliver" from "delivered + handled silently").
  logger.info(
    { hasSig: !!signature, bodyBytes: req.rawBody ? req.rawBody.length : 0 },
    '[meta-webhook] POST received',
  );
  if (!req.metaSignatureVerified
      && !metaSignatureAuthorizesPayload(candidates, req.body)) {
    return rejectInvalidSignature(req, res);
  }
  const derivedSignatureCredential = metaSignatureCredentialForPayload(candidates, req.body);
  const signatureCredential = req.metaSignatureVerified
    ? req.metaSignatureCredential
    : derivedSignatureCredential;
  // The production raw-body gate freezes the winning credential. The router's
  // defensive path derives the same value itself. Refuse any middleware drift
  // instead of letting a verified body be relabelled between those boundaries.
  if (!signatureCredential || signatureCredential !== derivedSignatureCredential) {
    return rejectInvalidSignature(req, res);
  }

  // 26-Sep-2026: WhatsApp Business Account events. Meta sends account_update (its warnings and
  // restrictions) only to the app's default callback, never to a tenant's override URL, so this is
  // where an Embedded Signup tenant's bot gets paused. Messages keep arriving on the tenant URL.
  if (String((req.body && req.body.object) || '').toLowerCase() === 'whatsapp_business_account') {
    try {
      const tenants = await whatsappAccountSignals.applyWabaAccountSignals(req.body);
      return res.json({ ok: true, whatsapp_account_tenants: tenants });
    } catch (e) {
      logger.error({ err: e.message }, '[meta-webhook] WhatsApp account signal failed - asking Meta to retry');
      return res.status(500).json({ error: 'handler_failed' });
    }
  }

  // A valid delivery must never be acknowledged as an "unlinked account" merely because a rolling
  // deployment has not installed the base routing schema yet. Meta retries 5xx responses, so fail
  // closed before parsing/resolution and let the provider redeliver after the migration completes.
  try {
    if (!(await channelConnections.routingTableReady(adminPool))) {
      logger.error('[meta-webhook] routing schema unavailable — asking Meta to retry');
      res.set('Retry-After', '60');
      return res.status(503).json({ error: 'meta_routing_not_ready' });
    }
  } catch (e) {
    logger.error({ err: e.message }, '[meta-webhook] routing readiness check failed — asking Meta to retry');
    res.set('Retry-After', '60');
    return res.status(503).json({ error: 'meta_routing_not_ready' });
  }

  try {
    const leads = parseLeadgen(req.body);
    const instagramEvents = parseInstagramEvents(req.body);
    const socialEvents = parseSocialEvents(req.body);
    // Keep the HMAC acknowledgement path bounded. A valid oversized delivery is
    // encrypted + durably spooled before the 200; it is never rejected/lost with
    // 413 merely because the inline query budget was exceeded.
    const maxItems = (config.meta && config.meta.maxLeadgenItems) || 100;
    // Treat the configured value as the first spooled batch size, not the last
    // inline size. Otherwise a batch exactly at the default 100-item boundary
    // performs 100 sequential ownership/enqueue transactions before Meta gets
    // its acknowledgement and can time out despite being "within" the cap.
    if (leads.length + socialEvents.length >= maxItems) {
      logger.warn(
        { count: leads.length + socialEvents.length, max: maxItems },
        '[meta-webhook] event batch reached inline cap; storing encrypted overflow',
      );
      try {
        const stored = await metaWebhookSpool.storeOverflow({
          rawBody: req.rawBody,
          leads,
          socialEvents,
          signatureCredential,
        });
        if (stored.receiptRedactedItems > 0) {
          logger.warn(
            { items: leads.length + socialEvents.length, redacted: stored.receiptRedactedItems },
            '[meta-webhook] overflow receipt quarantined auth/generation-ambiguous events',
          );
        }
        return res.json({
          ok: true,
          spooled: true,
          items: leads.length + socialEvents.length,
          duplicate: !!stored.duplicate,
        });
      } catch (error) {
        res.set('Retry-After', '60');
        if (metaWebhookSpool.isMigrationError(error)) {
          logger.error(
            { migration: 'migrate-meta-webhook-spool.sql' },
            '[meta-webhook] overflow spool migration missing; asking Meta to retry',
          );
          return res.status(503).json({ error: 'meta_webhook_spool_not_ready' });
        }
        logger.error(
          { errCode: error.code || error.name || 'spool_write_failed' },
          '[meta-webhook] overflow spool write failed; asking Meta to retry',
        );
        return res.status(503).json({ error: 'meta_webhook_spool_unavailable' });
      }
    }
    let enqueued = 0;
    for (const lead of leads) {
      if (!lead.pageId || !lead.leadgenId) continue;
      // eslint-disable-next-line no-await-in-loop
      const handled = await metaWebhookIngest.processLeadgen(lead, { signatureCredential });
      if (handled.status === 'unknown_account') {
        // Unknown / unclaimed Page → ack + drop (never 4xx a retryable webhook).
        logger.info({ pageId: lead.pageId }, '[meta-webhook] leadgen for an unlinked Page — dropped');
        continue;
      }
      if (handled.status === 'timestamp_missing' || handled.status === 'stale_generation'
          || handled.status === metaWebhookIngest.WEBHOOK_AUTH_DOMAIN_MISMATCH
          || handled.status === metaWebhookIngest.WEBHOOK_AUTH_DOMAIN_MISSING) {
        logger.warn(
          {
            platform: 'facebook', accountId: lead.pageId, kind: 'leadgen',
            disposition: handled.status,
          },
          '[meta-webhook] leadgen quarantined by webhook auth/connection-generation guard',
        );
        continue;
      }
      if (handled.status !== 'handled') continue;
      enqueued += 1;
      logger.info(
        { pageId: lead.pageId, leadgenId: lead.leadgenId, tenantId: handled.conn.tenantId },
        '[meta-webhook] leadgen received + enqueued ✓',
      );
    }
    let socialEnqueued = 0;
    for (const event of socialEvents) {
      // eslint-disable-next-line no-await-in-loop
      const handled = await metaWebhookIngest.processSocialEvent(event, { signatureCredential });
      if (handled.status === 'unknown_account') {
        logger.info(
          { platform: event.platform, accountId: event.accountId, kind: event.kind },
          '[meta-webhook] social event for an unlinked account — dropped',
        );
        continue;
      }
      if (handled.status === 'timestamp_missing' || handled.status === 'stale_generation'
          || handled.status === metaWebhookIngest.WEBHOOK_AUTH_DOMAIN_MISMATCH
          || handled.status === metaWebhookIngest.WEBHOOK_AUTH_DOMAIN_MISSING) {
        logger.warn(
          {
            platform: event.platform, accountId: event.accountId, kind: event.kind,
            disposition: handled.status,
          },
          '[meta-webhook] social event quarantined by webhook auth/connection-generation guard',
        );
        continue;
      }
      if (handled.enqueued) socialEnqueued += 1;
    }
    return res.json({
      ok: true,
      leads: leads.length,
      enqueued,
      instagram_events: instagramEvents.length,
      social_events: socialEvents.length,
      social_enqueued: socialEnqueued,
    });
  } catch (e) {
    logger.error({ err: e.message }, '[meta-webhook] handler failed');
    // 500 asks Meta to retry; queue uniqueness absorbs a redelivery safely.
    return res.status(500).json({ error: 'handler_failed' });
  }
});

module.exports = router;
module.exports.hmacJsonGate = hmacJsonGate;
module.exports.metaSignatureCandidates = metaSignatureCandidates;
module.exports.metaSignatureAuthorizesPayload = metaSignatureAuthorizesPayload;
module.exports.metaSignatureCredentialForPayload = metaSignatureCredentialForPayload;
module.exports.enqueueLeadgen = metaWebhookIngest.enqueueLeadgen; // ownership-freeze unit tests
module.exports.parseLeadgen = parseLeadgen; // exported for unit tests
module.exports.parseInstagramEvents = parseInstagramEvents;
module.exports.parseSocialEvents = parseSocialEvents;
