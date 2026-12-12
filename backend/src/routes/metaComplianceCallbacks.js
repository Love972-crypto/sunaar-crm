'use strict';

const express = require('express');
const logger = require('../logger');
const metaCompliance = require('../services/metaCompliance');

function createRouter(compliance = metaCompliance) {
  const router = express.Router();

  function verifiedUserRef(req) {
    const signedRequest = req.body && req.body.signed_request;
    const { userId } = compliance.parseSignedRequest(signedRequest);
    return compliance.metaUserRef(userId);
  }

  function fail(error, res, label) {
    const status = error && Number.isInteger(error.status) ? error.status : 503;
    const code = error && error.code ? error.code : 'meta_compliance_unavailable';
    if (status >= 500) {
      res.set('Retry-After', '60');
      logger.error({ err: error && error.message }, `[meta-compliance] ${label} failed`);
    } else {
      logger.warn({ code }, `[meta-compliance] ${label} rejected`);
    }
    return res.status(status).json({ error: code });
  }

  router.post('/deauthorize', async (req, res) => {
    res.set({ 'Cache-Control': 'no-store', Pragma: 'no-cache' });
    try {
      const userRef = verifiedUserRef(req);
      await compliance.deauthorizeByUserRef(userRef);
      // Do not reveal tenant/account matches to this public endpoint.
      return res.json({ ok: true });
    } catch (error) {
      return fail(error, res, 'deauthorization');
    }
  });

  router.post('/data-deletion', async (req, res) => {
    res.set({ 'Cache-Control': 'no-store', Pragma: 'no-cache' });
    try {
      const userRef = verifiedUserRef(req);
      await compliance.deleteDataByUserRef(userRef);
      const confirmationCode = compliance.issueDeletionConfirmation();
      return res.json({
        url: compliance.deletionStatusUrl(confirmationCode),
        confirmation_code: confirmationCode,
      });
    } catch (error) {
      return fail(error, res, 'data deletion');
    }
  });

  router.get('/data-deletion/status', (req, res) => {
    res.set({ 'Cache-Control': 'no-store', Pragma: 'no-cache' });
    const code = req.query && typeof req.query.code === 'string' ? req.query.code : '';
    if (!compliance.verifyDeletionConfirmation(code)) {
      return res.status(404).json({ error: 'not_found' });
    }
    return res.json({ status: 'completed' });
  });

  return router;
}

module.exports = createRouter();
module.exports.createRouter = createRouter;
