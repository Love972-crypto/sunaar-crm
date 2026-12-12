// TOTP (RFC 6238) helpers for mandatory platform 2FA, wrapping otplib v13.
//
// otplib v13 is a ground-up rewrite — NOT the v12 `authenticator` API. Key points:
//  • The top-level functional API (generateSecret / generateURI / verifySync)
//    defaults its crypto plugin to noble and base32 to scure, so no plugin wiring
//    is needed here.
//  • verifySync() returns a DISCRIMINATED UNION { valid:true, delta, ... } |
//    { valid:false } — the object is ALWAYS truthy, so we must read `.valid`,
//    never `if (verifySync(...))`.
//  • epochTolerance is in SECONDS (not v12 "steps"). 30 is otplib's own
//    recommended "standard" value — accepts ~1 period of clock drift either way.
const crypto = require('crypto');
const { generateSecret, generateURI, verifySync } = require('otplib');
const { sha256 } = require('./tokens');

// Shown as the account issuer inside Google Authenticator / Authy etc.
const ISSUER = 'Anvatrix Platform';
const EPOCH_TOLERANCE_SECONDS = 30;
const RECOVERY_CODE_COUNT = 10;

// A fresh Base32 secret (20 random bytes, RFC 4226 recommended length).
function newTotpSecret() {
  return generateSecret({ length: 20 });
}

// otpauth:// URI for the QR code the platform user scans during enrollment.
// `accountLabel` is the human identifier shown in the authenticator (the email).
function totpKeyUri(secret, accountLabel) {
  return generateURI({
    strategy: 'totp',
    issuer: ISSUER,
    label: accountLabel,
    secret,
    algorithm: 'sha1',
    digits: 6,
    period: 30,
  });
}

// Verify a 6-digit code against the stored secret. Returns a plain boolean.
// Pre-validates shape (otplib throws on malformed tokens) and reads `.valid`.
function verifyTotp(token, secret) {
  if (!token || !secret) return false;
  const clean = String(token).replace(/\D/g, '');
  if (clean.length !== 6) return false;
  try {
    const result = verifySync({ secret, token: clean, epochTolerance: EPOCH_TOLERANCE_SECONDS });
    return result.valid === true;
  } catch {
    return false;
  }
}

// Canonical form for a recovery code: lowercase, alphanumerics only. Makes the
// stored hash insensitive to the display dash, spaces, or case the user types.
function canonRecovery(code) {
  return String(code || '').toLowerCase().replace(/[^a-z0-9]/g, '');
}

function hashRecoveryCode(code) {
  return sha256(canonRecovery(code));
}

// One-time recovery codes for when the authenticator device is lost. The plaintext
// (dashed, for readability) is shown to the user EXACTLY ONCE at enable time; only
// the SHA-256 hashes are persisted in platform_users.recovery_codes.
function generateRecoveryCodes(n = RECOVERY_CODE_COUNT) {
  const plain = [];
  const hashes = [];
  for (let i = 0; i < n; i += 1) {
    const raw = crypto.randomBytes(5).toString('hex'); // 10 lowercase hex chars
    plain.push(`${raw.slice(0, 5)}-${raw.slice(5)}`); // display form: xxxxx-xxxxx
    hashes.push(sha256(raw)); // raw is already canonical → matches hashRecoveryCode
  }
  return { plain, hashes };
}

module.exports = {
  ISSUER,
  newTotpSecret,
  totpKeyUri,
  verifyTotp,
  hashRecoveryCode,
  generateRecoveryCodes,
};
