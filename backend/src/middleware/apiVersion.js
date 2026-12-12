'use strict';
// ============================================================================
// API version negotiation (Day 138 · Sprint 28). Parses the Anvatrix-Api-Version request header
// and resolves req.apiVersion to a PUBLISHED version: absent → LATEST (existing clients are
// unaffected); present + published → that version; present + UNpublished → 400 (fail fast — never
// serve a silently-wrong shape for a version we don't support). The resolved version is echoed
// back as a response header so a client can confirm what representation it received. Handlers opt
// into transforms via services/apiVersions.applyVersion(req, resource, payload).
// ============================================================================
const { isKnown, LATEST, VERSIONS } = require('../services/apiVersions');

const HEADER = 'anvatrix-api-version'; // node lowercases incoming header names

function apiVersion(req, res, next) {
  const raw = req.headers[HEADER];
  const requested = Array.isArray(raw) ? raw[0] : raw;
  if (requested && String(requested).trim()) {
    const v = String(requested).trim();
    if (!isKnown(v)) {
      return res.status(400).json({ error: 'unsupported_api_version', requested: v, supported: VERSIONS });
    }
    req.apiVersion = v;
    req.apiVersionExplicit = true;
  } else {
    req.apiVersion = LATEST;
    req.apiVersionExplicit = false;
  }
  res.setHeader('Anvatrix-Api-Version', req.apiVersion);
  return next();
}

module.exports = { apiVersion, HEADER };
