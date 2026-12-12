'use strict';
// ============================================================================
// Filing-grade payslip PDF (HRMS Phase 3 · Day 8 · §2.6 / M-PAYSLIP-1) via pdfkit
// (pure-JS, no headless browser). Renders to a Buffer so the caller can store it in
// the PRIVATE R2 bucket (a payslip is salary PII — never the public bucket).
//
// IMMUTABILITY (D8.2 / L-IMMUT-1): this renderer reads ONLY from the persisted
// payroll_run_line columns + its frozen `snapshot` (+ live statutory IDs off the
// employee, which are stable identifiers, not money). It NEVER recomputes — a group
// edited after finalize cannot change a rendered payslip.
//
// MONEY (M-MONEY-1): the payslip keeps EXACT grouped rupees. The standard PDF font
// (Helvetica) has no ₹ glyph, so money is "Rs. 1,23,456.78" (en-IN grouping) — always
// renders, no font embedding (mirrors services/invoicePdf.js).
//
// FILING-GRADE (D8.1): shows statutory IDs (UAN, PF A/C, ESIC IP, PAN), days paid/LOP,
// the earnings-by-head breakup, employee + employer PF/ESI, PT, penalties, TDS (0/manual),
// and Net Payable = Gross Earnings − Total Deductions.
// ============================================================================
const PDFDocument = require('pdfkit');

const INDIGO = '#4B39EF';
const INK = '#14181B';
const MUTED = '#57636C';
const LINE = '#DBE2EA';
const WASH = '#F1F4F8';
const POSITIVE = '#16A34A';

// rupees (a NUMERIC(15,2) — node-pg returns it as a string) → "Rs. 1,23,456.78".
const money = (rupees) =>
  'Rs. ' +
  (Number(rupees || 0)).toLocaleString('en-IN', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });

const num = (v) => Number(v || 0);

// Month label for a 'YYYY-MM' or a period_start 'YYYY-MM-DD'.
function monthLabel(periodStart, periodEnd) {
  if (!periodStart) return '—';
  const d = new Date(`${String(periodStart).slice(0, 10)}T00:00:00Z`);
  if (Number.isNaN(d.getTime())) return String(periodStart);
  const m = d.toLocaleDateString('en-IN', { month: 'long', year: 'numeric', timeZone: 'Asia/Kolkata' });
  return m;
}

const fmtDate = (d) => {
  if (!d) return '—';
  const dt = d instanceof Date ? d : new Date(d);
  if (Number.isNaN(dt.getTime())) return String(d);
  return dt.toLocaleDateString('en-IN', {
    day: '2-digit', month: 'short', year: 'numeric', timeZone: 'Asia/Kolkata',
  });
};

/**
 * Render ONE payslip to a Buffer.
 *
 * @param {object} o
 * @param {object} o.line     a payroll_run_lines row (PERSISTED money columns + JSONB `snapshot`).
 * @param {object} o.run      the parent run { period_start, period_end, status, finalized_at, paid_at }.
 * @param {object} o.employee live employee identity { name, emp_code, uan_no, pf_account_no, esic_ip_no,
 *                            pan_no, designation?, branch_name? } — IDs are stable identifiers, not money.
 * @param {object} o.template tenants.settings.payslip_template { company_name, address, contact, logo_url? }.
 * @returns {Promise<Buffer>}
 */
/**
 * The printed DEDUCTIONS ledger and its total.
 *
 * Q-015 — every amount the payroll run subtracts from gross MUST appear here, because the
 * document prints `Net Payable` under a heading that reads *(Gross - Deductions)*. The loan
 * installment was missing: `payrollRun.js:744-746` computes
 * `totalDeductions = deductionsBeforeLoan + loanRecoveryFinal` and
 * `net_payable = grossEarnings - totalDeductions`, so a recovered installment reduced the
 * employee's pay while appearing nowhere on their payslip. On any run with a loan recovery the
 * document did not add up and the shortfall was unexplained.
 *
 * The invariant this function has to hold, and which `payslipDeductionLedger.test.js` asserts:
 *   gross_earnings - total === net_payable
 *
 * @param {object} line  a payroll_run_lines row
 * @param {object} snap  the run's settings snapshot (only `tds_mode` is read)
 * @returns {{rows: Array<[string, string]>, total: number}}
 */
function deductionLedger(line, snap = {}) {
  const tdsMode = snap.tds_mode || 'manual';
  const rows = [
    ['EPF (employee)', money(line.epf)],
    ['ESI (employee)', money(line.esi)],
    ['Professional Tax', money(line.pt)],
    [`TDS (${tdsMode})`, money(line.tds)],
  ];
  if (num(line.penalties) !== 0) rows.push(['Penalties / fines', money(line.penalties)]);
  if (num(line.other_deductions) !== 0) rows.push(['Other deductions', money(line.other_deductions)]);
  // Same label the payroll preview prints (process_payroll_page.dart:2134, :2523), so the
  // employee reads one name for one thing.
  if (num(line.loan_recovery) !== 0) rows.push(['Loan recovery (EMI)', money(line.loan_recovery)]);

  const total =
    num(line.epf) + num(line.esi) + num(line.pt) + num(line.tds)
    + num(line.penalties) + num(line.other_deductions) + num(line.loan_recovery);
  return { rows, total };
}

function renderPayslip({ line, run, employee, template } = {}) {
  return new Promise((resolve, reject) => {
    // Pin the PDF's metadata CreationDate to the run's finalize instant (fallback: period_end).
    // pdfkit otherwise stamps `new Date()` into the info dict, which breaks the D8.2 frozen-PDF
    // guarantee — a re-generate must be byte-identical, and a live timestamp differs every render.
    const finalizedAt = run && run.finalized_at ? new Date(run.finalized_at) : null;
    const periodEnd = run && run.period_end ? new Date(`${String(run.period_end).slice(0, 10)}T00:00:00Z`) : null;
    const pinned = finalizedAt && !Number.isNaN(finalizedAt.getTime()) ? finalizedAt
      : periodEnd && !Number.isNaN(periodEnd.getTime()) ? periodEnd
      : new Date(0);
    const doc = new PDFDocument({ size: 'A4', margin: 48, info: { CreationDate: pinned } });
    const chunks = [];
    doc.on('data', (c) => chunks.push(c));
    doc.on('end', () => resolve(Buffer.concat(chunks)));
    doc.on('error', reject);
    try {
      _draw(doc, {
        line: line || {},
        run: run || {},
        employee: employee || {},
        template: template || {},
      });
      doc.end();
    } catch (e) {
      reject(e);
    }
  });
}

function _draw(doc, { line, run, employee, template }) {
  const left = doc.page.margins.left;
  const right = doc.page.width - doc.page.margins.right;
  const width = right - left;
  const snap = (line.snapshot && typeof line.snapshot === 'object') ? line.snapshot : {};
  const employer = (snap.employer && typeof snap.employer === 'object') ? snap.employer : {};

  // ── Masthead — tenant payslip-template (company name/address) ────────────────
  doc.fillColor(INDIGO).font('Helvetica-Bold').fontSize(20)
    .text(template.company_name || 'Anvatrix', left, 48, { width: width - 180 });
  doc.fillColor(MUTED).font('Helvetica').fontSize(9)
    .text([template.address, template.contact].filter(Boolean).join('  ·  ') || 'AI CRM + HRMS',
      left, 72, { width: width - 180 });
  doc.fillColor(INK).font('Helvetica-Bold').fontSize(15)
    .text('PAYSLIP', left, 50, { width, align: 'right' });
  doc.fillColor(MUTED).font('Helvetica').fontSize(10)
    .text(monthLabel(run.period_start, run.period_end), left, 70, { width, align: 'right' });

  doc.moveTo(left, 96).lineTo(right, 96).strokeColor(LINE).lineWidth(1).stroke();

  // ── Employee + statutory identity cards (live IDs — D8.1) ─────────────────────
  let y = 110;
  const colW = (width - 16) / 2;
  _idCard(doc, left, y, colW, 'Employee', [
    ['Name', employee.name || '—'],
    ['Employee code', employee.emp_code || '—'],
    employee.designation ? ['Designation', employee.designation] : null,
    employee.branch_name ? ['Branch', employee.branch_name] : null,
    ['Pay period', `${fmtDate(run.period_start)} — ${fmtDate(run.period_end)}`],
  ].filter(Boolean));
  _idCard(doc, left + colW + 16, y, colW, 'Statutory identifiers', [
    ['UAN', employee.uan_no || '—'],
    ['PF A/C No.', employee.pf_account_no || '—'],
    ['ESIC IP No.', employee.esic_ip_no || '—'],
    ['PAN', employee.pan_no || '—'],
  ]);

  // ── Attendance / days paid + LOP (D8.1) ──────────────────────────────────────
  y += 132;
  const lopDays = num(line.unpaid_days);
  const daysCells = [
    ['Paid days', String(num(line.paid_days))],
    ['Full days', String(num(line.full_days))],
    ['Half days', String(num(line.half_days))],
    ['Weekly offs', String(num(line.off_days))],
    ['Paid leave', String(num(line.paid_leave_days))],
    ['LOP (unpaid)', String(lopDays)],
  ];
  doc.rect(left, y, width, 44).fillAndStroke(WASH, LINE);
  const cellW = width / daysCells.length;
  daysCells.forEach((c, i) => {
    const cx = left + i * cellW;
    doc.fillColor(MUTED).font('Helvetica').fontSize(8).text(c[0], cx + 8, y + 8, { width: cellW - 12 });
    doc.fillColor(INK).font('Helvetica-Bold').fontSize(13).text(c[1], cx + 8, y + 22, { width: cellW - 12 });
  });

  // ── Earnings / Deductions two-column ledger ──────────────────────────────────
  y += 60;
  const gap = 16;
  const half = (width - gap) / 2;

  // EARNINGS — earned heads breakup (snapshot) then other earnings / OT / extras.
  const heads = Array.isArray(snap.heads) ? snap.heads : [];
  const earnRows = [];
  if (heads.length) {
    for (const h of heads) earnRows.push([h.name || h.key || 'Head', money(h.amount_earned)]);
  } else {
    earnRows.push(['Earned wages', money(line.earned_wages)]);
  }
  if (num(line.other_earnings) !== 0) earnRows.push(['Other earnings', money(line.other_earnings)]);
  if (num(line.overtime) !== 0) earnRows.push(['Overtime', money(line.overtime)]);
  if (num(line.extras) !== 0) earnRows.push(['Extras', money(line.extras)]);

  // DEDUCTIONS — see deductionLedger(); it is exported so the arithmetic can be tested
  // without rendering a PDF.
  const { rows: dedRows, total: totalDeductions } = deductionLedger(line, snap);

  const earnBottom = _ledger(doc, left, y, half, 'EARNINGS', earnRows, 'Gross Earnings', money(line.gross_earnings));
  const dedBottom = _ledger(doc, left + half + gap, y, half, 'DEDUCTIONS', dedRows, 'Total Deductions',
    money(totalDeductions.toFixed(2)));

  // ── Net Payable headline (Gross − Deductions) ────────────────────────────────
  y = Math.max(earnBottom, dedBottom) + 14;
  doc.rect(left, y, width, 40).fillAndStroke(WASH, INDIGO);
  doc.fillColor(INK).font('Helvetica-Bold').fontSize(12)
    .text('Net Payable', left + 14, y + 13, { width: width / 2 });
  doc.fillColor(INDIGO).font('Helvetica-Bold').fontSize(16)
    .text(money(line.net_payable), left + width / 2, y + 11, { width: width / 2 - 14, align: 'right' });
  y += 50;

  // ── Employer-side contributions (statutory record — NOT deducted from the employee) ──
  doc.fillColor(MUTED).font('Helvetica-Bold').fontSize(9)
    .text('EMPLOYER CONTRIBUTIONS (not deducted from net)', left, y);
  y += 16;
  const empRows = [
    ['EPF (employer)', money(employer.epf)],
    ['EPS (pension)', money(employer.eps)],
    ['EDLI', money(employer.edli)],
    ['ESI (employer)', money(employer.esi)],
  ];
  const ecW = width / empRows.length;
  doc.rect(left, y, width, 38).fillAndStroke('#FFFFFF', LINE);
  empRows.forEach((c, i) => {
    const cx = left + i * ecW;
    doc.fillColor(MUTED).font('Helvetica').fontSize(8).text(c[0], cx + 8, y + 7, { width: ecW - 12 });
    doc.fillColor(POSITIVE).font('Helvetica-Bold').fontSize(10).text(c[1], cx + 8, y + 20, { width: ecW - 12 });
  });

  // ── Footer — formula + "system-generated, no signature" (§2.6) ───────────────
  const fy = doc.page.height - doc.page.margins.bottom - 44;
  doc.moveTo(left, fy).lineTo(right, fy).strokeColor(LINE).lineWidth(0.5).stroke();
  doc.fillColor(MUTED).font('Helvetica').fontSize(8)
    .text('Net Payable = Gross Earnings - Total Deductions.', left, fy + 8, { width, align: 'center' });
  doc.fillColor(MUTED).font('Helvetica').fontSize(8)
    .text('This is a system-generated payslip and does not require a signature.', left, fy + 20, { width, align: 'center' });
}

// A label/value identity card with a heading.
function _idCard(doc, x, y, w, heading, rows) {
  const h = 124;
  doc.rect(x, y, w, h).fillAndStroke(WASH, LINE);
  doc.fillColor(MUTED).font('Helvetica-Bold').fontSize(8).text(heading.toUpperCase(), x + 10, y + 8, { width: w - 20 });
  let ly = y + 24;
  for (const [label, value] of rows) {
    doc.fillColor(MUTED).font('Helvetica').fontSize(8).text(label, x + 10, ly, { width: w / 2 - 14 });
    doc.fillColor(INK).font('Helvetica-Bold').fontSize(9)
      .text(String(value), x + w / 2, ly - 1, { width: w / 2 - 12, align: 'right' });
    ly += 18;
  }
}

// A two-column ledger panel (label / Rs. value rows) ending in a bold total row.
// Returns the y just below the panel so the caller can align the Net headline.
function _ledger(doc, x, y, w, heading, rows, totalLabel, totalValue) {
  const rowH = 18;
  const headH = 22;
  const totH = 24;
  const bodyH = Math.max(rows.length, 1) * rowH;
  const h = headH + bodyH + totH;

  doc.rect(x, y, w, h).fillAndStroke('#FFFFFF', LINE);
  doc.rect(x, y, w, headH).fill(WASH);
  doc.fillColor(MUTED).font('Helvetica-Bold').fontSize(9).text(heading, x + 10, y + 7, { width: w - 20 });

  let ry = y + headH + 2;
  doc.font('Helvetica').fontSize(9);
  for (const [label, value] of rows) {
    doc.fillColor(INK).text(String(label), x + 10, ry + 3, { width: w - 130 });
    doc.fillColor(INK).text(String(value), x + w - 120, ry + 3, { width: 110, align: 'right' });
    ry += rowH;
  }

  const ty = y + headH + bodyH;
  doc.moveTo(x, ty).lineTo(x + w, ty).strokeColor(LINE).lineWidth(0.5).stroke();
  doc.fillColor(INK).font('Helvetica-Bold').fontSize(10).text(totalLabel, x + 10, ty + 6, { width: w - 130 });
  doc.fillColor(INDIGO).font('Helvetica-Bold').fontSize(10)
    .text(String(totalValue), x + w - 120, ty + 6, { width: 110, align: 'right' });

  return y + h;
}

module.exports = { renderPayslip, deductionLedger };
