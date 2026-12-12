'use strict';
// Strip known secrets (tenant access tokens, app secrets) out of text that may reach a log line or
// an API response — Meta's error messages can echo a malformed token verbatim.
function redactSecrets(text, secrets = []) {
  let out = String(text || '');
  for (const secret of secrets) {
    if (typeof secret === 'string' && secret.length >= 8) out = out.split(secret).join('[redacted]');
  }
  return out;
}

module.exports = { redactSecrets };
