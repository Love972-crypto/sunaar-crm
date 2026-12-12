// ============================================================================
// Q-015 — the printed payslip must add up.
// ============================================================================
// A payslip prints `Net Payable` under a heading that reads *(Gross - Deductions)*. The run
// computes `net_payable = gross_earnings - totalDeductions` where
// `totalDeductions = epf + esi + pt + tds + penalties + other_deductions + loan_recovery`
// (payrollRun.js:744-746). The printed ledger used to omit `loan_recovery` from both the rows
// and the total, so on any run with a loan installment the document silently disagreed with
// itself and the employee was short by the installment with no line explaining it.
//
// These are pure arithmetic tests over the exported ledger builder — no database, no PDF, no
// network — so they run in every environment and fail loudly if the row is ever dropped again.

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const { deductionLedger } = require('../src/services/payslipPdf');

const num = (v) => Number(v || 0);

// Mirrors payrollRun.js:744-746 exactly.
const netPayable = (line) =>
  num(line.gross_earnings) -
  (num(line.epf) + num(line.esi) + num(line.pt) + num(line.tds) +
   num(line.penalties) + num(line.other_deductions) + num(line.loan_recovery));

const line = (over = {}) => ({
  gross_earnings: 47100, epf: 1800, esi: 0, pt: 200, tds: 0,
  penalties: 0, other_deductions: 0, loan_recovery: 0, ...over,
});

const labels = (l, snap) => deductionLedger(l, snap).rows.map((r) => r[0]);

describe('the printed deduction ledger', () => {
  it('adds up to the net the run actually pays — with a loan installment', () => {
    const l = line({ loan_recovery: 2500, penalties: 100 });
    const { total } = deductionLedger(l, {});
    assert.equal(num(l.gross_earnings) - total, netPayable(l),
      'Gross - printed Deductions must equal the Net Payable printed beneath it');
  });

  it('adds up with no loan installment, which is the common case', () => {
    const l = line();
    const { total } = deductionLedger(l, {});
    assert.equal(num(l.gross_earnings) - total, netPayable(l));
  });

  it('adds up when every optional deduction is present at once', () => {
    const l = line({ esi: 353, tds: 4200, penalties: 250, other_deductions: 1200, loan_recovery: 3000 });
    const { total } = deductionLedger(l, {});
    assert.equal(num(l.gross_earnings) - total, netPayable(l));
  });

  it('names the loan installment on the document whenever one was recovered', () => {
    assert.ok(labels(line({ loan_recovery: 2500 }), {}).includes('Loan recovery (EMI)'),
      'a recovered installment must be a named row, not an unexplained shortfall');
  });

  it('uses the same words as the payroll preview, so one thing has one name', () => {
    // process_payroll_page.dart:2134 and :2523 both print 'Loan recovery (EMI)'.
    assert.ok(labels(line({ loan_recovery: 1 }), {}).includes('Loan recovery (EMI)'));
  });

  it('omits the loan row entirely when nothing was recovered', () => {
    assert.ok(!labels(line({ loan_recovery: 0 }), {}).includes('Loan recovery (EMI)'),
      'a zero row would imply a loan the employee does not have');
  });

  it('always prints the four statutory rows, including the zeroes', () => {
    // A statutory head that is legitimately zero still has to be shown; its absence would read
    // as "not applicable" rather than "nil this month".
    const l = labels(line(), {});
    for (const head of ['EPF (employee)', 'ESI (employee)', 'Professional Tax']) {
      assert.ok(l.includes(head), `${head} must always be printed`);
    }
    assert.ok(l.some((x) => x.startsWith('TDS (')), 'TDS must always be printed, with its mode');
  });

  it('carries the TDS mode from the run snapshot, not a guess', () => {
    assert.ok(labels(line(), { tds_mode: 'computed' }).includes('TDS (computed)'));
    assert.ok(labels(line(), {}).includes('TDS (manual)'), 'manual is the documented fallback');
  });

  it('treats a null or string amount the way the run does', () => {
    // node-pg hands NUMERIC back as a string; a missing column arrives as null.
    const l = line({ loan_recovery: '2500.00', other_deductions: null });
    const { total } = deductionLedger(l, {});
    assert.equal(num(l.gross_earnings) - total, netPayable(l));
    assert.equal(total, 1800 + 200 + 2500);
  });
});
