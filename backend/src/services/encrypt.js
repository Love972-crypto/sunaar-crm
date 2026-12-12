'use strict';
// ============================================================================
// AES-256-GCM authenticated encryption for per-tenant SECRETS stored in the DB
// (e.g. WhatsApp BSP API key + webhook secret in tenant_comms_config). §7.6, Day 71.
//
// Key: config.dbEncryptionKey (DB_ENCRYPTION_KEY) — 32 bytes as 64 hex chars. Generate:
//   node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
//
// Packed ciphertext format: "<iv hex>:<authTag hex>:<ciphertext hex>" (one TEXT column).
// GCM gives us confidentiality + integrity (auth tag) — a tampered ciphertext fails decrypt.
//
// 🔴 If the key is unset/invalid, encrypt()/decrypt() THROW — we NEVER silently store or read
// plaintext. The key is only needed once a tenant actually configures a BSP; the rest of the
// app boots fine without it (the WhatsApp config row simply stays NULL until then).
// ============================================================================
const crypto = require('crypto');
const { config } = require('../config');

const ALGO = 'aes-256-gcm';
const IV_BYTES = 12; // 96-bit nonce — the GCM standard.

function keyBuf() {
  const k = config.dbEncryptionKey;
  if (!k) throw new Error('DB_ENCRYPTION_KEY is not set — cannot encrypt/decrypt secrets');
  const buf = Buffer.from(k, 'hex');
  if (buf.length !== 32) {
    throw new Error('DB_ENCRYPTION_KEY must be 32 bytes (64 hex chars)');
  }
  return buf;
}

/** True when a valid 32-byte key is configured (so callers can gate gracefully). */
function isConfigured() {
  try {
    keyBuf();
    return true;
  } catch (_) {
    return false;
  }
}

/** Encrypt a UTF-8 string → "iv:tag:ciphertext" (all hex). null/undefined passes through as null. */
function encrypt(plaintext) {
  if (plaintext == null) return null;
  const iv = crypto.randomBytes(IV_BYTES);
  const cipher = crypto.createCipheriv(ALGO, keyBuf(), iv);
  const ct = Buffer.concat([cipher.update(String(plaintext), 'utf8'), cipher.final()]);
  const tag = cipher.getAuthTag();
  return `${iv.toString('hex')}:${tag.toString('hex')}:${ct.toString('hex')}`;
}

/** Reverse encrypt(). Throws on a malformed or tampered ciphertext. null passes through as null. */
function decrypt(packed) {
  if (packed == null) return null;
  const parts = String(packed).split(':');
  if (parts.length !== 3 || !parts[0] || !parts[1] || !parts[2]) {
    throw new Error('malformed ciphertext (expected iv:tag:ciphertext)');
  }
  const [ivHex, tagHex, ctHex] = parts;
  const decipher = crypto.createDecipheriv(ALGO, keyBuf(), Buffer.from(ivHex, 'hex'));
  decipher.setAuthTag(Buffer.from(tagHex, 'hex'));
  return Buffer.concat([decipher.update(Buffer.from(ctHex, 'hex')), decipher.final()]).toString('utf8');
}

module.exports = { encrypt, decrypt, isConfigured };
