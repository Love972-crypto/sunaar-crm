// Firebase Admin SDK for FCM push notifications (push only — no Auth/Firestore).
// Lazily initializes one shared instance from the service-account JSON.
const fs = require('fs');
const path = require('path');
const admin = require('firebase-admin');
const { config } = require('./config');
const logger = require('./logger');

let initialized = false;
const DEAD_TOKEN_CODES = new Set([
  'messaging/registration-token-not-registered',
  'messaging/invalid-registration-token',
  'messaging/invalid-argument',
]);

function init() {
  if (initialized) return admin;

  const credPath = config.firebase.serviceAccountPath;
  if (!credPath) throw new Error('FIREBASE_SERVICE_ACCOUNT_PATH is not set');

  // Resolve relative to the backend root (this file lives in src/).
  const absolute = path.isAbsolute(credPath)
    ? credPath
    : path.resolve(__dirname, '..', credPath);
  if (!fs.existsSync(absolute)) {
    throw new Error(`Firebase service account not found at ${absolute}`);
  }

  const serviceAccount = JSON.parse(fs.readFileSync(absolute, 'utf8'));
  admin.initializeApp({
    credential: admin.credential.cert(serviceAccount),
    projectId: serviceAccount.project_id || config.firebase.projectId,
  });
  initialized = true;
  logger.info({ project: serviceAccount.project_id }, '[fcm] Firebase Admin SDK ready');
  return admin;
}

function stringifyData(data = {}) {
  return Object.fromEntries(Object.entries(data).map(([k, v]) => [k, String(v)]));
}

function buildPushMessage({ title, body, data = {} }) {
  const stringified = stringifyData(data);
  const tag = stringified.task_id || stringified.customer_id || stringified.type;
  const webNotification = {
    title,
    body,
  };
  if (tag) webNotification.tag = tag;

  return {
    notification: { title, body },
    data: stringified,
    android: {
      priority: 'high',
      notification: {
        sound: 'default',
        channelId: 'anvatrix_default',
      },
    },
    apns: {
      headers: { 'apns-priority': '10' },
      payload: { aps: { sound: 'default' } },
    },
    webpush: {
      headers: { Urgency: 'high' },
      notification: webNotification,
    },
  };
}

function isDeadTokenError(err) {
  return Boolean(err && DEAD_TOKEN_CODES.has(err.code));
}

// Send to one token. Returns the FCM message id on success, or null for a soft
// failure (dead/invalid token — caller should drop it from device_tokens).
async function sendToToken({ token, title, body, data = {} }) {
  const messaging = init().messaging();
  try {
    return await messaging.send({
      token,
      ...buildPushMessage({ title, body, data }),
    });
  } catch (err) {
    if (isDeadTokenError(err)) {
      logger.warn({ code: err.code }, '[fcm] dead token — caller should remove');
      return null;
    }
    throw err;
  }
}

// Data-ONLY message: no `notification` key anywhere, so Android delivers it silently to
// the app's background handler instead of posting a system notification. High priority
// grants the short Doze execution window the native sync nudge needs; the TTL lets a
// stale nudge die undelivered instead of waking a phone hours later for nothing.
function buildDataMessage({ data = {}, ttlSeconds = 600 }) {
  return {
    data: stringifyData(data),
    android: {
      priority: 'high',
      // firebase-admin validates AndroidConfig.ttl as a NUMBER of milliseconds and
      // converts to the "Ns" wire string itself — a pre-formatted string fails
      // validateMessage and every send dies client-side as invalid-payload.
      ttl: Math.max(0, Math.trunc(ttlSeconds)) * 1000,
    },
  };
}

// Silent-data variant of sendToTokens: same 500-chunking and dead-token collection,
// but the payload is data-only (see buildDataMessage). Never posts a visible notification.
async function sendDataToTokens({ tokens, data = {}, ttlSeconds = 600 }) {
  if (!Array.isArray(tokens) || tokens.length === 0) return { success: 0, failure: 0, dead: [] };
  const messaging = init().messaging();
  const message = buildDataMessage({ data, ttlSeconds });

  let success = 0;
  let failure = 0;
  const dead = [];
  for (let i = 0; i < tokens.length; i += 500) {
    const chunk = tokens.slice(i, i + 500);
    const resp = await messaging.sendEachForMulticast({
      tokens: chunk,
      ...message,
    });
    success += resp.successCount;
    failure += resp.failureCount;
    resp.responses.forEach((r, idx) => {
      if (
        !r.success &&
        r.error &&
        isDeadTokenError(r.error)
      ) {
        dead.push(chunk[idx]);
      }
    });
  }
  return { success, failure, dead };
}

// Send the same notification to many tokens (chunks of 500, FCM's limit).
// Returns { success, failure, dead[] } so callers can prune dead tokens.
async function sendToTokens({ tokens, title, body, data = {} }) {
  if (!Array.isArray(tokens) || tokens.length === 0) return { success: 0, failure: 0, dead: [] };
  const messaging = init().messaging();
  const message = buildPushMessage({ title, body, data });

  let success = 0;
  let failure = 0;
  const dead = [];
  for (let i = 0; i < tokens.length; i += 500) {
    const chunk = tokens.slice(i, i + 500);
    const resp = await messaging.sendEachForMulticast({
      tokens: chunk,
      ...message,
    });
    success += resp.successCount;
    failure += resp.failureCount;
    resp.responses.forEach((r, idx) => {
      if (
        !r.success &&
        r.error &&
        isDeadTokenError(r.error)
      ) {
        dead.push(chunk[idx]);
      }
    });
  }
  return { success, failure, dead };
}

module.exports = { init, sendToToken, sendToTokens, sendDataToTokens, buildDataMessage };
