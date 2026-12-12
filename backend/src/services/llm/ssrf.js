'use strict';
// ============================================================================
// Tenant-supplied LLM endpoints (Ollama / LM Studio / vLLM / any OpenAI-compatible server) are
// untrusted URLs our VPS will connect to. Rules:
//   • https only, public IP only (reuses the automation webhook guard: loopback / RFC1918 / link-local /
//     metadata / CGNAT / IPv4-mapped IPv6 all blocked, DNS resolved and every address screened).
//   • http and private hosts are allowed ONLY when AI_ALLOW_PRIVATE_LLM_HOSTS=true — for self-hosted
//     deployments where the CRM and the model run on the same network. Never on the SaaS VPS.
//   • No credentials in the URL, no fragments, bounded length.
// Known cloud providers use fixed base URLs (not tenant-editable) and skip this entirely.
// ============================================================================
const dns = require('node:dns').promises;
const net = require('node:net');
const { config } = require('../../config');
const { isBlockedIp } = require('../actionExecutor');

function bareHost(u) {
  return u.hostname.startsWith('[') && u.hostname.endsWith(']') ? u.hostname.slice(1, -1) : u.hostname;
}

// Synchronous write-time screen → error code or null.
function baseUrlError(rawUrl) {
  if (typeof rawUrl !== 'string' || rawUrl.length > 512) return 'llm_invalid_url';
  let u;
  try { u = new URL(rawUrl); } catch { return 'llm_invalid_url'; }
  if (u.username || u.password) return 'llm_url_credentials_not_allowed';
  if (u.hash) return 'llm_invalid_url';
  const allowPrivate = config.ai.allowPrivateHosts;
  if (u.protocol !== 'https:' && !(allowPrivate && u.protocol === 'http:')) return 'llm_url_must_be_https';
  const host = bareHost(u);
  if (!allowPrivate && net.isIP(host) && isBlockedIp(host)) return 'llm_private_address_blocked';
  if (!allowPrivate && /^(localhost|.*\.local|.*\.internal)$/i.test(host)) return 'llm_private_address_blocked';
  return null;
}

// Run-time check before every call: DNS-resolve and screen every address (fails closed).
async function assertSafeBaseUrl(rawUrl) {
  const code = baseUrlError(rawUrl);
  if (code) { const e = new Error(code); e.code = code; throw e; }
  if (config.ai.allowPrivateHosts) return;
  const u = new URL(rawUrl);
  const host = bareHost(u);
  if (net.isIP(host)) return; // literal already screened
  let addrs;
  try { addrs = await dns.lookup(host, { all: true }); } catch { const e = new Error('llm_dns_unresolved'); e.code = e.message; throw e; }
  if (!addrs.length) { const e = new Error('llm_dns_unresolved'); e.code = e.message; throw e; }
  for (const a of addrs) {
    if (isBlockedIp(a.address)) { const e = new Error('llm_resolves_to_private_address'); e.code = e.message; throw e; }
  }
}

module.exports = { baseUrlError, assertSafeBaseUrl };
