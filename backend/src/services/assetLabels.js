'use strict';

const PDFDocument = require('pdfkit');
const QRCode = require('qrcode');

const PAGE_MARGIN = 32;
const GAP = 12;
const COLS = 2;
const ROWS = 5;

function text(value, fallback = '') {
  const normalized = String(value == null ? '' : value).trim();
  return normalized || fallback;
}

/**
 * Render printable A4 asset labels. Only the approved display fields and the
 * opaque record UUID enter the document; serial/IMEI/custom values never do.
 */
async function renderAssetLabels({ companyName, assets }) {
  const rows = Array.isArray(assets) ? assets : [];
  if (rows.length === 0) throw new Error('no_assets');

  const doc = new PDFDocument({
    size: 'A4',
    margin: PAGE_MARGIN,
    autoFirstPage: false,
    info: {
      Title: 'Asset labels',
      Author: text(companyName, 'Anvatrix'),
      Subject: 'Company asset identification labels',
    },
  });
  const chunks = [];
  doc.on('data', (chunk) => chunks.push(chunk));
  const done = new Promise((resolve, reject) => {
    doc.on('end', () => resolve(Buffer.concat(chunks)));
    doc.on('error', reject);
  });

  const pageWidth = 595.28;
  const pageHeight = 841.89;
  const usableWidth = pageWidth - PAGE_MARGIN * 2;
  const usableHeight = pageHeight - PAGE_MARGIN * 2;
  const labelWidth = (usableWidth - GAP * (COLS - 1)) / COLS;
  const labelHeight = (usableHeight - GAP * (ROWS - 1)) / ROWS;

  for (let index = 0; index < rows.length; index += 1) {
    if (index % (COLS * ROWS) === 0) doc.addPage();
    const slot = index % (COLS * ROWS);
    const col = slot % COLS;
    const row = Math.floor(slot / COLS);
    const x = PAGE_MARGIN + col * (labelWidth + GAP);
    const y = PAGE_MARGIN + row * (labelHeight + GAP);
    const asset = rows[index];
    const payload = `anvatrix:asset:${asset.id}`;
    // eslint-disable-next-line no-await-in-loop
    const qr = await QRCode.toBuffer(payload, {
      type: 'png',
      errorCorrectionLevel: 'M',
      margin: 1,
      width: 180,
      color: { dark: '#111827', light: '#FFFFFF' },
    });

    doc
      .save()
      .roundedRect(x, y, labelWidth, labelHeight, 10)
      .lineWidth(0.8)
      .strokeColor('#CBD5E1')
      .fillAndStroke('#FFFFFF', '#CBD5E1');

    const qrSize = Math.min(92, labelHeight - 24);
    doc.image(qr, x + 12, y + (labelHeight - qrSize) / 2, {
      width: qrSize,
      height: qrSize,
    });
    const tx = x + 12 + qrSize + 12;
    const tw = labelWidth - (tx - x) - 12;
    doc
      .fillColor('#475569')
      .font('Helvetica-Bold')
      .fontSize(8)
      .text(text(companyName, 'Company asset').toUpperCase(), tx, y + 18, {
        width: tw,
        height: 22,
        ellipsis: true,
      });
    doc
      .fillColor('#0F172A')
      .font('Helvetica-Bold')
      .fontSize(13)
      .text(text(asset.asset_code, 'Asset'), tx, y + 47, {
        width: tw,
        height: 33,
        ellipsis: true,
      });
    doc
      .fillColor('#64748B')
      .font('Helvetica')
      .fontSize(9)
      .text(text(asset.asset_type_name, 'Asset'), tx, y + 83, {
        width: tw,
        height: 28,
        ellipsis: true,
      });
    doc.restore();
  }

  doc.end();
  return done;
}

module.exports = { renderAssetLabels };
