'use strict';

const assert = require('node:assert/strict');
const { describe, it } = require('node:test');
const QRCode = require('qrcode');

const { renderAssetLabels } = require('../src/services/assetLabels');

describe('asset label PDF', () => {
  it('encodes only the opaque asset UUID in the QR payload', async () => {
    const original = QRCode.toBuffer;
    const payloads = [];
    QRCode.toBuffer = async (payload, options) => {
      payloads.push({ payload, options });
      return original(payload, options);
    };
    try {
      const pdf = await renderAssetLabels({
        companyName: 'Acme India',
        assets: [{
          id: '11111111-1111-4111-8111-111111111111',
          asset_code: 'LAP-0001',
          asset_type_name: 'Laptop',
          serial_number: 'must-never-be-read',
        }],
      });
      assert.equal(pdf.subarray(0, 4).toString(), '%PDF');
      assert.deepEqual(payloads.map((entry) => entry.payload), [
        'anvatrix:asset:11111111-1111-4111-8111-111111111111',
      ]);
      assert.equal(payloads[0].options.errorCorrectionLevel, 'M');
    } finally {
      QRCode.toBuffer = original;
    }
  });

  it('rejects an empty selection', async () => {
    await assert.rejects(
      renderAssetLabels({ companyName: 'Acme', assets: [] }),
      /no_assets/,
    );
  });
});
